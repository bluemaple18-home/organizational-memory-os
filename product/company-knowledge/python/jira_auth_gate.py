"""同一公司 Reader 的固定 12 票本機授權契約；正式啟用仍由 Host 驗證。"""

from __future__ import annotations

import hashlib
import json
import re
from datetime import datetime, timedelta, timezone
from typing import Any, Callable
from uuid import uuid4

from jira_company_reader import CompanyJiraReader
from jira_company_use import BATCH_SOURCE_DIGEST, USAGE
from jira_live_source import collect_attempt
from jira_queue import CLOUD_ID, FIXED_KEYS, JQL, SITE


_HEX64 = re.compile(r"[0-9a-f]{64}\Z")
_ACL_REF = re.compile(r"urn:omos:acl-snapshot:[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\Z", re.I)
_POLICY_REF = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9:._/-]{7,160}\Z")


class Rejected(Exception):
    """本行程來源、ACL 或公司用途證據不符。"""


def _time(value: Any) -> datetime:
    if not isinstance(value, str):
        raise ValueError("時間缺失")
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError("時間缺時區")
    return parsed.astimezone(timezone.utc)


def _fresh(value: Any, now: datetime) -> bool:
    try:
        at = _time(value)
        return at <= now + timedelta(seconds=5) and now - at <= timedelta(seconds=900)
    except (ValueError, TypeError):
        return False


def _same_version(left: Any, right: Any) -> bool:
    try:
        return _time(left) == _time(right)
    except (ValueError, TypeError):
        return False


def _blocked(reason: str) -> dict[str, Any]:
    return {"status": "BLOCKED", "reason": reason, "activation": "BLOCKED",
            "authority_attested": False, "downstream_eligible": False,
            "company_release": "NO_GO", "publishing": "DISABLED"}


