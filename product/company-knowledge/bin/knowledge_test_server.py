#!/usr/bin/env python3
"""只使用合成知識的本機限時 HTTP 測試入口。"""

from __future__ import annotations

import argparse
import base64
import copy
from contextlib import nullcontext
import hashlib
import json
import os
import re
import stat
import sys
import tempfile
import threading
from uuid import UUID
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from company_store import CompanyStore, StoreRejected  # noqa: E402
from knowledge_preview import _private_bytes  # noqa: E402
from synthetic_model import _constant, _pairs, validate_saved_synthetic  # noqa: E402


SCOPE = "DEMO"
TOPIC_TITLE = "網站申請通知信"
PUBLIC_FIELDS = ("id", "title", "body", "scope", "source_refs", "revision", "history", "aspects", "state",
                 "classification", "classification_suggestion", "submission_context")
KNOWLEDGE_PATH = re.compile(r"/knowledge/([0-9a-f-]+)\Z")
CONSOLE_PATH = Path(__file__).resolve().parents[3] / ".work" / "JIRA-KNOWLEDGE-20261005" / "console-preview.html"
USAGE_IDENTITIES = {
    "demo-reader": ("示範讀者", "研發"),
    "demo-limited": ("示範受限同仁", "營運"),
    "demo-submitter": ("示範同仁", "研發"),
    "demo-owner": ("示範 Owner", "研發"),
}


def _source(ref: str) -> list[dict[str, str]]:
    return [{"ref": ref, "digest": hashlib.sha256(ref.encode("utf-8")).hexdigest()}]


def _public_history(row: dict, *, owner: bool = False) -> list[dict]:
    """對外歷史僅投影事件摘要，不帶未核准舊稿與內部回執。"""
    return [{key: event[key] for key in ("action", "actor", "at", "note") if key in event
             and (key != "note" or owner or event.get("action") in ("APPROVED", "REJECTED"))}
            for event in row.get("history", [])
            if event.get("action") in ("PROPOSED", "PROPOSAL_REVISED", "APPROVED", "REJECTED",
                                       "SUPPLEMENT_REQUESTED", "SUPPLEMENT_RESPONDED", "CONFLICT_RECORDED", "CONFLICT_RESOLVED",
                                       "CONFIRMED_PART_EXTRACTED", "CONFIRMED_PART_DRAFTED", "CLASSIFICATION_FEEDBACK")]


def create_demo(directory: Path) -> "Demo":
    """由既有 CompanyStore 建立一次性的合成、已核准資料。"""
    store = CompanyStore(directory)
    shared_source = _source("DEMO-1#/fields/summary")
    rows = [
        ("通知信排查", "建立網站申請後，可檢查通知信是否寄送成功。"),
        ("通知信值班設定", "測試收件信箱為 km-duty@example.invalid。"),
    ]
    ids = []
    for index, (title, body) in enumerate(rows):
        receipt = store.propose({
            "title": title, "body": "網站申請通知信的說明。", "scope": SCOPE,
            "source_refs": shared_source, "proposer": "測試提案人",
            "idempotency_key": f"demo-notification-{index}",
            "submission_context": {"group": "RD", "primary_owner": "示範 Owner"},
            "aspects": [{"id": "details", "title": title, "body": body,
                         "source_refs": shared_source}],
        })
        store.review(id=receipt["id"], scope=SCOPE, expected_revision=receipt["revision"],
                     reviewer="測試審核人", decision="APPROVE")
        ids.append(receipt["id"])
    shared = store.propose({
        "title": "通知信寄送與維運", "body": "網站申請建立後可檢查通知信的寄送狀態。",
        "scope": SCOPE, "source_refs": shared_source, "proposer": "測試提案人",
        "idempotency_key": "demo-notification-shared",
        "submission_context": {"group": "MD", "primary_owner": "示範 Owner"},
        "aspects": [
            {"id": "operations", "title": "一般排查", "body": "檢查寄送狀態與樣板名稱。",
             "source_refs": shared_source},
            {"id": "duty", "title": "值班收件設定",
             "body": "值班信箱為 facet-duty@example.invalid。",
             "source_refs": _source("DEMO-2#/comments/1")},
        ],
    })
    store.review(id=shared["id"], scope=SCOPE, expected_revision=shared["revision"],
                 reviewer="測試審核人", decision="APPROVE")
    ids.append(shared["id"])
    return Demo(store, ids)


