"""固定合成批次的模型接線；測試僅使用假 client／原生合成子程序。"""

import copy
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from codex_client import CodexUnavailable
from synthetic_model import (FIXTURE, SyntheticRejected, prepare_fixed_synthetic,
                             run_fixed_synthetic, validate_saved_synthetic)


def response_payload(input_text: str) -> dict:
    topics = json.loads(input_text)["topics"]
    rows = []
    for topic in topics:
        ref = next(ref for source in topic["source_entries"] for ref in source["refs"] if len(ref["text"]) >= 6)
        rows.append({"topic_id": topic["topic_id"], "analysis": {
            "relationship": "single" if len(topic["source_entries"]) == 1 else "related",
            "claims": [{"kind": "observation", "text": "合成來源的待審觀察。",
                        "evidence": [{"ref": ref["ref"], "quote": ref["text"][:120]}]}],
            "unknowns": ["待人工核對適用條件。"]}})
    return {"topics": rows}


class FakeClient:
    def __init__(self, mutate=None, warnings=0):
        self.calls = []
        self.mutate = mutate
        self.warnings = warnings

    def complete(self, **request):
        self.calls.append(copy.deepcopy(request))
        payload = response_payload(request["input"])
        if self.mutate:
            self.mutate(payload)
        return {"text": json.dumps(payload, ensure_ascii=False),
                "usage": {"input_tokens": 20, "cached_input_tokens": 4, "output_tokens": 10},
                "model_calls": 1, "api_calls": 0, "response_id": "synthetic-thread:item-1",
                "response_model": request["model"], "response_model_source": "requested_config",
                "runtime_warning_count": self.warnings, "transport": "codex_cli",
                "output_token_limit_enforcement": "prompt_only"}


def invalid_saved_runs():
    """共用純合成負例，兼驗整批拒絕及 Store 零寫入。"""
    request = prepare_fixed_synthetic("test-model")["request"]
    result = run_fixed_synthetic(FakeClient(), "test-model")
    edits = [
        (("request_digest",), "0" * 64), (("fixture_sha256",), "0" * 64),
        (("schema_version",), "其他版本"), (("status",), "APPROVED"),
        (("provider",), "其他提供者"), (("model",), "other-model"), (("cost_usd",), 0),
        (("excluded",), []), (("topics",), result["topics"][:-1]),
        (("topics",), [result["topics"][0]] * 7),
        (("topics", 6, "topic_id"), "未知主題"),
        (("topics", 6, "issue_keys"), ["SSP-999"]),
        (("topics", 6, "state"), "APPROVED"),
        (("topics", 6, "relationship"), "錯誤關係"),
        (("topics", 6, "unknowns"), [False]),
        (("topics", 6, "quote_verification"), "NO_CLAIMS"),
        (("topics", 6, "claims", 0, "text"), "竄改主張"),
        (("topics", 6, "claims", 0, "kind"), "錯誤類型"),
        (("topics", 6, "claims", 0, "quote_verification"), "NO_CLAIMS"),
        (("topics", 6, "claims", 0, "citations", 0, "ref"), "SSP-999#/fields/summary"),
        (("topics", 6, "claims", 0, "citations", 0, "source_entry_sha256"), "0" * 64),
        (("topics", 6, "claims", 0, "citations", 0, "quote_sha256"), "0" * 64),
        (("topics", 6, "claims", 0, "citations", 0, "verifier_version"), "v0"),
        (("topics", 6, "claims", 0, "citations", 0, "offset_source"), "model"),
        (("response_metadata", "usage", "cached_input_tokens"), 21),
        (("response_metadata", "runtime_warning_count"), True),
        (("response_metadata", "runtime_warning_count"), -1),
        (("response_metadata", "response_model_source"), "任意錯誤原文"),
        (("response_metadata", "runtime_warnings"), [{"id": "item-1", "category": "原始錯誤"}]),
        (("response_metadata", "runtime_warnings"), "錯誤型別"),
        (("response_metadata", "raw_usage"), {"input_tokens": False}),
    ]
    for key in ("source_count", "topic_count", "claim_count"):
        for value in (True, False, 7.0, "7", -1, 99):
            edits.append(((key,), value))
    for key in ("authority_attested", "downstream_eligible", "published"):
        for value in (True, 0, None, "false"):
            edits.append(((key,), value))
    for key in ("offset_bytes", "length_bytes"):
        for value in (True, -1, 1.0, "1", 10**9):
            edits.append((("topics", 6, "claims", 0, "citations", 0, key), value))
    for key in ("input_tokens", "cached_input_tokens", "output_tokens"):
        for value in (True, -1, 1.0, "1"):
            edits.append((("response_metadata", "usage", key), value))
    for path, value in edits:
        bad = copy.deepcopy(result)
        node = bad
        for key in path[:-1]:
            node = node[key]
        node[path[-1]] = value
        yield str((path, value)), copy.deepcopy(request), bad
    for path in ((), ("topics", 6), ("topics", 6, "claims", 0),
                 ("topics", 6, "claims", 0, "citations", 0), ("response_metadata", "usage")):
        node = result
        for key in path:
            node = node[key]
        for field in (*node, "額外欄位"):
            bad = copy.deepcopy(result)
            target = bad
            for key in path:
                target = target[key]
            if field == "額外欄位":
                target[field] = "不得外洩原文"
            else:
                del target[field]
            yield str((path, field)), copy.deepcopy(request), bad
    for field in ("usage", "response_model_source", "runtime_warning_count"):
        bad = copy.deepcopy(result)
        del bad["response_metadata"][field]
        yield field, copy.deepcopy(request), bad
    for value in (None, [], {**request, "額外欄位": "不得外洩"},
                  {key: value for key, value in request.items() if key != "schema"},
                  {**request, "max_output_tokens": True}, {**request, "input": "其他來源"}):
        yield "請求不符", value, copy.deepcopy(result)


