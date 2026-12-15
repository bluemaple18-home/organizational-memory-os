"""公司 Host 提供 bearer 後建立的本行程 Jira 唯讀 Reader。"""

from __future__ import annotations

import hashlib
import json
import re
from typing import Any, Callable, Mapping
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, quote, urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from jira_queue import CLOUD_ID, FIXED_KEYS, JQL, SITE


class ReaderRejected(Exception):
    """公司 Jira 身分、站台或當次來源無法證明。"""


Transport = Callable[[str, Mapping[str, str]], Any]
_RESOURCES = "https://api.atlassian.com/oauth/token/accessible-resources"
_API = f"https://api.atlassian.com/ex/jira/{CLOUD_ID}"
_SEARCH = f"{_API}/rest/api/3/search/jql"
_ISSUE_V2 = f"{_API}/rest/api/2/issue/"
_ISSUE_V3 = f"{_API}/rest/api/3/issue/"
_PERMISSIONS = f"{_API}/rest/api/3/mypermissions"
_COMMENT_PAGE_SIZE = 100


def _http_json(url: str, headers: Mapping[str, str]) -> Any:
    request = Request(url, headers=dict(headers), method="GET")
    class NoRedirect(HTTPRedirectHandler):
        def redirect_request(self, request: Request, fp: Any, code: int,
                             msg: str, headers: Any, newurl: str) -> None:
            return None

    try:
        with build_opener(NoRedirect).open(request, timeout=15) as response:
            if response.status != 200:
                raise ReaderRejected("Jira HTTP 狀態不符")
            raw = response.read(8 * 1024 * 1024 + 1)
            if len(raw) > 8 * 1024 * 1024:
                raise ReaderRejected("Jira 回應超過上限")
            return json.loads(raw)
    except (HTTPError, URLError, TimeoutError, OSError, UnicodeError, ValueError) as error:
        raise ReaderRejected("Jira 唯讀請求失敗") from error


