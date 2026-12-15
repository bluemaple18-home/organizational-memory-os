"""核對固定 Owner 公司用途紀錄；外部 Reader 授權須另由 Host 證明。"""

from __future__ import annotations

import hashlib
import json
import os
import re
import stat
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Mapping

from jira_queue import CLOUD_ID, FIXED_KEYS, SITE


class Rejected(Exception):
    """公司用途核准或固定範圍不符。"""


ROOT = Path(__file__).resolve().parents[3]
RECORD_DIR = ROOT / ".work/JIRA-KNOWLEDGE-20261005"
RECORD_PATH = RECORD_DIR / "HOST-AUTHORIZATION-ATTESTATION-20261113.md"
RECORD_SHA256 = "62fb9890ab57af60964d4db2f38cc481a89e057d2c641e6c54434a88115dcd07"
EVIDENCE_REF = f"owner-chat-approval:sha256:{RECORD_SHA256}"
STARTS_AT = datetime.fromisoformat("2026-11-13T00:00:00+08:00")
EXPIRES_AT = datetime.fromisoformat("2027-11-13T00:00:00+08:00")
BATCH_SOURCE_DIGEST = "8dd1f456a8e9f890dc16b54152f06051a471729f8ed4afe2364b5b1b8a0379e4"
BATCH_STARTS_AT = datetime.fromisoformat("2026-11-17T00:00:00+08:00")
GEMINI_BATCH_STARTS_AT = datetime.fromisoformat("2026-11-18T00:00:00+08:00")
USAGE = "CJIRA04_KNOWLEDGE_CANDIDATE_ANALYSIS"
OAUTH_READ_SCOPE = "read:jira-work"
OPENAI_MODEL = "gpt-5-mini"
GEMINI_MODEL = "gemini-3.5-flash-lite"
PROMPT_VERSION = "v2_verbatim_strict"
PROMPT_SHA256 = "4fad57a674c51018483e7138503269c5f7602a4b73a1b9d5d0d9d8d6febb5ba7"

_RECORDS = {
    "openai": ("OWNER-CJIRA-04-OPENAI-BATCH-AUTHORIZATION-20261117.md", "d144dead36bf76034b526b45e03240edfb26f7ff592c846fdcb88d0b73a940b1", "owner-chat-batch-approval"),
    "gemini": ("OWNER-CJIRA-04-GEMINI-BATCH-AUTHORIZATION-20261118.md", "2d2ecddb0eb8b82ba5dbe12a44479cdb188f098926700e81cc394bd223e96b1f", "owner-chat-gemini-batch-approval"),
    "diagnostic": ("OWNER-CJIRA-04-GEMINI-DIAGNOSTIC-AUTHORIZATION-20261118.md", "c64b8297fd952221ca22c5371404eeb5a0b925247f18f7293b1ea01838446c6a", "owner-chat-gemini-diagnostic-approval"),
    "prompt": ("OWNER-CJIRA-04-GEMINI-PROMPT-AUTHORIZATION-20261118.md", "704db03f03d8572e0bee1c91106b5c4ac5fc74d41f42921e3113d06629fd8006", "owner-chat-gemini-prompt-alpha-1"),
    "alpha2": ("OWNER-CJIRA-04-GEMINI-PROMPT-ALPHA2-AUTHORIZATION-20261118.md", "0396a03683aaa204e0a6179102f0e65d624a621d6b52863d42178c5cfc7494c3", "owner-chat-gemini-prompt-alpha-2"),
    "continuation": ("OWNER-CJIRA-04-GEMINI-PROMPT-CONTINUATION-AUTHORIZATION-20261118.md", "a19ed9e09c01f2e23f341a48ac2616af2be077241408e0c94001ed067ea7617a", "owner-chat-gemini-prompt-continuation-once"),
}
_ARTIFACTS = ROOT / ".work/artifacts/company-knowledge"
FIRST_GEMINI_RECEIPT = _ARTIFACTS / "gemini-measurement-20261118/batch/ai-real.json"
FIRST_GEMINI_SHA256 = "ef99682e815a3b1d43ab2dc3307ed321122436dee755de2b389038fbc2cfcf00"
DIAGNOSTIC_RECEIPT = _ARTIFACTS / "gemini-diagnostic-20261118/batch/ai-real.json"
DIAGNOSTIC_SHA256 = "c9c62e10f784347d3ef7a85a0fcbc0fc92f05b37d40b5ea702f7531f7cbfaf27"
PROMPT_SOURCE = _ARTIFACTS / "gemini-measurement-20261118/cjira-live-review.json"
PROMPT_SOURCE_SHA256 = "eb614f6eacab81c72b091279eff4f617afc9fdcd07fa4f6dc459beb347c5ff0e"
ALPHA1_RECEIPT = _ARTIFACTS / "gemini-prompt-hardening-20261118/round-3-alpha/ai-real.json"
R3_RECEIPT = _ARTIFACTS / "gemini-prompt-hardening-20261118/round-3-alpha-continuation/ai-real.json"
R3_SHA256 = "16b790628157e382744fff910a4ae76fe076f3af301004fea3bf4171ff620913"
CONTINUATION_PRIOR_SHA256 = "5cb8fe50c12416e892a5df45984d1d7bd4a8c9768ecfd7f993e2c8cc27e3d9da"
CONTINUATION_PREFIX_SHA256 = "41ed90fe79c4d1f96e2c0d172c8f438ea41ab730ef7c14971b5e94bb0c677bd6"
CONTINUATION_TOPIC_IDS = ("topic-16f7a1b27ad1", "topic-bf4002e4c5d9", "topic-df856b1a16d7", "topic-599ddeb9ea6e", "topic-3557d4bf8c7a")
_HEX64 = re.compile(r"[0-9a-f]{64}\Z")
_RESPONSE_ID = re.compile(r"[a-zA-Z0-9_-]{1,256}\Z")
_MODEL_VERSION = re.compile(r"gemini-3\.5-flash-lite(?:-\d{4}-\d{2}-\d{2})?\Z")


