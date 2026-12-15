"""OMOS 0.1.0 的本機擷取與隔離交接。"""

from __future__ import annotations

import errno
import fcntl
import hashlib
import json
import math
import os
import re
import shutil
import sqlite3
import stat
import threading
import time
from contextlib import closing, contextmanager
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

from omos_readonly import SnapshotError, validate_schema


CLI = "LOCAL_CLI"
MCP = "LOCAL_STDIO_MCP"
PROFILES = {".md": "MARKDOWN_TEXT_V1", ".txt": "PLAIN_TEXT_V1"}
CAPTURE_PROFILE = "MARKDOWN_TEXT_V1"
MEMORY_KINDS = frozenset({
    "WORK_PREFERENCE", "WORKING_STYLE", "DOMAIN_FACT", "DEFINITION", "RULE", "DECISION",
    "LESSON", "PROCEDURE", "PROJECT_CONTEXT", "RELATIONSHIP_CONTEXT", "LONG_LIVED_CONSTRAINT",
})
TRANSIENT_KINDS = frozenset({
    "CURRENT_TASK_STATUS", "ONE_OFF_COMMAND_OUTPUT", "TRANSIENT_OPEN_LOOP",
    "TEMPORARY_BRANCH_OR_WORKTREE_STATE", "RUNTIME_COMPLETION_MESSAGE",
    "UNVERIFIED_MODEL_SUGGESTION", "SHORT_LIVED_SCHEDULE",
})
AFFIRMATIVE = frozenset({"保存", "同意保存", "確認保存"})
QUESTION = "是否保存上面這份完整內容到個人知識庫？請明確答覆「保存」或「取消」。"
CONFIRMATION_CONTRACT = "CHAT_CAPTURE_V1"
CONFIRMATION_PROOF = "confirmation.sha256"
UNBOUND_HANDOVER = object()
WRITER_EXTENSION = "omos_writer_vfs.dylib"
WRITER_VFS = "omos-writer"
_writer_extension_lock = threading.Lock()
_writer_extension_loaded = False
BINDING_IDENTITY = ("executor_ref", "executor_session_ref")
BINDING_ADDITIONAL = ("cwd", "project_ref", "effective_scope")
BINDING_FORBIDDEN = {"host", "host_session_id", "session_id", "client_id", "agent_id", "remote_endpoint"}
WRITE_PATH = ["RUNTIME_POLICY_CHECK", "RUNTIME_TRANSACTION", "STORE_WRITE"]
ADMISSION = {
    "capture_scope": "EMPLOYEE_PRIVATE",
    "consent_basis": "EMPLOYEE_SELF_SUPPLIED",
    "content_encoding": "UTF-8",
}
OWNER_REF = re.compile(r"urn:omos:[a-z0-9][a-z0-9-]*:[^\s:]+", re.ASCII)
TENANT_ID = re.compile(r"[^\s\x00-\x1f\x7f-\x9f]+", re.ASCII)
DIGEST = re.compile(r"[a-f0-9]{64}")
RUBY_STRIP = "\x00\t\n\v\f\r "
UTC_STAMP = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
CONFIRMED_WRITE_STAMP = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{6}Z")


class CaptureError(Exception):
    def __init__(self, code, detail=None):
        self.code = code
        self.detail = detail
        super().__init__(code if detail is None else f"{code}: {detail}")


def load_writer_vfs():
    global _writer_extension_loaded
    with _writer_extension_lock:
        if _writer_extension_loaded:
            return
        library = Path(__file__).resolve().with_name(WRITER_EXTENSION)
        try:
            with closing(sqlite3.connect(":memory:")) as db:
                db.enable_load_extension(True)
                try:
                    db.load_extension(str(library))
                finally:
                    db.enable_load_extension(False)
        except (AttributeError, sqlite3.Error) as exc:
            raise CaptureError("HANDOVER_WRITER_VFS_UNAVAILABLE", str(exc)) from exc
        _writer_extension_loaded = True


@dataclass(frozen=True)
class Source:
    raw: bytes
    profile: str
    origin: dict
    source_identity: dict | None = None
    source_aliases: list | None = None
    source_version: dict | None = None
    profile_details: dict | None = None
    anchors: list | None = None
    admission: dict | None = None


@dataclass(frozen=True)
class Identity:
    owner_ref: str
    tenant_id: str


@dataclass(frozen=True)
class Confirmation:
    request_id: str
    asked_at: float
    confirmed_at: float
    session_ref: str
    reply: str


@dataclass
class _Request:
    source: Source
    identity: Identity
    memory_kind: str
    surface: str
    binding: dict | None
    request_id: str
    session_ref: str
    asked_at: float
    grant: object | None = None
    confirmation: Confirmation | None = None
    result: dict | None = None


def _nonblank(value):
    return type(value) is str and bool(value.strip(RUBY_STRIP))


def _finite(value):
    if type(value) is int:
        return -(2 ** 53) < value < 2 ** 53
    return type(value) is float and math.isfinite(value)


def _json(value, *, sorted_keys=False):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=sorted_keys,
                      allow_nan=False)


def _identity(identity):
    if type(identity) is not Identity:
        raise CaptureError("INBOX_OWNER_IDENTITY_REQUIRED")
    if type(identity.owner_ref) is not str or not OWNER_REF.fullmatch(identity.owner_ref):
        raise CaptureError("INBOX_OWNER_REF_MALFORMED")
    if type(identity.tenant_id) is not str or not TENANT_ID.fullmatch(identity.tenant_id):
        raise CaptureError("INBOX_TENANT_ID_MALFORMED")
    try:
        identity.owner_ref.encode("utf-8")
        identity.tenant_id.encode("utf-8")
    except UnicodeError as exc:
        raise CaptureError("INBOX_OWNER_IDENTITY_REQUIRED") from exc


def _binding(surface, binding):
    if surface == CLI:
        if binding is not None:
            raise CaptureError("PMR_CLI_OPERATION_CLAIMS_HOST_BINDING")
        return
    if surface in ("HTTP_TUNNEL", "REMOTE_QUERY", "REMOTE_MOUNT", "COMPANY_SIDE_FORWARDING"):
        raise CaptureError("PMR_SURFACE_FORBIDDEN")
    if surface != MCP:
        raise CaptureError("PMR_SURFACE_NOT_IN_CLOSED_ENUM")
    if binding is None:
        raise CaptureError("PMR_MCP_OPERATION_MISSING_HOST_BINDING")
    if type(binding) is not dict:
        raise CaptureError("PMR_HOST_BINDING_NOT_MAP")
    if BINDING_FORBIDDEN.intersection(binding):
        raise CaptureError("PMR_HOST_BINDING_SHADOW_IDENTITY_FIELD")
    if binding.keys() - (*BINDING_IDENTITY, *BINDING_ADDITIONAL):
        raise CaptureError("PMR_HOST_BINDING_UNKNOWN_FIELD")
    if not all(_nonblank(binding.get(key)) for key in BINDING_IDENTITY):
        raise CaptureError("PMR_HOST_BINDING_IDENTITY_FIELD_MISSING")
    if any(key in binding and not _nonblank(binding[key]) for key in BINDING_ADDITIONAL):
        raise CaptureError("PMR_HOST_BINDING_ADDITIONAL_FIELD_NOT_STRING")
    if "effective_scope" in binding and binding["effective_scope"] not in (
        "SELF_ONLY", "EMPLOYEE_AND_POLICY_SYSTEM", "WORK_CONTEXT_PARTICIPANTS",
    ):
        raise CaptureError("PMR_HOST_BINDING_EFFECTIVE_SCOPE_NOT_VISIBILITY_SCOPE")
    if binding["executor_ref"] not in ("Codex", "Claude Code"):
        raise CaptureError("PMR_HOST_BINDING_EXECUTOR_NOT_SUPPORTED_HOST")