class CompanyJiraReader:
    """只持有 Host 明示交付的公司 token；不讀個人 Store 或憑證檔。"""

    def __init__(self, bearer_token: str, *, transport: Transport | None = None) -> None:
        if transport is None or transport is _http_json:
            raise ReaderRejected("TRUSTED_COMPANY_HOST_UNAVAILABLE")
        if not isinstance(bearer_token, str) or not bearer_token.strip() or not callable(transport):
            raise ReaderRejected("缺公司 Host bearer 或傳輸端")
        self._token = bearer_token
        self._transport = transport
        self._broken = False
        self.verified_oauth_scope = ""
        self.verified_oauth_cloud_id = ""
        self.verified_oauth_site = ""
        resources = self._get(_RESOURCES)
        if not isinstance(resources, list) or sum(
            isinstance(item, dict) and item.get("id") == CLOUD_ID and item.get("url") == SITE
            and isinstance(item.get("scopes"), list) and "read:jira-work" in item["scopes"]
            for item in resources
        ) != 1:
            self._broken = True
            raise ReaderRejected("公司 Jira OAuth 站台或唯讀 scope 未核實")
        self.verified_oauth_scope = "read:jira-work"
        self.verified_oauth_cloud_id = CLOUD_ID
        self.verified_oauth_site = SITE

    def _get(self, url: str) -> Any:
        if self._broken or not self._allowed_url(url):
            raise ReaderRejected("Jira Reader 已失效或請求超出固定主機")
        try:
            return self._transport(url, {"Authorization": f"Bearer {self._token}",
                                         "Accept": "application/json"})
        except Exception as error:
            self._broken = True
            raise ReaderRejected("Jira Host 傳輸失敗") from error

    @staticmethod
    def _allowed_url(url: str) -> bool:
        if url == _RESOURCES:
            return True
        parsed = urlsplit(url)
        base = urlsplit(_API)
        if (parsed.scheme, parsed.netloc) != (base.scheme, base.netloc) or parsed.fragment:
            return False
        query = parse_qs(parsed.query, keep_blank_values=True)
        if parsed.path == urlsplit(_SEARCH).path:
            return (query.get("jql") == [JQL] and query.get("fields") == ["updated"]
                    and query.get("maxResults") == [str(len(FIXED_KEYS))]
                    and set(query) <= {"jql", "fields", "maxResults", "nextPageToken"}
                    and ("nextPageToken" not in query or len(query["nextPageToken"]) == 1
                         and bool(query["nextPageToken"][0])))
        if parsed.path == urlsplit(_PERMISSIONS).path:
            return (set(query) == {"permissions", "issueKey"}
                    and query["permissions"] == ["BROWSE_PROJECTS"]
                    and query["issueKey"] in ([key] for key in FIXED_KEYS))
        for prefix in (_ISSUE_V2, _ISSUE_V3):
            path = urlsplit(prefix).path
            if parsed.path.startswith(path):
                rest = parsed.path[len(path):]
                if prefix == _ISSUE_V3:
                    return rest in FIXED_KEYS and query == {"fields": ["updated"]}
                if rest in FIXED_KEYS:
                    return query == {"fields": ["summary,description,updated,status"]}
                if rest.endswith("/comment") and rest[:-8] in FIXED_KEYS:
                    return (set(query) == {"startAt", "maxResults"}
                            and query["maxResults"] == [str(_COMMENT_PAGE_SIZE)]
                            and len(query["startAt"]) == 1
                            and query["startAt"][0].isdecimal())
                return False
        return False

    def identity_fingerprint(self) -> str:
        if self._broken or not self.verified_oauth_scope:
            raise ReaderRejected("Jira Reader 身分未核實")
        return hashlib.sha256((CLOUD_ID + ":" + self._token).encode("utf-8")).hexdigest()

    def precheck(self, key: str) -> dict[str, str]:
        if key not in FIXED_KEYS or not self.verified_oauth_scope:
            raise ReaderRejected("票號超出固定來源")
        url = f"{_API}/rest/api/3/issue/{quote(key, safe='')}?fields=updated"
        issue = self._get(url)
        if not (isinstance(issue, dict) and issue.get("key") == key
                and isinstance(issue.get("id"), str) and re.fullmatch(r"\d+", issue["id"])
                and isinstance(issue.get("fields"), dict)
                and isinstance(issue["fields"].get("updated"), str)):
            raise ReaderRejected("Jira 單票身分或版本缺失")
        return {"issue_key": key, "issue_id": issue["id"], "updated": issue["fields"]["updated"]}

    def mypermissions(self, *, permissions: str, issue_key: str) -> dict[str, Any]:
        if permissions != "BROWSE_PROJECTS" or issue_key not in FIXED_KEYS or not self.verified_oauth_scope:
            raise ReaderRejected("權限請求超出固定範圍")
        query = urlencode({"permissions": permissions, "issueKey": issue_key})
        result = self._get(f"{_API}/rest/api/3/mypermissions?{query}")
        if not isinstance(result, dict):
            raise ReaderRejected("Jira 權限回應無效")
        return result

    def list_page(self, *, jql: str, cursor: str | None = None) -> dict[str, Any]:
        """只列固定 JQL；搜尋分頁形狀由收集層再核對。"""
        if jql != JQL or (cursor is not None and (not isinstance(cursor, str) or not cursor)):
            raise ReaderRejected("查詢超出固定來源")
        query = {"jql": JQL, "maxResults": len(FIXED_KEYS), "fields": "updated"}
        if cursor is not None:
            query["nextPageToken"] = cursor
        result = self._get(f"{_SEARCH}?{urlencode(query)}")
        if not isinstance(result, dict):
            raise ReaderRejected("Jira 搜尋回應無效")
        return result

    def issue_and_comments(self, key: str) -> dict[str, Any]:
        """以 v2 取得 wiki 本文及完整留言；只回傳固定票號。"""
        if key not in FIXED_KEYS:
            raise ReaderRejected("票號超出固定來源")
        query = urlencode({"fields": "summary,description,updated,status"})
        raw = self._get(f"{_ISSUE_V2}{quote(key, safe='')}?{query}")
        fields = raw.get("fields") if isinstance(raw, dict) else None
        if not (isinstance(fields, dict) and raw.get("key") == key
                and isinstance(raw.get("id"), str) and re.fullmatch(r"\d+", raw["id"])
                and isinstance(fields.get("summary"), str)
                and isinstance(fields.get("description"), str)
                and isinstance(fields.get("updated"), str)
                and isinstance(fields.get("status"), dict)
                and isinstance(fields["status"].get("name"), str)):
            raise ReaderRejected("Jira 本文欄位不完整或非 wiki 文字")
        return {"source_issue_id": raw["id"],
                "issue": {"key": key, "summary": fields["summary"],
                          "description": fields["description"],
                          "updated": fields["updated"], "status": fields["status"]["name"]},
                "comment_pages": self.comment_pages(key)}

    def comment_pages(self, key: str) -> list[dict[str, Any]]:
        """依回傳筆數推進，遇到總數漂移、空轉或超頁即停止。"""
        if key not in FIXED_KEYS:
            raise ReaderRejected("票號超出固定來源")
        pages: list[dict[str, Any]] = []
        start = 0
        total: int | None = None
        for _ in range(100):
            query = urlencode({"startAt": start, "maxResults": _COMMENT_PAGE_SIZE})
            raw = self._get(f"{_ISSUE_V2}{quote(key, safe='')}/comment?{query}")
            if not (isinstance(raw, dict) and type(raw.get("startAt")) is int
                    and raw["startAt"] == start and type(raw.get("total")) is int
                    and raw["total"] >= 0 and type(raw.get("maxResults")) is int
                    and raw["maxResults"] > 0 and isinstance(raw.get("comments"), list)
                    and len(raw["comments"]) <= raw["maxResults"]):
                raise ReaderRejected("Jira 留言分頁不合法")
            if total is None:
                total = raw["total"]
            if raw["total"] != total:
                raise ReaderRejected("Jira 留言總數中途變更")
            comments = raw["comments"]
            if any(not isinstance(item, dict) or not isinstance(item.get("id"), str)
                   or not item["id"] or not isinstance(item.get("body"), str)
                   for item in comments):
                raise ReaderRejected("Jira 留言不是文字")
            start += len(comments)
            if start > total or (start < total and not comments):
                raise ReaderRejected("Jira 留言分頁空轉或溢出")
            pages.append({"startAt": raw["startAt"], "maxResults": raw["maxResults"],
                          "total": total, "isLast": start == total,
                          "comments": [{"id": item["id"], "body": item["body"]} for item in comments]})
            if start == total:
                return pages
        raise ReaderRejected("Jira 留言超過分頁上限")