def _sha(path: Path, expected: str, failure: str, *, private: bool = False) -> bytes:
    """只讀實體檔；私有收據另核對擁有者與 0600。"""
    try:
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode):
            raise Rejected(failure)
        if private and (path.resolve() != path or info.st_uid != os.geteuid() or stat.S_IMODE(info.st_mode) != 0o600):
            raise Rejected(failure)
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != expected:
            raise Rejected(failure)
        return data
    except OSError as error:
        raise Rejected(failure) from error


def _record(kind: str, failure: str) -> str:
    name, digest, prefix = _RECORDS[kind]
    _sha(RECORD_DIR / name, digest, failure)
    return f"{prefix}:sha256:{digest}"


def _fixed(keys: Any) -> bool:
    return isinstance(keys, (list, tuple)) and all(isinstance(key, str) for key in keys) and sorted(keys) == sorted(FIXED_KEYS)


def _topics(receipt: Mapping[str, Any]) -> list[dict[str, Any]]:
    topics = receipt["topics"]
    if not isinstance(topics, list) or len(topics) != 10 or not all(isinstance(row, dict) for row in topics):
        raise ValueError
    if len({row["topic_id"] for row in topics}) != 10 or sorted({key for row in topics for key in row["issue_keys"]}) != sorted(FIXED_KEYS):
        raise ValueError
    return topics


def _receipt(data: bytes) -> dict[str, Any]:
    result = json.loads(data)
    if not isinstance(result, dict):
        raise ValueError
    return result


def _private_receipt(path: Path, failure: str) -> bytes:
    try:
        info = path.lstat()
        if (not stat.S_ISREG(info.st_mode) or path.resolve() != path
                or info.st_uid != os.geteuid() or stat.S_IMODE(info.st_mode) != 0o600):
            raise Rejected(failure)
        return path.read_bytes()
    except OSError as error:
        raise Rejected(failure) from error


def _response(row: Mapping[str, Any], *, version: bool = False) -> bool:
    response_id = row.get("response_id")
    model = row.get("response_model")
    usage = row.get("model_usage")
    return (isinstance(response_id, str) and _RESPONSE_ID.fullmatch(response_id) is not None
            and (not version or isinstance(model, str) and _MODEL_VERSION.fullmatch(model) is not None)
            and isinstance(usage, dict) and type(usage.get("calls")) is int and usage["calls"] == 1)


