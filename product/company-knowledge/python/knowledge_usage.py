"""SSP-358：同一 knowledge.json 的查詢受理與使用結果；不執行 I/O。"""

from __future__ import annotations

import copy
import hashlib
import json
from datetime import datetime, timezone
from uuid import UUID

from company_store import StoreRejected


PROGRESS = {"NOT_USED_YET", "VERIFYING"}
FINAL = {"SOLVED", "PARTIAL", "UNSOLVED", "NOT_ADOPTED", "NO_USABLE_KNOWLEDGE", "CLOSED_UNVERIFIED"}
EVIDENCE_KINDS = {"SELF_REPORTED", "TEST_RECORD", "ARTIFACT"}


def _text(value, limit=4096):
    return isinstance(value, str) and bool(value.strip()) and len(value) <= limit


def _time():
    return datetime.now(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z")


def _reported_time(value):
    if value is None:
        return None
    if not isinstance(value, str):
        raise StoreRejected("使用或驗證時間無效")
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        raise StoreRejected("使用或驗證時間無效") from None
    if parsed.tzinfo is None:
        raise StoreRejected("使用或驗證時間須含時區")
    return value


def _digest(value):
    try:
        return hashlib.sha256(json.dumps(value, ensure_ascii=False, sort_keys=True,
            separators=(",", ":"), allow_nan=False).encode("utf-8")).hexdigest()
    except (TypeError, ValueError, UnicodeError, RecursionError):
        raise StoreRejected("查用資料不是有效 JSON") from None


def query_request(*, request_id, identity, group, scope, task_ref, query):
    """identity／group／scope 由可信 Host 傳入，不從使用者 JSON 讀取。"""
    if (any(not _text(value, 256) for value in (request_id, identity, group, scope, task_ref))
            or not _text(query, 512) or len(query.encode("utf-8")) > 512):
        raise StoreRejected("查詢受理欄位無效")
    return dict(request_id=request_id, identity=identity, scope=scope, task_ref=task_ref, query=query)


def _cases(data):
    rows = data.get("usage_cases", [])
    if (not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows)
            or any(not {"query_id", "reply_id", "request", "request_digest", "group", "receipt",
                        "reply", "revision", "status", "history"} <= row.keys() for row in rows)
            or len({row["query_id"] for row in rows}) != len(rows)
            or len({row["reply_id"] for row in rows}) != len(rows)):
        raise StoreRejected("查用收件資料損壞")
    return rows


def find_query(data, request):
    matches = [row for row in _cases(data) if all(row["request"].get(key) == request[key]
               for key in ("request_id", "identity", "scope"))]
    if len(matches) > 1:
        raise StoreRejected("查詢受理識別重複")
    if not matches:
        return None
    row = matches[0]
    if row["request_digest"] != _digest(request) or row["request"] != request:
        raise StoreRejected("查詢識別已用於不同內容")
    return {"receipt": copy.deepcopy(row["receipt"]), "replayed": True}


def _uuid(value):
    try:
        return isinstance(value, str) and str(UUID(value)) == value
    except ValueError:
        return False


def accept_query(data, *, request, group, reply):
    prior = find_query(data, request)
    if prior is not None:
        return prior, False
    if (not isinstance(reply, dict) or not _uuid(reply.get("query_id")) or not _uuid(reply.get("reply_id"))
            or reply["query_id"] == reply["reply_id"] or reply.get("query") != request["query"].strip()
            or reply.get("status") not in ("CITED_RESULTS", "NO_TRUSTED_ANSWER")
            or not isinstance(reply.get("results"), list) or not isinstance(reply.get("context"), str)
            or not isinstance(reply.get("retrieval_config"), str)
            or (reply["status"] == "CITED_RESULTS") != bool(reply["results"])):
        raise StoreRejected("缺少實際檢索回覆")
    seen = set()
    for item in reply["results"]:
        if (not isinstance(item, dict) or not _text(item.get("id"), 256)
                or type(item.get("revision")) is not int or item["revision"] < 1
                or not isinstance(item.get("sections"), list) or not item["sections"]
                or item["id"] in seen):
            raise StoreRejected("實際回覆知識或選段無效")
        seen.add(item["id"])
        for section in item["sections"]:
            if (not isinstance(section, dict) or not {"aspect_id", "start", "end", "source_refs",
                    "context_start", "context_end"} <= section.keys()
                    or section["aspect_id"] is not None and not _text(section["aspect_id"], 256)
                    or any(type(section[key]) is not int for key in ("start", "end", "context_start", "context_end"))
                    or not 0 <= section["start"] < section["end"]
                    or not 0 <= section["context_start"] < section["context_end"] <= len(reply["context"])
                    or not isinstance(section["source_refs"], list) or not section["source_refs"]):
                raise StoreRejected("實際回覆來源選段無效")
            for ref in section["source_refs"]:
                if not isinstance(ref, dict) or not _text(ref.get("ref")) or not _text(ref.get("digest"), 128):
                    raise StoreRejected("實際回覆缺來源")
    rows = _cases(data)
    if any(row["query_id"] in (reply["query_id"], reply["reply_id"])
           or row["reply_id"] in (reply["query_id"], reply["reply_id"]) for row in rows):
        raise StoreRejected("檢索回覆識別已使用")
    saved = copy.deepcopy(reply)
    saved["trace_persisted"] = True
    _digest(saved)
    accepted_at = _time()
    metadata = {key: copy.deepcopy(saved[key]) for key in
                ("status", "reason", "retrieval_config", "timing_ms", "budget") if key in saved}
    metadata["result_versions"] = [{"id": item["id"], "revision": item["revision"],
                                   "sections": copy.deepcopy(item["sections"])} for item in saved["results"]]
    receipt = {"request_id": request["request_id"], "query_id": saved["query_id"], "reply_id": saved["reply_id"],
               "revision": 1, "status": "PENDING", "accepted_at": accepted_at, "trace_persisted": True,
               "reply_metadata": metadata}
    row = {"query_id": saved["query_id"], "reply_id": saved["reply_id"], "request": copy.deepcopy(request),
           "group": group, "request_digest": _digest(request), "receipt": receipt, "reply": saved,
           "revision": 1, "status": "PENDING", "latest": None, "history": []}
    data.setdefault("usage_cases", []).append(row)
    return {"receipt": copy.deepcopy(receipt), "replayed": False}, True


