"""公司端只驗精確提交的個人最小證據包；不讀取個人 Store。"""

from __future__ import annotations

import hashlib
import json
import re
from pathlib import Path
from typing import Any

import yaml


SPEC_DIR = Path(__file__).resolve().parents[3] / "規格" / "v0.1"
_OMOS_URN = re.compile(r"urn:omos:[a-z0-9-]+:.+\Z")


class PackageRejected(ValueError):
    """請求或封包超出已定案的最小提交邊界。"""


def _fail(code: str) -> None:
    raise PackageRejected(code)


def _pattern(template: str, placeholder: str, version: str) -> re.Pattern[str]:
    if template.count(placeholder) != 1:
        _fail("MEP_CONTRACT_UNAVAILABLE")
    uuid = rf"[0-9a-f]{{8}}-[0-9a-f]{{4}}-{version}[0-9a-f]{{3}}-[89ab][0-9a-f]{{3}}-[0-9a-f]{{12}}"
    return re.compile(re.escape(template).replace(re.escape(placeholder), uuid) + r"\Z")


def _contracts() -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
    try:
        spec = yaml.safe_load((SPEC_DIR / "personal-harness-integration.yaml").read_text(encoding="utf-8"))
        vocab = yaml.safe_load((SPEC_DIR / "common-vocabulary.yaml").read_text(encoding="utf-8"))
        std01 = json.loads((SPEC_DIR / "raw-evidence-envelope.schema.json").read_text(encoding="utf-8"))
        return spec, vocab, std01
    except (OSError, UnicodeError, ValueError, yaml.YAMLError) as error:
        raise PackageRejected("MEP_CONTRACT_UNAVAILABLE") from error


