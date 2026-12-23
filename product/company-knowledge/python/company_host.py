"""公司 HTTP Host 的 CUA 身分、查用收件與來源可讀接點。"""

from __future__ import annotations

import copy
import json
import re
import time
from contextlib import contextmanager
from dataclasses import dataclass, field
from threading import Lock

import requests

from company_store import StoreRejected
from jira_queue import CLOUD_ID, SITE
from knowledge_read import read_reviewed, read_usage_references
from knowledge_retrieval import retrieve_readable

API = f"https://api.atlassian.com/ex/jira/{CLOUD_ID}/rest/api/3"
RESOURCES = "https://api.atlassian.com/oauth/token/accessible-resources"
# 15 列、129 次新鮮驗權、每次 200ms 的量測約需 28 秒，保留有界餘裕。
AUTHORITY_BUDGET_SECONDS = 60
_HTTP = requests.Session()
_HTTP.trust_env = False
_HTTP_LOCK = Lock()
SOURCE = re.compile(r"([A-Z][A-Z0-9_]*-[1-9][0-9]*)(?:#(/.*))?\Z")
FIELD = re.compile(r"/fields/(?:summary|description)(?:/.*)?\Z")
COMMENT = re.compile(r"/comments/([1-9][0-9]*)/body(?:/.*)?\Z")


class HostRejected(Exception):
    """對外只傳固定狀態，保留服務故障與查無內容的差異。"""

    def __init__(self, status, code):
        super().__init__(code)
        self.status = status
        self.code = code


def jira_get(url, token):
    """重用固定官方 HTTPS 連線，逐次傳本人的 bearer 並清除使用者 cookie。"""
    if not (url == RESOURCES or url.startswith(API + "/")):
        raise HostRejected(503, "AUTHORITY_UNAVAILABLE")
    with _HTTP_LOCK:
        _HTTP.cookies.clear()
        try:
            with _HTTP.get(url, headers={"Authorization": "Bearer " + token, "Accept": "application/json"},
                           timeout=(3, 3), allow_redirects=False, stream=True) as response:
                if response.status_code in (401, 403, 404):
                    return response.status_code, None
                if response.status_code != 200:
                    raise HostRejected(503, "AUTHORITY_UNAVAILABLE")
                data = bytearray()
                for chunk in response.iter_content(chunk_size=8192):
                    data.extend(chunk)
                    if len(data) > 1024 * 1024:
                        raise HostRejected(503, "AUTHORITY_UNAVAILABLE")
                return response.status_code, json.loads(data)
        except (requests.RequestException, OSError, ValueError, RecursionError):
            raise HostRejected(503, "AUTHORITY_UNAVAILABLE") from None
        finally:
            _HTTP.cookies.clear()


@dataclass(frozen=True)
class Principal:
    """只由已核對的 OAuth 回件建立，token 排除於文字表示。"""

    account_id: str
    token: str = field(repr=False)
    deadline: float = field(default_factory=lambda: time.monotonic() + AUTHORITY_BUDGET_SECONDS, repr=False, compare=False)