def _selection(items, reply):
    if not isinstance(items, list):
        raise StoreRejected("使用與未使用選段須為清單")
    sources = {item["id"]: item for item in reply["results"]}
    selected = set()
    for item in items:
        if (not isinstance(item, dict) or set(item) != {"id", "revision", "selected_sections"}
                or not isinstance(item["id"], str) or type(item["revision"]) is not int
                or not isinstance(item["selected_sections"], list) or not item["selected_sections"]):
            raise StoreRejected("使用結果選段欄位無效")
        original = sources.get(item["id"])
        if original is None or item["revision"] != original["revision"]:
            raise StoreRejected("使用結果不屬於原回覆版本")
        for section in item["selected_sections"]:
            if not any(_digest(section) == _digest(candidate) for candidate in original["sections"]):
                raise StoreRejected("使用結果不是原回覆精確選段")
            key = (item["id"], item["revision"], _digest(section))
            if key in selected:
                raise StoreRejected("使用選段重複")
            selected.add(key)
    return selected


def _report_case(case, row):
    required = {"query_id", "reply_id", "expected_revision", "outcome", "notes", "reason", "used", "unused", "evidence"}
    if not isinstance(case, dict) or not required <= case.keys() or set(case) - required - {"explicit_closeout", "used_at", "verified_at", "original_problem", "personal_final_answer"}:
        raise StoreRejected("使用回報 case 欄位不符")
    if (case["query_id"] != row["query_id"] or case["reply_id"] != row["reply_id"]
            or type(case["expected_revision"]) is not int or case["expected_revision"] != row["revision"]):
        raise StoreRejected("查詢／回覆關聯或受審版本不符")
    outcome = case["outcome"]
    if (not isinstance(outcome, str) or outcome not in PROGRESS | FINAL or not _text(case["notes"])
            or not isinstance(case["reason"], str) or len(case["reason"]) > 4096):
        raise StoreRejected("使用回報結果或註記無效")
    if ((outcome in {"NOT_ADOPTED", "NO_USABLE_KNOWLEDGE"} or not row["reply"]["results"])
            and not _text(case["reason"])):
        raise StoreRejected("未採用或無可用知識須有原因")
    used = _selection(case["used"], row["reply"])
    unused = _selection(case["unused"], row["reply"])
    if used & unused or outcome in {"NOT_ADOPTED", "NO_USABLE_KNOWLEDGE", "NOT_USED_YET"} and used:
        raise StoreRejected("採用與未採用註記互斥")
    evidence = case["evidence"]
    if not isinstance(evidence, list):
        raise StoreRejected("結果依據須為清單")
    refs = set()
    for item in evidence:
        if (not isinstance(item, dict) or set(item) != {"kind", "refs", "notes"}
                or not isinstance(item["kind"], str) or item["kind"] not in EVIDENCE_KINDS
                or not isinstance(item["refs"], list) or not item["refs"]
                or any(not _text(ref) for ref in item["refs"]) or not _text(item["notes"])):
            raise StoreRejected("結果依據種類、來源或註記無效")
        refs.update(item["refs"])
    for field in ("original_problem", "personal_final_answer"):
        shared = case.get(field)
        if shared is not None and (not isinstance(shared, dict) or set(shared) != {"text", "evidence_refs"}
                or not _text(shared["text"]) or not isinstance(shared["evidence_refs"], list) or not shared["evidence_refs"]
                or any(not isinstance(ref, str) or ref not in refs for ref in shared["evidence_refs"])):
            raise StoreRejected("原問題或個人答案須有本次獲准提交的依據關聯")
    closeout = case.get("explicit_closeout")
    if outcome == "CLOSED_UNVERIFIED":
        if (not isinstance(closeout, dict) or set(closeout) != {"query_id", "reply_id", "evidence_ref", "notes"}
                or closeout["query_id"] != row["query_id"] or closeout["reply_id"] != row["reply_id"]
                or not _text(closeout["evidence_ref"]) or closeout["evidence_ref"] not in refs
                or not _text(closeout["notes"])):
            raise StoreRejected("收尾未驗證須有本次明確收尾關聯依據")
    elif closeout is not None:
        raise StoreRejected("非收尾結果不得帶收尾處置")
    for field in ("used_at", "verified_at"):
        _reported_time(case.get(field))
    # 收到測試／產物引用不等於已驗證其真實性；無採用不歸功於知識。
    attribution = ({"SOLVED": "SUCCESS", "PARTIAL": "PARTIAL", "UNSOLVED": "FAILURE"}.get(outcome)
                   if used else None) or "NOT_EVALUATED"
    return dict(status="PENDING" if outcome in PROGRESS else "COMPLETE", attribution=attribution,
                result_basis="REPORTED", evidence_verified=False,
                used_at=case.get("used_at"), verified_at=case.get("verified_at"))