def _source(source, surface, binding):
    if type(source) is not Source or type(source.raw) is not bytes:
        raise CaptureError("INBOX_SOURCE_UNREADABLE")
    if source.profile not in (*PROFILES.values(), "JIRA_CLOUD_ENTITY_SEGMENT_V1"):
        raise CaptureError("INBOX_UNSUPPORTED_FORMAT")
    origin = source.origin
    if type(origin) is not dict:
        raise CaptureError("INBOX_CAPTURE_PROVENANCE_INCOMPLETE")
    operation = origin.get("kind") == "JIRA_OPERATION_RESULT"
    jira_cloud = origin.get("kind") == "JIRA_CLOUD"
    if jira_cloud:
        if (source.profile != "JIRA_CLOUD_ENTITY_SEGMENT_V1" or surface not in (CLI, MCP)
                or any(not isinstance(value, expected) for value, expected in (
                    (source.source_identity, dict), (source.source_aliases, list),
                    (source.source_version, dict), (source.profile_details, dict),
                    (source.anchors, list), (source.admission, dict)))
                or not source.anchors or not all(isinstance(anchor, dict) for anchor in source.anchors)
                or origin.get("cloud_id") != source.source_identity.get("source_instance_id")
                or origin.get("issue_id") != source.source_identity.get("native_id")
                or origin.get("permission_decision_ref") != source.admission.get("permission_decision_ref")):
            raise CaptureError("INBOX_CAPTURE_PROVENANCE_INCOMPLETE")
    elif operation:
        required = {"kind", "original_filename", "source_evidence_ref", "tool_call_ref",
                    "operation", "outcome"}
        optional = {"issue_identity", "comment_id"}
        identity = origin.get("issue_identity")
        if (surface != CLI or source.profile != CAPTURE_PROFILE
                or not required <= origin.keys() or origin.keys() - required - optional
                or origin["original_filename"] != "jira-operation-result.md"
                or origin["operation"] not in ("CREATE", "EDIT", "COMMENT", "LINK")
                or origin["outcome"] not in ("SUCCEEDED", "FAILED", "UNCONFIRMED")
                or not all(_nonblank(origin[key]) for key in ("source_evidence_ref", "tool_call_ref"))
                or (identity is not None and (type(identity) is not dict
                    or identity.keys() != {"cloud_id", "id", "key"}
                    or not all(_nonblank(identity[key]) for key in identity)
                    or re.fullmatch(r"[0-9]+", identity["id"]) is None
                    or re.fullmatch(r"[A-Z][A-Z0-9]{1,9}-[0-9]{1,9}", identity["key"]) is None))
                or (origin["outcome"] == "SUCCEEDED") != (identity is not None)
                or (origin["operation"] == "COMMENT" and origin["outcome"] == "SUCCEEDED"
                    and "comment_id" not in origin)
                or ("comment_id" in origin and (origin["operation"] != "COMMENT"
                    or origin["outcome"] != "SUCCEEDED"
                    or type(origin["comment_id"]) is not str
                    or re.fullmatch(r"[0-9]+", origin["comment_id"]) is None))):
            raise CaptureError("INBOX_CAPTURE_PROVENANCE_INCOMPLETE")
    elif surface == CLI:
        if origin.keys() != {"kind", "original_filename", "original_path"} or origin["kind"] != "FILE":
            raise CaptureError("INBOX_CAPTURE_PROVENANCE_INCOMPLETE")
        filename, path = origin["original_filename"], origin["original_path"]
        if not _nonblank(filename) or not _nonblank(path) or "\x00" in path:
            raise CaptureError("INBOX_CAPTURE_PROVENANCE_INCOMPLETE")
        if path != os.path.abspath(path) or os.path.basename(path) != filename:
            raise CaptureError("INBOX_CAPTURE_PROVENANCE_INCOMPLETE")
        if PROFILES.get(os.path.splitext(filename)[1].lower()) != source.profile:
            raise CaptureError("INBOX_UNSUPPORTED_FORMAT")
    elif (origin.keys() != {"kind", *BINDING_IDENTITY} or origin["kind"] != "MCP_TEXT"
          or any(origin[key] != binding[key] for key in BINDING_IDENTITY)):
        raise CaptureError("INBOX_CAPTURE_PROVENANCE_INCOMPLETE")
    if not source.raw:
        raise CaptureError("INBOX_SOURCE_EMPTY")
    try:
        source.raw.decode("utf-8")
        for value in (*origin.values(), *(binding or {}).values()):
            if type(value) is dict:
                for nested in value.values():
                    if type(nested) is str:
                        nested.encode("utf-8")
                continue
            if type(value) is str:
                value.encode("utf-8")
    except UnicodeError as exc:
        raise CaptureError("INBOX_SOURCE_NOT_UTF8") from exc


def _memory_kind(value):
    kind = value.strip(RUBY_STRIP).upper() if type(value) is str else ""
    if not kind:
        raise CaptureError("INBOX_MEMORY_KIND_REQUIRED")
    if kind in TRANSIENT_KINDS:
        raise CaptureError("INBOX_MEMORY_KIND_NOT_LONG_LIVED", kind)
    if kind not in MEMORY_KINDS:
        raise CaptureError("INBOX_MEMORY_KIND_UNKNOWN", kind)
    return kind


