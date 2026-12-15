"""核對 Host 已供給的固定 12 票 Jira 資料切片。"""

from __future__ import annotations

import hashlib
import json
import re
from datetime import datetime
from typing import Any

from jira_queue import CLOUD_ID, FIXED_KEYS, JQL, SITE


class InvalidInput(ValueError):
    """來源範圍或分頁形狀違反固定契約。"""


MAX_ISSUES = len(FIXED_KEYS)
OAUTH_ERROR_CODES = frozenset({
    "OAUTH_SCOPE_DENIED", "OAUTH_SITE_MISMATCH", "OAUTH_SITE_NOT_GRANTED",
    "OAUTH_RESOURCES_INVALID", "OAUTH_TOKEN_MISSING", "OAUTH_RESOURCES_REJECTED",
    "OAUTH_UNCLASSIFIED",
})
ERROR_CODES = frozenset({
    "RATE_LIMITED", "FORBIDDEN", "NOT_FOUND", "INTERRUPTED", "UNREACHABLE", "HTTP_ERROR",
}) | OAUTH_ERROR_CODES
_TZ = re.compile(r"(?:Z|[+-]\d{2}:?\d{2})\Z")


def _time(value: Any) -> datetime:
    if not isinstance(value, str) or not _TZ.search(value):
        raise InvalidInput("來源時間必須含時區")
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as error:
        raise InvalidInput("來源時間格式無效") from error
    if parsed.tzinfo is None:
        raise InvalidInput("來源時間必須含時區")
    return parsed


def _scope(snapshot: Any) -> None:
    if not isinstance(snapshot, dict):
        raise InvalidInput("輸入必須是物件")
    if not (
        snapshot.get("source_system") == "jira-cloud"
        and snapshot.get("project") == "SSP"
        and snapshot.get("site") == SITE
        and snapshot.get("cloud_id") == CLOUD_ID
        and snapshot.get("jql") == JQL
        and snapshot.get("read_authorized") is True
    ):
        raise InvalidInput("來源或固定範圍不符")
    _time(snapshot.get("captured_at"))
    if not isinstance(snapshot.get("list_pages"), list) or not snapshot["list_pages"]:
        raise InvalidInput("缺少列票分頁")
    stop = snapshot.get("source_stop_reason")
    if stop is not None and (not isinstance(stop, str) or stop not in ERROR_CODES):
        raise InvalidInput("來源停損碼不合法")
    if not isinstance(snapshot.get("sources"), dict):
        raise InvalidInput("sources 必須是物件")
    if not set(snapshot["sources"]).issubset(FIXED_KEYS):
        raise InvalidInput("來源包含固定範圍以外的 key")


def _listing(pages: list[Any]) -> tuple[dict[str, str], bool, str | None]:
    listed: dict[str, str] = {}
    cursor: str | None = None
    seen: set[str | None] = set()
    complete = False
    reason: str | None = "LIST_NOT_COMPLETE"
    for index, page in enumerate(pages):
        if not isinstance(page, dict) or page.get("request_cursor") != cursor:
            raise InvalidInput("列票 cursor 不連續")
        if cursor in seen:
            raise InvalidInput("列票 cursor 形成循環")
        seen.add(cursor)
        if "error" in page:
            if not isinstance(page["error"], str) or page["error"] not in ERROR_CODES or index != len(pages) - 1:
                raise InvalidInput("列票錯誤頁無效")
            reason = page["error"]
            break
        rows = page.get("issues")
        has_next = page.get("has_next_page")
        if not isinstance(rows, list) or type(has_next) is not bool:
            raise InvalidInput("列票頁缺欄位")
        if has_next and not rows:
            raise InvalidInput("列票頁空轉")
        for row in rows:
            if not isinstance(row, dict) or row.get("key") not in FIXED_KEYS:
                raise InvalidInput("列票資料錯誤")
            key = row["key"]
            _time(row.get("updated"))
            if key in listed:
                raise InvalidInput("列票重複")
            listed[key] = row["updated"]
        if len(listed) > MAX_ISSUES:
            raise InvalidInput("超過票數上限")
        if has_next:
            following = page.get("next_cursor")
            if not isinstance(following, str) or not following or following == cursor:
                raise InvalidInput("下一頁 cursor 無效")
            if index == len(pages) - 1:
                reason = "INTERRUPTED"
                break
            cursor = following
        else:
            if index != len(pages) - 1 or page.get("next_cursor") is not None:
                raise InvalidInput("末頁後不得再有頁或 cursor")
            complete = set(listed) == set(FIXED_KEYS)
            reason = None if complete else "LIST_MISSING_KEY"
    return listed, complete, reason