class JiraAuthority:
    """不保存 session／權限快取，身分及來源權限隨請求重新核實。"""

    identity_basis = "ATLASSIAN_OAUTH_MYSELF"

    def __init__(self, transport=jira_get):
        self.transport = transport

    def authenticate(self, authorization):
        match = re.fullmatch(r"Bearer ([A-Za-z0-9._~+/-]+=*)", authorization or "")
        if not match or len(match[1]) > 16384:
            raise HostRejected(401, "UNAUTHENTICATED")
        token = match[1]
        status, resources = self.transport(RESOURCES, token)
        if status in (401, 403):
            raise HostRejected(401, "UNAUTHENTICATED")
        if status != 200 or not isinstance(resources, list):
            raise HostRejected(503, "AUTHORITY_UNAVAILABLE")
        site = [row for row in resources if isinstance(row, dict)
                and row.get("id") == CLOUD_ID and row.get("url") == SITE]
        if len(site) != 1 or not isinstance(site[0].get("scopes"), list):
            raise HostRejected(403, "COMPANY_SITE_REQUIRED")
        if not {"read:jira-work", "read:jira-user"} <= set(site[0]["scopes"]):
            raise HostRejected(403, "IDENTITY_SCOPE_REQUIRED")
        status, profile = self.transport(API + "/myself", token)
        if status in (401, 403):
            raise HostRejected(401, "UNAUTHENTICATED")
        if (status != 200 or not isinstance(profile, dict)
                or not isinstance(profile.get("accountId"), str) or not profile["accountId"].strip()
                or profile.get("active") is not True or profile.get("accountType") != "atlassian"):
            raise HostRejected(403, "ACTIVE_EMPLOYEE_REQUIRED")
        return Principal(profile["accountId"], token)

    def current(self, principal):
        refreshed = self.authenticate("Bearer " + principal.token)
        if refreshed.account_id != principal.account_id:
            raise HostRejected(401, "IDENTITY_CHANGED")

    def readable_sources(self, principal, sources):
        if not isinstance(sources, list) or not sources or len(sources) > 100:
            return False
        for source in sources:
            if time.monotonic() > principal.deadline:
                raise HostRejected(503, "AUTHORITY_TIMEOUT")
            if not isinstance(source, dict) or not isinstance(source.get("ref"), str):
                return False
            match = SOURCE.fullmatch(source["ref"])
            if not match:
                return False
            key, pointer = match.groups()
            if pointer is None:
                return False
            if FIELD.fullmatch(pointer):
                path = f"/issue/{key}?fields=updated"
            elif comment := COMMENT.fullmatch(pointer):
                path = f"/issue/{key}/comment/{comment[1]}"
            else:
                return False
            status, payload = self.transport(API + path, principal.token)
            if status in (401, 403, 404):
                return False
            if status != 200 or not isinstance(payload, dict):
                raise HostRejected(503, "AUTHORITY_UNAVAILABLE")
            if comment_match := COMMENT.fullmatch(pointer or ""):
                if str(payload.get("id")) != comment_match[1]:
                    raise HostRejected(503, "AUTHORITY_UNAVAILABLE")
            elif payload.get("key") != key or not isinstance(payload.get("id"), str):
                raise HostRejected(503, "AUTHORITY_UNAVAILABLE")
        return True