class PendingConsent:
    """每個 store 實例只保留目前展示的問句及其授權。"""

    def __init__(self, clock):
        self._clock = clock
        self._pid = os.getpid()
        self._lock = threading.RLock()
        self._request = None

    def prepare(self, *, source, identity, memory_kind, surface, binding=None, request_id, session_ref):
        with self._lock:
            previous = self._request
            self._request = None
            if self._pid != os.getpid() or not _nonblank(request_id) or not _nonblank(session_ref):
                raise CaptureError("CAPTURE_CONFIRMATION_UNKNOWN")
            if previous is not None and previous.request_id == request_id:
                raise CaptureError("CAPTURE_CONFIRMATION_UNKNOWN")
            try:
                request_id.encode("utf-8")
                session_ref.encode("utf-8")
            except UnicodeError as exc:
                raise CaptureError("CAPTURE_CONFIRMATION_UNKNOWN") from exc
            _identity(identity)
            if type(binding) is dict:
                binding = dict(binding)
            if type(source) is Source and type(source.origin) is dict:
                source = Source(source.raw, source.profile, dict(source.origin))
            _binding(surface, binding)
            _source(source, surface, binding)
            # Ruby 的 CaptureSource 能辨識 .txt，但既有治理契約不准入其支援連結。
            if source.profile != CAPTURE_PROFILE:
                raise CaptureError("INBOX_UNSUPPORTED_FORMAT", source.profile)
            kind = _memory_kind(memory_kind)
            if surface == MCP and session_ref != binding["executor_session_ref"]:
                raise CaptureError("CAPTURE_CONFIRMATION_SESSION_CHANGED")
            asked_at = self._clock()
            if not _finite(asked_at):
                raise CaptureError("CAPTURE_CONFIRMATION_EXPIRED")
            self._request = _Request(
                source, identity, kind, surface, binding, request_id, session_ref, asked_at,
            )
            return asked_at

    def confirm(self, confirmation):
        with self._lock:
            request = self._request
            if (self._pid != os.getpid() or type(confirmation) is not Confirmation
                    or request is None or confirmation.request_id != request.request_id
                    or not _finite(confirmation.asked_at) or confirmation.asked_at != request.asked_at):
                raise CaptureError("CAPTURE_CONFIRMATION_UNKNOWN")
            if confirmation.session_ref != request.session_ref:
                self._request = None
                raise CaptureError("CAPTURE_CONFIRMATION_SESSION_CHANGED")
            if not _nonblank(confirmation.reply) or confirmation.reply.strip() not in AFFIRMATIVE:
                self._request = None
                raise CaptureError("CAPTURE_CONFIRMATION_CANCELLED")
            if request.result is None:
                now = self._clock()
                if (not _finite(now) or not _finite(confirmation.confirmed_at)
                        or not request.asked_at <= confirmation.confirmed_at <= now
                        or now - request.asked_at >= 600):
                    self._request = None
                    raise CaptureError("CAPTURE_CONFIRMATION_EXPIRED")
            if request.grant is None:
                request.grant = object()
                request.confirmation = confirmation
            return request.grant

    def cancel(self, request_id):
        with self._lock:
            if self._request is not None and self._request.request_id == request_id:
                self._request = None

    def cancel_all(self):
        with self._lock:
            self._request = None

    def _require(self, grant):
        request = self._request
        if (self._pid != os.getpid() or request is None or grant is None
                or request.grant is not grant):
            raise CaptureError("CAPTURE_CONFIRMATION_UNKNOWN")
        if request.result is None:
            now = self._clock()
            if (not _finite(now) or now < request.confirmation.confirmed_at
                    or now - request.asked_at >= 600):
                self._request = None
                raise CaptureError("CAPTURE_CONFIRMATION_EXPIRED")
        return request


