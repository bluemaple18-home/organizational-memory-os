"""既有固定合成案例的一次模型批次；不接收 Jira 原件或自訂來源。"""

from __future__ import annotations

import copy
import hashlib
import json
import re
from pathlib import Path

from jsonschema import Draft202012Validator, ValidationError

from codex_client import CATEGORIES, COUNTS
from jira_ai_extraction import INSTRUCTIONS, MAX_OUTPUT_TOKENS, MAX_SOURCE_CHARS, SCHEMA, source_catalog
from jira_first_batch import _classify, _relations
from jira_measurement import verify_claims


FIXTURE = Path(__file__).resolve().parents[3] / "scripts/fixtures/cjira_knowledge_synthetic.json"
FIXTURE_SHA256 = "21e4387bb819ed2d2c1a0dda24fcdcdf04e4a916c0d05352d195086021cf3718"
METADATA = ("usage", "raw_usage", "response_id", "response_id_source", "response_model",
            "response_model_source", "runtime_warning_count", "runtime_warnings", "transport",
            "model_calls", "api_calls", "cleanup_status", "process_reap_status",
            "output_token_limit_enforcement", "requested_max_output_tokens")


class SyntheticRejected(ValueError):
    """固定來源、主題集合或模型引文不符。"""

    def __init__(self, reason: str, evidence: dict | None = None) -> None:
        super().__init__(reason)
        self.evidence = evidence or {}