def open_persistent_demo(directory: Path) -> "Demo":
    """僅開啟明示建立的私有合成 Store，不接管既有公司資料。"""
    directory = directory.absolute()
    if any(part.is_symlink() for part in (directory, *directory.parents)):
        raise StoreRejected("合成資料路徑不可經過 symlink")
    store = CompanyStore(directory)

    def claim(data):
        marker = data.get("demo_service")
        if marker is None:
            if data["records"] or store.path.exists():
                raise StoreRejected("既有非服務合成資料不得接管")
            data["demo_service"] = {"version": 1, "model_evidence": {}}
            return None, True
        if (not isinstance(marker, dict) or marker.get("version") != 1
                or not isinstance(marker.get("model_evidence"), dict)
                or any(not isinstance(row, dict) or row.get("scope") != SCOPE for row in data["records"])):
            raise StoreRejected("合成服務資料標記無效")
        return None, False

    store._with_data(True, claim)
    demo = create_demo(directory)
    demo.model_evidence = store._with_data(False, lambda data: (data["demo_service"]["model_evidence"], False))
    rows = store.proposal_workspace(scope=SCOPE)
    # 恢復原核准入口曾授予的合成讀取範圍；歷史引用仍需原 Store 精確版本驗證。
    reviewed = frozenset(row["id"] for row in rows
                         if any(event.get("action") == "APPROVED" for event in row.get("history", [])))
    demo.ids = tuple(row["id"] for row in rows if row.get("state") == "APPROVED")
    for token in ("demo-reader", "demo-submitter", "demo-owner"):
        demo.permissions[token] = reviewed
    return demo


