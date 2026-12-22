#!/usr/bin/env python3
"""固定八種合成查用案例；預設準備，明示才呼叫原生模型一次。"""

from __future__ import annotations

import argparse
import copy
import hashlib
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))

from codex_client import CodexClient
from jira_batch import _write
from knowledge_evaluation import digest, evaluate_usage, prepare_evaluation
from knowledge_test_server import create_demo


OUTCOMES = ("SOLVED", "PARTIAL", "UNSOLVED", "NOT_ADOPTED", "NO_USABLE_KNOWLEDGE", "VERIFYING", "CLOSED_UNVERIFIED", "NOT_USED_YET")
HOLDOUT = Path(__file__).resolve().parents[3] / ".work/JIRA-KNOWLEDGE-20261005/reviews/SSP-365-HOLDOUT-20261215.json"
HOLDOUT_SHA = "4f8a9b21ad924cf9a4e5a4b5bd7354fb96ea276f3bb08e5c471c45419e1f58f9"


def seed_fixed_usage(directory):
    """只有程式內固定合成來源，沒有自訂 Store／輸入入口。"""
    demo = create_demo(directory)
    query_ids = []
    for index, outcome in enumerate(OUTCOMES):
        query = "不存在的火星制度" if outcome == "NO_USABLE_KNOWLEDGE" else "網站申請的電子郵件沒有寄來該怎麼排查？" if outcome == "UNSOLVED" else "通知信"
        response = demo.accept_query({"request_id": f"fixed-evaluation-query-{index}", "scope": "DEMO",
            "task_ref": f"合成查用任務-{index}", "query": query}, "demo-submitter")
        receipt = response["receipt"]
        choices = [{"id": item["id"], "revision": item["revision"], "selected_sections": item["sections"]}
                   for item in receipt["reply_metadata"]["result_versions"]]
        adopted = outcome in ("SOLVED", "PARTIAL", "UNSOLVED", "VERIFYING")
        case = {"query_id": receipt["query_id"], "reply_id": receipt["reply_id"], "expected_revision": 1,
            "outcome": outcome, "notes": {"SOLVED": "同仁回報按步驟處理後通知信已送達，尚未提交可核驗操作紀錄。",
                "PARTIAL": "同仁回報部分通知信送達，仍有收件者未收到。", "UNSOLVED": "這次自然問句查無可信匹配，未取得可採用內容，問題尚未解決。",
                "NOT_ADOPTED": "目前任務改用其他方式，沒有採用查得內容。", "NO_USABLE_KNOWLEDGE": "查無火星制度的可信知識。",
                "VERIFYING": "已開始按排查步驟操作，仍在驗證中。", "CLOSED_UNVERIFIED": "使用者明確要求本案收尾，未取得實作驗證結果。",
                "NOT_USED_YET": "已查詢，尚未開始採用或實作。"}[outcome],
            "reason": "本次合成回報，不將未採用項目計入知識成效。", "used": choices[:1] if adopted else [],
            "unused": choices[1:] if adopted else choices,
            "evidence": [{"kind": "SELF_REPORTED", "refs": [f"DEMO-usage-record-{index}"], "notes": "固定合成同仁回報，非已核驗證據。"}],
            "used_at": None, "verified_at": None}
        if outcome == "CLOSED_UNVERIFIED":
            case["explicit_closeout"] = {"query_id": case["query_id"], "reply_id": case["reply_id"],
                "evidence_ref": f"DEMO-usage-record-{index}", "notes": "固定合成使用者明示收尾紀錄。"}
        if index == 0:
            case["original_problem"] = {"text": "合成網站申請完成後沒有收到通知信。", "evidence_refs": ["DEMO-usage-record-0"]}
            case["personal_final_answer"] = {"text": "按通知信排查步驟處理，同仁回報已送達，仍缺可核驗操作紀錄。", "evidence_refs": ["DEMO-usage-record-0"]}
            previous = {**case, "outcome": "UNSOLVED", "notes": "初次同仁回報仍未解決。"}
            demo.usage_report({"report_id": "fixed-evaluation-initial", "cases": [previous]}, "demo-submitter")
            case["expected_revision"] = 2
        demo.usage_report({"report_id": f"fixed-evaluation-report-{index}", "cases": [case]}, "demo-submitter")
        query_ids.append(case["query_id"])
    return demo, query_ids