def _json(value: object) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def _digest(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def _pairs(items: list) -> dict:
    result = {}
    for key, value in items:
        if key in result:
            raise SyntheticRejected("SYNTHETIC_DUPLICATE_FIELD")
        result[key] = value
    return result


def _constant(_value: str) -> None:
    raise SyntheticRejected("SYNTHETIC_NONFINITE_JSON")


def prepare_fixed_synthetic(model: str) -> dict:
    """沿原分類／關係規則分組；固定 bytes 以外的資料在呼叫前拒絕。"""
    if not isinstance(model, str) or not re.fullmatch(r"[a-zA-Z0-9_.:-]{1,128}", model):
        raise SyntheticRejected("SYNTHETIC_MODEL_INVALID")
    raw = FIXTURE.read_bytes()
    if hashlib.sha256(raw).hexdigest() != FIXTURE_SHA256:
        raise SyntheticRejected("SYNTHETIC_FIXTURE_CHANGED")
    packet = json.loads(raw)
    if packet.get("demo_synthetic") is not True or packet.get("cloud_id") != "synthetic-demo-cloud-only":
        raise SyntheticRejected("SYNTHETIC_SOURCE_REQUIRED")
    issues = copy.deepcopy(packet["issues"])
    for issue in issues:
        issue["comments"].sort(key=lambda row: row["id"])
    by_key = {issue["key"]: issue for issue in issues}
    reverse, references, replacements = _relations(issues)
    rows = {}
    for issue in issues:
        key = issue["key"]
        outcome, reason = _classify(issue, reverse, replacements)
        related = (set(re.findall(r"\bSSP-\d+\b", issue["description"]))
                   | set(reverse.get(key, [])) | set(references.get(key, []))) - {key}
        rows[key] = {"outcome": outcome, "reason": reason, "related": sorted(related)}
    excluded = [{"issue_key": key, "outcome": row["outcome"]} for key, row in rows.items()
                if row["outcome"] in {"skip_in_first_tranche", "incomplete"}]
    remaining = [key for key in rows if key not in {row["issue_key"] for row in excluded}]
    topics = []
    while remaining:
        connected, pending = [], [remaining[0]]
        while pending:
            key = pending.pop(0)
            if key not in remaining:
                continue
            remaining.remove(key)
            connected.append(key)
            pending.extend(other for other in rows[key]["related"] if other in remaining)
        keys = sorted(connected)
        held = any(rows[key]["outcome"].startswith("hold_") for key in keys)
        topic = {"group_id": "topic-" + _digest(",".join(keys))[:12], "issue_keys": keys,
                 "review_state": "HOLD_FOR_VERIFICATION" if held else
                                 "REVIEW_RELATION" if len(keys) > 1 else "PROPOSAL_ONLY",
                 "review_questions": [], "sources": []}
        for key in keys:
            content = {field: by_key[key][field] for field in
                       ("summary", "description", "status", "comments_complete", "comments")}
            topic["sources"].append({"issue_key": key, "source_digest": _digest(_json(content))})
        catalog = source_catalog(topic, by_key)
        if len(_json(catalog).encode("utf-8")) > MAX_SOURCE_CHARS:
            raise SyntheticRejected("SYNTHETIC_TOPIC_TOO_LARGE")
        topic["catalog"] = catalog
        topics.append(topic)
    topics.sort(key=lambda row: (row["review_state"] == "PROPOSAL_ONLY", row["issue_keys"][0]))
    ids = [topic["group_id"] for topic in topics]
    if len(issues) != 12 or len(topics) != 7 or len(excluded) != 2:
        raise SyntheticRejected("SYNTHETIC_GROUPING_CHANGED")
    schema = {"type": "object", "additionalProperties": False, "required": ["topics"], "properties": {
        "topics": {"type": "array", "minItems": len(topics), "maxItems": len(topics), "items": {
            "type": "object", "additionalProperties": False, "required": ["topic_id", "analysis"],
            "properties": {"topic_id": {"type": "string", "enum": ids}, "analysis": copy.deepcopy(SCHEMA)}}}}}
    request = {"model": model, "instructions": INSTRUCTIONS +
               "\n本次外層 topics 含多個獨立主題。依指定 schema 對每個 topic_id 各回一份 analysis，"
               "只引用該主題自己的 source_entries，不可跨主題混用來源；每個 topic_id 恰好一次。",
               "input": _json({"mode": "FIXED_SYNTHETIC_ONLY", "topics": [
                   {"topic_id": topic["group_id"], "review_state": topic["review_state"],
                    "source_entries": topic["catalog"]} for topic in topics]}),
               "schema": schema, "max_output_tokens": MAX_OUTPUT_TOKENS * len(topics)}
    return {"status": "SYNTHETIC_BATCH_PREPARED", "fixture_sha256": FIXTURE_SHA256,
            "source_count": len(issues), "topic_count": len(topics), "excluded": excluded,
            "topics": topics, "request": request, "request_digest": _digest(_json(request)),
            "authority_attested": False, "downstream_eligible": False, "published": False}


def run_fixed_synthetic(client: object, model: str) -> dict:
    """一次 complete 後逐題驗證；任何主題不符都不回部分成功。"""
    prepared = prepare_fixed_synthetic(model)
    response = client.complete(**prepared["request"])
    try:
        text = response["text"]
        if not isinstance(text, str) or len(text.encode("utf-8")) > 142_048:
            raise SyntheticRejected("SYNTHETIC_RESPONSE_BOUND")
        payload = json.loads(text, object_pairs_hook=_pairs, parse_constant=_constant)
        Draft202012Validator(prepared["request"]["schema"]).validate(payload)
        expected = {topic["group_id"]: topic for topic in prepared["topics"]}
        if sorted(row["topic_id"] for row in payload["topics"]) != sorted(expected):
            raise SyntheticRejected("SYNTHETIC_TOPIC_SET_MISMATCH")
        supplied = {row["topic_id"]: row["analysis"] for row in payload["topics"]}
        topics = []
        for topic in prepared["topics"]:
            analysis = supplied[topic["group_id"]]
            claims = verify_claims(_json(analysis), topic["catalog"], topic, include_claim_text=True)
            topics.append({"topic_id": topic["group_id"], "issue_keys": topic["issue_keys"],
                           "state": "UNREVIEWED", "relationship": analysis["relationship"],
                           "claims": claims, "unknowns": analysis["unknowns"],
                           "quote_verification": "MATCHED" if claims else "NO_CLAIMS"})
    except (KeyError, TypeError, ValueError, UnicodeError, RecursionError, ValidationError) as error:
        evidence = {key: response[key] for key in METADATA if isinstance(response, dict) and key in response}
        if isinstance(error, SyntheticRejected):
            error.evidence = evidence
            raise
        raise SyntheticRejected("SYNTHETIC_RESPONSE_REJECTED", evidence) from error
    claim_count = sum(len(topic["claims"]) for topic in topics)
    status = ("NO_SUPPORTED_CLAIMS" if not claim_count else "REVIEW_REQUIRED_WITH_RUNTIME_WARNING"
              if response.get("runtime_warning_count", 0) else "COMPLETED_UNREVIEWED")
    return {"schema_version": "company-synthetic-model-v1", "status": status,
            "fixture_sha256": FIXTURE_SHA256, "request_digest": prepared["request_digest"],
            "source_count": prepared["source_count"], "topic_count": len(topics),
            "claim_count": claim_count, "excluded": prepared["excluded"], "topics": topics,
            "provider": "codex", "model": model, "cost_usd": None,
            "response_metadata": {key: response[key] for key in METADATA if key in response},
            "authority_attested": False, "downstream_eligible": False, "published": False}


def _saved_fields(value: object, fields: set[str]) -> None:
    if not isinstance(value, dict) or set(value) != fields:
        raise SyntheticRejected("保存產物欄位不符")


def _saved_model_info(metadata: dict, model: str) -> dict:
    """僅投影名稱、合法用量與警告分類；不重新證明模型身分。"""
    required = {"usage", "response_model_source", "runtime_warning_count"}
    if (not isinstance(metadata, dict) or not required <= metadata.keys()
            or metadata.keys() - set(METADATA)):
        raise SyntheticRejected("保存模型資訊欄位不符")
    tokens = metadata["usage"]
    _saved_fields(tokens, set(COUNTS))
    if (any(type(value) is not int or value < 0 for value in tokens.values())
            or tokens["cached_input_tokens"] > tokens["input_tokens"]):
        raise SyntheticRejected("保存用量不符")
    count = metadata["runtime_warning_count"]
    if type(count) is not int or count < 0:
        raise SyntheticRejected("保存警告數不符")
    enums = {"response_model_source": {"requested_config", "codex_runtime_event"},
             "response_id_source": {"codex_runtime_thread_item"}, "transport": {"codex_cli"},
             "cleanup_status": {"CONFIRMED", "FAILED_UNCONFIRMED"},
             "process_reap_status": {"REAPED", "PENDING", "NOT_STARTED"},
             "output_token_limit_enforcement": {"prompt_only"}}
    for key, choices in enums.items():
        if key in metadata and (not isinstance(metadata[key], str) or metadata[key] not in choices):
            raise SyntheticRejected("保存模型資訊值不符")
    for key in ("model_calls", "api_calls", "requested_max_output_tokens"):
        if key in metadata and (type(metadata[key]) is not int or metadata[key] < 0):
            raise SyntheticRejected("保存模型計數不符")
    for key in ("response_id", "response_model"):
        if key in metadata and not isinstance(metadata[key], str):
            raise SyntheticRejected("保存模型名稱型別不符")
    if "raw_usage" in metadata:
        raw = metadata["raw_usage"]
        if (not isinstance(raw, dict) or any(not isinstance(key, str)
                or not re.fullmatch(r"[a-z_]{1,64}", key) or type(value) is not int or value < 0
                for key, value in raw.items())):
            raise SyntheticRejected("保存原始用量型別不符")
    warnings = metadata.get("runtime_warnings", [])
    if not isinstance(warnings, list):
        raise SyntheticRejected("保存警告型別不符")
    for warning in warnings:
        _saved_fields(warning, {"id", "category"})
        if (not isinstance(warning["id"], str)
                or not re.fullmatch(r"[a-zA-Z0-9_-]{1,256}", warning["id"])
                or not isinstance(warning["category"], str) or warning["category"] not in CATEGORIES):
            raise SyntheticRejected("保存警告分類不符")
    if "runtime_warnings" in metadata and len({row["id"] for row in warnings}) != count:
        raise SyntheticRejected("保存警告數不符")
    return {"model": model, "provider": "codex", "response_model_source": metadata["response_model_source"],
            "usage": copy.deepcopy(tokens), "runtime_warning_count": count,
            "runtime_warnings": [{"category": category} for category in
                                 dict.fromkeys(row["category"] for row in warnings)]}


def validate_saved_synthetic(request: dict, result: dict) -> list[dict]:
    """核對固定合成形狀與來源 bytes；整批合格才回傳待審提案及顯示證據。"""
    try:
        _saved_fields(result, {"schema_version", "status", "fixture_sha256", "request_digest",
                              "source_count", "topic_count", "claim_count", "excluded", "topics",
                              "provider", "model", "cost_usd", "response_metadata",
                              "authority_attested", "downstream_eligible", "published"})
        prepared = prepare_fixed_synthetic(result["model"])
        if (request != prepared["request"] or _json(request) != _json(prepared["request"])
                or result["request_digest"] != prepared["request_digest"]
                or _digest(_json(request)) != result["request_digest"]
                or result["fixture_sha256"] != prepared["fixture_sha256"]
                or result["schema_version"] != "company-synthetic-model-v1"
                or result["provider"] != "codex" or result["cost_usd"] is not None
                or any(result[key] is not False for key in
                       ("authority_attested", "downstream_eligible", "published"))
                or any(type(result[key]) is not int or result[key] != expected
                       for key, expected in (("source_count", 12), ("topic_count", 7)))
                or _json(result["excluded"]) != _json(prepared["excluded"])
                or type(result["claim_count"]) is not int or result["claim_count"] < 0):
            raise SyntheticRejected("保存批次契約不符")
        info = _saved_model_info(result["response_metadata"], prepared["request"]["model"])
        expected = {topic["group_id"]: topic for topic in prepared["topics"]}
        rows = result["topics"]
        if not isinstance(rows, list) or len(rows) != 7:
            raise SyntheticRejected("保存主題集合不符")
        seen, proposals, count = set(), [], 0
        for row in rows:
            _saved_fields(row, {"topic_id", "issue_keys", "state", "relationship", "claims",
                                "unknowns", "quote_verification"})
            topic_id = row["topic_id"]
            if not isinstance(topic_id, str) or topic_id not in expected or topic_id in seen:
                raise SyntheticRejected("保存主題集合不符")
            seen.add(topic_id)
            topic = expected[topic_id]
            if (row["issue_keys"] != topic["issue_keys"] or row["state"] != "UNREVIEWED"
                    or not isinstance(row["claims"], list)
                    or row["quote_verification"] != ("MATCHED" if row["claims"] else "NO_CLAIMS")):
                raise SyntheticRejected("保存主題內容不符")
            texts = {ref["ref"]: ref["text"] for source in topic["catalog"] for ref in source["refs"]}
            claims, refs = [], {}
            for claim in row["claims"]:
                _saved_fields(claim, {"kind", "text", "claim_sha256", "citations", "quote_verification"})
                if (not isinstance(claim["text"], str) or _digest(claim["text"]) != claim["claim_sha256"]
                        or not isinstance(claim["citations"], list)):
                    raise SyntheticRejected("保存主張不符")
                evidence = []
                for citation in claim["citations"]:
                    _saved_fields(citation, {"ref", "offset_bytes", "length_bytes", "source_entry_sha256",
                                             "quote_sha256", "verifier_version", "offset_source"})
                    raw = texts[citation["ref"]].encode("utf-8")
                    start, length = citation["offset_bytes"], citation["length_bytes"]
                    if (type(start) is not int or type(length) is not int
                            or not 0 <= start < start + length <= len(raw)
                            or hashlib.sha256(raw).hexdigest() != citation["source_entry_sha256"]):
                        raise SyntheticRejected("保存引文範圍不符")
                    quote = raw[start:start + length].decode("utf-8")
                    if _digest(quote) != citation["quote_sha256"]:
                        raise SyntheticRejected("保存引文雜湊不符")
                    evidence.append({"ref": citation["ref"], "quote": quote,
                                     "source_entry_sha256": citation["source_entry_sha256"]})
                    refs[(citation["ref"], citation["source_entry_sha256"])] = None
                claims.append({"text": claim["text"], "kind": claim["kind"], "evidence": evidence})
            analysis = {"relationship": row["relationship"], "unknowns": row["unknowns"], "claims": [
                {**claim, "evidence": [{"ref": item["ref"], "quote": item["quote"]}
                                       for item in claim["evidence"]]} for claim in claims]}
            Draft202012Validator(SCHEMA).validate(analysis)
            checked = verify_claims(_json(analysis), topic["catalog"], topic, include_claim_text=True)
            if checked != row["claims"]:
                raise SyntheticRejected("保存主張重驗不符")
            count += len(checked)
            if not checked:
                continue
            proposals.append({"proposal": {
                "title": topic["catalog"][0]["refs"][0]["text"],
                "body": "\n\n".join(claim["text"] for claim in checked), "scope": "DEMO",
                "source_refs": [{"ref": ref, "digest": digest} for ref, digest in refs],
                "proposer": "固定合成模型", "idempotency_key":
                "fixed-model-" + prepared["request_digest"] + "-" + topic_id},
                "evidence": {"claims": claims, "unknowns": copy.deepcopy(row["unknowns"]),
                             "model_info": copy.deepcopy(info)}})
        status = ("NO_SUPPORTED_CLAIMS" if not count else "REVIEW_REQUIRED_WITH_RUNTIME_WARNING"
                  if info["runtime_warning_count"] else "COMPLETED_UNREVIEWED")
        if result["claim_count"] != count or result["status"] != status:
            raise SyntheticRejected("保存批次計數或狀態不符")
        return proposals
    except (KeyError, TypeError, ValueError, UnicodeError, RecursionError, ValidationError) as error:
        raise SyntheticRejected("固定合成產物驗證失敗") from None