def _comments(pages: Any) -> tuple[list[dict[str, str]] | None, str | None]:
    if not isinstance(pages, list) or not pages:
        return None, "COMMENTS_PAGES_MISSING"
    collected: list[dict[str, str]] = []
    seen: set[str] = set()
    total: int | None = None
    for index, page in enumerate(pages):
        if not (
            isinstance(page, dict)
            and type(page.get("startAt")) is int and page["startAt"] == len(collected)
            and type(page.get("total")) is int and page["total"] >= 0
            and type(page.get("maxResults")) is int and page["maxResults"] > 0
            and isinstance(page.get("comments"), list)
            and len(page["comments"]) <= page["maxResults"]
        ):
            return None, "COMMENTS_PAGE_INVALID"
        if total is None:
            total = page["total"]
        if page["total"] != total:
            return None, "COMMENTS_TOTAL_CHANGED"
        for comment in page["comments"]:
            if not (isinstance(comment, dict) and isinstance(comment.get("id"), str)
                    and comment["id"] and isinstance(comment.get("body"), str)):
                return None, "COMMENTS_BODY_INVALID"
            if comment["id"] in seen:
                return None, "COMMENTS_DUPLICATE"
            seen.add(comment["id"])
            collected.append({"id": comment["id"], "body": comment["body"]})
        if len(collected) > total:
            return None, "COMMENTS_OVERFLOW"
        last = len(collected) == total
        if "isLast" in page and (type(page["isLast"]) is not bool or page["isLast"] != last):
            return None, "COMMENTS_LAST_INCONSISTENT"
        if last and index != len(pages) - 1:
            return None, "COMMENTS_PAGES_INCONSISTENT"
        if not last and not page["comments"]:
            return None, "COMMENTS_STALLED"
    if len(collected) != total:
        return None, "COMMENTS_PARTIAL"
    return collected, None


def _issue(source: dict[str, Any], key: str, listed_updated: str) -> tuple[dict[str, Any] | None, str | None]:
    issue = source.get("issue")
    if not isinstance(issue, dict):
        return None, "ISSUE_MISSING"
    if issue.get("key") != key:
        return None, "ISSUE_KEY_MISMATCH"
    if not (isinstance(issue.get("summary"), str) and issue["summary"].strip()
            and isinstance(issue.get("description"), str)
            and isinstance(issue.get("status"), str) and issue["status"]):
        return None, "ISSUE_FIELDS_INCOMPLETE"
    try:
        actual = _time(issue.get("updated"))
    except InvalidInput:
        return None, "ISSUE_VERSION_INVALID"
    if actual != _time(listed_updated):
        return None, "VERSION_DRIFT_LIST_TO_READ"
    try:
        postcheck = _time(source.get("postcheck_updated"))
    except InvalidInput:
        return None, "POSTCHECK_MISSING_OR_INVALID"
    if postcheck != actual:
        return None, "VERSION_DRIFT_READ_TO_POSTCHECK"
    comments, reason = _comments(source.get("comment_pages"))
    if reason:
        return None, reason
    return {**{field: issue[field] for field in ("key", "summary", "description", "status", "updated")},
            "comments": comments, "comments_complete": True}, None


def _entry(key: str, status: str, reason: str | None, updated: str | None = None,
           digest: str | None = None) -> dict[str, Any]:
    return {"issue_key": key, "source_updated_at": updated, "status": status,
            "reason": reason, "source_digest": digest}


def process(snapshot: dict[str, Any]) -> dict[str, Any]:
    """只驗 Host 提供的快照；結果不代表即時 ACL 或 OAuth 核准。"""
    _scope(snapshot)
    listed, complete, list_reason = _listing(snapshot["list_pages"])
    sources = snapshot["sources"]
    accepted: list[dict[str, Any]] = []
    items: list[dict[str, Any]] = []
    for key in FIXED_KEYS:
        if key not in listed:
            items.append(_entry(key, "UNPROCESSED", list_reason or "LIST_MISSING_KEY"))
            continue
        source = sources.get(key)
        if source is None:
            stop = snapshot.get("source_stop_reason")
            items.append(_entry(key, "UNPROCESSED",
                                f"SOURCE_STOPPED_AFTER_{stop}" if stop else "SOURCE_NOT_FETCHED",
                                listed[key]))
            continue
        if not isinstance(source, dict):
            raise InvalidInput("來源項目必須是物件")
        if "error" in source:
            if not isinstance(source["error"], str) or source["error"] not in ERROR_CODES:
                raise InvalidInput("來源錯誤碼不合法")
            items.append(_entry(key, "ERROR", source["error"], listed[key]))
            continue
        issue, reason = _issue(source, key, listed[key])
        if reason:
            items.append(_entry(key, "INCOMPLETE", reason, listed[key]))
            continue
        accepted.append(issue)
        digest = hashlib.sha256(json.dumps(issue, ensure_ascii=False, separators=(",", ":")).encode("utf-8")).hexdigest()
        items.append(_entry(key, "READY", None, listed[key], digest))
    ready = complete and all(item["status"] == "READY" for item in items)
    return {
        "schema_version": "cjira-source-slice-v1",
        "status": "READY_SOURCE_SLICE" if ready else "BLOCKED_INCOMPLETE_SOURCE",
        "batch": {
            "project": "SSP", "cloud_id": CLOUD_ID, "site": SITE,
            "captured_at": snapshot["captured_at"], "jql": JQL,
            "scope_count": MAX_ISSUES, "max_issues": MAX_ISSUES,
            "source_list_complete": complete, "list_stop_reason": list_reason,
            "ready_count": sum(item["status"] == "READY" for item in items),
            "publishing": "DISABLED", "model_usage": 0,
            "authorization_evidence": "UPSTREAM_FLAG_UNVERIFIED",
        },
        "items": items,
        "source_packet": {
            "source_system": "jira-cloud", "project": "SSP", "cloud_id": CLOUD_ID,
            "site": SITE, "captured_at": snapshot["captured_at"], "jql": JQL,
            "issues": accepted, "has_next_page": False,
        } if ready else None,
    }