def validate_package_lookup(request: Any, package: Any) -> None:
    """本地形狀檢查；未證明已提交、真正節錄或公司知識核准。"""

    spec, vocab, std01 = _contracts()
    policy = spec["minimal_evidence_package"]
    if not isinstance(request, dict):
        _fail("MEP_ACCESS_REQUEST_NOT_MAP")
    if request.get("request_kind") != "PACKAGE_LOOKUP":
        _fail("MEP_ACCESS_KIND_FORBIDDEN")
    if set(request) != set(policy["access_boundary"]["allowed_request_fields"]):
        _fail("MEP_ACCESS_REQUEST_UNKNOWN_FIELD")
    package_ref = request["package_ref"]
    if not isinstance(package_ref, str) or not _OMOS_URN.fullmatch(package_ref):
        _fail("MEP_PACKAGE_REF_NOT_URN")
    if not isinstance(package, dict):
        _fail("MEP_PACKAGE_NOT_MAP")
    required = set(policy["package_required_fields"])
    if required - package.keys():
        _fail("MEP_REQUIRED_FIELD_MISSING")
    if set(policy["package_forbidden_fields"]) & package.keys():
        _fail("MEP_FORBIDDEN_FIELD_PRESENT")
    if set(package) != required:
        _fail("MEP_PACKAGE_UNKNOWN_FIELD")
    if package["package_id"] != package_ref:
        _fail("MEP_PACKAGE_REF_MISMATCH")

    identity = vocab["identifiers"]["omos_generated"]
    version = re.fullmatch(r"UUIDv([0-9])", identity["algorithm"])
    if not version or identity["id_serialization"] != "lowercase-hyphenated-uuid":
        _fail("MEP_CONTRACT_UNAVAILABLE")
    digit = version[1]
    template = identity["ref_template"]
    kinds = vocab["resource_kinds"]
    if (not isinstance(kinds, list) or not {"EVIDENCE_RECORD", "SOURCE_ANCHOR"} <= set(kinds)
            or template.count("{resource-kind}") != 1):
        _fail("MEP_CONTRACT_UNAVAILABLE")
    patterns = {kind: _pattern(template.replace("{resource-kind}", kind.lower().replace("_", "-")),
                               "{uuid}", digit) for kind in kinds}
    package_id_pattern = _pattern(policy["package_identity"]["id_template"], "{uuidv7}", digit)
    candidate_template = spec["personal_memory_resource_contracts"]["shared_constraints"]["id_templates"]["PersonalMemoryCandidate"]
    candidate_pattern = _pattern(candidate_template, "{uuidv7}", digit)
    acl_source = std01["properties"]["access"]["properties"]["acl_snapshot_ref"]["pattern"]
    acl_pattern = re.compile(acl_source)
    acl_identity = _pattern("urn:omos:acl-snapshot:{uuid}", "{uuid}", digit)

    if not isinstance(package["employee_owner_ref"], str) or not _OMOS_URN.fullmatch(package["employee_owner_ref"]):
        _fail("MEP_REF_FIELD_NOT_URN")
    if not isinstance(package["package_id"], str) or not package_id_pattern.fullmatch(package["package_id"]):
        _fail("MEP_PACKAGE_ID_NOT_EVIDENCE_PACKAGE")
    if not isinstance(package["candidate_ref"], str) or not candidate_pattern.fullmatch(package["candidate_ref"]):
        _fail("MEP_CANDIDATE_REF_NOT_CANDIDATE")
    for field in ("evidence_refs", "source_anchor_refs", "provenance_chain_refs"):
        if not isinstance(package[field], list) or not package[field]:
            _fail("MEP_REF_LIST_NOT_ARRAY")
    for field, accepted, code in (
        ("evidence_refs", ("EVIDENCE_RECORD",), "MEP_EVIDENCE_REF_NOT_CANONICAL"),
        ("source_anchor_refs", ("SOURCE_ANCHOR",), "MEP_SOURCE_ANCHOR_REF_NOT_CANONICAL"),
        ("provenance_chain_refs", kinds, "MEP_PROVENANCE_REF_NOT_CANONICAL"),
    ):
        if any(not isinstance(ref, str) or not any(patterns[kind].fullmatch(ref) for kind in accepted)
               for ref in package[field]):
            _fail(code)
    if (not isinstance(package["source_acl_snapshot_ref"], str)
            or not acl_pattern.match(package["source_acl_snapshot_ref"])
            or not acl_identity.fullmatch(package["source_acl_snapshot_ref"])):
        _fail("MEP_ACL_SNAPSHOT_REF_NOT_CANONICAL")

    for field in ("tenant_id", "sensitivity", "content_snapshot", "content_hash", "submitted_at"):
        if not isinstance(package[field], str) or not package[field].strip():
            _fail("MEP_TEXT_FIELD_BLANK")
    for field in ("consent_ref", "redaction_ref", "unresolved_question", "suggested_expert"):
        if package[field] is not None and not isinstance(package[field], str):
            _fail("MEP_NULLABLE_FIELD_NOT_STRING")
    reasons = package["organizational_value_reasons"]
    if not isinstance(reasons, list) or not reasons or any(
            not isinstance(reason, str) or not reason.strip() for reason in reasons):
        _fail("MEP_VALUE_REASONS_EMPTY")
    raw = package["content_snapshot"].encode("utf-8")
    if len(raw) > policy["content_bound"]["max_bytes"]:
        _fail("MEP_CONTENT_SNAPSHOT_OVER_BOUND")
    try:
        structured = json.loads(package["content_snapshot"])
    except json.JSONDecodeError:
        structured = None
    if isinstance(structured, dict) and isinstance(structured.get("records"), list):
        _fail("MEP_CONTENT_SNAPSHOT_STORE_DUMP")
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", package["content_hash"]):
        _fail("MEP_CONTENT_HASH_NOT_SHA256")
    if package["content_hash"] != "sha256:" + hashlib.sha256(raw).hexdigest():
        _fail("MEP_CONTENT_HASH_MISMATCH")

    if not isinstance(package["scope_mode"], str):
        _fail("MEP_UNKNOWN_SCOPE_MODE")
    mode = spec["ownership_visibility_contract"]["mode_definitions"].get(package["scope_mode"])
    if not isinstance(mode, dict):
        _fail("MEP_UNKNOWN_SCOPE_MODE")
    if package["ownership_mode"] != mode["ownership_mode"]:
        _fail("MEP_OWNERSHIP_MODE_MISMATCH")
    if package["visibility_scope"] != mode["visibility_scope"]:
        _fail("MEP_VISIBILITY_SCOPE_MISMATCH")
    if mode["consent_or_notice_required"] == "CONSENT_REQUIRED" and (
            not isinstance(package["consent_ref"], str) or not package["consent_ref"].strip()):
        _fail("MEP_CONSENT_REQUIRED_BUT_MISSING")