def seed_fixed_holdout(directory):
    """獨立回件凍結後只讀同一份已驗 bytes；預期判斷不送模型。"""
    raw = HOLDOUT.read_bytes()
    if hashlib.sha256(raw).hexdigest() != HOLDOUT_SHA:
        raise ValueError("固定保留情境已變更")
    fixtures = json.loads(raw)
    demo = create_demo(directory)
    query_ids = []
    for fixture in fixtures:
        response = demo.accept_query({"request_id": fixture["fixture"], "scope": "DEMO",
            "task_ref": "獨立合成查用情境", "query": fixture["query"]}, "demo-submitter")
        receipt = response["receipt"]
        choices = [{"id": item["id"], "revision": item["revision"], "selected_sections": item["sections"]}
                   for item in receipt["reply_metadata"]["result_versions"]]
        revision = 1
        for index, report in enumerate(fixture["reports"]):
            case = {"query_id": receipt["query_id"], "reply_id": receipt["reply_id"], "expected_revision": revision,
                "outcome": report["outcome"], "notes": report["notes"], "reason": "固定合成回報，保留未知。",
                "used": choices[:1], "unused": choices[1:], "evidence": copy.deepcopy(report["evidence"]),
                "used_at": None, "verified_at": None}
            received = demo.usage_report({"report_id": fixture["fixture"] + f"-{index}", "cases": [case]}, "demo-submitter")
            revision = received["receipt"]["cases"][0]["revision"]
        query_ids.append(receipt["query_id"])
    return demo, query_ids


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", required=True)
    parser.add_argument("--endpoint", default="/usr/local/bin/codex")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--allow-synthetic-call", action="store_true")
    parser.add_argument("--holdout-only", action="store_true")
    args = parser.parse_args(argv)
    try:
        args.output.mkdir(mode=0o700)
        demo, query_ids = (seed_fixed_holdout if args.holdout_only else seed_fixed_usage)(args.output / "store")
        arguments = dict(query_ids=query_ids, scope="DEMO", model=args.model, can_evaluate_case=lambda value: value in query_ids,
                         readable_knowledge=lambda value: value in demo.permissions["demo-submitter"],
                         readable_aspect=lambda _id, aspect: aspect in demo.aspect_permissions["demo-submitter"])
        prepared = prepare_evaluation(demo.store, **arguments)
        fixed_request = copy.deepcopy(prepared["request"])
        _write(args.output / "request.json", json.dumps({"mode": "FIXED_SYNTHETIC_ONLY", "request": fixed_request,
            "request_digest": digest(fixed_request), "split": "independent_holdout" if args.holdout_only else "development",
            "holdout_sha256": HOLDOUT_SHA if args.holdout_only else None}, ensure_ascii=False, indent=2) + "\n")
        result = {"status": "PREPARED_ONLY", "model_calls": 0, "case_count": len(query_ids),
                  "authority_attested": False, "downstream_eligible": False, "published": False}
        if args.allow_synthetic_call:
            client = CodexClient(endpoint=args.endpoint, reasoning_effort="medium", timeout_seconds=180)
            evaluated = evaluate_usage(demo.store, client, attempt_id="fixed-synthetic-evaluation-1",
                authorize=lambda request: request == fixed_request, **arguments)
            metadata = evaluated["attempts"][0].get("model_metadata") or {}
            success = all(event["finished_at"] is not None and event["error"] is None for event in evaluated["attempts"])
            result.update(status="EVALUATED_SYNTHETIC" if success else "EVALUATION_FAILED", evaluation=evaluated,
                model_calls=metadata.get("model_calls"), response_metadata=metadata)
        _write(args.output / "result.json", json.dumps(result, ensure_ascii=False, indent=2) + "\n")
        print(json.dumps({key: result[key] for key in ("status", "case_count", "model_calls", "authority_attested")}, ensure_ascii=False))
        return 0 if result["status"] != "EVALUATION_FAILED" else 3
    except (OSError, ValueError, KeyError, TypeError):
        print("EVALUATION_DEMO_INPUT_OR_OUTPUT_REJECTED", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