def inspect_local(*, reader: CompanyJiraReader, cloud_id: str,
                  acl_checker: Any = None, company_use_checker: Any = None,
                  now: Callable[[], datetime] | None = None) -> dict[str, Any]:
    """只由本行程 Attempt 取來源；即使合成契約 PASS 也不核發外部資格。"""
    clock = now or (lambda: datetime.now(timezone.utc))
    try:
        if not callable(getattr(acl_checker, "call", None)) or not callable(getattr(company_use_checker, "call", None)):
            raise Rejected("MISSING_AUTHORITY_READER")
        if (type(reader) is not CompanyJiraReader or cloud_id != CLOUD_ID
                or reader.verified_oauth_scope != "read:jira-work"
                or reader.verified_oauth_cloud_id != CLOUD_ID or reader.verified_oauth_site != SITE):
            raise Rejected("UNTRUSTED_READER")
        identity = reader.identity_fingerprint()
        if not _HEX64.fullmatch(identity):
            raise Rejected("IDENTITY_MISSING")
        nonce = str(uuid4())
        try:
            company = company_use_checker.call(reader=reader, cloud_id=cloud_id, site=SITE,
                                               keys=list(FIXED_KEYS), source_digest=BATCH_SOURCE_DIGEST,
                                               identity=identity, usage=USAGE, nonce=nonce)
        except Exception as error:
            raise Rejected("COMPANY_USE_CHECKER_FAILED") from error
        stamp = clock().astimezone(timezone.utc)
        if (not isinstance(company, dict) or company.get("decision") != "ALLOW"
                or company.get("cloud_id") != cloud_id or company.get("site") != SITE
                or sorted(company.get("keys", [])) != sorted(FIXED_KEYS)
                or company.get("source_digest") != BATCH_SOURCE_DIGEST
                or company.get("identity") != identity or company.get("usage") != USAGE
                or company.get("nonce") != nonce
                or not isinstance(company.get("evidence_ref"), str)
                or not _POLICY_REF.fullmatch(company["evidence_ref"])
                or not _fresh(company.get("verified_at"), stamp)
                or _time(company.get("expires_at")) <= stamp):
            raise Rejected("COMPANY_USE_NOT_GRANTED")
        if not callable(getattr(acl_checker, "can_read", None)):
            raise Rejected("PRE_READ_ACL_MISSING")
        preflight = {}
        for key in FIXED_KEYS:
            try:
                preflight[key] = acl_checker.can_read(reader=reader, cloud_id=cloud_id,
                                                      key=key, identity=identity)
            except Exception as error:
                raise Rejected("PRE_READ_ACL_DENIED") from error
        attempt = collect_attempt(reader=reader, cloud_id=cloud_id)
        if not attempt.belongs_to(reader):
            raise Rejected("SOURCE_READER_CHANGED")
        collected = attempt.result
        source, review = collected["source"], collected["review"]
        batch, rows = source["batch"], source["items"]
        ids = attempt.issue_ids
        if (source["status"] != "READY_SOURCE_SLICE" or not isinstance(review, dict)
                or batch["cloud_id"] != CLOUD_ID or batch["jql"] != JQL
                or batch["scope_count"] != len(FIXED_KEYS) or batch["ready_count"] != len(FIXED_KEYS)
                or batch["source_list_complete"] is not True or batch["list_stop_reason"] is not None
                or batch["publishing"] != "DISABLED" or batch["model_usage"] != 0
                or sorted(row["issue_key"] for row in rows) != sorted(FIXED_KEYS)
                or any(row["status"] != "READY" or row["reason"] is not None
                       or not _HEX64.fullmatch(row["source_digest"]) for row in rows)
                or sorted(ids) != sorted(FIXED_KEYS)
                or any(not isinstance(value, str) or not value.isdecimal() for value in ids.values())
                or sorted(item["issue_key"] for item in review["results"]) != sorted(FIXED_KEYS)):
            raise Rejected("SOURCE_NOT_READY")
        source_digest = hashlib.sha256(json.dumps(sorted(rows, key=lambda row: row["issue_key"]),
                                                  ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()
        if source_digest != BATCH_SOURCE_DIGEST:
            raise Rejected("APPROVED_SOURCE_VERSION_CHANGED")
        if any(str(preflight[key].get("issue_id")) != ids[key]
               or not _same_version(preflight[key].get("updated"), row["source_updated_at"])
               for row in rows for key in (row["issue_key"],)):
            raise Rejected("PRE_READ_SOURCE_CHANGED")
        acl_refs = {}
        checked = []
        for row in rows:
            key = row["issue_key"]
            current = reader.precheck(key)
            if (current.get("issue_key") != key or str(current.get("issue_id")) != ids[key]
                    or not _same_version(current.get("updated"), row["source_updated_at"])):
                raise Rejected("ISSUE_READ_PROOF_INVALID")
            try:
                proof = acl_checker.call(reader=reader, cloud_id=cloud_id, site=SITE, key=key,
                                         issue_id=ids[key], source_version=row["source_updated_at"],
                                         source_digest=row["source_digest"], identity=identity, nonce=nonce)
            except Exception as error:
                raise Rejected("ACL_CHECKER_FAILED") from error
            stamp = clock().astimezone(timezone.utc)
            if (not isinstance(proof, dict) or proof.get("key") != key or str(proof.get("issue_id")) != ids[key]
                    or proof.get("cloud_id") != cloud_id or proof.get("site") != SITE
                    or not _same_version(proof.get("source_version"), row["source_updated_at"])
                    or proof.get("source_digest") != row["source_digest"]
                    or proof.get("identity") != identity or proof.get("nonce") != nonce
                    or proof.get("decision") != "ALLOW_READ" or not isinstance(proof.get("acl_snapshot_ref"), str)
                    or not _ACL_REF.fullmatch(proof["acl_snapshot_ref"])
                    or not _fresh(proof.get("checked_at"), stamp)):
                raise Rejected("ACL_PROOF_INVALID")
            acl_refs[key] = proof["acl_snapshot_ref"].lower()
            checked.append(proof["checked_at"])
        if len(set(acl_refs.values())) != len(FIXED_KEYS):
            raise Rejected("ACL_PROOF_REUSED")
        stamp = clock().astimezone(timezone.utc)
        if (not isinstance(company, dict) or company.get("decision") != "ALLOW"
                or company.get("cloud_id") != cloud_id or company.get("site") != SITE
                or sorted(company.get("keys", [])) != sorted(FIXED_KEYS)
                or company.get("source_digest") != source_digest or company.get("identity") != identity
                or company.get("usage") != USAGE or company.get("nonce") != nonce
                or not isinstance(company.get("evidence_ref"), str)
                or not _POLICY_REF.fullmatch(company["evidence_ref"])
                or not _fresh(company.get("verified_at"), stamp)
                or _time(company.get("expires_at")) <= stamp):
            raise Rejected("COMPANY_USE_NOT_GRANTED")
        for row in rows:
            current = reader.precheck(row["issue_key"])
            if (current.get("issue_key") != row["issue_key"]
                    or str(current.get("issue_id")) != ids[row["issue_key"]]
                    or not _same_version(current.get("updated"), row["source_updated_at"])):
                raise Rejected("SOURCE_VERSION_CHANGED")
            try:
                final_acl = acl_checker.can_read(reader=reader, cloud_id=cloud_id,
                                                 key=row["issue_key"], identity=identity)
            except Exception as error:
                raise Rejected("FINAL_ACL_DENIED") from error
            if (str(final_acl.get("issue_id")) != ids[row["issue_key"]]
                    or not _same_version(final_acl.get("updated"), row["source_updated_at"])):
                raise Rejected("FINAL_ACL_SOURCE_CHANGED")
        finished = clock().astimezone(timezone.utc)
        if not (all(_fresh(value, finished) for value in checked)
                and _fresh(company["verified_at"], finished)
                and _time(company["expires_at"]) > finished
                and attempt.belongs_to(reader)):
            raise Rejected("AUTHORITY_EVIDENCE_EXPIRED")
        results = review["results"]
        if (sorted(item["issue_key"] for item in results) != sorted(FIXED_KEYS)
                or any(item["candidate_status"] != "PROPOSAL_ONLY"
                       or item["source_acl_snapshot_ref"] is not None for item in results)):
            raise Rejected("REVIEW_SCOPE_CHANGED")
        return {"status": "LOCAL_AUTH_CONTRACT_PASS", "activation": "BLOCKED_PENDING_HOST_ATTESTATION",
                "authority_attested": False, "downstream_eligible": False,
                "company_release": "NO_GO", "publishing": "DISABLED",
                "run_nonce": nonce, "issue_count": len(FIXED_KEYS),
                "source_batch_digest": source_digest, "company_use_evidence_ref": company["evidence_ref"],
                "acl_bindings": [{"issue_key": item["issue_key"], "candidate_id": item["candidate_id"],
                                  "source_acl_snapshot_ref": acl_refs[item["issue_key"]]} for item in results]}
    except Rejected as error:
        return _blocked(str(error))
    except Exception:
        return _blocked("LOCAL_GATE_ERROR")
