"""SSP-360：將可核對的舊 Jira 引用接到既有 SourceAnchor。"""

from __future__ import annotations

import json
import copy
import hashlib
import re
from pathlib import Path
from typing import Any
from uuid import UUID

from jsonschema import Draft202012Validator, FormatChecker
from jsonschema.exceptions import SchemaError, ValidationError
from referencing import Registry, Resource


class MappingRejected(Exception):
    """舊引用與正式來源無法證明是同一份表示。"""


SCHEMA_DIR = Path(__file__).resolve().parents[3] / "規格" / "v0.1"


def map_jira_source(legacy: dict[str, Any], anchor: dict[str, Any]) -> dict[str, Any]:
    """只對明確同一 Jira 欄位及同 digest 的來源建立可重跑映射。"""

    try:
        if not isinstance(legacy["knowledge_id"], str):
            raise MappingRejected("舊知識識別無效")
        UUID(legacy["knowledge_id"])
        if (
            type(legacy["revision"]) is not int or legacy["revision"] < 1
            or not isinstance(legacy["ref"], str)
            or not isinstance(legacy["digest"], str)
            or not re.fullmatch(r"[0-9a-f]{64}", legacy["digest"])
            or (legacy["aspect_id"] is not None and not isinstance(legacy["aspect_id"], str))
        ):
            raise MappingRejected("舊來源識別或版本無效")
        base = json.loads((SCHEMA_DIR / "source-anchor.schema.json").read_text(encoding="utf-8"))
        jira = json.loads((SCHEMA_DIR / "source-anchor-jira-cloud-entity-segment-v1.schema.json").read_text(encoding="utf-8"))
        registry = Registry().with_resource(base["$id"], Resource.from_contents(base))
        Draft202012Validator(jira, registry=registry, format_checker=FormatChecker()).validate(anchor)
        details = anchor["profile_details"]
        identity = anchor["source_identity"]
        representation = anchor["representation"]
        selector = details["text_selector"]
        quote = anchor["quote"]
        pointer = details["json_pointer"]
        field_prefix = f"/fields/{details['field_id']}"
        expected_ref = f"{details['issue_key_alias']}#{details['json_pointer']}"
        expected_digest = representation["representation_digest"].removeprefix("sha256:")
        expected_anchor_ref = f"urn:omos:source-anchor:{anchor['anchor_id']}"
        if (
            legacy["ref"] != expected_ref
            or legacy["digest"] != expected_digest
            or anchor["anchor_ref"] != expected_anchor_ref
            or identity["source_system"] != "jira-cloud"
            or identity["source_instance_id"] != details["cloud_id"]
            or identity["entity_type"] != "issue"
            or identity["native_id"] != details["issue_id"]
            or not (pointer == field_prefix or pointer.startswith(f"{field_prefix}/"))
            or selector["representation_ref"] != representation["representation_ref"]
            or selector["representation_digest"] != representation["representation_digest"]
            or selector["end"] <= selector["start"]
            or any(selector[key] != quote[key] for key in ("exact", "prefix", "suffix"))
            or anchor["source_availability"] != "AVAILABLE"
            or anchor["resolution"]["status"] not in {"EXACT_MATCH", "RELOCATED"}
        ):
            raise MappingRejected("舊引用與正式 Jira 來源不一致或不可用")
    except (KeyError, TypeError, ValueError, OSError) as error:
        raise MappingRejected("來源映射輸入不完整") from error
    except (SchemaError, ValidationError) as error:
        raise MappingRejected("SourceAnchor 不符合既有契約") from error

    return {
        "knowledge_id": legacy["knowledge_id"],
        "revision": legacy["revision"],
        "aspect_id": legacy["aspect_id"],
        "legacy_ref": legacy["ref"],
        "anchor_ref": anchor["anchor_ref"],
        "evidence_ref": anchor["evidence_ref"],
        "source_anchor_schema_version": anchor["schema_version"],
        "source_anchor_ref": anchor["anchor_ref"],
        "source_anchor_profile": anchor["profile"],
        "permission_decision_ref": anchor["access"]["permission_decision_ref"],
        "profile_details": copy.deepcopy(anchor["profile_details"]),
    }


def bind_jira_evidence(legacy: dict[str, Any], anchor: dict[str, Any],
                       envelope: dict[str, Any], *, representation_text: str | None = None) -> dict[str, Any]:
    """同版 STD-01／02 實體交叉核對；不以 schema 正例冒充 payload 已回讀。"""

    mapped = map_jira_source(legacy, anchor)
    try:
        schema = json.loads((SCHEMA_DIR / "raw-evidence-envelope.schema.json").read_text(encoding="utf-8"))
        Draft202012Validator(schema, format_checker=FormatChecker()).validate(envelope)
        if envelope["payload_retention_state"] not in {"RETAINED", "LEGAL_HOLD"}:
            raise MappingRejected("RawEvidence payload 已不在可保留狀態")
        if envelope["provenance"].get("verification_status") == "FAIL":
            raise MappingRejected("RawEvidence 已記錄驗證失敗")
        representation = anchor["representation"]
        if (
            envelope["evidence_ref"] != anchor["evidence_ref"]
            or envelope["source_identity"] != anchor["source_identity"]
            or envelope["source_version"] != anchor["source_version"]
            or envelope["source_availability"] != anchor["source_availability"]
            or envelope["payload"]["payload_ref"] != representation["source_payload_ref"]
            or envelope["digests"]["raw_digest"] != representation["source_payload_digest"]
            or envelope["access"]["acl_snapshot_ref"] != anchor["access"]["acl_snapshot_ref"]
            or envelope["permission_decision_ref"] != anchor["access"]["permission_decision_ref"]
        ):
            raise MappingRejected("RawEvidence 與 SourceAnchor 不是同一份受審來源")
    except (KeyError, TypeError, ValueError, OSError) as error:
        raise MappingRejected("RawEvidence 欄位不完整") from error
    except (SchemaError, ValidationError) as error:
        raise MappingRejected("RawEvidence 不符合既有契約") from error
    result = {**mapped, "raw_evidence_schema_version": envelope["schema_version"],
              "payload_retention_state": envelope["payload_retention_state"],
              "payload_verification_status": envelope["provenance"].get("verification_status"),
              "quality_gaps": copy.deepcopy(envelope["quality_gaps"]),
              "raw_payload_verified": False,
              "source_payload_ref": envelope["payload"]["payload_ref"],
              "source_payload_digest": envelope["digests"]["raw_digest"]}
    if representation_text is not None:
        try:
            if not isinstance(representation_text, str):
                raise MappingRejected("來源表示須為文字")
            selector = anchor["profile_details"]["text_selector"]
            start, end = selector["start"], selector["end"]
            prefix, suffix = selector["prefix"], selector["suffix"]
            observed = "sha256:" + hashlib.sha256(representation_text.encode("utf-8")).hexdigest()
            if (observed != representation["representation_digest"]
                    or not 0 <= start < end <= len(representation_text)
                    or representation_text[start:end] != selector["exact"]
                    or representation_text[max(0, start - len(prefix)):start] != prefix
                    or representation_text[end:end + len(suffix)] != suffix):
                raise MappingRejected("來源表示文字與 Anchor 雜湊或選段不一致")
        except (KeyError, TypeError, UnicodeError) as error:
            raise MappingRejected("來源表示無法核對") from error
        result.update({"representation_ref": representation["representation_ref"],
                       "representation_digest": observed, "representation_bytes_verified": True})
    return result
