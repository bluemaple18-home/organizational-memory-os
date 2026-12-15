"""SSP-360：沿用公司知識資料格式的 Python 正式入庫入口。"""

from __future__ import annotations

import copy
import fcntl
import hashlib
import json
import os
import re
import stat
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable
from uuid import uuid4

from knowledge_classification import validate_suggestion, validate_feedback, record_feedback, locate


class StoreRejected(Exception):
    """資料、版本或持久化結果無法安全接受。"""

    def __init__(self, message: str, *, outcome_unknown: bool = False) -> None:
        super().__init__(message)
        self.outcome_unknown = outcome_unknown


def _nonempty(value: Any) -> bool:
    return isinstance(value, str) and bool(value.strip())


def _event(action: str, actor: str) -> dict[str, str]:
    return {"action": action, "actor": actor,
            "at": datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")}


def _receipt(row_id: str, state: str, revision: int) -> dict[str, Any]:
    return {"id": row_id, "state": state, "revision": revision}


class CompanyStore:
    """以既有 knowledge.json 和同一鎖檔處理公司主知識；不建立第二份資料。"""

    ACL_REF = re.compile(r"urn:omos:acl-snapshot:[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}", re.I)
    SNAPSHOT_FIELDS = {"key", "issue_id", "cloud_id", "site", "source_version",
                       "source_digest", "identity", "nonce", "decision", "checked_at",
                       "acl_snapshot_ref", "permission", "permission_context"}

    def __init__(self, directory: Path, *, fault: Callable[[str], None] | None = None) -> None:
        self.directory = Path(directory).absolute()
        self.path = self.directory / "knowledge.json"
        self.lock_path = self.directory / ".knowledge.lock"
        self._fault = fault
        self._check_paths()

    def accept_query(self, *, request_id: str, identity: str, group: str, scope: str,
                     task_ref: str, query: str, retrieve_reply: Callable[[], dict]) -> dict:
        """Host 傳入身分及真檢索函式；重送不再次取得正文。"""
        from knowledge_usage import accept_query, find_query, query_request

        request = query_request(request_id=request_id, identity=identity, group=group,
                                scope=scope, task_ref=task_ref, query=query)
        prior = self._with_data(False, lambda data: (find_query(data, request), False))
        if prior is not None:
            return prior
        if not callable(retrieve_reply):
            raise StoreRejected("缺實際檢索接點")
        reply = retrieve_reply()
        return self._with_data(True, lambda data: accept_query(data, request=request, group=group, reply=reply))

    def report_usage(self, *, identity: str, scope: str, payload: dict) -> dict:
        """整批先驗後同一原子保存；回執隨原 case 歷史留存。"""
        from knowledge_usage import report_usage

        return self._with_data(True, lambda data: report_usage(data, identity=identity, scope=scope, payload=payload))

    def usage(self, *, identity: str, scope: str, status: str | None = None, include_scope: bool = False) -> dict:
        """範圍提升僅由 Host 角色映射決定；不返回已保存的檢索正文。"""
        from knowledge_usage import list_usage

        return self._with_data(False, lambda data: (list_usage(data, identity=identity, scope=scope,
                                                status=status, include_scope=include_scope), False))

    def usage_evaluation_case(self, *, query_id: str, scope: str) -> dict:
        """內部評估接點；Host 先核案例用途，不由外部請求直接讀取。"""
        from knowledge_usage import _cases
        def action(data):
            rows = [row for row in _cases(data) if row["query_id"] == query_id and row["request"]["scope"] == scope]
            if len(rows) != 1:
                raise StoreRejected("受評案例不存在或範圍不符")
            return rows[0], False
        return self._with_data(False, action)

    def begin_usage_evaluation(self, **request) -> dict:
        """評估收件使用同一鎖與原子保存；不另建工作佇列。"""
        from knowledge_evaluation import begin_evaluation
        return self._with_data(True, lambda data: begin_evaluation(data, **request))

    def finish_usage_evaluation(self, **response) -> dict:
        """成功或失敗都保存回原案例的同一次評估。"""
        from knowledge_evaluation import finish_evaluation
        return self._with_data(True, lambda data: finish_evaluation(data, **response))

    def _check_paths(self) -> None:
        if any(path.is_symlink() for path in (self.directory, self.path, self.lock_path)):
            raise StoreRejected("資料目錄、資料檔及鎖檔不可為 symlink")

    def _ensure_directory(self) -> None:
        self._check_paths()
        try:
            self.directory.mkdir(parents=True, exist_ok=True, mode=0o700)
            info = self.directory.stat()
        except OSError as error:
            raise StoreRejected("資料目錄無法使用") from error
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
            raise StoreRejected("資料目錄擁有權或權限不符")

    def _with_data(self, write: bool, action: Callable[[dict[str, Any]], tuple[Any, bool]]) -> Any:
        self._ensure_directory()
        try:
            fd = os.open(self.lock_path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
            with os.fdopen(fd, "r+") as lock:
                info = os.fstat(lock.fileno())
                if info.st_uid != os.geteuid() or info.st_mode & 0o077 or not stat.S_ISREG(info.st_mode):
                    raise StoreRejected("鎖檔權限不符")
                fcntl.flock(lock, fcntl.LOCK_EX if write else fcntl.LOCK_SH)
                self._check_paths()
                data = self._load()
                result, changed = action(data)
                if changed:
                    if not write:
                        raise StoreRejected("唯讀操作不得寫入")
                    self._save(data)
                return copy.deepcopy(result)
        except StoreRejected:
            raise
        except OSError as error:
            raise StoreRejected("資料操作未完成；結果待對帳", outcome_unknown=write) from error

    def _load(self) -> dict[str, Any]:
        if not self.path.exists():
            return {"schema_version": 1, "records": []}
        try:
            info = self.path.stat()
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
                raise StoreRejected("資料檔權限不符")
            data = json.loads(self.path.read_text(encoding="utf-8"))
        except (OSError, UnicodeError, ValueError) as error:
            raise StoreRejected("資料檔無法回讀") from error
        if (not isinstance(data, dict) or data.get("schema_version") != 1
                or not isinstance(data.get("records"), list)):
            raise StoreRejected("資料格式不符")
        return data

    def _save(self, data: dict[str, Any]) -> None:
        staged: str | None = None
        replaced = False
        try:
            fd, staged = tempfile.mkstemp(prefix=".knowledge-", suffix=".tmp", dir=self.directory)
            with os.fdopen(fd, "w", encoding="utf-8") as output:
                os.fchmod(output.fileno(), 0o600)
                json.dump(data, output, ensure_ascii=False, indent=2)
                output.write("\n")
                output.flush()
                os.fsync(output.fileno())
            if self._fault:
                self._fault("before_replace")
            self._check_paths()
            os.replace(staged, self.path)
            replaced = True
            if self._fault:
                self._fault("after_replace")
            directory_fd = os.open(self.directory, os.O_RDONLY | os.O_DIRECTORY)
            try:
                os.fsync(directory_fd)
            finally:
                os.close(directory_fd)
        except OSError as error:
            raise StoreRejected("保存失敗；結果待對帳", outcome_unknown=replaced) from error
        finally:
            if staged and os.path.exists(staged):
                os.unlink(staged)

    @staticmethod
    def _find(data: dict[str, Any], row_id: str) -> dict[str, Any]:
        row = next((item for item in data["records"] if isinstance(item, dict) and item.get("id") == row_id), None)
        if row is None:
            raise StoreRejected("找不到知識")
        return row

    @staticmethod
    def _validate_sources(refs: Any, *, allow_empty: bool = False) -> None:
        if not isinstance(refs, list) or (not refs and not allow_empty):
            raise StoreRejected("來源引用無效")
        if any(not isinstance(ref, dict) or not _nonempty(ref.get("ref"))
               or not isinstance(ref.get("digest"), str)
               or not re.fullmatch(r"[0-9a-f]{64}", ref["digest"]) for ref in refs):
            raise StoreRejected("來源引用無效")

    def propose(self, proposal: dict[str, Any]) -> dict[str, Any]:
        """穩定提交鍵、原回執與主知識提案同筆保存。"""

        required = {"title", "body", "scope", "source_refs", "proposer", "idempotency_key"}
        extra = {"classification_suggestion", "submission_context"}
        allowed = required | {"supersedes", "aspects", "derived_from"} | extra
        if not isinstance(proposal, dict) or required - proposal.keys() or proposal.keys() - allowed:
            raise StoreRejected("提案欄位不符")
        if any(not _nonempty(proposal[key]) for key in ("title", "body", "scope", "proposer", "idempotency_key")):
            raise StoreRejected("提案必要文字不得為空")
        aspects = proposal.get("aspects")
        if aspects is not None:
            if not isinstance(aspects, list) or not aspects or any(
                not isinstance(item, dict) or set(item) != {"id", "title", "body", "source_refs"}
                or not isinstance(item.get("id"), str)
                or not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,63}", item["id"])
                or not all(_nonempty(item.get(key)) for key in ("title", "body"))
                for item in aspects
            ):
                raise StoreRejected("面向資料無效")
            if len({item["id"] for item in aspects}) != len(aspects):
                raise StoreRejected("面向 ID 重複")
            for item in aspects:
                self._validate_sources(item["source_refs"])
        self._validate_sources(proposal["source_refs"], allow_empty=bool(aspects))
        derived = proposal.get("derived_from")
        if "derived_from" in proposal and (
                not isinstance(derived, dict) or set(derived) != {"id", "revision", "actor", "reason"}
                or any(not _nonempty(derived[key]) for key in ("id", "actor", "reason"))
                or type(derived["revision"]) is not int or derived["revision"] < 1
                or len(derived["reason"]) > 1000 or len(derived["actor"]) > 256 or len(derived["id"]) > 256
                or len(proposal["title"]) > 120 or len(proposal["body"]) > 4096
                or aspects is not None or proposal.get("supersedes") is not None):
            raise StoreRejected("分出內容的原提案依據無效")
        # 未帶新欄位的既有請求雜湊必須維持，才能重送歷史提案。
        try:
            suggestion = validate_suggestion(proposal.get("classification_suggestion"))
        except ValueError as error:
            raise StoreRejected(str(error)) from error
        submission = proposal.get("submission_context")
        if "submission_context" in proposal and (
                not isinstance(submission, dict) or set(submission) != {"group", "primary_owner"}
                or any(not _nonempty(text) or len(text) > 256 for text in submission.values())):
            raise StoreRejected("提交組別或主責資料無效")
        normalized = {key: proposal.get(key) for key in sorted(allowed - {"idempotency_key", "derived_from"} - extra)}
        for field in extra & proposal.keys():
            normalized[field] = proposal[field]
        if derived is not None:
            normalized["derived_from"] = derived
        digest = hashlib.sha256(json.dumps(normalized, ensure_ascii=False, sort_keys=True,
                                           separators=(",", ":"), allow_nan=False).encode("utf-8")).hexdigest()

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            key = proposal["idempotency_key"]
            existing = next((row for row in data["records"] if row.get("idempotency_key") == key), None)
            if existing:
                want = _receipt(existing["id"], "PROPOSAL", 1)
                if existing.get("proposal_request_digest") != digest or existing.get("proposal_receipt") != want:
                    raise StoreRejected("提案識別已用於不同內容或回執受損")
                return want, False
            supersedes = proposal.get("supersedes")
            if supersedes is not None:
                old = self._find(data, supersedes)
                if (old.get("state") != "APPROVED" or old.get("scope") != proposal["scope"]
                        or type(old.get("revision")) is not int):
                    raise StoreRejected("只能取代同範圍的已核准知識")
            parent = None
            if derived is not None:
                parent = self._find(data, derived["id"])
                if (parent.get("scope") != proposal["scope"] or parent.get("state") != "PROPOSAL"
                        or parent.get("revision") != derived["revision"] or "aspects" in parent
                        or "aspect_reply_to" in parent or parent.get("proposer") != proposal["proposer"]
                        or derived["actor"] == parent.get("proposer")):
                    raise StoreRejected("原提案範圍、版本或分出人員不符")
                context = self._validate_review_context(parent)
                conflict = context.get("conflict")
                if not conflict or conflict.get("resolution"):
                    raise StoreRejected("沒有可保留的未裁決衝突")
                allowed_refs = {(ref["ref"], ref["digest"]) for ref in parent["source_refs"]}
                allowed_refs.update((ref["ref"], ref["digest"]) for side in conflict["sides"].values() for ref in side["source_refs"])
                if any((ref["ref"], ref["digest"]) not in allowed_refs for ref in proposal["source_refs"]):
                    raise StoreRejected("分出內容來源不在原提案與雙方佐證內")
                if submission is not None and submission != parent.get("submission_context"):
                    raise StoreRejected("分出內容須沿原提案組別與主責")
            row_id = str(uuid4())
            row = {key: copy.deepcopy(proposal[key]) for key in ("title", "body", "scope", "source_refs", "proposer")}
            row.update({"id": row_id, "supersedes": supersedes, "state": "PROPOSAL", "revision": 1,
                        "history": [_event("PROPOSED", proposal["proposer"])],
                        "idempotency_key": key, "proposal_request_digest": digest,
                        "proposal_receipt": _receipt(row_id, "PROPOSAL", 1)})
            if supersedes is not None:
                row["supersedes_revision"] = old["revision"]
            if "classification_suggestion" in proposal:
                row["classification_suggestion"] = suggestion
            if submission is not None:
                row["submission_context"] = copy.deepcopy(submission)
            if aspects is not None:
                row["aspects"] = copy.deepcopy(aspects)
            if derived is not None:
                row["derived_from"] = copy.deepcopy(derived)
                if "submission_context" in parent:
                    row["submission_context"] = copy.deepcopy(parent["submission_context"])
                drafted = _event("CONFIRMED_PART_DRAFTED", derived["actor"])
                drafted["note"] = derived["reason"]
                row["history"].append(drafted)
                event = _event("CONFIRMED_PART_EXTRACTED", derived["actor"])
                event.update(previous=self._review_snapshot(parent), child_id=row_id, note=derived["reason"])
                parent["history"].append(event)
                parent["revision"] += 1
            data["records"].append(row)
            return row["proposal_receipt"], True

        return self._with_data(True, action)

    @staticmethod
    def _review_snapshot(row: dict) -> dict:
        snapshot = copy.deepcopy({key: row[key] for key in ("revision", "title", "body", "source_refs")})
        if "supersedes_revision" in row:
            snapshot["supersedes_revision"] = row["supersedes_revision"]
        for field in ("classification", "classification_suggestion", "submission_context"):
            if field in row:
                snapshot[field] = copy.deepcopy(row[field])
        if "review_context" in row:
            snapshot["review_context"] = copy.deepcopy(row["review_context"])
        return snapshot

    @staticmethod
    def _invalidate_resolution(row: dict) -> None:
        conflict = row.get("review_context", {}).get("conflict")
        if conflict:
            for key in ("resolution", "reason", "resolved_revision"):
                conflict.pop(key, None)

    def _validate_review_context(self, row: dict) -> dict:
        """新審核欄位須有完整形狀與同筆歷史，空物件不是已補件或已裁決。"""
        context = row.get("review_context", {})
        if not isinstance(context, dict) or set(context) - {"supplement", "conflict"}:
            raise StoreRejected("審核上下文無效")
        def evidence(action, actor, revision):
            if type(revision) is not int or not 1 < revision <= row["revision"] or not _nonempty(actor):
                raise StoreRejected("審核依據版本或人員無效")
            matches = [event for event in row.get("history", []) if isinstance(event, dict)
                       and event.get("action") == action and event.get("actor") == actor
                       and event.get("receipt") == _receipt(row["id"], "PROPOSAL", revision)
                       and isinstance(event.get("previous"), dict)
                       and type(event["previous"].get("revision")) is int
                       and event["previous"]["revision"] == revision - 1]
            if len(matches) != 1:
                raise StoreRejected("缺同筆審核歷史")
        if "supplement" in context:
            item = context["supplement"]
            if (not isinstance(item, dict) or set(item) != {"reason", "requester", "request_revision", "response"}
                    or not _nonempty(item["reason"]) or len(item["reason"]) > 1000
                    or item["requester"] == row.get("proposer")):
                raise StoreRejected("補件要求格式無效")
            evidence("SUPPLEMENT_REQUESTED", item["requester"], item["request_revision"])
            reply = item["response"]
            if reply is not None:
                if (not isinstance(reply, dict) or set(reply) != {"actor", "note", "revision", "source_refs"}
                        or reply["actor"] != row.get("proposer") or not _nonempty(reply["note"])
                        or len(reply["note"]) > 1000 or type(reply["revision"]) is not int
                        or reply["revision"] <= item["request_revision"]):
                    raise StoreRejected("補件回覆格式無效")
                self._validate_sources(reply["source_refs"])
                evidence("SUPPLEMENT_RESPONDED", reply["actor"], reply["revision"])
        if "conflict" in context:
            item = context["conflict"]
            if not isinstance(item, dict) or set(item) not in (
                    {"sides"}, {"sides", "resolution", "reason", "resolved_revision"}):
                raise StoreRejected("衝突上下文格式無效")
            self._validate_conflict_sides(item["sides"])
            if "resolution" in item:
                if (not isinstance(item["resolution"], str) or item["resolution"] not in ("A", "B", "both")
                        or not _nonempty(item["reason"]) or len(item["reason"]) > 1000):
                    raise StoreRejected("衝突裁決格式無效")
                events = [event for event in row.get("history", []) if isinstance(event, dict)
                          and event.get("action") == "CONFLICT_RESOLVED"
                          and event.get("receipt") == _receipt(row["id"], "PROPOSAL", item["resolved_revision"])]
                if len(events) != 1 or events[0].get("actor") == row.get("proposer"):
                    raise StoreRejected("缺裁決依據")
                evidence("CONFLICT_RESOLVED", events[0].get("actor"), item["resolved_revision"])
        return context

    def _validate_conflict_sides(self, sides: dict) -> None:
        if not isinstance(sides, dict) or set(sides) != {"A", "B"}:
            raise StoreRejected("衝突須具備完整雙方")
        for side in sides.values():
            if (not isinstance(side, dict) or set(side) != {"title", "body", "conditions", "source_refs"}
                    or not _nonempty(side["title"]) or len(side["title"]) > 120
                    or not _nonempty(side["body"]) or len(side["body"]) > 4096
                    or not isinstance(side["conditions"], str) or len(side["conditions"]) > 1000):
                raise StoreRejected("衝突說法、來源或適用條件無效")
            self._validate_sources(side["source_refs"])

    def _change_proposal_review(self, *, id: str, scope: str, expected_revision: int,
                                actor: str, operation_id: str, action_name: str,
                                payload: dict, change: Callable[[dict], None]) -> dict:
        """補件與裁決共用原鎖、歷史與回執，不另建工作狀態。"""
        if (any(not _nonempty(value) or len(value) > 256 for value in (id, scope, actor, operation_id))
                or type(expected_revision) is not int or expected_revision < 1):
            raise StoreRejected("審核操作識別或版本無效")
        request = {"id": id, "scope": scope, "expected_revision": expected_revision,
                   "actor": actor, "operation_id": operation_id, "action": action_name, "payload": payload}
        try:
            digest = hashlib.sha256(json.dumps(request, ensure_ascii=False, sort_keys=True,
                    separators=(",", ":"), allow_nan=False).encode("utf-8")).hexdigest()
        except (ValueError, TypeError, UnicodeError):
            raise StoreRejected("審核操作內容無效") from None

        def action(data):
            row = self._find(data, id)
            if row.get("scope") != scope:
                raise StoreRejected("審核操作範圍不符")
            history = row.get("history")
            if not isinstance(history, list) or any(not isinstance(event, dict) for event in history):
                raise StoreRejected("審核歷史無效")
            self._validate_review_context(row)
            prior = [event for event in history if event.get("operation_id") == operation_id]
            receipt = _receipt(id, "PROPOSAL", expected_revision + 1)
            if prior:
                if (len(prior) != 1 or prior[0].get("request_digest") != digest
                        or prior[0].get("receipt") != receipt or prior[0].get("actor") != actor
                        or not isinstance(prior[0].get("previous"), dict)
                        or type(prior[0]["previous"].get("revision")) is not int
                        or prior[0]["previous"]["revision"] != expected_revision):
                    raise StoreRejected("審核操作鍵已用於不同內容或回執受損")
                return receipt, False
            if (row.get("state") != "PROPOSAL" or row.get("revision") != expected_revision
                    or "aspects" in row or "aspect_reply_to" in row):
                raise StoreRejected("僅能處理精確版本的純主文提案")
            if (actor == row.get("proposer")) != (action_name == "SUPPLEMENT_RESPONDED"):
                raise StoreRejected("補件回覆限原提交人，其餘操作須由審核人處理")
            previous = self._review_snapshot(row)
            change(row)
            if action_name not in {"CONFLICT_RESOLVED", "CLASSIFICATION_FEEDBACK"}:
                self._invalidate_resolution(row)
            row["revision"] += 1
            event = _event(action_name, actor)
            event.update(previous=previous, operation_id=operation_id, request_digest=digest, receipt=receipt)
            event["note"] = payload.get("reason", payload.get("note", ""))
            history.append(event)
            return receipt, True

        return self._with_data(True, action)

    def request_supplement(self, *, id: str, scope: str, expected_revision: int,
                           actor: str, operation_id: str, reason: str) -> dict:
        """保留原稿並要求原提交人補證；未回覆前不能核准。"""
        if not _nonempty(reason) or len(reason) > 1000:
            raise StoreRejected("補件理由不得空白或過長")
        def change(row):
            row.setdefault("review_context", {})["supplement"] = {
                "reason": reason, "requester": actor, "request_revision": expected_revision + 1, "response": None}
        return self._change_proposal_review(id=id, scope=scope, expected_revision=expected_revision,
                    actor=actor, operation_id=operation_id, action_name="SUPPLEMENT_REQUESTED",
                    payload={"reason": reason}, change=change)

    def respond_supplement(self, *, id: str, scope: str, expected_revision: int,
                           actor: str, operation_id: str, body: str, source_refs: list, note: str) -> dict:
        """補證送回同一提案，原來源保留；不替提交人做核准。"""
        if not _nonempty(body) or len(body) > 4096 or not _nonempty(note) or len(note) > 1000:
            raise StoreRejected("補件正文或說明無效")
        self._validate_sources(source_refs)
        def change(row):
            supplement = row.get("review_context", {}).get("supplement")
            if not supplement or supplement.get("response") is not None:
                raise StoreRejected("沒有待回覆的補件")
            refs = {(ref["ref"], ref["digest"]): copy.deepcopy(ref) for ref in [*row["source_refs"], *source_refs]}
            row.update(body=body, source_refs=list(refs.values()))
            supplement["response"] = {"actor": actor, "note": note, "revision": expected_revision + 1,
                                      "source_refs": copy.deepcopy(source_refs)}
        return self._change_proposal_review(id=id, scope=scope, expected_revision=expected_revision,
                    actor=actor, operation_id=operation_id, action_name="SUPPLEMENT_RESPONDED",
                    payload={"body": body, "source_refs": source_refs, "note": note}, change=change)

    def set_proposal_conflict(self, *, id: str, scope: str, expected_revision: int,
                              actor: str, operation_id: str, sides: dict) -> dict:
        """把已取得的雙方證據掛回同一待審提案；不猜測衝突。"""
        self._validate_conflict_sides(sides)
        def change(row):
            row.setdefault("review_context", {})["conflict"] = {"sides": copy.deepcopy(sides)}
        return self._change_proposal_review(id=id, scope=scope, expected_revision=expected_revision,
                    actor=actor, operation_id=operation_id, action_name="CONFLICT_RECORDED",
                    payload={"sides": sides}, change=change)

    def resolve_proposal_conflict(self, *, id: str, scope: str, expected_revision: int,
                                  actor: str, operation_id: str, choice: str, reason: str) -> dict:
        """裁決產生待審新版本；另一次內容核准才能入庫。"""
        if (not isinstance(choice, str) or choice not in ("A", "B", "both")
                or not _nonempty(reason) or len(reason) > 1000):
            raise StoreRejected("裁決方式與理由必填")
        def change(row):
            conflict = row.get("review_context", {}).get("conflict")
            if not conflict or ("resolution" in conflict and conflict.get("resolved_revision") == row["revision"]):
                raise StoreRejected("沒有待裁決衝突")
            sides = conflict["sides"]
            if choice == "both" and (any(not _nonempty(side["conditions"]) for side in sides.values())
                                      or sides["A"]["conditions"].strip() == sides["B"]["conditions"].strip()):
                raise StoreRejected("並存須有雙方可區分的適用條件")
            selected = ("A", "B") if choice == "both" else (choice,)
            row["body"] = "\n\n".join(sides[key]["body"] + ("\n適用條件：" + sides[key]["conditions"]
                                      if sides[key]["conditions"].strip() else "") for key in selected)
            row["body"] += "\n\n裁決理由：" + reason
            refs = {(ref["ref"], ref["digest"]): copy.deepcopy(ref) for ref in
                    [*row["source_refs"], *(ref for side in sides.values() for ref in side["source_refs"]) ]}
            row["source_refs"] = list(refs.values())
            conflict.update(resolution=choice, reason=reason, resolved_revision=expected_revision + 1)
        return self._change_proposal_review(id=id, scope=scope, expected_revision=expected_revision,
                    actor=actor, operation_id=operation_id, action_name="CONFLICT_RESOLVED",
                    payload={"choice": choice, "reason": reason}, change=change)

    def revise_proposal(self, *, id: str, scope: str, expected_revision: int,
                        title: str, body: str, editor: str, edit_id: str,
                        expected_supersedes_revision: int | None = None) -> dict[str, Any]:
        """同一待審主文增版；舊稿及穩定回執留在原 history。"""
        if (any(not _nonempty(value) or len(value) > 256 for value in (id, scope, editor, edit_id))
                or type(expected_revision) is not int or expected_revision < 1
                or not _nonempty(title) or len(title) > 120
                or not _nonempty(body) or len(body) > 4096):
            raise StoreRejected("改稿識別、版本或文字無效")
        request = {"id": id, "scope": scope, "expected_revision": expected_revision,
                   "title": title, "body": body, "editor": editor, "edit_id": edit_id}
        if expected_supersedes_revision is not None:
            if type(expected_supersedes_revision) is not int or expected_supersedes_revision < 1:
                raise StoreRejected("原知識核對版本無效")
            request["expected_supersedes_revision"] = expected_supersedes_revision
        try:
            digest = hashlib.sha256(json.dumps(request, ensure_ascii=False, sort_keys=True,
                                               separators=(",", ":"), allow_nan=False).encode("utf-8")).hexdigest()
        except (ValueError, UnicodeError):
            raise StoreRejected("改稿文字編碼無效") from None

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            row = self._find(data, id)
            if row.get("scope") != scope:
                raise StoreRejected("改稿對象範圍不符")
            self._validate_review_context(row)
            history = row.get("history")
            if not isinstance(history, list) or any(not isinstance(event, dict) for event in history):
                raise StoreRejected("改稿歷史格式不符")
            prior = [event for event in history if event.get("action") == "PROPOSAL_REVISED"
                     and event.get("edit_id") == edit_id]
            want = _receipt(id, "PROPOSAL", expected_revision + 1)
            if prior:
                if (len(prior) != 1 or prior[0].get("request_digest") != digest
                        or prior[0].get("receipt") != want or prior[0].get("actor") != editor
                        or not isinstance(prior[0].get("previous"), dict)
                        or type(prior[0]["previous"].get("revision")) is not int
                        or prior[0]["previous"]["revision"] != expected_revision):
                    raise StoreRejected("改稿識別已用於不同請求或回執受損")
                return want, False
            if "aspects" in row or "aspect_reply_to" in row:
                raise StoreRejected("含面向的提案不可改主文")
            if row.get("state") != "PROPOSAL" or row.get("revision") != expected_revision:
                raise StoreRejected("改稿狀態或版本已變更")
            rebase = False
            if expected_supersedes_revision is not None:
                old = self._find(data, row.get("supersedes"))
                if (old.get("scope") != scope or old.get("state") != "APPROVED"
                        or old.get("revision") != expected_supersedes_revision):
                    raise StoreRejected("原知識已再次改版，須重新核對")
                rebase = row.get("supersedes_revision") != expected_supersedes_revision
            if row.get("title") == title and row.get("body") == body and not rebase:
                raise StoreRejected("改稿內容未變更")
            previous = self._review_snapshot(row)
            event = _event("PROPOSAL_REVISED", editor)
            event.update(previous=previous, edit_id=edit_id, request_digest=digest, receipt=want)
            history.append(event)
            row.update(title=title, body=body, revision=expected_revision + 1)
            if rebase:
                row["supersedes_revision"] = expected_supersedes_revision
            self._invalidate_resolution(row)
            return want, True

        return self._with_data(True, action)

    def feedback_classification(self, *, id: str, scope: str, expected_revision: int,
                                actor: str, operation_id: str, feedback: dict) -> dict:
        """回饋獨立增版；不把分類當作內容核准。"""
        try:
            feedback = validate_feedback(feedback)
        except ValueError as error:
            raise StoreRejected(str(error)) from error
        return self._change_proposal_review(id=id, scope=scope, expected_revision=expected_revision,
            actor=actor, operation_id=operation_id, action_name="CLASSIFICATION_FEEDBACK",
            payload=feedback, change=lambda row: record_feedback(row, feedback, actor,
                _event("CLASSIFICATION_FEEDBACK", actor)["at"], expected_revision))

    def review(self, *, id: str, scope: str, expected_revision: int, reviewer: str,
               decision: str, reviewer_role: str | None = None,
               review_note: str | None = None, classification_feedback: dict | None = None) -> dict[str, Any]:
        """主知識與面向回覆走同一核准入口，重送回原決定。"""

        if not _nonempty(id) or not _nonempty(scope) or not _nonempty(reviewer) or type(expected_revision) is not int \
                or expected_revision < 1 or decision not in {"APPROVE", "REJECT"}:
            raise StoreRejected("審核請求無效")
        if review_note is not None and (not isinstance(review_note, str) or len(review_note) > 1000):
            raise StoreRejected("審核註記無效")
        request = {"expected_revision": expected_revision, "reviewer": reviewer, "decision": decision,
                   "reviewer_role": reviewer_role, "review_note": review_note}
        if classification_feedback is not None:
            try:
                classification_feedback = validate_feedback(classification_feedback)
            except ValueError as error:
                raise StoreRejected(str(error)) from error
            if decision != "APPROVE":
                raise StoreRejected("核准回饋不可附在退回決定")
            request["classification_feedback"] = classification_feedback

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            row = self._find(data, id)
            if row.get("scope") != scope:
                raise StoreRejected("審核對象範圍不符")
            result_state = ("APPLIED" if row.get("aspect_reply_to") else "APPROVED") \
                if decision == "APPROVE" else "REJECTED"
            want = _receipt(id, result_state, expected_revision + 1)
            prior = row.get("review_receipt")
            if prior and prior.get("request") == request:
                history = row.get("history", [])
                if (prior.get("result") != want or not any(
                    isinstance(event, dict) and event.get("action") == result_state
                    and event.get("actor") == reviewer and (event.get("note") or "") == (review_note or "")
                    for event in history
                )):
                    raise StoreRejected("審核回執不一致")
                return want, False
            if row.get("revision") != expected_revision:
                raise StoreRejected("版本已變更")
            if row.get("state") != "PROPOSAL":
                raise StoreRejected("只能審核提案")
            if row.get("proposer") == reviewer:
                raise StoreRejected("提案人不得自審")
            if row.get("aspect_reply_to"):
                if classification_feedback is not None:
                    raise StoreRejected("面向回覆沿原知識分類")
                return self._review_aspect_reply(data, row, reviewer, decision,
                                                 reviewer_role=reviewer_role, review_note=review_note,
                                                 request=request, result=want), True
            context = self._validate_review_context(row)
            supplement, conflict = context.get("supplement"), context.get("conflict")
            if decision == "APPROVE" and (
                    supplement and supplement.get("response") is None
                    or conflict and (not conflict.get("resolution") or conflict.get("resolved_revision") != expected_revision)):
                raise StoreRejected("尚缺補件或精確版本的衝突裁決")
            old = self._find(data, row["supersedes"]) if row.get("supersedes") else None
            if decision == "APPROVE" and old:
                if old.get("state") != "APPROVED" or old.get("scope") != scope:
                    raise StoreRejected("被取代版本已變更")
                if type(row.get("supersedes_revision")) is not int or old.get("revision") != row["supersedes_revision"]:
                    raise StoreRejected("原知識版本已變更或缺受審依據，須核對後改稿")
                old["state"] = "SUPERSEDED"
                old["revision"] += 1
                old["history"].append(_event(f"SUPERSEDED_BY_{id}", reviewer))
            row["state"] = result_state
            row["revision"] += 1
            review_event = _event(result_state, reviewer)
            if reviewer_role:
                review_event["role"] = reviewer_role
            if review_note:
                review_event["note"] = review_note
            row["history"].append(review_event)
            if decision == "APPROVE":
                if classification_feedback is not None:
                    record_feedback(row, classification_feedback, reviewer, review_event["at"], expected_revision)
                locate(row, old)
                row["classification"]["approved_revision"] = row["revision"]
                row["approved_snapshot"] = copy.deepcopy({
                    "revision": row["revision"], "title": row["title"], "body": row["body"],
                    "source_refs": row["source_refs"], "aspects": row.get("aspects", []),
                    "reviewer": reviewer,
                    "classification": row["classification"],
                    "classification_suggestion": row.get("classification_suggestion"),
                    "submission_context": row.get("submission_context"),
                })
            row["review_receipt"] = {"request": request, "result": want}
            return want, True

        return self._with_data(True, action)

    def get(self, *, id: str, scope: str, include_archived: bool = False,
            reviewed_revision: int | None = None) -> dict[str, Any]:
        """內部回讀已核准版本；明示歷史用途才包含封存原件。"""

        if (not _nonempty(id) or not _nonempty(scope)
                or reviewed_revision is not None and (type(reviewed_revision) is not int or reviewed_revision < 1)):
            raise StoreRejected("回讀請求無效")

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            row = self._find(data, id)
            states = {"APPROVED", "SUPERSEDED", "ARCHIVED"} if include_archived else {"APPROVED", "SUPERSEDED"}
            if row.get("scope") != scope or row.get("aspect_reply_to") or row.get("state") not in states:
                raise StoreRejected("知識尚未核准或範圍不符")
            if reviewed_revision is not None:
                versions = row.get("reviewed_versions")
                if versions is None:
                    snapshot = row.get("approved_snapshot")
                    versions = [snapshot if snapshot is not None else self._legacy_reviewed_snapshot(row)]
                if (not isinstance(versions, list) or not versions or any(
                        not isinstance(item, dict) or type(item.get("revision")) is not int
                        for item in versions)
                        or len({item["revision"] for item in versions}) != len(versions)):
                    raise StoreRejected("缺可證實的核准內容快照")
                matches = [item for item in versions if item["revision"] == reviewed_revision]
                if len(matches) != 1:
                    raise StoreRejected("指定的核准版本無法定位")
                snapshot = matches[0]
                if (not all(_nonempty(snapshot.get(key)) for key in ("title", "body", "reviewer"))
                        or not isinstance(snapshot.get("aspects"), list)):
                    raise StoreRejected("指定版本缺完整核准內容")
                self._validate_sources(snapshot.get("source_refs"), allow_empty=True)
                for aspect in snapshot["aspects"]:
                    if not isinstance(aspect, dict) or not all(_nonempty(aspect.get(key))
                                                              for key in ("id", "title", "body")):
                        raise StoreRejected("指定版本面向內容無效")
                    self._validate_sources(aspect.get("source_refs"), allow_empty=True)
                return {"id": id, "scope": scope, "state": "APPROVED",
                        **{key: snapshot[key] for key in
                           ("revision", "title", "body", "source_refs", "aspects", "reviewer")},
                        **{key: copy.deepcopy(snapshot[key]) for key in
                           ("classification", "classification_suggestion", "submission_context") if key in snapshot},
                        "current_revision": row["revision"], "current_state": row["state"],
                        "version_basis": snapshot.get("version_basis", "RECORDED")}, False
            return row, False

        return self._with_data(False, action)

    def proposal_workspace(self, *, scope: str) -> list[dict[str, Any]]:
        """私有範圍內的主知識提案與既有版本。"""

        if not _nonempty(scope):
            raise StoreRejected("範圍無效")
        return self._with_data(False, lambda data: (
            [row for row in data["records"] if row.get("scope") == scope and not row.get("aspect_reply_to")], False))

    def draft_in_scope(self, *, scope: str) -> str | None:
        """僅有唯一待審主知識時回傳其 ID。"""

        drafts = [row for row in self.proposal_workspace(scope=scope) if row.get("state") == "PROPOSAL"]
        if len(drafts) > 1:
            raise StoreRejected("此範圍有多條待審知識")
        return drafts[0]["id"] if drafts else None

    def aspect_workspace(self, *, id: str, scope: str) -> dict[str, Any]:
        """私有回讀知識及其面向回覆。"""

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            knowledge = self._find(data, id)
            if knowledge.get("scope") != scope:
                raise StoreRejected("找不到知識")
            replies = [row for row in data["records"] if row.get("aspect_reply_to") == id
                       and row.get("scope") == scope]
            return {"knowledge": knowledge, "replies": replies}, False

        return self._with_data(False, action)

    def open_aspect_question(self, *, id: str, scope: str, aspect_id: str, body: str,
                             source_refs: list[dict[str, str]], asker: str) -> dict[str, Any]:
        """面向提問與知識一起持久化。"""

        if not all(_nonempty(value) for value in (scope, body, asker, aspect_id)):
            raise StoreRejected("提問必要文字不得為空")
        self._validate_sources(source_refs)

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            knowledge = self._find(data, id)
            if knowledge.get("scope") != scope or knowledge.get("state") not in {"PROPOSAL", "APPROVED"} \
                    or knowledge.get("aspect_reply_to"):
                raise StoreRejected("此知識無法提出問題")
            if not any(item.get("id") == aspect_id for item in knowledge.get("aspects", [])):
                raise StoreRejected("找不到面向")
            questions = knowledge.setdefault("aspect_questions", [])
            if any(item.get("aspect_id") == aspect_id for item in questions):
                raise StoreRejected("這個面向的問題已提出")
            question = {"id": str(uuid4()), "aspect_id": aspect_id, "body": body,
                        "source_refs": copy.deepcopy(source_refs), "state": "OPEN",
                        "history": [_event("OPENED", asker)]}
            questions.append(question)
            return question, True

        return self._with_data(True, action)

    def revise_open_aspect_question(self, *, id: str, scope: str, question_id: str,
                                    previous_body: str, body: str,
                                    source_refs: list[dict[str, str]], editor: str) -> dict[str, Any]:
        """以舊文比對避免覆蓋已變更或已回覆提問。"""

        if not all(_nonempty(value) for value in (scope, body, editor)):
            raise StoreRejected("修訂必要文字不得為空")
        self._validate_sources(source_refs)

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            knowledge = self._find(data, id)
            question = next((item for item in knowledge.get("aspect_questions", [])
                             if item.get("id") == question_id), None)
            if knowledge.get("scope") != scope or not question \
                    or (question.get("state"), question.get("body")) != ("OPEN", previous_body):
                raise StoreRejected("問題已變更，請重新載入")
            if any(row.get("question_id") == question_id for row in data["records"]):
                raise StoreRejected("已有回覆的問題保留原文")
            event = _event("REVISED", editor)
            event.update({"previous_body": question["body"],
                          "previous_source_refs": copy.deepcopy(question["source_refs"])})
            question["history"].append(event)
            question["body"] = body
            question["source_refs"] = copy.deepcopy(source_refs)
            return question, True

        return self._with_data(True, action)

    @staticmethod
    def _reply_question(knowledge: dict[str, Any], aspect_id: str,
                        question_id: str | None) -> dict[str, Any] | None:
        question = next((item for item in knowledge.get("aspect_questions", [])
                         if item.get("aspect_id") == aspect_id), None)
        if question is None and question_id is None:
            return None
        if not question or (question.get("id"), question.get("state")) != (question_id, "OPEN"):
            raise StoreRejected("請先提出此面向的問題，並回覆仍待釐清的提問")
        return question

    def propose_aspect_reply(self, *, id: str, scope: str, expected_revision: int,
                             aspect_id: str, body: str, source_refs: list[dict[str, str]],
                             proposer: str, question_id: str | None = None,
                             draft_answer: dict[str, Any] | None = None,
                             proposer_role: str | None = None) -> dict[str, Any]:
        """對精確面向版本提出更新，不直接改核准內容。"""

        if not all(_nonempty(value) for value in (scope, body, proposer, aspect_id)):
            raise StoreRejected("面向回覆必要文字不得為空")
        if draft_answer is not None and not isinstance(draft_answer, dict):
            raise StoreRejected("面向整理資料無效")
        self._validate_sources(source_refs)

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            knowledge = self._find(data, id)
            expected_state = "PROPOSAL" if draft_answer is not None else "APPROVED"
            if (knowledge.get("scope"), knowledge.get("state")) != (scope, expected_state):
                raise StoreRejected("知識無法更新")
            if knowledge.get("revision") != expected_revision:
                raise StoreRejected("知識已更新，請重新載入")
            aspect = next((item for item in knowledge.get("aspects", [])
                           if item.get("id") == aspect_id), None)
            if aspect is None:
                raise StoreRejected("找不到面向")
            question = self._reply_question(knowledge, aspect_id, question_id)
            if draft_answer is not None:
                if not question:
                    raise StoreRejected("請先提出此面向的問題")
                if any(item.get("question_id") == question_id and item.get("state") == "PROPOSAL"
                       for item in data["records"]):
                    raise StoreRejected("這題已送審，請等待審核")
            reply_id = str(uuid4())
            row = {"id": reply_id, "aspect_reply_to": id, "scope": scope,
                   "base_aspect": copy.deepcopy(aspect), "body": body,
                   "source_refs": copy.deepcopy(source_refs), "proposer": proposer,
                   "revision": 1, "state": "PROPOSAL",
                   "history": [_event("PROPOSED", proposer)]}
            if proposer_role:
                row["history"][0]["role"] = proposer_role
            if draft_answer is not None:
                row["draft_answer"] = copy.deepcopy(draft_answer)
            if question_id:
                row["question_id"] = question_id
            data["records"].append(row)
            return _receipt(reply_id, "PROPOSAL", 1), True

        return self._with_data(True, action)

    def _review_aspect_reply(self, data: dict[str, Any], reply: dict[str, Any], reviewer: str,
                             decision: str, *, reviewer_role: str | None, review_note: str | None,
                             request: dict[str, Any], result: dict[str, Any]) -> dict[str, Any]:
        if decision == "APPROVE":
            knowledge = self._find(data, reply["aspect_reply_to"])
            answer = reply.get("draft_answer")
            if answer is not None and answer.get("needs_evidence"):
                raise StoreRejected("這則回覆仍缺資料，不能結案")
            if answer is not None and "automatic_analysis" in answer \
                    and answer["automatic_analysis"].get("state") != "ready":
                raise StoreRejected("正在等待自動整理結果")
            if answer is not None and (answer.get("requires_source") or answer.get("verification_gap")) \
                    and not answer.get("checks"):
                raise StoreRejected("等待系統整理可支持結果的來源")
            if answer is not None and answer.get("needs_confirmation") and answer.get("owner_confirmation") != "confirmed":
                raise StoreRejected("等待責任人確認整理結果")
            expected_state = "PROPOSAL" if answer is not None else "APPROVED"
            if (knowledge.get("scope"), knowledge.get("state")) != (reply["scope"], expected_state):
                raise StoreRejected("知識無法更新")
            previous = reply["base_aspect"]
            question = self._reply_question(knowledge, previous["id"], reply.get("question_id"))
            index = next((i for i, item in enumerate(knowledge.get("aspects", []))
                          if item.get("id") == previous["id"]), None)
            if index is None or knowledge["aspects"][index] != previous:
                raise StoreRejected("這個面向已更新，請重新送審")
            versions = knowledge.get("reviewed_versions") if expected_state == "APPROVED" else None
            if expected_state == "APPROVED" and versions is None:
                initial = knowledge.get("approved_snapshot")
                if initial is None:
                    history = knowledge.get("history")
                    actions = [item.get("action") for item in history] if isinstance(history, list) \
                        and all(isinstance(item, dict) for item in history) else []
                    if knowledge.get("revision") != 2 or actions != ["PROPOSED", "APPROVED"]:
                        raise StoreRejected("舊知識缺可證實的原核准來源版本")
                    if not _nonempty(history[1].get("actor")):
                        raise StoreRejected("舊知識缺原核准人紀錄，不能增版")
                    initial = {"revision": knowledge["revision"], "title": knowledge["title"],
                               "body": knowledge["body"], "reviewer": history[1].get("actor"),
                               "source_refs": knowledge["source_refs"],
                               "aspects": knowledge.get("aspects", []),
                               "version_basis": "LEGACY_HISTORY_DERIVED"}
                if (not isinstance(initial, dict) or type(initial.get("revision")) is not int
                        or not isinstance(initial.get("source_refs"), list)
                        or not isinstance(initial.get("aspects"), list)):
                    raise StoreRejected("原核准來源快照無效")
                versions = [copy.deepcopy(initial)]
                knowledge["reviewed_versions"] = versions
            elif expected_state == "APPROVED" and (not isinstance(versions, list) or not versions):
                raise StoreRejected("受審版本紀錄無效")
            applied = answer.get("summary") if answer is not None else None
            if not applied:
                applied = f"{reply['proposer']}確認的決策：{reply['body']}" \
                    if answer is not None and answer.get("requires_source") and not answer.get("checks") else reply["body"]
            refs = previous["source_refs"] + reply["source_refs"]
            unique_refs = []
            for ref in refs:
                if ref not in unique_refs:
                    unique_refs.append(ref)
            knowledge["aspects"][index] = {**previous, "body": applied, "source_refs": unique_refs}
            if answer is not None:
                reply["applied_body"] = applied
            knowledge["revision"] += 1
            if versions is not None:
                versions.append({"revision": knowledge["revision"],
                                 "title": knowledge["title"], "body": knowledge["body"],
                                 "source_refs": copy.deepcopy(knowledge["source_refs"]),
                                 "aspects": copy.deepcopy(knowledge["aspects"]), "reviewer": reviewer,
                                 **{key: copy.deepcopy(knowledge[key]) for key in
                                    ("classification", "classification_suggestion", "submission_context") if key in knowledge}})
            updated = _event(f"ASPECT_UPDATED_{reply['id']}", reviewer)
            if reviewer_role:
                updated["role"] = reviewer_role
            knowledge["history"].append(updated)
            if question and not (answer is not None and answer.get("verification_gap")):
                question["state"] = "RESOLVED"
                question["approved_reply_id"] = reply["id"]
                question["history"].append(_event("RESOLVED", reviewer))
        reply["state"] = result["state"]
        reply["revision"] += 1
        event = _event(reply["state"], reviewer)
        if reviewer_role:
            event["role"] = reviewer_role
        if review_note:
            event["note"] = review_note
        reply["history"].append(event)
        reply["review_receipt"] = {"request": request, "result": result}
        return result

    def claim_aspect_analysis(self, *, id: str, scope: str, expected_revision: int,
                              now: int | None = None) -> str | None:
        """以持久化 token 取得一次自動整理工作。"""

        now = int(time.time()) if now is None else now

        def action(data: dict[str, Any]) -> tuple[str | None, bool]:
            reply = self._find(data, id)
            answer = reply.get("draft_answer")
            if (reply.get("scope"), reply.get("state"), reply.get("revision")) != \
                    (scope, "PROPOSAL", expected_revision) or not answer \
                    or answer.get("needs_evidence") or (answer.get("summary") and
                    answer.get("owner_confirmation") != "correction"):
                return None, False
            status = answer.get("automatic_analysis", {"state": "queued", "attempts": 0})
            if (status.get("state") in {"ready", "failed"} or status.get("retry_at", 0) > now
                    or (status.get("state") == "running" and status.get("started_at", 0) + 160 > now)):
                return None, False
            attempts = status.get("attempts", 0)
            if attempts >= 3:
                answer["automatic_analysis"] = {**status, "state": "failed"}
                return None, True
            token = str(uuid4())
            answer["automatic_analysis"] = {"state": "running", "token": token,
                                             "attempts": attempts + 1, "started_at": now}
            return token, True

        return self._with_data(True, action)

    def fail_aspect_analysis(self, *, id: str, scope: str, expected_revision: int,
                             token: str, reason: str) -> None:
        """只讓持有當次 token 的失敗回件更新工作狀態。"""

        def action(data: dict[str, Any]) -> tuple[None, bool]:
            reply = self._find(data, id)
            answer = reply.get("draft_answer")
            status = answer.get("automatic_analysis") if isinstance(answer, dict) else None
            if (reply.get("scope"), reply.get("state"), reply.get("revision")) != \
                    (scope, "PROPOSAL", expected_revision) or not status \
                    or (status.get("state"), status.get("token")) != ("running", token):
                return None, False
            attempts = status["attempts"]
            answer["automatic_analysis"] = {"state": "failed" if attempts >= 3 else "retry",
                                             "attempts": attempts, "retry_at": int(time.time()) + 5 * attempts,
                                             "reason": reason}
            return None, True

        self._with_data(True, action)

    def retry_aspect_analysis(self, *, id: str, scope: str, expected_revision: int) -> None:
        """人工重開已暫停的整理工作。"""

        def action(data: dict[str, Any]) -> tuple[None, bool]:
            reply = self._find(data, id)
            answer = reply.get("draft_answer")
            if (reply.get("scope"), reply.get("state"), reply.get("revision")) != \
                    (scope, "PROPOSAL", expected_revision) or not isinstance(answer, dict) \
                    or answer.get("automatic_analysis", {}).get("state") != "failed":
                raise StoreRejected("只有暫停的整理能重試")
            answer["automatic_analysis"] = {"state": "queued", "attempts": 0}
            return None, True

        self._with_data(True, action)

    def record_aspect_analysis(self, *, id: str, scope: str, expected_revision: int,
                               analysis: dict[str, Any], source_refs: list[dict[str, str]],
                               actor: str, token: str | None = None) -> dict[str, Any]:
        """保存分析結果並更新回覆版本；舊 token 不得套用。"""

        allowed_analysis = {"summary", "checks", "relation", "verification_gap",
                            "needs_confirmation", "model_receipt"}
        if (not isinstance(analysis, dict) or not analysis or set(analysis) - allowed_analysis
                or not isinstance(source_refs, list) or not _nonempty(actor)
                or ("needs_confirmation" in analysis and type(analysis["needs_confirmation"]) is not bool)
                or ("checks" in analysis and not isinstance(analysis["checks"], list))):
            raise StoreRejected("分析資料無效")
        if source_refs:
            self._validate_sources(source_refs)

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            reply = self._find(data, id)
            answer = reply.get("draft_answer")
            if (reply.get("scope"), reply.get("state"), reply.get("revision")) != \
                    (scope, "PROPOSAL", expected_revision) or not isinstance(answer, dict) \
                    or answer.get("needs_evidence"):
                raise StoreRejected("回覆已處理或不能分析，請重新載入")
            status = answer.get("automatic_analysis")
            if (status is not None and (not _nonempty(token) or not isinstance(status, dict)
                                       or (status.get("state"), status.get("token")) != ("running", token))) \
                    or (status is None and token is not None):
                raise StoreRejected("自動整理已換批，請重新讀取")
            was_required = answer.get("needs_confirmation") is True
            answer.update(copy.deepcopy(analysis))
            if was_required:
                answer["needs_confirmation"] = True
            answer.pop("owner_confirmation", None)
            if status:
                answer["automatic_analysis"] = {"state": "ready"}
            if source_refs:
                reply["source_refs"] = copy.deepcopy(source_refs)
            reply["revision"] += 1
            event = _event("ANALYZED", actor)
            event["role"] = "batch_reviewer"
            reply["history"].append(event)
            return _receipt(id, "PROPOSAL", reply["revision"]), True

        return self._with_data(True, action)

    def confirm_aspect_analysis(self, *, id: str, scope: str, expected_revision: int,
                                accepted: bool, note: str | None, actor: str,
                                actor_role: str) -> dict[str, Any]:
        """讓原提交者確認或退回自動整理。"""

        if type(accepted) is not bool or not _nonempty(actor) or not _nonempty(actor_role):
            raise StoreRejected("確認請求無效")

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            reply = self._find(data, id)
            answer = reply.get("draft_answer")
            if (reply.get("scope"), reply.get("state"), reply.get("revision"), reply.get("proposer")) != \
                    (scope, "PROPOSAL", expected_revision, actor) or not isinstance(answer, dict) \
                    or not answer.get("needs_confirmation") or answer.get("owner_confirmation"):
                raise StoreRejected("無可確認的整理結果，請重新載入")
            answer["owner_confirmation"] = "confirmed" if accepted else "correction"
            if not accepted and answer.get("automatic_analysis"):
                answer["automatic_analysis"] = {"state": "queued", "attempts": 0}
            reply["revision"] += 1
            event = _event("INTERPRETATION_CONFIRMED" if accepted else "INTERPRETATION_CORRECTION", actor)
            event["role"] = actor_role
            if note:
                event["note"] = note
            reply["history"].append(event)
            return _receipt(id, "PROPOSAL", reply["revision"]), True

        return self._with_data(True, action)

    def archive(self, *, id: str, expected_revision: int, actor: str) -> dict[str, Any]:
        """封存現行核准版本，保留歷史原件。"""

        if not _nonempty(id) or not _nonempty(actor) or type(expected_revision) is not int:
            raise StoreRejected("封存請求無效")

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            row = self._find(data, id)
            if row.get("revision") != expected_revision:
                raise StoreRejected("版本已變更")
            if row.get("state") != "APPROVED" or row.get("aspect_reply_to"):
                raise StoreRejected("只能封存已核准知識")
            row["state"] = "ARCHIVED"
            row["revision"] += 1
            row["history"].append(_event("ARCHIVED", actor))
            return _receipt(id, "ARCHIVED", row["revision"]), True

        return self._with_data(True, action)

    @staticmethod
    def _visible(row: dict[str, Any]) -> bool:
        return row.get("state") == "APPROVED" and not row.get("aspect_reply_to")

    @staticmethod
    def _knowledge_result(row: dict[str, Any]) -> dict[str, Any]:
        fields = ("id", "title", "body", "scope", "source_refs", "revision", "history", "aspects", "state")
        return {key: copy.deepcopy(row[key]) for key in fields if key in row}

    def search(self, *, query: str, scope: str) -> list[dict[str, Any]]:
        """只供內部私有 Store 查詢；對外共享另須正式權限入口。"""

        if not _nonempty(query) or not _nonempty(scope):
            raise StoreRejected("檢索請求無效")
        needle = query.strip().lower()
        source_key = query.strip().upper() if re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*-\d+", query.strip()) else None
        exact_key = re.compile(rf"(?<![A-Z0-9_]){re.escape(source_key)}(?![A-Z0-9_])", re.I) if source_key else None

        def action(data: dict[str, Any]) -> tuple[list[dict[str, Any]], bool]:
            matches = []
            for row in data["records"]:
                if row.get("scope") != scope or not self._visible(row):
                    continue
                result = self._knowledge_result(row)
                sections = [result, *result.get("aspects", [])]
                matches_text = any(
                    bool(exact_key.search(str(section.get(field, "")))) if exact_key
                    else needle in str(section.get(field, "")).lower()
                    for section in sections for field in ("title", "body")
                )
                matches_source = source_key is not None and any(
                    isinstance(ref, dict) and isinstance(ref.get("ref"), str)
                    and ref["ref"].partition("#")[0] == source_key
                    and bool(ref["ref"].partition("#")[2])
                    for section in sections for ref in section.get("source_refs", [])
                )
                if matches_text or matches_source:
                    matches.append(result)
            return matches, False

        return self._with_data(False, action)

    def approved_revisions(self, *, scope: str) -> list[dict]:
        """檢索前只列同範圍核准 ID／版本；內容須另過可讀判定。"""
        if not _nonempty(scope):
            raise StoreRejected("檢索範圍無效")
        return self._with_data(False, lambda data: (
            [{"id": row["id"], "revision": row["revision"]} for row in data["records"]
             if row.get("scope") == scope and self._visible(row)], False))

    def pending_conflict_revisions(self, *, scope: str, supersedes: str) -> list[dict]:
        """內部僅列明示關聯的待裁決版本；不依標題推斷。"""
        if not _nonempty(scope) or not _nonempty(supersedes):
            raise StoreRejected("衝突關聯無效")
        return self._with_data(False, lambda data: ([
            {"id": row["id"], "revision": row["revision"]}
            for row in data["records"] if row.get("scope") == scope
            and row.get("state") == "PROPOSAL" and row.get("supersedes") == supersedes
            and row.get("review_context", {}).get("conflict")], False))

    def proposal_conflict(self, *, id: str, scope: str, expected_revision: int) -> dict:
        """僅供已獲 Host 可讀判定的接點讀取同版衝突佐證。"""
        def action(data):
            row = self._find(data, id)
            if (row.get("scope") != scope or row.get("state") != "PROPOSAL"
                    or type(expected_revision) is not int or row.get("revision") != expected_revision):
                raise StoreRejected("待裁決版本已變更")
            self._validate_review_context(row)
            conflict = row.get("review_context", {}).get("conflict")
            events = [event for event in row["history"] if event.get("action") == "CONFLICT_RECORDED"]
            if not conflict or not events:
                raise StoreRejected("缺可追溯衝突")
            return {"id": id, "revision": expected_revision, "supersedes": row.get("supersedes"),
                    "recorded_by": events[-1]["actor"], "conflict": conflict}, False
        return self._with_data(False, action)

    def answer(self, *, query: str, scope: str) -> dict[str, Any]:
        """只回可信來源匹配結果，不合成答案。"""

        results = self.search(query=query, scope=scope)
        return {"status": "CITED_RESULTS" if results else "NO_TRUSTED_ANSWER", "results": results}

    def jira_graph(self, *, issue: str, scope: str) -> dict[str, Any]:
        """沿已核准來源引用列出私有 Jira 鄰域。"""

        issue_pattern = re.compile(r"[A-Z][A-Z0-9_]*-\d+")
        if not _nonempty(scope) or not isinstance(issue, str) or not issue_pattern.fullmatch(issue):
            raise StoreRejected("Jira 票號格式不符")

        def action(data: dict[str, Any]) -> tuple[dict[str, Any], bool]:
            related = []
            for row in data["records"]:
                if row.get("scope") != scope or not self._visible(row):
                    continue
                refs = [*row.get("source_refs", []),
                        *(ref for aspect in row.get("aspects", []) for ref in aspect.get("source_refs", []))]
                grouped: dict[str, list[dict[str, Any]]] = {}
                for ref in refs:
                    key, marker, anchor = ref["ref"].partition("#/")
                    if marker and anchor and issue_pattern.fullmatch(key):
                        group = grouped.setdefault(key, [])
                        if ref not in group:
                            group.append(ref)
                if issue not in grouped:
                    continue
                evidence = [{"issue": key, "source_refs": grouped[key]} for key in sorted(grouped)]
                related.append({"id": row["id"], "title": row["title"], "revision": row["revision"],
                                "jira_evidence": evidence})
            return {"issue": issue, "scope": scope, "knowledge": related}, False

        return self._with_data(False, action)

    def write_snapshot(self, ref: str, record: dict[str, Any]) -> str:
        """沿同一私有資料包保存逐票 ACL metadata，不覆寫既有快照。"""

        if (not isinstance(ref, str) or not self.ACL_REF.fullmatch(ref)
                or not isinstance(record, dict) or set(record) != self.SNAPSHOT_FIELDS
                or record["acl_snapshot_ref"] != ref
                or record["permission"] != "BROWSE_PROJECTS"
                or record["permission_context"] != "issueKey"
                or record["decision"] != "ALLOW_READ"
                or not re.fullmatch(r"[0-9a-f]{64}", str(record["source_digest"]))
                or not re.fullmatch(r"SSP-\d+", str(record["key"]))
                or not re.fullmatch(r"\d+", str(record["issue_id"]))
                or not re.fullmatch(r"[0-9a-f]{64}", str(record["identity"]))):
            raise StoreRejected("ACL 快照欄位不符")

        def action(data: dict[str, Any]) -> tuple[str, bool]:
            snapshots = data.setdefault("snapshots", {})
            if not isinstance(snapshots, dict) or ref in snapshots:
                raise StoreRejected("ACL 快照不可覆寫")
            snapshots[ref] = copy.deepcopy(record)
            return ref, True

        return self._with_data(True, action)

    def read_snapshot(self, ref: str) -> dict[str, Any] | None:
        """唯讀回取同份資料中的 ACL 快照。"""

        def action(data: dict[str, Any]) -> tuple[dict[str, Any] | None, bool]:
            return data.get("snapshots", {}).get(ref), False

        return self._with_data(False, action)

    def snapshot_refs(self) -> list[str]:
        """列出已保存的 ACL 快照參照。"""

        def action(data: dict[str, Any]) -> tuple[list[str], bool]:
            return sorted(data.get("snapshots", {})), False

        return self._with_data(False, action)


    @staticmethod
    def _legacy_reviewed_snapshot(record: dict) -> dict:
        """只有完整核准歷史且之後未改內容的舊格式才可推導。"""
        history = record.get("history")
        actions = [item.get("action") for item in history] if isinstance(history, list) and all(
            isinstance(item, dict) for item in history) else []
        later = actions[2:]
        if (actions[:2] != ["PROPOSED", "APPROVED"] or any(
                action != "ARCHIVED" and not (isinstance(action, str) and action.startswith("SUPERSEDED_BY_"))
                for action in later) or record.get("revision") != 2 + len(later)):
            raise StoreRejected("舊版本缺可證實的受審來源快照")
        return {"revision": 2, "title": record.get("title"), "body": record.get("body"),
                "source_refs": record.get("source_refs"), "aspects": record.get("aspects", []),
                "reviewer": history[1].get("actor"), "version_basis": "LEGACY_HISTORY_DERIVED"}

    def legacy_sources(self, *, id: str, scope: str, reviewed_revision: int | None = None) -> list[dict[str, Any]]:
        """保留舊來源識別；無法證實的歷史快照拒絕推造。"""

        record = self.get(id=id, scope=scope, include_archived=True)
        versions = record.get("reviewed_versions")
        if versions is not None:
            if (not isinstance(versions, list) or not versions or any(
                    not isinstance(item, dict) or type(item.get("revision")) is not int
                    or not isinstance(item.get("source_refs"), list)
                    or not isinstance(item.get("aspects"), list) for item in versions)
                    or len({item["revision"] for item in versions}) != len(versions)):
                raise StoreRejected("受審版本紀錄無效")
            matches = [item for item in versions if item["revision"] == reviewed_revision] \
                if reviewed_revision is not None else versions[-1:]
            if len(matches) != 1:
                raise StoreRejected("指定的受審版本無法定位")
            reviewed, basis = matches[0], matches[0].get("version_basis", "RECORDED")
        elif (snapshot := record.get("approved_snapshot")) is not None:
            if not isinstance(snapshot, dict) or type(snapshot.get("revision")) is not int:
                raise StoreRejected("受審來源快照無效")
            reviewed, basis = snapshot, "RECORDED"
        else:
            reviewed = self._legacy_reviewed_snapshot(record)
            basis = "LEGACY_HISTORY_DERIVED"
        if reviewed_revision is not None and reviewed_revision != reviewed["revision"]:
            raise StoreRejected("指定的受審版本無法定位")
        sources: list[dict[str, Any]] = []

        def collect(section: dict[str, Any], aspect_id: str | None) -> None:
            refs = section.get("source_refs")
            if not isinstance(refs, list):
                raise StoreRejected("舊來源格式不符")
            for ref in refs:
                if not isinstance(ref, dict) or not isinstance(ref.get("ref"), str) \
                        or not isinstance(ref.get("digest"), str) or not re.fullmatch(r"[0-9a-f]{64}", ref["digest"]):
                    raise StoreRejected("舊來源格式不符")
                sources.append({"knowledge_id": record["id"], "revision": reviewed["revision"],
                                "current_revision": record["revision"], "version_basis": basis,
                                "aspect_id": aspect_id, "ref": ref["ref"], "digest": ref["digest"]})

        collect(reviewed, None)
        for aspect in reviewed.get("aspects", []):
            if not isinstance(aspect, dict) or not isinstance(aspect.get("id"), str):
                raise StoreRejected("舊面向格式不符")
            collect(aspect, aspect["id"])
        return sources

    def map_jira_sources(self, *, id: str, scope: str, anchors: list[dict[str, Any]],
                         reviewed_revision: int | None = None,
                         envelopes: list[dict[str, Any]] | None = None,
                         representations: dict[str, str] | None = None) -> list[dict[str, Any]]:
        """每個舊引用須恰有一個 Jira Anchor；提供 RawEvidence 時逐一交叉核對。"""

        from jira_source_mapping import MappingRejected, bind_jira_evidence, map_jira_source

        if representations is not None and (envelopes is None or not isinstance(representations, dict)
                or any(not _nonempty(key) or not isinstance(value, str) for key, value in representations.items())):
            raise StoreRejected("來源表示對照須為 ref 與文字，並提供 RawEvidence")

        mapped = []
        for source in self.legacy_sources(id=id, scope=scope, reviewed_revision=reviewed_revision):
            matches = []
            for anchor in anchors:
                try:
                    details = anchor["profile_details"]
                    claimed_ref = f"{details['issue_key_alias']}#{details['json_pointer']}"
                    claimed_digest = anchor["representation"]["representation_digest"].removeprefix("sha256:")
                except (KeyError, TypeError, AttributeError):
                    continue
                if (claimed_ref, claimed_digest) != (source["ref"], source["digest"]):
                    continue
                try:
                    if envelopes is None:
                        matches.append(map_jira_source(source, anchor))
                    else:
                        evidence_matches = [row for row in envelopes if isinstance(row, dict)
                                            and row.get("evidence_ref") == anchor.get("evidence_ref")]
                        if len(evidence_matches) != 1:
                            raise StoreRejected("正式來源缺唯一 RawEvidence")
                        kwargs = {}
                        if representations is not None:
                            representation_ref = anchor.get("representation", {}).get("representation_ref")
                            if not isinstance(representation_ref, str) or representation_ref not in representations:
                                raise StoreRejected("正式來源缺指定的文字表示")
                            kwargs["representation_text"] = representations[representation_ref]
                        matches.append(bind_jira_evidence(source, anchor, evidence_matches[0], **kwargs))
                except MappingRejected as error:
                    raise StoreRejected("對應的正式來源內容無效") from error
            if len(matches) != 1:
                raise StoreRejected("舊來源缺正式映射或有多個候選")
            mapped.extend(matches)
        if not mapped:
            raise StoreRejected("知識缺少可核對來源")
        return mapped