class Demo:
    """明示可讀知識與面向；不開放 CompanyStore 的內部搜尋結果。"""

    def __init__(self, store: CompanyStore, ids: list[str], *, match_client=None, match_model=None, match_authorize=None) -> None:
        self.store = store
        self.ids = tuple(ids)
        self.model_evidence = {}
        self.match_client, self.match_model, self.match_authorize = match_client, match_model, match_authorize
        self.permissions = {"demo-reader": frozenset(ids),
                            "demo-limited": frozenset((ids[0], ids[2])),
                            "demo-submitter": frozenset(ids),
                            "demo-owner": frozenset(ids)}
        self.aspect_permissions = {"demo-reader": frozenset(("details", "operations", "duty")),
                                   "demo-limited": frozenset(("details", "operations")),
                                   "demo-submitter": frozenset(("details", "operations", "duty")),
                                   "demo-owner": frozenset(("details", "operations", "duty"))}

    def seed_model_run(self, directory: Path) -> None:
        """只讀明示私有合成產物，整批核對後沿既有提案路徑送審。"""
        try:
            info = directory.lstat()
            if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid()
                    or stat.S_IMODE(info.st_mode) != 0o700):
                raise ValueError("合成產物目錄權限不符")
            documents = []
            for name in ("request.json", "result.json"):
                file_info = (directory / name).lstat()
                if stat.S_IMODE(file_info.st_mode) != 0o600:
                    raise ValueError("合成產物檔案權限不符")
                raw = _private_bytes(directory, name, limit=1024 * 1024)
                documents.append(json.loads(raw.decode("utf-8"), object_pairs_hook=_pairs,
                                            parse_constant=_constant))
            proposals = validate_saved_synthetic(*documents)
        except (OSError, ValueError, TypeError, RecursionError):
            raise ValueError("固定合成產物無法載入或驗證") from None
        for item in proposals:
            receipt = self.store.propose(item["proposal"])
            self.model_evidence[receipt["id"]] = item["evidence"]

    def persist_model_evidence(self) -> None:
        """沿同 Store 原子合併證據；保存失敗可重跑同一合成模型產物。"""
        def save(data):
            data["demo_service"]["model_evidence"].update(copy.deepcopy(self.model_evidence))
            return None, True
        self.store._with_data(True, save)

    def seed_review_workflow(self) -> None:
        """明示選用的補件／衝突合成案例，全部走原 Store 入口。"""
        def propose(key, title, body, supersedes=None):
            return self.store.propose({"title": title, "body": body, "scope": SCOPE,
                "source_refs": _source("DEMO-workflow-" + key), "proposer": "示範同仁",
                "submission_context": {"group": "RD", "primary_owner": "示範 Owner"},
                "idempotency_key": "review-workflow-" + key, **({"supersedes": supersedes} if supersedes else {})})
        propose("supplement", "補件驗收：通知信寄送測試", "已提出路徑調整，尚缺寄送測試紀錄。")
        old = propose("old", "衝突驗收：預算生效時間", "舊版預算設定立即生效。")
        self.review({"id": old["id"], "revision": 1, "decision": "APPROVE"})
        draft = propose("new", "衝突驗收：預算生效時間", "新版投放端在下一整點載入。", old["id"])
        self.store.set_proposal_conflict(id=draft["id"], scope=SCOPE, expected_revision=1,
            actor="示範 Owner", operation_id="seed-conflict", sides={
                "A": {"title": "舊版立即生效", "body": "舊版預算設定立即生效。", "conditions": "舊版投放流程",
                      "source_refs": _source("DEMO-workflow-old")},
                "B": {"title": "新版整點載入", "body": "新版投放端在下一整點載入。", "conditions": "新版投放流程",
                      "source_refs": _source("DEMO-workflow-new")}})

    def get(self, row_id: str, token: str, revision: int | None = None) -> dict:
        if revision is not None:
            from knowledge_read import read_reviewed
            return read_reviewed(self.store, id=row_id, scope=SCOPE, revision=revision,
                readable_knowledge=lambda value: value in self.permissions[token],
                readable_aspect=lambda _id, aspect: aspect in self.aspect_permissions[token])
        if row_id not in self.permissions[token]:
            raise StoreRejected("知識不可讀")
        row = self.store.get(id=row_id, scope=SCOPE)
        aspects = row.get("aspects", [])
        if (row.get("state") != "APPROVED" or row.get("scope") != SCOPE
                or not isinstance(aspects, list)):
            raise StoreRejected("知識不可共享")
        result = {key: row[key] for key in PUBLIC_FIELDS if key in row}
        result["history"] = _public_history(row)
        result["aspects"] = [aspect for aspect in aspects
                             if isinstance(aspect, dict)
                             and aspect.get("id") in self.aspect_permissions[token]]
        return result

    def topic(self, token: str) -> dict:
        return {"title": TOPIC_TITLE,
                "results": [self.get(row_id, token) for row_id in self.ids
                            if row_id in self.permissions[token]]}

    def answer(self, query: str, token: str) -> dict:
        needle = query.lower()
        results = []
        for row_id in self.ids:
            if row_id not in self.permissions[token]:
                continue
            row = self.get(row_id, token)
            sections = [row, *row["aspects"]]
            if any(needle in section.get(field, "").lower()
                   for section in sections for field in ("title", "body")):
                results.append(row)
        return {"status": "CITED_RESULTS" if results else "NO_TRUSTED_ANSWER",
                "results": results}

    def retrieve(self, query: str, token: str) -> dict:
        """合成角色沿同一可讀範圍接正常檢索；不把此範圍當公司登入。"""
        from tokenizers import Tokenizer
        from knowledge_retrieval import retrieve_readable
        from knowledge_query import readable_match_decider
        readable = lambda row_id: row_id in self.permissions[token]
        readable_aspect = lambda row_id, aspect: readable(row_id) and aspect in self.aspect_permissions[token]
        decider = None
        if any(value is not None for value in (self.match_client, self.match_model, self.match_authorize)):
            decider = readable_match_decider(self.store, scope=SCOPE, client=self.match_client,
                model=self.match_model, authorize=self.match_authorize,
                readable_knowledge=readable, readable_aspect=readable_aspect)
        tokenizer_path = Path(__file__).resolve().parents[3] / ".tools/company-rag-research-20261208/probe/models/bge-small-zh/tokenizer.json"
        result = retrieve_readable(self.store, query=query, scope=SCOPE,
            readable_knowledge=readable, readable_aspect=readable_aspect,
            match_decider=decider,
            readable_conflict=lambda _id, _side: token == "demo-owner",
            conflict_owner=lambda row_id: next((row.get("submission_context", {}).get("primary_owner")
                for row in self.store.proposal_workspace(scope=SCOPE) if row["id"] == row_id), None),
            tokenizer=Tokenizer.from_file(str(tokenizer_path)))
        result.update(access_mode="DEMO_SYNTHETIC_ONLY", authority_attested=False)
        return result

    def accept_query(self, payload: dict, token: str) -> dict:
        """固定 Host 身分受理真 retrieve；重送僅回原回執與無正文中繼資料。"""
        if (not isinstance(payload, dict) or set(payload) != {"request_id", "scope", "task_ref", "query"}
                or payload["scope"] != SCOPE):
            raise ValueError("查詢受理欄位或範圍無效")
        identity, group = USAGE_IDENTITIES[token]
        fresh = []
        def retrieve():
            fresh.append(self.retrieve(payload["query"], token))
            return fresh[-1]
        result = self.store.accept_query(request_id=payload["request_id"], identity=identity, group=group,
            scope=SCOPE, task_ref=payload["task_ref"], query=payload["query"],
            retrieve_reply=retrieve)
        if not result["replayed"] and fresh:
            reply = fresh[0]
            try:
                for item in reply["results"]:
                    row = self.get(item["id"], token, item["revision"])
                    if row["current_state"] != "APPROVED" or row["current_revision"] != item["revision"]:
                        raise StoreRejected("回覆知識已更新")
                    sections = {None: row, **{aspect["id"]: aspect for aspect in row["aspects"]}}
                    for section in item["sections"]:
                        source = sections.get(section["aspect_id"])
                        if (source is None or source["body"][section["start"]:section["end"]]
                                != reply["context"][section["context_start"]:section["context_end"]]
                                or source["source_refs"] != section["source_refs"]):
                            raise StoreRejected("回覆選段已不可讀")
                    if token == "demo-owner":
                        identities = self.store.pending_conflict_revisions(scope=SCOPE, supersedes=item["id"])
                        if identities != [{"id": conflict["proposal_id"], "revision": conflict["revision"]}
                                           for conflict in item["conflicts"]]:
                            raise StoreRejected("待裁決版本已變更")
            except StoreRejected:
                result["reply_unavailable"] = "CURRENT_POLICY_OR_VERSION_CHANGED"
            else:
                reply["trace_persisted"] = True
                result["reply"] = reply
        result.update(access_mode="DEMO_SYNTHETIC_ONLY", authority_attested=False)
        return result

    def usage_report(self, payload: dict, token: str) -> dict:
        """結果只掛回本人原查詢；不將 Owner 角色當作代填他人結果的授權。"""
        identity, _group = USAGE_IDENTITIES[token]
        result = self.store.report_usage(identity=identity, scope=SCOPE, payload=payload)
        result.update(access_mode="DEMO_SYNTHETIC_ONLY", authority_attested=False)
        return result

    def usage(self, token: str, status: str | None = None) -> dict:
        """示範 Owner 可看同 scope；其餘角色只見自己的查用紀錄。"""
        identity, _group = USAGE_IDENTITIES[token]
        result = self.store.usage(identity=identity, scope=SCOPE, status=status, include_scope=token == "demo-owner")
        result.update(access_mode="DEMO_SYNTHETIC_ONLY", authority_attested=False)
        return result

    def submit(self, payload: dict) -> dict:
        """以示範同仁身分送入暫存 Store 的待審區。"""
        if not isinstance(payload, dict) or set(payload) != {"title", "body", "submission_id"}:
            raise ValueError("提交欄位不符")
        title, body, submission_id = (payload[key] for key in ("title", "body", "submission_id"))
        if (not isinstance(title, str) or not 1 <= len(title.strip()) <= 120
                or not isinstance(body, str) or not 1 <= len(body.strip()) <= 4096
                or not isinstance(submission_id, str)):
            raise ValueError("提交內容或識別無效")
        try:
            if str(UUID(submission_id)) != submission_id:
                raise ValueError("提交識別無效")
        except ValueError as error:
            raise ValueError("提交識別無效") from error
        return self.store.propose({
            "title": title.strip(), "body": body.strip(), "scope": SCOPE,
            "source_refs": [{"ref": f"DEMO-{submission_id}#/fields/body",
                             "digest": hashlib.sha256(body.strip().encode("utf-8")).hexdigest()}],
            "proposer": "示範同仁", "idempotency_key": submission_id,
            "submission_context": {"group": "RD", "primary_owner": "示範 Owner"},
        })

    def usage_references(self, query_id: str, token: str) -> dict:
        """先核查用紀錄所屬人，再依目前權限回讀精確公司引用。"""
        from knowledge_read import read_usage_references
        case = next((row for row in self.usage(token)["items"] if row["query_id"] == query_id), None)
        if case is None:
            raise StoreRejected("查用紀錄不可讀")
        return read_usage_references(self.store, case=case,
            readable_knowledge=lambda row_id: row_id in self.permissions[token],
            readable_aspect=lambda row_id, aspect: row_id in self.permissions[token] and aspect in self.aspect_permissions[token])

    def revise(self, payload: dict) -> dict:
        """Owner 只修改待審主文，來源與原提案身分沿用 Store 原件。"""
        required = {"id", "revision", "title", "body", "edit_id"}
        if not isinstance(payload, dict) or not required <= payload.keys() or set(payload) - required - {"expected_supersedes_revision"}:
            raise ValueError("改稿欄位不符")
        return self.store.revise_proposal(id=payload["id"], scope=SCOPE,
                                          expected_revision=payload["revision"], title=payload["title"],
                                          body=payload["body"], editor="示範 Owner", edit_id=payload["edit_id"],
                                          expected_supersedes_revision=payload.get("expected_supersedes_revision"))

    def review(self, payload: dict) -> dict:
        """示範 Owner 核准或退回精確受審版本。"""
        if (not isinstance(payload, dict) or not {"id", "revision", "decision"} <= set(payload)
                or set(payload) - {"id", "revision", "decision", "note", "classification_feedback"}
                or not isinstance(payload["id"], str) or type(payload["revision"]) is not int
                or payload["decision"] not in ("APPROVE", "REJECT")
                or not isinstance(payload.get("note", ""), str)
                or len(payload.get("note", "")) > 1000):
            raise ValueError("審核欄位不符")
        note = payload.get("note", "").strip() or None
        if payload["decision"] == "REJECT" and note is None:
            raise ValueError("退回須有理由")
        receipt = self.store.review(id=payload["id"], scope=SCOPE,
                                    expected_revision=payload["revision"],
                                    reviewer="示範 Owner", decision=payload["decision"],
                                    review_note=note, classification_feedback=payload.get("classification_feedback"))
        if receipt["state"] == "APPROVED" and receipt["id"] not in self.ids:
            self.ids += (receipt["id"],)
            for token in ("demo-reader", "demo-submitter", "demo-owner"):
                self.permissions[token] = self.permissions[token] | {receipt["id"]}
        if receipt["state"] == "APPROVED":
            current = {row["id"] for row in self.store.proposal_workspace(scope=SCOPE) if row.get("state") == "APPROVED"}
            self.ids = tuple(row_id for row_id in self.ids if row_id in current)
        return receipt

    def review_workflow(self, path: str, payload: dict) -> dict:
        """示範身分固定映射原審核入口，HTTP caller 不能指定 actor。"""
        fields, method, actor = {
            "supplement-request": ({"reason"}, self.store.request_supplement, "示範 Owner"),
            "supplement-response": ({"body", "note"}, self.store.respond_supplement, "示範同仁"),
            "conflict": ({"sides"}, self.store.set_proposal_conflict, "示範 Owner"),
            "resolve-conflict": ({"choice", "reason"}, self.store.resolve_proposal_conflict, "示範 Owner"),
            "classification-feedback": ({"feedback"}, self.store.feedback_classification, "示範 Owner"),
        }[path.rsplit("/", 1)[-1]]
        if not isinstance(payload, dict) or set(payload) != {"id", "revision", "operation_id"} | fields:
            raise ValueError("審核操作欄位不符")
        args = {field: payload[field] for field in fields}
        if path.endswith("supplement-response"):
            body = payload["body"]
            if not isinstance(body, str):
                raise ValueError("補件內容無效")
            args["source_refs"] = _source("DEMO-supplement-" + str(payload["operation_id"]))
            args["source_refs"][0]["digest"] = hashlib.sha256(body.encode("utf-8")).hexdigest()
        return method(id=payload["id"], scope=SCOPE, expected_revision=payload["revision"],
                      actor=actor, operation_id=payload["operation_id"], **args)

    def extract_confirmed_part(self, payload: dict) -> dict:
        """固定 Owner 分出待審內容；父衝突的版本與來源由原 Store 再核。"""
        if (not isinstance(payload, dict) or set(payload) !=
                {"id", "revision", "title", "body", "source_refs", "reason", "operation_id"}
                or not isinstance(payload["operation_id"], str) or not 1 <= len(payload["operation_id"]) <= 256):
            raise ValueError("分出內容欄位不符")
        parent = next((row for row in self.store.proposal_workspace(scope=SCOPE) if row["id"] == payload["id"]), None)
        if parent is None:
            raise StoreRejected("找不到原提案")
        return self.store.propose({"title": payload["title"], "body": payload["body"], "scope": SCOPE,
            "source_refs": payload["source_refs"], "proposer": parent["proposer"],
            "idempotency_key": "confirmed-part-" + payload["operation_id"],
            "derived_from": {"id": payload["id"], "revision": payload["revision"],
                             "actor": "示範 Owner", "reason": payload["reason"]}})

    def state(self, token: str) -> dict:
        """只投影示範頁需要的待審與已核准欄位。"""
        rows = self.store.proposal_workspace(scope=SCOPE)
        def project(row: dict) -> dict:
            result = {key: row[key] for key in
                      ("id", "title", "body", "revision", "state", "proposer", "source_refs")}
            result["supersedes"] = row.get("supersedes")
            if row["state"] == "APPROVED":
                snapshot = next((version for version in row.get("reviewed_versions", [])
                                 if version.get("revision") == row["revision"]), row.get("approved_snapshot", {}))
                result["approved_by"] = snapshot.get("reviewer") or next((event["actor"] for event in reversed(row.get("history", []))
                                                                        if event.get("action") == "APPROVED"), None)
            for field in ("classification", "classification_suggestion", "submission_context"):
                if field in row:
                    result[field] = copy.deepcopy(row[field])
            result["proposed_at"] = next((event["at"] for event in row.get("history", [])
                                          if event.get("action") == "PROPOSED"), None)
            result["review_note"] = next((event.get("note", "") for event in reversed(row.get("history", []))
                                           if event.get("action") == row["state"]), "")
            revised = any("previous" in event for event in row.get("history", []))
            if row["id"] in self.model_evidence and (token == "demo-owner" or not revised):
                result["model_evidence"] = copy.deepcopy(self.model_evidence[row["id"]])
            if token == "demo-owner" or (token == "demo-submitter" and row.get("state") == "PROPOSAL"
                                         and row.get("proposer") == "示範同仁"):
                result["review_context"] = copy.deepcopy(row.get("review_context", {}))
            if token == "demo-owner":
                result["supersedes_revision"] = row.get("supersedes_revision")
                original = next((item for item in rows if item["id"] == row.get("supersedes")
                                 and item["id"] in self.permissions[token]), None)
                if original is not None:
                    result["supersedes_current_revision"] = original["revision"]
                    result["supersedes_current_state"] = original["state"]
                    if row["state"] == "PROPOSAL":
                        result.setdefault("classification", {})["storage_path"] = original.get("classification", {}).get("storage_path")
                if "derived_from" in row:
                    result["derived_from"] = copy.deepcopy(row["derived_from"])
                result["draft_versions"] = [copy.deepcopy({key: event["previous"][key] for key in
                                                          ("revision", "title", "body", "source_refs", "review_context", "supersedes_revision", "classification", "classification_suggestion")
                                                          if key in event["previous"]})
                                            for event in row.get("history", [])
                                            if "previous" in event]
            return result
        pending = [project(row) for row in rows if row.get("state") == "PROPOSAL"
                   and token in ("demo-owner", "demo-submitter")
                   and (token == "demo-owner" or row.get("proposer") == "示範同仁")]
        approved = [project(row) for row in rows if row.get("state") == "APPROVED"
                    and row.get("id") in self.permissions[token]]
        review_log = []
        for row in rows:
            if token != "demo-owner" and not (row.get("state") == "APPROVED"
                                              and row.get("id") in self.permissions[token]):
                continue
            for event in _public_history(row, owner=token == "demo-owner"):
                review_log.append({"id": row["id"], "title": row["title"],
                                   "group": row.get("submission_context", {}).get("group"),
                                   **{key: event[key] for key in ("action", "actor", "at")},
                                   "note": event.get("note", "")})
        return {"role": token, "pending": pending, "approved": approved,
                "review_log": review_log, "temporary": True, "scope": SCOPE}