class CompanyHost:
    """既有 Store 原件及檢索回呼的薄接線，呼叫端不提供可讀宣告。"""

    def __init__(self, store, *, scope, tokenizer, authority=None,
                 evaluation_client=None, evaluation_model=None, evaluation_authorize=None):
        if not isinstance(scope, str) or not scope.strip():
            raise ValueError("缺公司知識範圍")
        self.store = store
        self.scope = scope
        self.tokenizer = tokenizer
        if authority is None or any(not callable(getattr(authority, name, None))
                                    for name in ("authenticate", "current", "readable_sources")):
            raise ValueError("缺公司 CUA 身分與可讀接點")
        self.authority = authority
        self.identity_basis = getattr(authority, "identity_basis", "COMPANY_CUA")
        configured = (evaluation_client, evaluation_model, evaluation_authorize)
        if any(value is not None for value in configured) and (
                not callable(getattr(evaluation_client, "complete", None))
                or not isinstance(evaluation_model, str)
                or not re.fullmatch(r"[a-zA-Z0-9_.:-]{1,128}", evaluation_model)
                or not callable(evaluation_authorize)):
            raise ValueError("評估須同時提供可信模型 client、model 及用途接點")
        self.evaluation_client = evaluation_client
        self.evaluation_model = evaluation_model
        self.evaluation_authorize = evaluation_authorize

    def _callbacks(self, principal, revisions, failures):
        def sources(refs):
            try:
                return self.authority.readable_sources(principal, refs)
            except HostRejected as error:
                failures.append(error)
                raise

        def row(row_id):
            return self.store.get(id=row_id, scope=self.scope, reviewed_revision=(revisions or {}).get(row_id))

        def knowledge(row_id):
            try:
                current = self.store.get(id=row_id, scope=self.scope)
                selected = row(row_id) if revisions and row_id in revisions else current
                return (sources(current["source_refs"])
                        and (selected["source_refs"] == current["source_refs"] or sources(selected["source_refs"])))
            except StoreRejected:
                return False

        def aspect(row_id, aspect_id):
            if not knowledge(row_id):
                return False
            selected = next((item for item in row(row_id).get("aspects", []) if item["id"] == aspect_id), None)
            current = self.store.get(id=row_id, scope=self.scope)
            current_aspect = next((item for item in current.get("aspects", []) if item["id"] == aspect_id), None)
            return (selected is not None and current_aspect is not None
                    and sources(current_aspect["source_refs"])
                    and (selected["source_refs"] == current_aspect["source_refs"] or sources(selected["source_refs"])))

        def conflict(row_id, side):
            for item in self.store.proposal_workspace(scope=self.scope):
                if item["id"] == row_id:
                    proposal = self.store.proposal_conflict(id=row_id, scope=self.scope,
                                                            expected_revision=item["revision"])
                    return sources(proposal["conflict"]["sides"][side]["source_refs"])
            return False

        def owner(row_id):
            return next((item.get("submission_context", {}).get("primary_owner")
                         for item in self.store.proposal_workspace(scope=self.scope) if item["id"] == row_id), None)

        return {"readable_knowledge": knowledge, "readable_aspect": aspect,
                "readable_conflict": conflict, "conflict_owner": owner}

    @contextmanager
    def _access(self, principal, revisions=None, failures=None):
        """保留 authority 故障，避免核心失敗關閉後被誤報為查無內容。"""
        self.authority.current(principal)
        if failures is None:
            failures = []
        try:
            yield self._callbacks(principal, revisions, failures)
        finally:
            if failures:
                raise failures[0]

    def retrieve(self, principal, query):
        if not isinstance(query, str) or not query.strip() or len(query.encode("utf-8")) > 512:
            raise ValueError("查詢內容無效")
        with self._access(principal) as callbacks:
            return retrieve_readable(self.store, query=query, scope=self.scope, tokenizer=self.tokenizer,
                                     **callbacks)

    def get(self, principal, row_id, revision):
        versions = {row_id: revision} if revision is not None else None
        with self._access(principal, versions) as callbacks:
            result = read_reviewed(self.store, id=row_id, scope=self.scope, revision=revision,
                readable_knowledge=callbacks["readable_knowledge"], readable_aspect=callbacks["readable_aspect"])
            # 回件只傳精確可讀版本，Store 內部歷史可能含未核准稿或其他面向。
            return {key: result[key] for key in ("id", "title", "body", "scope", "source_refs", "revision",
                    "aspects", "current_state", "current_revision") if key in result}

    def query(self, principal, payload):
        if (not isinstance(payload, dict) or set(payload) - {"scope"} != {"request_id", "task_ref", "query"}
                or payload.get("scope", self.scope) != self.scope):
            raise ValueError("查詢只接受 request_id、task_ref、query")
        if any(not isinstance(payload[key], str) or not payload[key].strip()
               or len(payload[key]) > limit for key, limit in (("request_id", 256), ("task_ref", 256), ("query", 512))):
            raise ValueError("查詢收件欄位無效")
        if len(payload["query"].encode("utf-8")) > 512:
            raise ValueError("查詢內容超過預算")
        result = self.store.accept_query(request_id=payload["request_id"], identity=principal.account_id,
            group=self.scope, scope=self.scope, task_ref=payload["task_ref"], query=payload["query"],
            retrieve_reply=lambda: self.retrieve(principal, payload["query"]))
        # 重送 receipt 僅保留版本識別，正文每次重建並核目前權限。
        return {**result, **self.references(principal, result["receipt"]["query_id"])}

    def references(self, principal, query_id):
        case = next((row for row in self.store.usage(identity=principal.account_id, scope=self.scope)["items"]
                     if row["query_id"] == query_id), None)
        if case is None:
            raise StoreRejected("查用紀錄不可讀")
        versions = {item["id"]: item["revision"] for item in case["reply_metadata"]["result_versions"]}
        with self._access(principal, versions) as callbacks:
            return read_usage_references(self.store, case=case,
                readable_knowledge=callbacks["readable_knowledge"], readable_aspect=callbacks["readable_aspect"])

    def usage(self, principal, status=None):
        """只回本人原案例；來源撤權不把待回報紀錄誤當已完成。"""
        self.authority.current(principal)
        result = self.store.usage(identity=principal.account_id, scope=self.scope, status=status)
        self.authority.current(principal)
        return result

    def report(self, principal, payload):
        """同仁只能回報本人查詢，整批驗證及重送沿原 Store。"""
        if not isinstance(payload, dict) or set(payload) != {"report_id", "cases"}:
            raise ValueError("回報只接受 report_id 與 cases")
        self.authority.current(principal)
        result = self.store.report_usage(identity=principal.account_id, scope=self.scope, payload=payload)
        self.authority.current(principal)
        return result

    def evaluate(self, principal, payload):
        """一次明示評估本人一案；模型、用途與來源權限由可信接點提供。"""
        from knowledge_evaluation import EvaluationRejected, evaluate_usage
        if (not isinstance(payload, dict) or set(payload) != {"attempt_id", "query_id"}
                or any(not isinstance(payload[key], str) or not payload[key].strip()
                       or not 1 <= len(payload[key]) <= 256
                       for key in ("attempt_id", "query_id"))):
            raise ValueError("評估只接受 attempt_id 與 query_id")
        if self.evaluation_client is None:
            raise HostRejected(503, "EVALUATION_UNAVAILABLE")
        query_id = payload["query_id"]
        case = next((row for row in self.usage(principal)["items"] if row["query_id"] == query_id), None)
        if case is None:
            raise StoreRejected("查用紀錄不可讀")
        original = self.store.usage_evaluation_case(query_id=query_id, scope=self.scope)
        versions = {row["id"]: row["revision"]
                    for row in [*original["reply"].get("candidates", []), *original["reply"]["results"]]}
        failures, last_request = [], None
        def ensure_available():
            if failures:
                raise failures[0]
        def checked(callback, *arguments):
            ensure_available()
            try:
                return callback(*arguments)
            except HostRejected as error:
                failures.append(error)
                raise
        def can_evaluate(selected):
            return selected == query_id and any(row["query_id"] == selected
                for row in checked(self.usage, principal)["items"])
        def authorize(request):
            nonlocal last_request
            last_request = copy.deepcopy(request)
            checked(self.authority.current, principal)
            return checked(self.evaluation_authorize, principal, request) is True
        class CheckedClient:
            def complete(_client, **request):
                # 第二次備料也可能遇到間歇故障，模型呼叫前再核同一失敗集合。
                ensure_available()
                return self.evaluation_client.complete(**request)
        try:
            with self._access(principal, versions, failures) as callbacks:
                result = evaluate_usage(self.store, CheckedClient(), attempt_id=payload["attempt_id"],
                    authorize=authorize, query_ids=[query_id], scope=self.scope, model=self.evaluation_model,
                    can_evaluate_case=can_evaluate,
                    **{key: callbacks[key] for key in ("readable_knowledge", "readable_aspect", "readable_conflict")})
                self.authority.current(principal)
                if last_request is None or not authorize(last_request):
                    raise HostRejected(403, "EVALUATION_NOT_PERMITTED")
                return result
        except EvaluationRejected:
            raise HostRejected(403, "EVALUATION_NOT_PERMITTED") from None
        finally:
            # 核心失敗關閉可能將 callback 故障轉成 StoreRejected，Host 保留原服務狀態。
            if failures:
                raise failures[0]