class WriterLease:
    """在資料包父目錄上與 Ruby 交接包裝器共用排他鎖。"""

    def __init__(self, store_path):
        self._parent = Path(store_path).expanduser().resolve().parent
        self._fd = None

    def __enter__(self):
        if self._fd is not None:
            raise CaptureError("INBOX_CAPTURE_BUSY")
        fd = os.open(self._parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            os.close(fd)
            raise CaptureError("INBOX_CAPTURE_BUSY") from exc
        except BaseException:
            os.close(fd)
            raise
        self._fd = fd
        return self

    def __exit__(self, *_):
        fd, self._fd = self._fd, None
        os.close(fd)


def _stamp():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _confirmed_write_stamp():
    # Ruby 基準以整秒落交易時間。新確認交易保留實測微秒，供回退查核辨識來源。
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def _sha(raw):
    return hashlib.sha256(raw).hexdigest()


def _ref(digest, salt):
    value = _sha(f"{salt}:{digest}".encode())
    uuid = f"{value[:8]}-{value[8:12]}-7{value[13:16]}-8{value[17:20]}-{value[20:32]}"
    scope = "personal-memory:" if salt in ("support-link", "candidate") else ""
    return f"urn:omos:{scope}{salt}:{uuid}"


def _audit(request):
    answer = request.confirmation
    return {
        "request_id": answer.request_id,
        "session_ref": answer.session_ref,
        "asked_at": answer.asked_at,
        "confirmed_at": answer.confirmed_at,
        "clock": "monotonic",
        "question": QUESTION,
        "reply": answer.reply,
        "action": "CAPTURE",
    }


def _envelope(source, identity, surface, digest, captured_at, audit):
    admission = dict(source.admission if source.admission is not None else ADMISSION)
    if audit is not None:
        admission["confirmation_contract"] = CONFIRMATION_CONTRACT
        admission["confirmation"] = audit
    envelope = {
        "evidence_ref": _ref(digest, "evidence"),
        "source_anchor_ref": (source.anchors[0]["source_anchor_ref"] if source.anchors
                              else _ref(digest, "source-anchor")),
        "source_anchor_profile": source.profile,
        "tenant_id": identity.tenant_id,
        "employee_owner_ref": identity.owner_ref,
        "content_sha256": digest,
        "byte_size": len(source.raw),
        "captured_at": captured_at,
        "origin": {**source.origin, "capture_surface": surface},
        "admission": admission,
    }
    for field, value in (("source_identity", source.source_identity),
                         ("source_aliases", source.source_aliases),
                         ("source_version", source.source_version),
                         ("profile_details", source.profile_details),
                         ("source_anchors", source.anchors)):
        if value is not None:
            envelope[field] = value
    return envelope


def _row(kind, row_id, key, resource):
    return {"kind": kind, "row_id": row_id, "idempotency_key": key, "resource": resource}


def _capture_rows(envelope, raw, memory_kind):
    digest = envelope["content_sha256"]
    owner = envelope["employee_owner_ref"]
    identity = {"tenant_id": envelope["tenant_id"], "employee_owner_ref": owner}
    evidence = envelope["evidence_ref"]
    stamp = envelope["captured_at"]
    link_id, candidate_id = _ref(digest, "support-link"), _ref(digest, "candidate")
    excerpt = raw.decode("utf-8").strip(RUBY_STRIP)
    if len(excerpt) > 800:
        filename = envelope["origin"].get("original_filename", "")
        excerpt = f"{excerpt[:800]}…（節錄自 {filename}；全文見 evidence snapshot {digest[:12]}）"
    link = {
        "link_id": link_id,
        **identity,
        "target_ref": candidate_id,
        "evidence_ref": evidence,
        "source_anchor_ref": envelope["source_anchor_ref"],
        "source_anchor_profile": envelope["source_anchor_profile"],
        "relation": "SUPPORTS",
        "anchor_resolution": "EXACT_MATCH",
        "provenance": {"created_by": owner, "created_at": stamp},
    }
    candidate = {
        "candidate_id": candidate_id,
        **identity,
        "memory_kind": memory_kind,
        "content": {"statement_or_structured_content": excerpt},
        "applicability": {"scope_mode": "EMPLOYEE_PRIVATE", "applies_to_refs": [evidence]},
        "validity_interval": {"effective_from": stamp},
        "support_link_refs": [link_id],
        "provenance": {"generated_from_refs": [evidence], "proposed_by": owner},
        "governance": {
            "ownership_mode": "EMPLOYEE_CONTROLLED",
            "visibility_scope": "SELF_ONLY",
            "sensitivity": "NORMAL",
            "acl_ref": "urn:omos:acl:employee-private",
            "verification_status": "NOT_RUN",
            "acceptance_status": "PENDING",
        },
        "chronology": {"created_at": stamp},
        "candidate_status": "PROPOSED",
    }
    return (_row("MemorySupportLink", link_id, f"inbox-link-{digest}", link),
            _row("PersonalMemoryCandidate", candidate_id, f"inbox-candidate-{digest}", candidate))


def _exists(path):
    return os.path.lexists(path)


def _directory(path):
    if not stat.S_ISDIR(path.lstat().st_mode):
        raise CaptureError("INBOX_EVIDENCE_CONFLICT", str(path))


def _read_file(path):
    if not stat.S_ISREG(path.lstat().st_mode):
        raise CaptureError("INBOX_EVIDENCE_CONFLICT", str(path))
    return path.read_bytes()


def _snapshot(directory, digest):
    try:
        _directory(directory)
        raw = _read_file(directory / "raw.bin")
        envelope = _read_file(directory / "envelope.json")
    except OSError as exc:
        raise CaptureError("INBOX_EVIDENCE_CONFLICT", digest) from exc
    if _sha(raw) != digest:
        raise CaptureError("INBOX_EVIDENCE_CONFLICT", digest)
    return raw, _snapshot_envelope(envelope, raw, digest)


def _confirmation_proof(envelope):
    return (_sha(_json(envelope, sorted_keys=True).encode("utf-8")) + "\n").encode("ascii")


def _check_confirmation_proof(directory, envelope):
    proof = directory / CONFIRMATION_PROOF
    if (not _exists(proof) or "confirmation_contract" not in envelope["admission"]
            or _read_file(proof) != _confirmation_proof(envelope)):
        raise CaptureError("INBOX_CAPTURE_CONFIRMATION_PROOF_CONFLICT", envelope["content_sha256"])


def _snapshot_envelope(data, raw, digest):
    try:
        envelope = json.loads(data.decode("utf-8"))
        identity = Identity(envelope["employee_owner_ref"], envelope["tenant_id"])
        origin = dict(envelope["origin"])
        surface = origin.pop("capture_surface")
        if surface == "LOCAL_CLI_IMPORT":
            # 2026-09 的真 Ruby producer：只有這三個來源欄位，沒有 kind 或聊天確認。
            # 僅在讀既有快照時解讀；原 bytes 不重寫，新擷取仍走封閉 surface／確認契約。
            if origin.keys() != {"original_filename", "original_path"} or envelope["admission"] != ADMISSION:
                raise ValueError("envelope")
            origin["kind"] = "FILE"
            surface = CLI
            envelope = dict(envelope, origin={**origin, "capture_surface": surface})
        if origin.get("kind") == "JIRA_CLOUD":
            source = Source(raw, envelope["source_anchor_profile"], origin,
                            envelope.get("source_identity"), envelope.get("source_aliases"),
                            envelope.get("source_version"), envelope.get("profile_details"),
                            envelope.get("source_anchors"), envelope.get("admission"))
        else:
            source = Source(raw, envelope["source_anchor_profile"], origin)
        binding = ({key: origin.get(key) for key in BINDING_IDENTITY}
                   if surface == MCP and origin.get("kind") != "JIRA_CLOUD" else None)
        _identity(identity)
        if origin.get("kind") != "JIRA_CLOUD":
            _binding(surface, binding)
        _source(source, surface, binding)
        stamp = envelope["captured_at"]
        if not UTC_STAMP.fullmatch(stamp):
            raise ValueError("captured_at")
        datetime.fromisoformat(stamp)
        admission = envelope["admission"]
        audit = admission.get("confirmation")
        if "confirmation" in admission:
            asked, confirmed = audit["asked_at"], audit["confirmed_at"]
            if (audit["action"] != "CAPTURE" or audit["clock"] != "monotonic"
                    or audit["question"] != QUESTION
                    or not _nonblank(audit["request_id"]) or not _nonblank(audit["session_ref"])
                    or not _nonblank(audit["reply"]) or audit["reply"].strip() not in AFFIRMATIVE
                    or not _finite(asked) or not _finite(confirmed) or not 0 <= confirmed - asked < 600):
                raise ValueError("confirmation")
        expected = _envelope(source, identity, surface, digest, stamp, audit)
        if audit is not None and "confirmation_contract" not in admission:
            # 舊 Python 快照已記錄同意，仍可照原格式讀取。
            del expected["admission"]["confirmation_contract"]
        if _json(expected, sorted_keys=True) != _json(envelope, sorted_keys=True):
            raise ValueError("envelope")
    except (CaptureError, KeyError, AttributeError, TypeError, ValueError) as exc:
        raise CaptureError("INBOX_EVIDENCE_CONFLICT", digest) from exc
    return envelope


def _match_source(existing, source, identity):
    if (existing["employee_owner_ref"], existing["tenant_id"]) != (identity.owner_ref, identity.tenant_id):
        raise CaptureError("INBOX_EVIDENCE_OWNER_CONFLICT")
    origin = existing["origin"]
    if (origin["kind"] != source.origin["kind"]
            or existing["source_anchor_profile"] != source.profile
            or origin.get("original_path") != source.origin.get("original_path")):
        raise CaptureError("INBOX_EVIDENCE_SOURCE_CONFLICT")


def _found_rows(db, digest):
    result = []
    for salt, key_name in (("support-link", "link"), ("candidate", "candidate")):
        row_id = _ref(digest, salt)
        key = f"inbox-{key_name}-{digest}"
        found = db.execute(
            "SELECT row_id, kind, idempotency_key, supersedes_ref, canonical, resource_json, created_at "
            "FROM memory_rows WHERE row_id = ? OR idempotency_key = ?", (row_id, key),
        ).fetchall()
        if any(row["row_id"] != row_id for row in found):
            raise CaptureError("PMR_IDEMPOTENT_REPLAY_CREATED_SECOND_ROW", key)
        result.append(found[0] if found else None)
    return result


def _check_row(existing, expected):
    if (existing["kind"] != expected["kind"] or existing["idempotency_key"] != expected["idempotency_key"]
            or existing["supersedes_ref"] is not None
            or existing["canonical"] != _json(expected, sorted_keys=True)
            or json.loads(existing["resource_json"]) != expected["resource"]):
        raise CaptureError("PMR_IN_PLACE_ROW_OVERWRITE", expected["row_id"])


def _journal_entries(db, digest):
    return db.execute(
        "SELECT op_seq, surface, path_json, binding_json, payload_json, occurred_at, "
        "json_extract(payload_json, '$.row_id') AS payload_row_id "
        "FROM operation_journal WHERE kind = 'STORE_WRITE' AND ("
        "json_extract(payload_json, '$.row_id') IN (?, ?) OR "
        "json_extract(payload_json, '$.idempotency_key') IN (?, ?)) ORDER BY op_seq",
        (_ref(digest, "support-link"), _ref(digest, "candidate"),
         f"inbox-link-{digest}", f"inbox-candidate-{digest}"),
    ).fetchall()


def _journal_binding(entry, expected):
    binding = None if entry["binding_json"] is None else json.loads(entry["binding_json"])
    _binding(entry["surface"], binding)
    if (json.loads(entry["path_json"]) != WRITE_PATH
            or json.loads(entry["payload_json"]) != expected):
        raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", expected["row_id"])
    return binding


def _verify_commit(entries, found, expected, envelope, *, new_snapshot):
    digest = envelope["content_sha256"]
    by_id = {row["row_id"]: row for row in expected}
    candidate_id = expected[1]["row_id"]
    first_candidate = None
    bindings = []
    for index, entry in enumerate(entries):
        row_id = entry["payload_row_id"]
        if row_id not in by_id:
            raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
        bindings.append(_journal_binding(entry, by_id[row_id]))
        if row_id == candidate_id and first_candidate is None:
            first_candidate = index
    if first_candidate is None or first_candidate == 0 or (new_snapshot and first_candidate != 1):
        raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
    # Ruby 可在 Python 提交後重送，第一筆 Candidate journal 才對應原交易。
    link, candidate = entries[first_candidate - 1:first_candidate + 1]
    binding = bindings[first_candidate - 1]
    audit = envelope["admission"]["confirmation"]
    if (binding != bindings[first_candidate]
            or link["surface"] != candidate["surface"]
            or link["op_seq"] + 1 != candidate["op_seq"]
            or link["occurred_at"] != candidate["occurred_at"]
            or candidate["occurred_at"] != found[1]["created_at"]
            or (binding is not None and binding["executor_session_ref"] != audit["session_ref"])):
        raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
    origin = envelope["origin"]
    if new_snapshot:
        if (origin["capture_surface"] != link["surface"]
                or link["occurred_at"] != found[0]["created_at"]
                or (binding is not None and any(origin[key] != binding[key] for key in BINDING_IDENTITY))):
            raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
    return binding


def _verified_capture_binding(db, raw, envelope):
    digest = envelope["content_sha256"]
    found = _found_rows(db, digest)
    if not all(row is not None for row in found):
        raise CaptureError("HANDOVER_CAPTURE_INCOMPLETE", digest)
    memory_kind = json.loads(found[1]["resource_json"])["memory_kind"]
    expected = _capture_rows(envelope, raw, memory_kind)
    for row, want in zip(found, expected):
        _check_row(row, want)
    # 使用原始提交。Ruby 可能在之後追加重播 journal。
    return _verify_commit(_journal_entries(db, digest), found, expected, envelope, new_snapshot=False)


def _sync_dir(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def _write_private(path, data):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as output:
        output.write(data)
        output.flush()
        os.fsync(output.fileno())


def _without_audit(envelope):
    return {**envelope, "admission": dict(ADMISSION)}


class CaptureStore:
    """確認、寫入與恢復共用既有 SQLite 資料包。"""

    def __init__(self, store_path, *, receipt_path=None, clock=time.monotonic, fault=None):
        self.path = Path(store_path).expanduser().resolve()
        self.receipt_path = (Path(receipt_path).expanduser() if receipt_path is not None
                             else self.path.with_name("install-receipt.json"))
        self.pending = PendingConsent(clock)
        self._fault = fault
        self._evidence = self.path.parent / "evidence"
        self._staging = self.path.with_name(f".{self.path.name}.capture-staging")

    def _phase(self, phase):
        if self._fault is not None:
            self._fault(phase)

    def _authorize(self, request):
        try:
            receipt = json.loads(_read_file(self.receipt_path).decode("utf-8"))
            identity = receipt["personal_identity"]
            installed = Identity(identity["employee_owner_ref"], identity["tenant_id"])
            _identity(installed)
        except (OSError, CaptureError, KeyError, TypeError, ValueError) as exc:
            raise CaptureError("INBOX_OWNER_IDENTITY_REQUIRED") from exc
        if installed != request.identity:
            raise CaptureError("INBOX_CAPTURE_IDENTITY_CONFLICT")

    @contextmanager
    def _connect(self, *, protected=None):
        if sqlite3.sqlite_version_info < (3, 51, 3):
            raise CaptureError("INBOX_SQLITE_VERSION_UNSAFE", sqlite3.sqlite_version)
        if not self.path.is_file():
            raise CaptureError("INBOX_CAPTURE_STORE_UNAVAILABLE")
        if protected is None:
            from omos_flat_handover import is_python_path
            protected = is_python_path(self.path)
        uri = f"{self.path.as_uri()}?mode=rw"
        if protected:
            load_writer_vfs()
            uri += f"&vfs={WRITER_VFS}"
        db = sqlite3.connect(uri, uri=True, timeout=5, isolation_level=None)
        with closing(db):
            # 受保護模式以同一寫入租約序列化，避免使用原始路徑的 shared-memory sidecar。
            if protected and db.execute("PRAGMA locking_mode=EXCLUSIVE").fetchone() != ("exclusive",):
                raise CaptureError("HANDOVER_EXCLUSIVE_LOCK_FAILED", str(self.path))
            version = db.execute("SELECT sqlite_version()").fetchone()[0]
            if tuple(map(int, version.split("."))) < (3, 51, 3):
                raise CaptureError("INBOX_SQLITE_VERSION_UNSAFE", version)
            try:
                validate_schema(db)
            except SnapshotError as exc:
                raise CaptureError("UNSUPPORTED_SCHEMA", str(exc)) from exc
            if db.execute("PRAGMA journal_mode").fetchone()[0] != "wal":
                raise CaptureError("INBOX_CAPTURE_STORE_NOT_WAL")
            db.execute("PRAGMA foreign_keys=ON")
            db.execute("PRAGMA synchronous=FULL")
            db.row_factory = sqlite3.Row
            yield db

    @contextmanager
    def _leased(self):
        try:
            with WriterLease(self.path):
                from omos_handover import require_handover_path
                yield require_handover_path(self.path, receipt=self.receipt_path)
        except sqlite3.Error as exc:
            if getattr(exc, "sqlite_errorcode", 0) & 255 == sqlite3.SQLITE_BUSY:
                raise CaptureError("INBOX_CAPTURE_BUSY") from exc
            raise CaptureError("INBOX_CAPTURE_STORE_UNAVAILABLE", str(exc)) from exc
        except (OSError, ValueError) as exc:
            raise CaptureError("INBOX_CAPTURE_STORE_UNAVAILABLE", str(exc)) from exc

    def has_confirmed_host_capture(self, identity, hosts):
        """從既有提交查核這座庫是否已經有綁定的聊天保存。"""
        with self._leased(), self._connect() as db:
            if not _exists(self._evidence):
                return False
            try:
                _directory(self._evidence)
            except (CaptureError, OSError):
                return False
            rows = db.execute(
                "SELECT candidate.idempotency_key FROM operation_journal AS entry "
                "JOIN memory_rows AS candidate ON candidate.row_id = "
                "CASE WHEN json_valid(entry.payload_json) THEN json_extract(entry.payload_json, '$.row_id') END "
                "WHERE entry.kind = 'STORE_WRITE' AND entry.surface = ? "
                "AND candidate.kind = 'PersonalMemoryCandidate' AND candidate.created_at = entry.occurred_at "
                "AND candidate.idempotency_key GLOB 'inbox-candidate-*' ORDER BY entry.op_seq DESC",
                (MCP,),
            )
            for (key,) in rows:
                digest = key.removeprefix("inbox-candidate-")
                if not DIGEST.fullmatch(digest):
                    continue
                try:
                    directory = self._evidence / digest
                    raw, envelope = _snapshot(directory, digest)
                    if (envelope["origin"]["kind"] != "MCP_TEXT"
                            or (envelope["employee_owner_ref"], envelope["tenant_id"])
                            != (identity.owner_ref, identity.tenant_id)):
                        continue
                    _check_confirmation_proof(directory, envelope)
                    binding = _verified_capture_binding(db, raw, envelope)
                except (CaptureError, OSError, KeyError, TypeError, ValueError):
                    continue
                if binding is not None and binding["executor_ref"] in hosts:
                    return True
        return False

    def save(self, grant, *, handover_gate=UNBOUND_HANDOVER):
        with self._leased() as current_gate, self.pending._lock:
            if (current_gate is not None or handover_gate is not UNBOUND_HANDOVER) and handover_gate != current_gate:
                raise CaptureError("CAPTURE_CONFIRMATION_HANDOVER_CHANGED")
            request = self.pending._require(grant)
            self._authorize(request)
            if request.result is None or _exists(self._staging):
                with self._connect() as db:
                    self._recover(db)
                    if request.result is None:
                        self._save(db, grant)
                        self._phase("before_reply")
            return dict(request.result)

    def save_jira_operation(self, source):
        """沿用同一租約、交易與 staging，只增一筆來源見證，不產生候選。"""
        from omos_store_read import _receipt_identity
        from omos_work import verified_sources

        _source(source, CLI, None)
        if source.origin["kind"] != "JIRA_OPERATION_RESULT":
            raise CaptureError("INBOX_CAPTURE_PROVENANCE_INCOMPLETE")
        identity = _receipt_identity(self)
        with self._leased(), self._connect() as db:
            self._recover(db)
            parent = next((env for env, _ in verified_sources(self, db)
                           if env["evidence_ref"] == source.origin["source_evidence_ref"]), None)
            if (parent is None or parent["employee_owner_ref"] != identity.owner_ref
                    or parent["tenant_id"] != identity.tenant_id):
                raise CaptureError("INBOX_EVIDENCE_OWNER_CONFLICT")
            if parent["origin"].get("kind") == "JIRA_OPERATION_RESULT":
                raise CaptureError("INBOX_CAPTURE_PROVENANCE_INCOMPLETE")
            return self._save_external(db, source, identity)

    def save_jira_source(self, source, permission_ref, memory_kind=None, *, surface=CLI, binding=None):
        from omos_jira import require_authorization
        from omos_store_read import _receipt_identity

        _source(source, surface, binding)
        if source.origin["kind"] != "JIRA_CLOUD":
            raise CaptureError("INBOX_CAPTURE_PROVENANCE_INCOMPLETE")
        identity = _receipt_identity(self)
        with self._leased(), self._connect() as db:
            self._recover(db)
            receipt = require_authorization(db, permission_ref, source.origin["cloud_id"], identity,
                                            surface=surface, binding=binding)
            if (source.origin["permission_decision_ref"] != permission_ref
                    or receipt["issue_locator"] not in
                    (source.origin["issue_id"], source.origin["issue_key"])):
                raise CaptureError("JIRA_AUTHORIZATION_IDENTITY_MISMATCH")
            return self._save_external(db, source, identity, memory_kind,
                                       surface=surface, binding=binding)

    def _save_external(self, db, source, identity, memory_kind=None, *, surface=CLI, binding=None):
        from omos_work import _legacy_facts, legacy_capture_matches

        digest = _sha(source.raw)
        final = self._evidence / digest
        found = _found_rows(db, digest)
        entries = _journal_entries(db, digest)
        snapshot_replayed = _exists(final)
        if snapshot_replayed:
            raw, envelope = _snapshot(final, digest)
            expected_envelope = _envelope(source, identity, surface, digest, envelope["captured_at"], None)
            if raw != source.raw or envelope != expected_envelope:
                raise CaptureError("INBOX_EVIDENCE_SOURCE_CONFLICT", digest)
            if not legacy_capture_matches(db, envelope, raw, digest):
                raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
        else:
            if any(found) or entries:
                raise CaptureError("INBOX_EVIDENCE_CONFLICT", digest)
            envelope = _envelope(source, identity, surface, digest,
                                 datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), None)
        if memory_kind is not None:
            memory_kind = _memory_kind(memory_kind)
            expected = _capture_rows(envelope, source.raw, memory_kind)
            for existing, row in zip(found, expected):
                if existing is not None:
                    _check_row(existing, row)
            if found[1] is not None and found[0] is None:
                raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
        else:
            expected = None
            if any(found) or entries:
                raise CaptureError("INBOX_EVIDENCE_SOURCE_CONFLICT", digest)
        replayed = snapshot_replayed and (expected is None or all(found))
        if not replayed:
            staged = None
            self._begin(db)
            try:
                if not snapshot_replayed:
                    staged = self._stage(envelope, source.raw, None, confirmation=False)
                    self._phase("after_jira_stage")
                    facts = _legacy_facts(envelope, source.raw, digest)
                    db.execute(
                        "INSERT INTO operation_journal "
                        "(surface, kind, path_json, binding_json, payload_json, occurred_at) "
                        "VALUES (?, 'EVIDENCE_SNAPSHOT_CAPTURED', ?, ?, ?, ?)",
                        (surface, _json(WRITE_PATH),
                         None if binding is None else _json(binding),
                         _json(facts, sorted_keys=True), _stamp()),
                    )
                if expected is not None:
                    stamp = _stamp()
                    for existing, row in zip(found, expected):
                        self._insert(db, existing, row, surface, binding, stamp)
                db.execute("COMMIT")
            finally:
                if db.in_transaction:
                    db.execute("ROLLBACK")
                    if staged is not None:
                        self._discard(staged)
                        self._remove_empty_staging()
            self._phase("after_jira_commit")
            if staged is not None:
                self._recover(db)
        result = {"evidence_ref": envelope["evidence_ref"], "content_sha256": digest,
                  "snapshot_replayed": snapshot_replayed,
                  "status": "CANDIDATE_PROPOSED" if expected is not None else "NEEDS_CANDIDATE_INPUT"}
        if expected is not None:
            result["candidate_ref"] = expected[1]["row_id"]
        return result

    def recover(self):
        """交回 Ruby 之前，持同一把鎖恢復已提交的快照。"""
        with self._leased(), self._connect() as db:
            return self._recover(db)

    def _stage(self, envelope, raw, previous, *, confirmation=True):
        if not _exists(self._staging):
            self._staging.mkdir(mode=0o700)
            _sync_dir(self.path.parent)
        _directory(self._staging)
        state = self._staging.stat()
        if state.st_dev != self.path.parent.stat().st_dev or state.st_mode & 0o077:
            raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", str(self._staging))
        staged = self._staging / envelope["content_sha256"]
        staged.mkdir(mode=0o700)
        _write_private(staged / "raw.bin", raw)
        # Ruby 在最小 locale 下仍可用 File.read 解析 envelope。
        data = json.dumps(envelope, indent=2, allow_nan=False) + "\n"
        _write_private(staged / "envelope.json", data.encode("utf-8"))
        if confirmation:
            _write_private(staged / CONFIRMATION_PROOF, _confirmation_proof(envelope))
        if previous is not None:
            # 私有暫存保留交易前看到的快照，避免把 Ruby 後發的快照當成舊資料。
            _write_private(staged / "previous-envelope.json", _json(previous).encode("utf-8"))
        _sync_dir(staged)
        _sync_dir(self._staging)
        return staged

    def _discard(self, staged):
        # 先移除恢復入口，程序中止後可安全繼續清理剩餘檔案。
        discarded = staged.with_name(f"discard-{staged.name}")
        staged.rename(discarded)
        _sync_dir(self._staging)
        shutil.rmtree(discarded)

    def _publish(self, staged, raw, envelope, previous):
        digest = staged.name
        self._evidence.mkdir(mode=0o700, exist_ok=True)
        _directory(self._evidence)
        final = self._evidence / digest
        if not _exists(final):
            if previous is not None:
                raise CaptureError("INBOX_EVIDENCE_CONFLICT", digest)
            try:
                staged.rename(final)
            except OSError as exc:
                if exc.errno not in (errno.EEXIST, errno.ENOTEMPTY):
                    raise
            else:
                _sync_dir(self._evidence)
                _sync_dir(self.path.parent)
                _sync_dir(self._staging)
                return

        current_raw, current = _snapshot(final, digest)
        if current_raw != raw:
            raise CaptureError("INBOX_EVIDENCE_CONFLICT", digest)
        if current != envelope:
            ruby_envelope = previous
            if ruby_envelope is None:
                ruby_envelope = {**_without_audit(envelope), "captured_at": current["captured_at"]}
            if current != ruby_envelope:
                raise CaptureError("INBOX_EVIDENCE_CONFLICT", digest)
        if "confirmation_contract" in envelope["admission"]:
            final_proof = final / CONFIRMATION_PROOF
            if not _exists(final_proof):
                os.link(staged / CONFIRMATION_PROOF, final_proof)
                _sync_dir(final)
            _check_confirmation_proof(final, envelope)
        if current != envelope:
            # Ruby 快照已有相同原文；原子替換 envelope，保留 staging 直到同步完成。
            temporary = staged / ".envelope.publish"
            temporary.unlink(missing_ok=True)
            os.link(staged / "envelope.json", temporary)
            temporary.replace(final / "envelope.json")
        _sync_dir(final)
        _sync_dir(self._evidence)
        _sync_dir(self.path.parent)
        self._discard(staged)

    def _remove_empty_staging(self):
        if not any(self._staging.iterdir()):
            self._staging.rmdir()
            _sync_dir(self.path.parent)

    def _recover(self, db):
        if not _exists(self._staging):
            return 0
        _directory(self._staging)
        published = 0
        for staged in sorted(self._staging.iterdir()):
            _directory(staged)
            if staged.name.startswith("discard-") and DIGEST.fullmatch(staged.name[8:]):
                shutil.rmtree(staged)
                continue
            digest = staged.name
            if not DIGEST.fullmatch(digest):
                raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
            found = _found_rows(db, digest)
            entries = _journal_entries(db, digest)
            if found[1] is None:
                captures = db.execute(
                    "SELECT surface, path_json, binding_json, payload_json FROM operation_journal "
                    "WHERE kind = 'EVIDENCE_SNAPSHOT_CAPTURED' "
                    "AND json_extract(payload_json, '$.content_sha256') = ?", (digest,),
                ).fetchall()
                if captures:
                    from omos_work import _legacy_facts

                    if found[0] is not None or entries:
                        raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
                    raw, envelope = _snapshot(staged, digest)
                    if envelope["origin"].get("kind") not in ("JIRA_OPERATION_RESULT", "JIRA_CLOUD"):
                        raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
                    facts = _legacy_facts(envelope, raw, digest)
                    if any(row["surface"] != envelope["origin"]["capture_surface"]
                           or json.loads(row["path_json"]) != WRITE_PATH
                           or json.loads(row["payload_json"]) != facts for row in captures):
                        raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
                    for row in captures:
                        _binding(row["surface"], json.loads(row["binding_json"])
                                 if row["binding_json"] else None)
                    self._publish(staged, raw, envelope, None)
                    published += 1
                    continue
                # Ruby 可能已有只寫一半的匯入。僅在原快照仍可讀、且無本次
                # Candidate 提交跡象時清理未提交的暫存。
                if any(entry["payload_row_id"] != _ref(digest, "support-link")
                       for entry in entries):
                    raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
                if found[0] is not None or entries:
                    final = self._evidence / digest
                    if not _exists(final) or found[0] is None:
                        raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
                    raw, envelope = _snapshot(final, digest)
                    link = _capture_rows(envelope, raw, "")[0]
                    _check_row(found[0], link)
                    for entry in entries:
                        _journal_binding(entry, link)
                self._discard(staged)
                continue
            if found[0] is None:
                raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
            raw, envelope = _snapshot(staged, digest)
            if envelope["origin"].get("kind") == "JIRA_CLOUD":
                from omos_work import legacy_capture_matches

                if not legacy_capture_matches(db, envelope, raw, digest):
                    raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
                captures = db.execute(
                    "SELECT surface, binding_json FROM operation_journal "
                    "WHERE kind = 'EVIDENCE_SNAPSHOT_CAPTURED' AND "
                    "json_extract(payload_json, '$.content_sha256') = ?", (digest,),
                ).fetchall()
                memory_kind = _memory_kind(json.loads(found[1]["resource_json"]).get("memory_kind"))
                expected = _capture_rows(envelope, raw, memory_kind)
                for existing, row in zip(found, expected):
                    _check_row(existing, row)
                if (len(entries) != 2 or entries[0]["op_seq"] + 1 != entries[1]["op_seq"]
                        or entries[0]["occurred_at"] != entries[1]["occurred_at"]
                        or entries[0]["occurred_at"] != found[0]["created_at"]
                        or entries[1]["occurred_at"] != found[1]["created_at"]):
                    raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
                for entry, row in zip(entries, expected):
                    if entry["surface"] != envelope["origin"]["capture_surface"]:
                        raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
                    _journal_binding(entry, row)
                if entries[0]["binding_json"] != entries[1]["binding_json"]:
                    raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
                if len(captures) != 1 or captures[0]["binding_json"] != entries[0]["binding_json"]:
                    raise CaptureError("INBOX_CAPTURE_JOURNAL_CONFLICT", digest)
                self._publish(staged, raw, envelope, None)
                published += 1
                continue
            if ("confirmation" not in envelope["admission"]
                    or envelope["source_anchor_profile"] != CAPTURE_PROFILE):
                raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
            if "confirmation_contract" in envelope["admission"]:
                _check_confirmation_proof(staged, envelope)
            memory_kind = _memory_kind(json.loads(found[1]["resource_json"]).get("memory_kind"))
            expected = _capture_rows(envelope, raw, memory_kind)
            for existing, row in zip(found, expected):
                _check_row(existing, row)
            previous = None
            previous_path = staged / "previous-envelope.json"
            if _exists(previous_path):
                previous = _snapshot_envelope(_read_file(previous_path), raw, digest)
                if previous != _without_audit(envelope):
                    raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
            _verify_commit(entries, found, expected, envelope, new_snapshot=previous is None)
            self._publish(staged, raw, envelope, previous)
            published += 1
        self._remove_empty_staging()
        return published

    def _begin(self, db):
        # 與 Ruby 相同，BEGIN IMMEDIATE 遇 SQLite busy 最多重試五次。
        for attempt in range(6):
            try:
                db.execute("BEGIN IMMEDIATE")
                return
            except sqlite3.OperationalError as exc:
                if attempt == 5 or getattr(exc, "sqlite_errorcode", 0) & 255 != sqlite3.SQLITE_BUSY:
                    raise

    def _save(self, db, grant):
        request = self.pending._require(grant)
        raw = request.source.raw
        digest = _sha(raw)
        final = self._evidence / digest
        if _exists(self._evidence):
            _directory(self._evidence)
            if self._evidence.stat().st_dev != self.path.parent.stat().st_dev:
                raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
        snapshot_replayed = _exists(final)
        staged = None
        self._begin(db)
        try:
            self._phase("after_begin")
            found = _found_rows(db, digest)
            if snapshot_replayed:
                stored_raw, envelope = _snapshot(final, digest)
                if stored_raw != raw:
                    raise CaptureError("INBOX_EVIDENCE_CONFLICT", digest)
                if ("confirmation_contract" in envelope["admission"]
                        or _exists(final / CONFIRMATION_PROOF)):
                    _check_confirmation_proof(final, envelope)
                if (found[1] is not None and CONFIRMED_WRITE_STAMP.fullmatch(found[1]["created_at"])
                        and "confirmation_contract" not in envelope["admission"]):
                    raise CaptureError("INBOX_CAPTURE_CONFIRMATION_PROOF_CONFLICT", digest)
                _match_source(envelope, request.source, request.identity)
            else:
                if any(found) or _journal_entries(db, digest):
                    raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
                envelope = _envelope(
                    request.source, request.identity, request.surface, digest, _stamp(), _audit(request),
                )
            expected = _capture_rows(envelope, raw, request.memory_kind)
            for existing, row in zip(found, expected):
                if existing is not None:
                    _check_row(existing, row)
            replayed = all(row is not None for row in found)
            if found[1] is not None and not replayed:
                raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
            if not replayed:
                previous = None
                if snapshot_replayed:
                    if "confirmation" in envelope["admission"]:
                        raise CaptureError("INBOX_CAPTURE_STAGING_CONFLICT", digest)
                    previous = envelope
                    envelope = {**envelope, "admission": {
                        **envelope["admission"],
                        "confirmation_contract": CONFIRMATION_CONTRACT,
                        "confirmation": _audit(request),
                    }}
                self.pending._require(grant)
                staged = self._stage(envelope, raw, previous)
                self._phase("after_stage")
                stamp = _confirmed_write_stamp()
                for existing, row in zip(found, expected):
                    self._insert(db, existing, row, request.surface, request.binding, stamp)
            self._phase("before_commit")
            self.pending._require(grant)
            db.execute("COMMIT")
        finally:
            if db.in_transaction:
                db.execute("ROLLBACK")
                if staged is not None:
                    self._discard(staged)
                    self._remove_empty_staging()
        request.result = {
            "status": "CANDIDATE_PROPOSED",
            "candidate_id": expected[1]["row_id"],
            "link_id": expected[0]["row_id"],
            "evidence_ref": envelope["evidence_ref"],
            "content_sha256": digest,
            "snapshot_replayed": snapshot_replayed,
            "replayed": replayed,
        }
        self._phase("after_commit")
        if staged is not None:
            self._recover(db)
            self._phase("after_publish")

    def _insert(self, db, existing, row, surface, binding, stamp):
        if existing is None:
            db.execute(
                "INSERT INTO memory_rows (row_id, kind, idempotency_key, supersedes_ref, "
                "canonical, resource_json, created_at) VALUES (?, ?, ?, NULL, ?, ?, ?)",
                (row["row_id"], row["kind"], row["idempotency_key"],
                 _json(row, sorted_keys=True), _json(row["resource"]), stamp),
            )
        db.execute(
            "INSERT INTO operation_journal "
            "(surface, kind, path_json, binding_json, payload_json, occurred_at) "
            "VALUES (?, 'STORE_WRITE', ?, ?, ?, ?)",
            (surface, _json(WRITE_PATH),
             None if binding is None else _json(binding), _json(row), stamp),
        )