class DemoHandler(BaseHTTPRequestHandler):
    """既有唯讀 API 加上限時合成提交與審核；權限先於資料回讀。"""

    def setup(self) -> None:
        self.request.settimeout(3)
        super().setup()

    def log_message(self, _format: str, *args: object) -> None:
        pass

    def _reply(self, status: int, payload: dict, *, allow: bool = False) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        if allow:
            self.send_header("Allow", "GET")
        self.end_headers()
        self.wfile.write(body)

    def _non_get(self) -> None:
        self._reply(405, {"status": "METHOD_NOT_ALLOWED"}, allow=True)

    do_HEAD = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = do_TRACE = do_CONNECT = _non_get

    def _asset(self, name: str, content_type: str) -> None:
        body = (Path(__file__).resolve().parents[1] / "preview" / name).read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", f"{content_type}; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; base-uri 'none'")
        self.end_headers()
        self.wfile.write(body)

    def _console(self) -> None:
        """沿用已交付工作台，只在本機服務附上暫存流程接線。"""
        original = CONSOLE_PATH.read_bytes()
        body = original.replace(b"</body>", b'<script defer src="/console-integration.js"></script>\n</body>')
        script = re.search(rb"<script>(.*?)</script>", original, re.DOTALL)
        if script is None:
            self._reply(503, {"status": "CONSOLE_UNAVAILABLE"})
            return
        script_hash = base64.b64encode(hashlib.sha256(script.group(1)).digest()).decode("ascii")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'self'; "
                         f"script-src 'self' 'sha256-{script_hash}'; "
                         "style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'")
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self) -> None:
        path = urlsplit(self.path).path
        usage_paths = {"/api/query", "/api/usage-report"}
        workflow_paths = {"/api/hub/" + name for name in
                          ("supplement-request", "supplement-response", "conflict", "resolve-conflict", "classification-feedback")}
        if path not in {"/api/hub/submit", "/api/hub/review", "/api/hub/revise", "/api/hub/confirmed-part"} | workflow_paths | usage_paths:
            self._non_get()
            return
        match = re.fullmatch(r"Bearer (\S+)", self.headers.get("Authorization", ""))
        token = match.group(1) if match else None
        expected = "demo-submitter" if path.endswith(("submit", "supplement-response")) else "demo-owner"
        if token not in self.server.demo.permissions:
            self._reply(401, {"status": "UNAUTHENTICATED"})
            return
        if (path in usage_paths and token not in USAGE_IDENTITIES) or (path not in usage_paths and token != expected):
            self._reply(403, {"status": "FORBIDDEN"})
            return
        try:
            size = int(self.headers.get("Content-Length", ""))
            if (self.headers.get("Content-Type") != "application/json"
                    or not 0 < size <= (64 if path == "/api/hub/conflict" else 32) * 1024):
                raise ValueError("請求格式不符")
            payload = json.loads(self.rfile.read(size).decode("utf-8"), object_pairs_hook=_pairs,
                                 parse_constant=_constant)
            result = (self.server.demo.accept_query(payload, token) if path == "/api/query"
                      else self.server.demo.usage_report(payload, token) if path == "/api/usage-report"
                      else self.server.demo.review_workflow(path, payload) if path in workflow_paths
                      else self.server.demo.extract_confirmed_part(payload) if path.endswith("confirmed-part")
                      else self.server.demo.submit(payload) if path.endswith("submit")
                      else self.server.demo.revise(payload) if path.endswith("revise")
                      else self.server.demo.review(payload))
        except (ValueError, UnicodeError, json.JSONDecodeError):
            self._reply(400, {"status": "INVALID_INPUT"})
            return
        except StoreRejected as error:
            self._reply(503 if error.outcome_unknown else 409,
                        {"status": "SAVE_UNCONFIRMED" if error.outcome_unknown else "STORE_REJECTED"})
            return
        self._reply(200, result)

    def do_GET(self) -> None:
        path = urlsplit(self.path).path
        if path == "/hub":
            self._console()
            return
        if path == "/console-integration.js":
            self._asset("console-integration.js", "text/javascript")
            return
        authorization = self.headers.get("Authorization", "")
        match = re.fullmatch(r"Bearer (\S+)", authorization)
        token = match.group(1) if match else None
        demo = self.server.demo
        if token not in demo.permissions:
            self._reply(401, {"status": "UNAUTHENTICATED"})
            return
        try:
            url = urlsplit(self.path)
            if url.path == "/api/hub/state":
                payload = demo.state(token)
            elif url.path == "/api/usage-references":
                params = parse_qs(url.query, keep_blank_values=True)
                values = params.get("query_id", [])
                if set(params) != {"query_id"} or len(values) != 1 or not values[0] or token not in USAGE_IDENTITIES:
                    raise ValueError("查用引用參數無效")
                payload = demo.usage_references(values[0], token)
            elif url.path == "/api/usage":
                params = parse_qs(url.query, keep_blank_values=True)
                values = params.get("status", [])
                if (params and (set(params) != {"status"} or len(values) != 1
                               or values[0] not in ("PENDING", "COMPLETE"))):
                    raise ValueError("查用清單篩選無效")
                if token not in USAGE_IDENTITIES:
                    self._reply(403, {"status": "FORBIDDEN"})
                    return
                payload = demo.usage(token, values[0] if values else None)
            elif url.path in ("/answer", "/retrieve"):
                params = parse_qs(url.query, keep_blank_values=True, encoding="utf-8", errors="strict")
                values = params.get("q", [])
                if len(values) != 1 or not values[0].strip() or len(values[0].encode("utf-8")) > 512:
                    self._reply(400, {"status": "INVALID_QUERY"})
                    return
                payload = demo.answer(values[0], token) if url.path == "/answer" else demo.retrieve(values[0], token)
            elif url.path == "/topic/notification":
                payload = demo.topic(token)
            elif match_id := KNOWLEDGE_PATH.fullmatch(url.path):
                params = parse_qs(url.query, keep_blank_values=True)
                revisions = params.get("revision", [])
                if params and (set(params) != {"revision"} or len(revisions) != 1
                               or not re.fullmatch(r"[1-9][0-9]{0,8}", revisions[0])):
                    raise ValueError("歷史版本參數無效")
                payload = demo.get(match_id.group(1), token, int(revisions[0]) if revisions else None)
            else:
                self._reply(404, {"status": "NOT_FOUND"})
                return
        except (UnicodeError, ValueError):
            self._reply(400, {"status": "INVALID_QUERY"})
            return
        except StoreRejected:
            self._reply(404, {"status": "NOT_FOUND"})
            return
        except (AttributeError, KeyError, TypeError, ValueError):
            self._reply(503, {"status": "STORE_UNAVAILABLE"})
            return
        self._reply(200, payload)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("port", nargs="?", type=int, default=8765)
    parser.add_argument("--model-run-directory", type=Path)
    parser.add_argument("--review-workflow-demo", action="store_true")
    parser.add_argument("--store-directory", type=Path,
                        help="明示保留合成資料的私有目錄；仍只允許loopback限時驗證")
    args = parser.parse_args()
    if args.store_directory is not None and args.review_workflow_demo:
        parser.error("持久合成服務不重播補件／衝突種子；請由原工作台建立")
    if not 0 <= args.port <= 65535:
        parser.error("連接埠須為 0 至 65535")
    lifetime = (nullcontext(args.store_directory) if args.store_directory is not None
                else tempfile.TemporaryDirectory(prefix="company-knowledge-test-"))
    with lifetime as directory:
        try:
            demo = (open_persistent_demo(Path(directory)) if args.store_directory is not None
                    else create_demo(Path(directory)))
        except (StoreRejected, OSError, ValueError, TypeError, KeyError):
            print("合成服務資料無法開啟；原資料保留", file=sys.stderr)
            raise SystemExit(2) from None
        if args.model_run_directory is not None:
            try:
                demo.seed_model_run(args.model_run_directory)
                if args.store_directory is not None:
                    demo.persist_model_evidence()
            except StoreRejected:
                message = ("提案可能已保存，請以相同 --model-run-directory 重跑補齊證據"
                           if args.store_directory is not None else "固定合成產物無法載入或驗證")
                print(message, file=sys.stderr)
                raise SystemExit(2) from None
            except (OSError, ValueError, TypeError, RecursionError):
                print("固定合成產物無法載入或驗證", file=sys.stderr)
                raise SystemExit(2) from None
        if args.review_workflow_demo:
            demo.seed_review_workflow()
        server = HTTPServer(("127.0.0.1", args.port), DemoHandler)
        server.demo = demo
        deadline = threading.Timer(900, server.shutdown)
        deadline.daemon = True
        deadline.start()
        try:
            print(json.dumps({"url": f"http://127.0.0.1:{server.server_port}/hub",
                              "expires_in_seconds": 900,
                              "storage_mode": "PERSISTENT_SYNTHETIC" if args.store_directory is not None else "TEMPORARY_SYNTHETIC",
                              "authority_attested": False}), flush=True)
            server.serve_forever(poll_interval=0.2)
        except KeyboardInterrupt:
            pass
        finally:
            deadline.cancel()
            server.server_close()


if __name__ == "__main__":
    main()
