"""固定 12 票的公司 Jira 首輪唯讀收集；原始來源只留在本行程。"""

from __future__ import annotations

import copy
from datetime import datetime, timezone
from typing import Any
from uuid import uuid4

from jira_company_reader import CompanyJiraReader, ReaderRejected
from jira_first_batch import process as first_batch_process
from jira_queue import CLOUD_ID, FIXED_KEYS, JQL, SITE
from jira_source_slice import InvalidInput, process as source_slice_process


MAX_LIST_PAGES = len(FIXED_KEYS)


class Attempt:
    """保留本輪來源、票 ID 與 Reader 身分；不可序列化或跨行程重用。"""

    __slots__ = ("_result", "_snapshot", "_issue_ids", "_reader", "_identity", "_run_id")

    def __init__(self, result: dict[str, Any], snapshot: dict[str, Any],
                 issue_ids: dict[str, str], reader: CompanyJiraReader, identity: str) -> None:
        self._result = copy.deepcopy(result)
        self._snapshot = copy.deepcopy(snapshot)
        self._issue_ids = issue_ids.copy()
        self._reader = reader
        self._identity = identity
        self._run_id = str(uuid4())

    @property
    def result(self) -> dict[str, Any]:
        return copy.deepcopy(self._result)

    @property
    def source_snapshot(self) -> dict[str, Any]:
        return copy.deepcopy(self._snapshot)

    @property
    def review_report(self) -> dict[str, Any]:
        """同版收集轉接既有待審佇列；不是正式模型或來源權威。"""
        source, review = self._result["source"], self._result["review"]
        if (not self.belongs_to(self._reader) or source["status"] != "READY_SOURCE_SLICE"
                or not isinstance(review, dict)):
            raise InvalidInput("不完整來源不能產生待審報表")
        return copy.deepcopy({
            "status": "READY_FOR_HUMAN_REVIEW", "run_id": self._run_id,
            "batch": {**source["batch"],
                      "authorization_evidence": "OAUTH_ACCESSIBLE_RESOURCES_VERIFIED",
                      "authorization_scope": self._reader.verified_oauth_scope,
                      "authorization_cloud_id": self._reader.verified_oauth_cloud_id,
                      "authorization_site": self._reader.verified_oauth_site},
            "items": source["items"], "review": review,
            "authority_attested": False, "downstream_eligible": False,
            "company_release": "NO_GO", "published": False,
        })

    @property
    def issue_ids(self) -> dict[str, str]:
        return self._issue_ids.copy()

    def belongs_to(self, reader: CompanyJiraReader) -> bool:
        return reader is self._reader and reader.identity_fingerprint() == self._identity

    def __reduce_ex__(self, protocol: int) -> None:
        raise TypeError("Jira attempt 不可序列化")


def _list_pages(reader: CompanyJiraReader) -> list[dict[str, Any]]:
    pages: list[dict[str, Any]] = []
    cursor: str | None = None
    seen: set[str | None] = set()
    keys: set[str] = set()
    for _ in range(MAX_LIST_PAGES):
        if cursor in seen:
            raise InvalidInput("Jira 列票游標循環")
        seen.add(cursor)
        raw = reader.list_page(jql=JQL, cursor=cursor)
        if not (isinstance(raw.get("issues"), list) and type(raw.get("isLast")) is bool):
            raise InvalidInput("Jira 列票回應無效")
        rows = []
        for issue in raw["issues"]:
            fields = issue.get("fields") if isinstance(issue, dict) else None
            key = issue.get("key") if isinstance(issue, dict) else None
            if (key not in FIXED_KEYS or key in keys or not isinstance(fields, dict)
                    or not isinstance(fields.get("updated"), str)):
                raise InvalidInput("Jira 列票包含範圍外、重複或缺欄位的票")
            keys.add(key)
            rows.append({"key": key, "updated": fields["updated"]})
        last, following = raw["isLast"], raw.get("nextPageToken")
        if (last and following is not None) or (not last and
                (not isinstance(following, str) or not following or not rows)):
            raise InvalidInput("Jira 列票游標與末頁不符")
        pages.append({"request_cursor": cursor, "next_cursor": following,
                      "has_next_page": not last, "issues": rows})
        if last:
            if keys != set(FIXED_KEYS):
                raise InvalidInput("Jira 固定 12 票未取齊")
            return pages
        cursor = following
    raise InvalidInput("Jira 列票超過分頁上限")


def collect_attempt(*, reader: CompanyJiraReader, cloud_id: str = CLOUD_ID,
                    captured_at: str | None = None) -> Attempt:
    """同一已核對 Reader 擷取全部來源；處理結果仍不構成正式授權。"""
    if (type(reader) is not CompanyJiraReader or cloud_id != CLOUD_ID
            or reader.verified_oauth_scope != "read:jira-work"
            or reader.verified_oauth_cloud_id != CLOUD_ID
            or reader.verified_oauth_site != SITE):
        raise ReaderRejected("公司 Jira Reader 身分或站台不符")
    identity = reader.identity_fingerprint()
    for key in FIXED_KEYS:
        permission = reader.mypermissions(permissions="BROWSE_PROJECTS", issue_key=key)
        if (not isinstance(permission, dict)
                or not isinstance(permission.get("permissions"), dict)
                or not isinstance(permission["permissions"].get("BROWSE_PROJECTS"), dict)
                or permission["permissions"]["BROWSE_PROJECTS"].get("havePermission") is not True):
            raise ReaderRejected("Jira 票讀取權限不足")
    stamp = captured_at or datetime.now(timezone.utc).isoformat()
    pages = _list_pages(reader)
    sources: dict[str, Any] = {}
    issue_ids: dict[str, str] = {}
    for key in FIXED_KEYS:
        source = reader.issue_and_comments(key)
        postcheck = reader.precheck(key)
        if (postcheck["issue_key"] != key or source["source_issue_id"] != postcheck["issue_id"]):
            raise ReaderRejected("Jira 票 ID 在讀取中變更")
        issue_ids[key] = source.pop("source_issue_id")
        source["postcheck_updated"] = postcheck["updated"]
        sources[key] = source
    if reader.identity_fingerprint() != identity:
        raise ReaderRejected("Jira Reader 身分在讀取中變更")
    snapshot = {"source_system": "jira-cloud", "project": "SSP", "site": SITE,
                "cloud_id": CLOUD_ID, "jql": JQL, "captured_at": stamp,
                "read_authorized": True, "list_pages": pages, "sources": sources,
                "source_stop_reason": None}
    source_result = source_slice_process(snapshot)
    source_packet = source_result.pop("source_packet")
    result = {"source": source_result, "review": first_batch_process(source_packet)
              if source_packet is not None else None}
    return Attempt(result, snapshot, issue_ids, reader, identity)


def collect(*, reader: CompanyJiraReader, cloud_id: str = CLOUD_ID,
            captured_at: str | None = None) -> dict[str, Any]:
    """只回傳已正規化的本地待審結果。"""
    return collect_attempt(reader=reader, cloud_id=cloud_id, captured_at=captured_at).result