class SyntheticModelTest(unittest.TestCase):
    def test_saved_valid_proposals_proof_and_purity(self):
        request = prepare_fixed_synthetic("test-model")["request"]
        result = run_fixed_synthetic(FakeClient(), "test-model")
        before = copy.deepcopy((request, result))
        proposals = validate_saved_synthetic(request, result)
        self.assertEqual(7, len(proposals))
        for item, topic in zip(proposals, prepare_fixed_synthetic("test-model")["topics"]):
            proposal, evidence = item["proposal"], item["evidence"]
            self.assertEqual(topic["catalog"][0]["refs"][0]["text"], proposal["title"])
            self.assertEqual(("DEMO", "固定合成模型"), (proposal["scope"], proposal["proposer"]))
            self.assertEqual("fixed-model-" + result["request_digest"] + "-" + topic["group_id"],
                             proposal["idempotency_key"])
            self.assertEqual("\n\n".join(claim["text"] for claim in evidence["claims"]), proposal["body"])
            self.assertEqual({"claims", "unknowns", "model_info"}, set(evidence))
            self.assertEqual({"text", "kind", "evidence"}, set(evidence["claims"][0]))
            citation = evidence["claims"][0]["evidence"][0]
            self.assertEqual({"ref", "quote", "source_entry_sha256"}, set(citation))
            self.assertEqual([{"ref": citation["ref"], "digest": citation["source_entry_sha256"]}],
                             proposal["source_refs"])
        self.assertEqual(before, (request, result))
        proposals[0]["evidence"]["model_info"]["usage"]["input_tokens"] = 0
        self.assertEqual(before, (request, result))

    def test_saved_bad_contracts_fail_closed(self):
        for label, request, result in invalid_saved_runs():
            with self.subTest(label=label), self.assertRaises(SyntheticRejected) as raised:
                validate_saved_synthetic(request, result)
            self.assertEqual("固定合成產物驗證失敗", str(raised.exception))

    def test_saved_warning_projection_and_metadata_injection(self):
        request = prepare_fixed_synthetic("test-model")["request"]
        result = run_fixed_synthetic(FakeClient(warnings=1), "test-model")
        metadata = result["response_metadata"]
        metadata.update(response_id="不得外洩識別原文", response_model="不得外洩模型原文",
                        runtime_warnings=[{"id": "private-warning-id", "category": "NETWORK"}])
        info = validate_saved_synthetic(request, result)[0]["evidence"]["model_info"]
        self.assertEqual({"model", "provider", "response_model_source", "usage",
                          "runtime_warning_count", "runtime_warnings"}, set(info))
        self.assertEqual(("test-model", "codex", [{"category": "NETWORK"}]),
                         (info["model"], info["provider"], info["runtime_warnings"]))
        self.assertNotIn("不得外洩", json.dumps(info, ensure_ascii=False))
        self.assertNotIn("private-warning-id", json.dumps(info))
        for field in ("runtime_events", "reasoning", "stderr", "error"):
            bad = copy.deepcopy(result)
            bad["response_metadata"][field] = "不得外洩"
            with self.subTest(field=field), self.assertRaises(SyntheticRejected):
                validate_saved_synthetic(request, bad)
        metadata["runtime_warnings"][0]["message"] = "不得外洩"
        with self.assertRaises(SyntheticRejected):
            validate_saved_synthetic(request, result)

    def test_saved_zero_claims_skip_and_source_refs_deduplicate(self):
        request = prepare_fixed_synthetic("test-model")["request"]
        def empty(payload):
            for topic in payload["topics"]:
                topic["analysis"]["claims"] = []
        result = run_fixed_synthetic(FakeClient(mutate=empty), "test-model")
        self.assertEqual([], validate_saved_synthetic(request, result))
        def duplicate(payload):
            for topic in payload["topics"]:
                topic["analysis"]["claims"] *= 2
            payload["topics"][0]["analysis"]["claims"] = []
        result = run_fixed_synthetic(FakeClient(mutate=duplicate), "test-model")
        proposals = validate_saved_synthetic(request, result)
        self.assertEqual(6, len(proposals))
        self.assertTrue(all(len(item["proposal"]["source_refs"]) == 1 for item in proposals))

    def test_fixed_existing_groups_schema_and_source_bounds(self):
        prepared = prepare_fixed_synthetic("test-model")
        self.assertEqual((12, 7, 2), (prepared["source_count"], prepared["topic_count"], len(prepared["excluded"])))
        self.assertEqual([2, 2, 2, 1, 1, 1, 1], sorted(
            (len(topic["issue_keys"]) for topic in prepared["topics"]), reverse=True))
        self.assertFalse(prepared["published"])
        self.assertFalse(prepared["downstream_eligible"])
        self.assertEqual(16_800, prepared["request"]["max_output_tokens"])
        self.assertEqual(prepared, json.loads(json.dumps(prepared)))
        self.assertEqual(prepared, prepare_fixed_synthetic("test-model"))
        for model in ("", None, "chatgpt-web/gpt-6-sol", "a model"):
            with self.subTest(model=model), self.assertRaises(SyntheticRejected):
                prepare_fixed_synthetic(model)

    def test_one_call_verifies_all_seven_and_preserves_metadata(self):
        client = FakeClient()
        report = run_fixed_synthetic(client, "test-model")
        self.assertEqual(1, len(client.calls))
        self.assertEqual((7, 7), (report["topic_count"], report["claim_count"]))
        self.assertEqual("COMPLETED_UNREVIEWED", report["status"])
        self.assertTrue(all(row["state"] == "UNREVIEWED" and row["quote_verification"] == "MATCHED"
                            for row in report["topics"]))
        self.assertTrue(all(claim["citations"][0]["quote_sha256"] for topic in report["topics"]
                            for claim in topic["claims"]))
        self.assertEqual(20, report["response_metadata"]["usage"]["input_tokens"])
        self.assertIsNone(report["cost_usd"])
        self.assertFalse(report["authority_attested"])
        self.assertFalse(report["published"])
        self.assertEqual("REVIEW_REQUIRED_WITH_RUNTIME_WARNING",
                         run_fixed_synthetic(FakeClient(warnings=1), "test-model")["status"])

    def test_missing_duplicate_extra_topic_and_cross_topic_quote_fail_without_retry(self):
        mutations = (
            lambda p: p["topics"].pop(),
            lambda p: p["topics"].append(copy.deepcopy(p["topics"][0])),
            lambda p: p["topics"][-1].update(topic_id=p["topics"][0]["topic_id"]),
            lambda p: p["topics"][0].update(topic_id="not-in-fixed-topics"),
            lambda p: p["topics"][0]["analysis"]["claims"][0]["evidence"][0].update(quote="引文不存在於原文。"),
            lambda p: p["topics"][-1]["analysis"]["claims"][0].update(
                evidence=copy.deepcopy(p["topics"][0]["analysis"]["claims"][0]["evidence"])),
            lambda p: p.update(extra="unexpected"),
        )
        for index, mutate in enumerate(mutations):
            client = FakeClient(mutate)
            with self.subTest(index=index), self.assertRaises(SyntheticRejected) as raised:
                run_fixed_synthetic(client, "test-model")
            self.assertEqual(1, len(client.calls))
            self.assertEqual(20, raised.exception.evidence["usage"]["input_tokens"])

    def test_changed_fixture_never_calls_model(self):
        client = FakeClient()
        with tempfile.TemporaryDirectory() as root:
            changed = Path(root) / "changed.json"
            changed.write_bytes(FIXTURE.read_bytes() + b"\n")
            with patch("synthetic_model.FIXTURE", changed), self.assertRaises(SyntheticRejected):
                run_fixed_synthetic(client, "test-model")
        self.assertEqual([], client.calls)

    def test_model_failure_preserves_safe_evidence_and_zero_claims_is_not_success(self):
        class Failed:
            def complete(self, **_request):
                raise CodexUnavailable("CODEX_TIMEOUT", {"usage": {"input_tokens": 9}, "model_calls": 1})

        with self.assertRaises(CodexUnavailable) as raised:
            run_fixed_synthetic(Failed(), "test-model")
        self.assertEqual(9, raised.exception.evidence["usage"]["input_tokens"])
        report = run_fixed_synthetic(FakeClient(lambda p: [row["analysis"].update(claims=[])
                                                          for row in p["topics"]]), "test-model")
        self.assertEqual(("NO_SUPPORTED_CLAIMS", 0), (report["status"], report["claim_count"]))

    def test_cli_default_is_offline_fresh_private_output_and_source_override_rejected(self):
        cli = Path(__file__).resolve().parents[1] / "bin/knowledge_model_demo.py"
        with tempfile.TemporaryDirectory() as root:
            output = Path(root) / "prepared"
            command = [sys.executable, "-B", str(cli), "--model", "test-model", "--output", str(output)]
            result = subprocess.run(command, capture_output=True, text=True, check=False)
            self.assertEqual(0, result.returncode, result.stderr)
            self.assertFalse(json.loads(result.stdout)["model_called"])
            self.assertEqual(0o700, output.stat().st_mode & 0o777)
            self.assertEqual(0o600, (output / "request.json").stat().st_mode & 0o777)
            before = (output / "request.json").read_bytes()
            self.assertEqual(2, subprocess.run(command, capture_output=True).returncode)
            self.assertEqual(before, (output / "request.json").read_bytes())
            other = Path(root) / "other"
            command[command.index(str(output))] = str(other)
            self.assertEqual(2, subprocess.run([*command, "--source", str(FIXTURE)], capture_output=True).returncode)
            self.assertFalse(other.exists())

    def test_cli_native_adapter_success_invalid_quote_and_exit_failure_receipts(self):
        cli = Path(__file__).resolve().parents[1] / "bin/knowledge_model_demo.py"
        for fault in ("success", "quote", "exit"):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory() as root:
                endpoint = Path(root) / "fake-codex"
                program = "#!" + sys.executable + "\n" + """import json,sys
prompt=sys.stdin.read()
data=json.loads(prompt[prompt.index('{"mode":"FIXED_SYNTHETIC_ONLY"'):])
topics=[]
for topic in data['topics']:
    ref=next(r for source in topic['source_entries'] for r in source['refs'] if len(r['text'])>=6)
    topics.append({'topic_id':topic['topic_id'],'analysis':{'relationship':'single','claims':[
        {'kind':'observation','text':'合成來源的待審觀察。','evidence':[{'ref':ref['ref'],'quote':ref['text'][:120]}]}],
        'unknowns':[]}})
""" + f"fault={fault!r}\n" + """if fault=='quote':topics[-1]['analysis']['claims'][0]['evidence'][0]['quote']='不存在的逐字引文。'
events=[{'type':'thread.started','thread_id':'test-thread'},{'type':'turn.started'},
        {'type':'item.completed','item':{'type':'agent_message','id':'item-1','text':json.dumps({'topics':topics},ensure_ascii=False)}},
        {'type':'turn.completed','usage':{'input_tokens':60,'cached_input_tokens':0,'output_tokens':30}}]
print('不得保存的stderr原文',file=sys.stderr)
for event in events:print(json.dumps(event,ensure_ascii=False),flush=True)
sys.exit(7 if fault=='exit' else 0)
"""
                endpoint.write_text(program, encoding="utf-8")
                endpoint.chmod(0o700)
                output = Path(root) / "run"
                result = subprocess.run([sys.executable, "-B", str(cli), "--model", "test-model",
                                         "--endpoint", str(endpoint), "--output", str(output),
                                         "--allow-synthetic-call"], capture_output=True, text=True, check=False)
                self.assertEqual(0 if fault == "success" else 3, result.returncode, result.stderr)
                receipt = json.loads((output / "result.json").read_text())
                self.assertEqual(60, receipt["response_metadata"]["usage"]["input_tokens"])
                self.assertTrue(json.loads(result.stdout)["model_called"])
                self.assertNotIn("不得保存的stderr原文", json.dumps(receipt, ensure_ascii=False))
                self.assertEqual(0o600, (output / "result.json").stat().st_mode & 0o777)
                if fault == "success":
                    self.assertEqual(("COMPLETED_UNREVIEWED", 7), (receipt["status"], receipt["claim_count"]))
                else:
                    self.assertEqual("MODEL_RUN_FAILED", receipt["status"])
                    self.assertNotIn("topics", receipt)


if __name__ == "__main__":
    unittest.main()