def report_usage(data, *, identity, scope, payload):
    if (not _text(identity, 256) or not _text(scope, 256) or not isinstance(payload, dict)
            or set(payload) != {"report_id", "cases"} or not _text(payload["report_id"], 256)
            or not isinstance(payload["cases"], list) or not 1 <= len(payload["cases"]) <= 100):
        raise StoreRejected("使用回報批次無效")
    digest = _digest(payload)
    rows = _cases(data)
    prior = [event for row in rows for event in row["history"] if event["report_id"] == payload["report_id"]]
    if prior:
        if any(event["identity"] != identity or event["scope"] != scope
               or event["request_digest"] != digest or event["receipt"] != prior[0]["receipt"] for event in prior):
            raise StoreRejected("回報識別已用於不同內容或身分")
        return {"receipt": copy.deepcopy(prior[0]["receipt"]), "replayed": True}, False
    known = {row["query_id"]: row for row in rows}
    changes, seen = [], set()
    for case in payload["cases"]:
        if not isinstance(case, dict) or not isinstance(case.get("query_id"), str) or case["query_id"] in seen:
            raise StoreRejected("回報 case 缺查詢識別或重複")
        seen.add(case["query_id"])
        row = known.get(case["query_id"])
        if row is None or row["request"]["identity"] != identity or row["request"]["scope"] != scope:
            raise StoreRejected("查詢不存在或不屬於本次身分")
        changes.append((row, case, _report_case(case, row)))
    received_at = _time()
    receipt = {"report_id": payload["report_id"], "received_at": received_at,
               "cases": [{"query_id": row["query_id"], "reply_id": row["reply_id"], "revision": row["revision"] + 1,
                          **result} for row, _case, result in changes]}
    for row, case, result in changes:
        row["revision"] += 1
        row["status"] = result["status"]
        row["latest"] = {**copy.deepcopy(case), **result, "received_at": received_at}
        row["history"].append({"report_id": payload["report_id"], "identity": identity, "scope": scope,
            "request_digest": digest, "received_at": received_at, "case": copy.deepcopy(case),
            "receipt": copy.deepcopy(receipt)})
    return {"receipt": receipt, "replayed": False}, True


def list_usage(data, *, identity, scope, status=None, include_scope=False):
    if (not _text(identity, 256) or not _text(scope, 256) or type(include_scope) is not bool
            or status not in (None, "PENDING", "COMPLETE")):
        raise StoreRejected("查用清單範圍無效")
    visible = [row for row in _cases(data) if row["request"]["scope"] == scope
               and (include_scope or row["request"]["identity"] == identity)
               and (status is None or row["status"] == status)]
    items = []
    for row in visible:
        items.append({"query_id": row["query_id"], "reply_id": row["reply_id"],
            "request_id": row["request"]["request_id"], "identity": row["request"]["identity"], "group": row["group"],
            "scope": scope, "task_ref": row["request"]["task_ref"], "query": row["request"]["query"],
            "accepted_at": row["receipt"]["accepted_at"], "revision": row["revision"], "status": row["status"],
            "reply_metadata": copy.deepcopy(row["receipt"]["reply_metadata"]), "latest": copy.deepcopy(row["latest"]),
            "history": [{"report_id": event["report_id"], "received_at": event["received_at"],
                         "case": copy.deepcopy(event["case"])} for event in row["history"]]})
    return {"items": items, "count": len(items),
            "pending": sum(item["status"] == "PENDING" for item in items),
            "reported_solved": sum(item["latest"] is not None and item["latest"]["attribution"] == "SUCCESS" for item in items)}
