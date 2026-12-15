"""固定 Jira 候選票的離線準備與候選回件驗證。"""

from __future__ import annotations

import hashlib
import json
import re
from decimal import Decimal
from typing import Any

from jira_ai_extraction import (INSTRUCTIONS, MAX_OUTPUT_TOKENS, MAX_SOURCE_CHARS,
                                SCHEMA, InvalidInput as CatalogInvalidInput,
                                InvalidModelOutput, parse_claims, source_catalog)
from jira_queue import FIXED_KEYS, QueueRejected, build
from jira_source_slice import InvalidInput, _issue


class MeasurementRejected(ValueError):
    """來源證據不符，或尚無完整同版驗證證據。"""


_MODEL = re.compile(r"[a-zA-Z0-9_.:-]{1,128}\Z")
_RATE = re.compile(r"\d{1,8}(?:\.\d{1,8})?\Z")


def _json(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def digest(value: str) -> str:
    """回傳 UTF-8 原文的 SHA-256。"""
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def prepare(*, report: dict[str, Any], source: dict[str, Any], model: str) -> dict[str, Any]:
    """核對固定範圍中的單張候選票並組成模型請求，不呼叫模型。"""
    if not isinstance(model, str) or _MODEL.fullmatch(model) is None:
        raise MeasurementRejected("模型識別不符")
    try:
        queue = build(report)
        if not isinstance(source, dict) or not isinstance(source.get("issue"), dict):
            raise MeasurementRejected("樣本來源格式不符")
        key = source["issue"]["key"]
        if key not in FIXED_KEYS:
            raise MeasurementRejected("來源票不在固定批次範圍")
        row = next((item for item in queue["rows"] if item["issue_key"] == key), None)
        if row is None or row["outcome"] != "candidate":
            raise MeasurementRejected("樣本必須是固定批次中的候選票")
        issue, reason = _issue(source, key, row["source_updated_at"])
        if reason is not None or issue is None:
            raise MeasurementRejected(f"樣本來源格式不符：{reason}")
        source_digest = digest(_json(issue))
        if source_digest != row["source_snapshot_digest"]:
            raise MeasurementRejected("樣本來源與 OAuth 收據不符")
        content = {field: issue[field] for field in
                   ("summary", "description", "status", "comments_complete", "comments")}
        if digest(_json(content)) != row["candidate_source_digest"]:
            raise MeasurementRejected("候選內容與審查來源 digest 不符")
        topic = {
            "group_id": row["candidate_id"], "issue_keys": [key],
            "sources": [{"issue_key": key, "source_digest": row["candidate_source_digest"]}],
            "review_state": "UNREVIEWED", "review_questions": [],
        }
        catalog = source_catalog(topic, {key: issue})
        if len(_json(catalog).encode("utf-8")) > MAX_SOURCE_CHARS:
            raise MeasurementRejected("樣本超過模型輸入上限")
        input_text = _json({"topic_id": topic["group_id"],
                            "deterministic_review_state": topic["review_state"],
                            "source_entries": catalog})
        request = {"model": model, "instructions": INSTRUCTIONS, "input": input_text,
                   "schema": SCHEMA, "max_output_tokens": MAX_OUTPUT_TOKENS}
        return {"status": "SOURCE_PREPARED_ONLY", "row": row, "run_id": queue["run_id"],
                "topic": topic, "catalog": catalog, "request": request,
                "request_digest": digest(_json(request)), "published": False}
    except (QueueRejected, InvalidInput, CatalogInvalidInput, KeyError, TypeError, ValueError) as error:
        if isinstance(error, MeasurementRejected):
            raise
        raise MeasurementRejected("樣本來源格式不符") from error


def prepare_batch(*, report: dict[str, Any], sources: dict[str, Any],
                  model: str) -> dict[str, Any]:
    """依固定佇列順序準備候選請求；任一候選不符即拒絕整批。"""
    if not isinstance(model, str) or _MODEL.fullmatch(model) is None:
        raise MeasurementRejected("模型識別不符")
    if not isinstance(sources, dict) or any(key not in FIXED_KEYS for key in sources):
        raise MeasurementRejected("批次來源須為固定票號的物件")
    try:
        queue = build(report)
    except QueueRejected as error:
        raise MeasurementRejected("批次報表格式不符") from error
    prepared = []
    skipped = []
    for row in queue["rows"]:
        key = row["issue_key"]
        if row["outcome"] != "candidate":
            skipped.append({"issue_key": key, "outcome": row["outcome"]})
            continue
        source = sources.get(key)
        if (not isinstance(source, dict) or not isinstance(source.get("issue"), dict)
                or source["issue"].get("key") != key):
            raise MeasurementRejected("候選來源缺漏或票號不符")
        prepared.append(prepare(report=report, source=source, model=model))
    return {"status": "BATCH_SOURCE_PREPARED_ONLY", "run_id": queue["run_id"],
            "source_count": queue["source_count"], "prepared_count": len(prepared),
            "skipped_count": len(skipped), "prepared": prepared, "skipped": skipped,
            "published": False, "downstream_eligible": False}


def verify_claims(raw: str, catalog: list[dict[str, Any]], topic: dict[str, Any],
                  *, include_claim_text: bool = False) -> list[dict[str, Any]]:
    """檢查候選回件的逐字引文，計算首個 UTF-8 byte offset。"""
    try:
        analysis = parse_claims(raw, catalog, topic)
        refs = {ref["ref"]: ref["text"] for issue in catalog for ref in issue["refs"]}
        claims = []
        for claim in analysis["claims"]:
            citations = []
            for citation in claim["evidence"]:
                original = refs[citation["ref"]]
                quote = citation["quote"]
                start = original.encode("utf-8").find(quote.encode("utf-8"))
                if start < 0:
                    raise MeasurementRejected("模型證據或引文不符")
                citations.append({"ref": citation["ref"], "offset_bytes": start,
                                  "length_bytes": len(quote.encode("utf-8")),
                                  "source_entry_sha256": digest(original), "quote_sha256": digest(quote),
                                  "verifier_version": "v1_strict_offset",
                                  "offset_source": "verifier_computed"})
            item = {"kind": claim["kind"], "claim_sha256": digest(claim["text"]),
                    "citations": citations}
            if include_claim_text:
                item["text"] = claim["text"]
                item["quote_verification"] = "MATCHED"
            claims.append(item)
        return claims
    except (InvalidModelOutput, KeyError, TypeError, ValueError, UnicodeError) as error:
        if isinstance(error, MeasurementRejected):
            raise
        raise MeasurementRejected("模型證據或引文不符") from error


def usage(evidence: dict[str, Any]) -> dict[str, Any]:
    """按回報 token 與給定費率計算候選用量。"""
    try:
        tokens = evidence["response"]["usage"]
        if not isinstance(tokens, dict):
            raise MeasurementRejected("模型用量不符")
        input_tokens, output_tokens = tokens["input_tokens"], tokens["output_tokens"]
        if any(type(value) is not int or value < 0 for value in (input_tokens, output_tokens)):
            raise MeasurementRejected("模型用量不符")
        prices = evidence["usd_per_million_tokens"]
        rates = []
        for key in ("input", "output"):
            value = prices[key]
            if not isinstance(value, str) or _RATE.fullmatch(value) is None:
                raise MeasurementRejected("模型費率不符")
            rates.append(Decimal(value))
        cost = (input_tokens * rates[0] + output_tokens * rates[1]) / Decimal(1_000_000)
        result = {"calls": 1, "input_tokens": input_tokens, "output_tokens": output_tokens,
                  "cost_basis": "REPORTED_USAGE_AT_SUPPLIED_LIST_RATES",
                  "usd_per_million_tokens": {"input": prices["input"], "output": prices["output"]}}
        if "cached_input" in prices:
            rate = prices["cached_input"]
            details = tokens.get("input_tokens_details")
            cached = details.get("cached_tokens") if isinstance(details, dict) else None
            if (not isinstance(rate, str) or _RATE.fullmatch(rate) is None
                    or type(cached) is not int or not 0 <= cached <= input_tokens):
                raise MeasurementRejected("快取 token 用量或費率不符")
            if Decimal(rate) > rates[0]:
                raise MeasurementRejected("快取 token 費率高於輸入費率")
            cost -= cached * (rates[0] - Decimal(rate)) / Decimal(1_000_000)
            result["cached_input_tokens"] = cached
            result["usd_per_million_tokens"]["cached_input"] = rate
        result["cost_usd"] = format(cost.normalize(), "f") if cost else "0.0"
        return result
    except (KeyError, TypeError, ValueError, ArithmeticError) as error:
        if isinstance(error, MeasurementRejected):
            raise
        raise MeasurementRejected("模型用量不符") from error


def verify_prepared(prepared: dict[str, Any], evidence: dict[str, Any],
                    *, include_claim_text: bool = False) -> None:
    """先核對候選證據；完整同版 parity 未證時仍拒絕核發。"""
    try:
        row = prepared["row"]
        topic = prepared["topic"]
        catalog = prepared["catalog"]
        request = prepared["request"]
        key = row["issue_key"]
        if (key not in FIXED_KEYS or topic["issue_keys"] != [key]
                or len(catalog) != 1 or catalog[0]["issue_key"] != key
                or catalog[0]["source_digest"] != row["candidate_source_digest"]):
            raise MeasurementRejected("固定候選票或來源 digest 不符")
        expected_input = _json({"topic_id": topic["group_id"],
                                "deterministic_review_state": topic["review_state"],
                                "source_entries": catalog})
        expected_request = {"model": request["model"], "instructions": INSTRUCTIONS,
                            "input": expected_input, "schema": SCHEMA,
                            "max_output_tokens": MAX_OUTPUT_TOKENS}
        if request != expected_request or _MODEL.fullmatch(request["model"]) is None:
            raise MeasurementRejected("模型請求與固定契約不符")
        request_digest = digest(_json(request))
        if prepared["request_digest"] != request_digest or evidence["request_digest"] != request_digest:
            raise MeasurementRejected("模型輸入 SHA 不符")
        if evidence["model"] != request["model"]:
            raise MeasurementRejected("模型識別不符")
        if type(evidence["calls"]) is not int or evidence["calls"] != 1:
            raise MeasurementRejected("單票量測須記錄一次呼叫")
        response = evidence["response"]
        if not isinstance(response, dict) or not isinstance(response.get("text"), str):
            raise MeasurementRejected("模型回覆格式不符")
        verify_claims(response["text"], catalog, topic, include_claim_text=include_claim_text)
        usage(evidence)
    except (KeyError, TypeError, ValueError, UnicodeError) as error:
        if isinstance(error, MeasurementRejected):
            raise
        raise MeasurementRejected("模型證據格式不符") from error
    raise MeasurementRejected(
        "同版 parity 未證：Ruby/Python schema、來源 catalog、歷史私有案例及費率字串未完成逐項對照；"
        "不得核發量測或 downstream eligible"
    )


def verify(*, report: dict[str, Any], source: dict[str, Any],
           evidence: dict[str, Any], include_claim_text: bool = False) -> None:
    """重新準備來源並套用封閉的回件核對入口。"""
    if not isinstance(evidence, dict) or not isinstance(evidence.get("model"), str):
        raise MeasurementRejected("模型證據格式不符")
    prepared = prepare(report=report, source=source, model=evidence["model"])
    verify_prepared(prepared, evidence, include_claim_text=include_claim_text)