class JiraCompanyUse:
    """只核對固定核准檔及已核准的本機量測範圍。"""

    def __init__(self, record_path: Path = RECORD_PATH, clock: Callable[[], datetime] | None = None,
                 environment: Mapping[str, str] | None = None) -> None:
        self.record_path = Path(record_path)
        self.clock = clock or (lambda: datetime.now(timezone.utc))
        self.environment = os.environ if environment is None else environment

    def verify_record(self) -> datetime:
        try:
            now = self.clock()
            if not isinstance(now, datetime) or now.tzinfo is None or not STARTS_AT <= now < EXPIRES_AT:
                raise Rejected("公司用途核准不在有效期間")
            _sha(self.record_path, RECORD_SHA256, "公司用途核准紀錄 SHA 不符")
            return now
        except (TypeError, ValueError, OSError) as error:
            raise Rejected("無法讀取公司用途核准紀錄") from error

    def verify_openai_scope(self, *, keys: Any, model: str, source_batch_digest: str | None = None) -> str:
        now = self.verify_record()
        if keys == ["SSP-344"] and model == OPENAI_MODEL:
            return EVIDENCE_REF
        if not (_fixed(keys) and model == OPENAI_MODEL and now >= BATCH_STARTS_AT
                and source_batch_digest == BATCH_SOURCE_DIGEST):
            raise Rejected("缺 12 票 OpenAI 批次核准，或模型、票號與核准來源不符")
        return _record("openai", "12 票單次批次補充核准紀錄 SHA 不符")

    def verify_gemini_scope(self, *, keys: Any, model: str, source_batch_digest: str | None = None) -> str:
        now = self.verify_record()
        round_id = self.environment.get("CJIRA_GEMINI_DIAGNOSTIC_ROUND")
        prompt = self.environment.get("CJIRA_GEMINI_PROMPT_ROUND")
        continuation = self.environment.get("CJIRA_GEMINI_PROMPT_CONTINUATION")
        if continuation is not None and not (continuation == "20261118-once" and prompt == "20261118-alpha-1" and round_id is None):
            raise Rejected("Gemini 單次續跑須限定原 alpha1，且與其他輪次互斥")
        if prompt is not None and not (prompt in ("20261118-alpha-1", "20261118-alpha-2") and round_id is None):
            raise Rejected("Gemini prompt 輪次不符或與診斷輪互斥")
        if round_id is not None and round_id != "20261118":
            raise Rejected("Gemini 診斷輪次不符")
        if not (_fixed(keys) and model == GEMINI_MODEL and now >= GEMINI_BATCH_STARTS_AT
                and source_batch_digest == BATCH_SOURCE_DIGEST):
            raise Rejected("缺 12 票 Gemini 批次核准，或模型、票號與核准來源不符")
        if prompt is not None:
            kind = "alpha2" if prompt == "20261118-alpha-2" else "prompt"
            ref = _record(kind, "Gemini prompt 核准或來源報告 SHA 不符")
            _sha(PROMPT_SOURCE, PROMPT_SOURCE_SHA256, "Gemini prompt 核准或來源報告 SHA 不符")
            if continuation is not None:
                self.verify_prompt_continuation()
                return _record("continuation", "Gemini 單次續跑核准 SHA 不符")
            if kind == "alpha2":
                self.verify_prompt_alpha2()
            return ref
        if round_id == "20261118":
            ref = _record("diagnostic", "Gemini 診斷核准紀錄 SHA 不符")
            _sha(FIRST_GEMINI_RECEIPT, FIRST_GEMINI_SHA256, "Gemini 診斷首輪收據 SHA 不符")
            return ref
        return _record("gemini", "12 票 Gemini 批次核准紀錄 SHA 不符")

    def verify_prompt_continuation(self) -> dict[str, Any]:
        _record("continuation", "Gemini 單次續跑核准 SHA 不符")
        try:
            data = _sha(ALPHA1_RECEIPT, CONTINUATION_PRIOR_SHA256, "Gemini 原 partial SHA 不符", private=True)
            receipt = _receipt(data)
            topics = _topics(receipt)
            prefix = json.dumps(topics[:5], ensure_ascii=False, separators=(",", ":")).encode()
            expected = ("gemini", GEMINI_MODEL, 12, BATCH_SOURCE_DIGEST, PROMPT_VERSION, PROMPT_SHA256,
                        "20261118-alpha-1", _RECORDS["prompt"][2] + ":sha256:" + _RECORDS["prompt"][1],
                        10, 5, 6, False, "JIRA_GEMINI_BATCH_INCOMPLETE", None)
            fields = ("provider", "model", "source_count", "source_batch_digest", "prompt_version", "prompt_sha256",
                      "experiment_round", "gemini_batch_approval_ref", "topic_count", "api_calls", "attempted_calls",
                      "published", "status", "cost_usd")
            if (tuple(receipt.get(key) for key in fields) != expected or "blocked_reason" in receipt
                    or hashlib.sha256(prefix).hexdigest() != CONTINUATION_PREFIX_SHA256
                    or tuple(row["topic_id"] for row in topics[5:]) != CONTINUATION_TOPIC_IDS
                    or not all(_response(row, version=True) for row in topics[:5])
                    or tuple(topics[5].get(key) for key in ("status", "quote_verification", "failure_reason")) != ("UNMETERED", "UNAVAILABLE", "GEMINI_HTTP_503")
                    or not all(row.get("status") == "PENDING" for row in topics[6:])
                    or any(any(key in row for key in ("response_id", "model_usage", "raw_usage", "response_sha256")) for row in topics[5:])):
                raise ValueError
            return receipt
        except (ValueError, TypeError, KeyError, AttributeError, Rejected) as error:
            raise Rejected("無法核對 Gemini 單次續跑核准或原 partial") from error

    def verify_prompt_alpha1(self) -> None:
        try:
            data = _private_receipt(ALPHA1_RECEIPT, "Gemini alpha1 收據須為私有實體檔案")
            receipt = _receipt(data)
            topics = _topics(receipt)
            expected = ("gemini", GEMINI_MODEL, 12, BATCH_SOURCE_DIGEST, PROMPT_VERSION, PROMPT_SHA256,
                        "20261118-alpha-1", _RECORDS["prompt"][2] + ":sha256:" + _RECORDS["prompt"][1],
                        10, 10, 10, False, "JIRA_GEMINI_BATCH_INCOMPLETE")
            fields = ("provider", "model", "source_count", "source_batch_digest", "prompt_version", "prompt_sha256",
                      "experiment_round", "gemini_batch_approval_ref", "topic_count", "api_calls", "attempted_calls", "published", "status")
            if (tuple(receipt.get(key) for key in fields) != expected or "blocked_reason" in receipt
                    or not all((row.get("status"), row.get("quote_verification")) in (("MEASURED", "MATCHED"), ("MEASURED", "NO_CLAIMS"), ("QUOTE_REJECTED", "REJECTED"))
                               and _response(row, version=True) and all(isinstance(row.get(key), str) and _HEX64.fullmatch(row[key]) for key in ("request_digest", "response_sha256")) for row in topics)):
                raise ValueError
            if sum(row["quote_verification"] == "MATCHED" for row in topics) not in (3, 4):
                raise Rejected("Gemini alpha1 通過數須為 3 或 4 才能確認")
        except (ValueError, TypeError, KeyError, AttributeError) as error:
            raise Rejected("無法核對 Gemini alpha1 持久收據") from error

    def verify_prompt_alpha2(self) -> dict[str, Any]:
        try:
            receipt = _receipt(_sha(R3_RECEIPT, R3_SHA256, "Gemini alpha2 的 R3 累計收據須為固定 SHA 的私有實體檔案", private=True))
            topics = _topics(receipt)
            expected = ("gemini", GEMINI_MODEL, 12, BATCH_SOURCE_DIGEST, PROMPT_VERSION, PROMPT_SHA256,
                        "20261118-alpha-1", _RECORDS["continuation"][2] + ":sha256:" + _RECORDS["continuation"][1],
                        10, 10, 11, "20261118-once", True, False)
            fields = ("provider", "model", "source_count", "source_batch_digest", "prompt_version", "prompt_sha256",
                      "experiment_round", "gemini_batch_approval_ref", "topic_count", "api_calls", "attempted_calls",
                      "continuation", "topics_complete", "published")
            attempts = receipt["attempt_history"]
            if (tuple(receipt.get(key) for key in fields) != expected or "blocked_reason" in receipt
                    or not all(_response(row) for row in topics) or not isinstance(attempts, list)
                    or not any(isinstance(attempt, dict) and isinstance(attempt.get("topic"), dict)
                               and attempt["topic"].get("failure_reason") == "GEMINI_HTTP_503" for attempt in attempts)):
                raise ValueError
            return receipt
        except (ValueError, TypeError, KeyError, AttributeError) as error:
            raise Rejected("無法核對 Gemini alpha2 的 R3 累計收據") from error

    def call(self, *, reader: Any, cloud_id: str, site: str, keys: Any, source_digest: str,
             identity: str, usage: str, nonce: str) -> dict[str, Any]:
        """只核對固定 Owner 公司用途；此回件須再經同一 AuthGate，不能單獨啟用。"""
        from jira_company_reader import CompanyJiraReader

        now = self.verify_record()
        if not (cloud_id == CLOUD_ID and site == SITE and _fixed(keys) and usage == USAGE
                and source_digest == BATCH_SOURCE_DIGEST
                and isinstance(identity, str) and _HEX64.fullmatch(identity)
                and isinstance(nonce, str) and bool(nonce)
                and type(reader) is CompanyJiraReader
                and reader.verified_oauth_cloud_id == cloud_id
                and reader.verified_oauth_site == site
                and reader.verified_oauth_scope == OAUTH_READ_SCOPE
                and reader.identity_fingerprint() == identity):
            raise Rejected("公司用途核准範圍不符")
        return {"decision": "ALLOW", "cloud_id": cloud_id, "site": site, "keys": list(keys),
                "source_digest": source_digest, "identity": identity, "usage": usage,
                "nonce": nonce, "evidence_ref": EVIDENCE_REF,
                "verified_at": now.astimezone(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
                "expires_at": EXPIRES_AT.astimezone(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
                "authority_attested": False, "downstream_eligible": False}
