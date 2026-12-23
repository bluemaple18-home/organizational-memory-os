"""以既有假 CUA、真 HTTP 與同 Store 驗查用收件及有界評估。"""

import json
from pathlib import Path
import selectors
import subprocess
import sys
import unittest

import test_cua_permissions as cua_tests
from test_company_host import load_server, TOKENIZER
from test_knowledge_evaluation import FakeEvaluationClient


class CuaUsageHTTPTest(unittest.TestCase):
    def setUp(self):
        self.helper = cua_tests.CuaGroupHTTPTest()
        self.addCleanup(self.helper.doCleanups)
        self.helper.setUp()
        self.helper.stop()
        self.helper.state["evaluation_allowed"] = True
        self.helper.save_state()
        self.start()

    def start(self):
        helper = self.helper
        helper.process = subprocess.Popen([sys.executable, "-B", str(Path(__file__).resolve()),
            "--serve-usage-fixture", str(helper.directory / "store"), str(helper.authority_path), str(TOKENIZER)],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        with selectors.DefaultSelector() as selector:
            selector.register(helper.process.stdout, selectors.EVENT_READ)
            self.assertTrue(selector.select(timeout=10), "查用 HTTP 入口未就緒")
            line = helper.process.stdout.readline()
        self.assertTrue(line, "查用 HTTP 子程序啟動失敗")
        helper.url = "http://127.0.0.1:" + str(json.loads(line)["address"][1])

    def query(self, key="request", token="cua-rd", query="權限驗收"):
        status, result = self.helper.query(token, request_id=key, query=query)
        self.assertEqual(200, status)
        return result["receipt"]

    def case(self, receipt, outcome="VERIFYING", revision=1):
        choices = [{"id": row["id"], "revision": row["revision"], "selected_sections": row["sections"]}
                   for row in receipt["reply_metadata"]["result_versions"]]
        adopted = outcome in ("VERIFYING", "SOLVED", "UNSOLVED") and bool(choices)
        return {"query_id": receipt["query_id"], "reply_id": receipt["reply_id"], "expected_revision": revision,
                "outcome": outcome, "notes": "合成回報，實作證據尚未核驗", "reason": "驗收案例",
                "used": choices[:1] if adopted else [], "unused": choices[1:] if adopted else choices,
                "evidence": [{"kind": "SELF_REPORTED", "refs": ["CUA-test-result"], "notes": "同仁自述"}]}

    def report(self, cases, key="report", token="cua-rd"):
        return self.helper.request("/api/usage-report", token, {"report_id": key, "cases": cases})

    def evaluate(self, receipt, key="evaluation", token="cua-rd", **extra):
        return self.helper.request("/api/usage-evaluation", token,
            {"attempt_id": key, "query_id": receipt["query_id"], **extra})

    def test_pending_final_revision_no_hit_and_restart_keep_exact_receipts(self):
        hit, nohit = self.query(), self.query("nohit", query="不存在的火星制度")
        self.assertEqual(2, self.helper.request("/api/usage?status=PENDING")[1]["pending"])
        progress = self.case(hit)
        self.assertEqual(200, self.report([progress])[0])
        self.assertEqual(2, self.helper.request("/api/usage")[1]["pending"])
        final = self.case(hit, "SOLVED", 2)
        no_result = self.case(nohit, "NO_USABLE_KNOWLEDGE")
        self.assertEqual(404, self.report([final, {**no_result, "reason": ""}], "invalid-batch")[0])
        self.assertEqual(2, self.helper.request("/api/usage")[1]["pending"])
        status, saved = self.report([final, no_result], "final")
        self.assertEqual(200, status)
        self.assertFalse(saved["receipt"]["cases"][0]["evidence_verified"])
        self.helper.stop()
        self.start()
        status, replay = self.report([final, no_result], "final")
        self.assertEqual(200, status)
        self.assertEqual(saved["receipt"], replay["receipt"])
        listing = self.helper.request("/api/usage?status=COMPLETE")[1]
        self.assertEqual((2, 0, 1), (listing["count"], listing["pending"], listing["reported_solved"]))
        self.assertEqual(2, len(next(row for row in listing["items"] if row["query_id"] == hit["query_id"])["history"]))

    def test_owner_identity_scope_and_batch_validation_do_not_cross_people(self):
        mine, other = self.query(), self.query("other", "cua-finance")
        self.assertEqual(1, self.helper.request("/api/usage", "cua-rd")[1]["count"])
        self.assertEqual(1, self.helper.request("/api/usage", "cua-finance")[1]["count"])
        before = self.helper.store.path.read_bytes()
        self.assertEqual(404, self.report([self.case(mine), self.case(other)])[0])
        self.assertEqual(before, self.helper.store.path.read_bytes())
        self.assertEqual(400, self.helper.request("/api/usage?identity=employee-finance")[0])
        self.assertEqual(400, self.helper.request("/api/usage?status=PENDING&status=COMPLETE")[0])
        self.assertEqual(400, self.helper.request("/api/usage-report", payload={"report_id": "x", "cases": [], "identity": "employee-finance"})[0])
        self.assertEqual(404, self.evaluate(other)[0])
        self.assertEqual(400, self.evaluate(mine, model="caller-model")[0])
        self.assertEqual(400, self.evaluate(mine, "   ")[0])

    def test_disabled_identity_and_cua_failure_do_not_write_reports(self):
        receipt = self.query()
        before = self.helper.store.path.read_bytes()
        self.helper.state["identities"]["cua-rd"]["active"] = False
        self.helper.save_state()
        self.assertEqual(401, self.report([self.case(receipt)])[0])
        self.assertEqual(401, self.helper.request("/api/usage")[0])
        self.helper.state["unavailable"] = True
        self.helper.save_state()
        self.assertEqual(503, self.report([self.case(receipt)])[0])
        self.assertEqual(before, self.helper.store.path.read_bytes())

    def test_evaluation_uses_trusted_model_policy_and_is_not_recalled_on_replay(self):
        receipt = self.query()
        self.assertEqual(200, self.report([self.case(receipt, "SOLVED")])[0])
        status, evaluated = self.evaluate(receipt)
        self.assertEqual(200, status)
        self.assertEqual("UNKNOWN", evaluated["attempts"][0]["result"]["implementation_result"])
        self.assertEqual("REVIEW_REQUIRED", evaluated["improvement_candidates"][0]["disposition"])
        self.assertFalse(evaluated["improvement_candidates"][0]["applied"])
        self.helper.stop()
        self.start()
        self.assertEqual(evaluated["attempts"], self.evaluate(receipt)[1]["attempts"])
        calls = self.helper.directory / "model-calls.jsonl"
        self.assertEqual(1, len(calls.read_text().splitlines()))
        self.helper.state["evaluation_allowed"] = False
        self.helper.save_state()
        self.assertEqual(403, self.evaluate(receipt, "denied")[0])
        self.assertEqual(1, len(calls.read_text().splitlines()))

    def test_revoked_historical_source_cannot_reappear_in_model_or_old_evaluation(self):
        receipt = self.query()
        self.assertEqual(200, self.evaluate(receipt)[0])
        self.helper.state["identities"]["cua-rd"]["groups"] = ["staff"]
        self.helper.save_state()
        status, replay = self.evaluate(receipt)
        self.assertEqual((404, "NOT_FOUND"), (status, replay["status"]))
        self.assertNotIn("權限驗收正文 rd", json.dumps(replay, ensure_ascii=False))
        self.assertEqual(200, self.evaluate(receipt, "after-revoke")[0])
        calls = [json.loads(line) for line in (self.helper.directory / "model-calls.jsonl").read_text().splitlines()]
        self.assertEqual(2, len(calls))
        self.assertNotIn("權限驗收正文 rd", json.dumps(calls[-1], ensure_ascii=False))
        self.assertIn("權限驗收正文 common", json.dumps(calls[-1], ensure_ascii=False))

    def test_old_reply_keeps_its_version_and_checks_old_and_current_source_permissions(self):
        receipt = self.query()
        original_id = self.helper.ids["rd"]
        self.helper.propose("new-rd", "CUA-common", supersedes=original_id)
        status, result = self.evaluate(receipt)
        self.assertEqual(200, status)
        calls = self.helper.directory / "model-calls.jsonl"
        packet = json.loads(json.loads(calls.read_text().splitlines()[-1])["input"])
        old = [entry for entry in packet["sources"] if entry.get("knowledge_id") == original_id]
        self.assertTrue(old)
        self.assertTrue(all(entry["revision"] == 2 for entry in old))
        self.assertTrue(all(entry["current_state"] == "SUPERSEDED" for entry in old))
        self.helper.state["identities"]["cua-rd"]["groups"] = ["staff"]
        self.helper.save_state()
        self.assertEqual(200, self.evaluate(receipt, "old-source-revoked")[0])
        packet = json.loads(json.loads(calls.read_text().splitlines()[-1])["input"])
        self.assertFalse(any(entry.get("knowledge_id") == original_id for entry in packet["sources"]))

    def test_unconfigured_evaluation_rejects_without_persisting_attempt(self):
        self.helper.stop()
        self.helper.start()
        receipt = self.query()
        before = self.helper.store.path.read_bytes()
        status, result = self.evaluate(receipt)
        self.assertEqual((503, "EVALUATION_UNAVAILABLE"), (status, result["status"]))
        self.assertEqual(before, self.helper.store.path.read_bytes())

    def test_model_use_outage_and_revocation_are_not_reported_as_success(self):
        receipt = self.query()
        self.helper.state["evaluation_outage"] = True
        self.helper.save_state()
        before = self.helper.store.path.read_bytes()
        status, error = self.evaluate(receipt)
        self.assertEqual((503, "MODEL_USE_UNAVAILABLE"), (status, error["status"]))
        self.assertEqual(before, self.helper.store.path.read_bytes())
        self.helper.state["evaluation_outage"] = False
        self.helper.state["revoke_use_during_model"] = True
        self.helper.save_state()
        self.assertEqual(403, self.evaluate(receipt, "use-revoked-during-model")[0])
        self.assertEqual(1, len((self.helper.directory / "model-calls.jsonl").read_text().splitlines()))

    def test_report_storage_faults_return_retryable_status_and_keep_original_receipt(self):
        for stage in ("before_replace", "after_replace"):
            with self.subTest(stage=stage):
                receipt = self.query(stage)
                case = self.case(receipt, "SOLVED")
                self.helper.state["save_fault"] = {"stage": stage, "remaining": 1}
                self.helper.save_state()
                status, error = self.report([case], stage)
                self.assertEqual(503, status)
                self.assertEqual("SERVICE_UNAVAILABLE", error["status"])
                self.assertEqual(stage == "after_replace", error["outcome_unknown"])
                status, accepted = self.report([case], stage)
                self.assertEqual(200, status)
                self.assertEqual(accepted["receipt"], self.report([case], stage)[1]["receipt"])
                row = next(row for row in self.helper.request("/api/usage")[1]["items"]
                           if row["query_id"] == receipt["query_id"])
                self.assertEqual(1, len(row["history"]))

    def test_evaluation_storage_faults_do_not_repeat_model_calls_or_invent_completion(self):
        calls = self.helper.directory / "model-calls.jsonl"
        for stage in ("before_replace", "after_replace"):
            for save_number in (1, 2):
                key = stage + str(save_number)
                with self.subTest(stage=stage, save_number=save_number):
                    receipt = self.query(key)
                    before = len(calls.read_text().splitlines()) if calls.exists() else 0
                    self.helper.state["save_fault"] = {"stage": stage, "remaining": save_number}
                    self.helper.save_state()
                    status, error = self.evaluate(receipt, key)
                    self.assertEqual(503, status)
                    self.assertEqual(stage == "after_replace", error["outcome_unknown"])
                    status, replay = self.evaluate(receipt, key)
                    self.assertEqual(200, status)
                    expected_calls = 0 if stage == "after_replace" and save_number == 1 else 1
                    after = len(calls.read_text().splitlines()) if calls.exists() else 0
                    self.assertEqual(expected_calls, after - before)
                    pending = (stage == "after_replace" and save_number == 1
                               or stage == "before_replace" and save_number == 2)
                    self.assertEqual(pending, replay["attempts"][0]["finished_at"] is None)
                    if pending:
                        self.assertIsNone(replay["attempts"][0]["result"])
                    self.assertEqual(replay["attempts"], self.evaluate(receipt, key)[1]["attempts"])
                    self.assertEqual(after, len(calls.read_text().splitlines()) if calls.exists() else 0)

    def test_partial_source_authority_failure_stops_before_intake_or_model(self):
        receipt = self.query()
        before = self.helper.store.path.read_bytes()
        self.helper.state["source_outage_ref"] = "CUA-rd"
        self.helper.state["source_outage_every"] = 2
        self.helper.save_state()
        status, error = self.evaluate(receipt, "partial-source-outage")
        self.assertEqual((503, "CUA_SOURCE_UNAVAILABLE"), (status, error["status"]))
        calls = self.helper.directory / "model-calls.jsonl"
        self.assertFalse(calls.exists())
        self.assertEqual(before, self.helper.store.path.read_bytes())


if __name__ == "__main__" and len(sys.argv) > 1 and sys.argv[1] == "--serve-usage-fixture":
    module = load_server()
    store, path, tokenizer = sys.argv[2:]
    authority = cua_tests.FakeCuaAuthority(path)
    original_readable = authority.readable_sources
    source_checks = [0]
    def readable(principal, sources):
        data = authority._data()
        if any(source["ref"] == data.get("source_outage_ref") for source in sources):
            source_checks[0] += 1
            if source_checks[0] % data.get("source_outage_every", 1) == 0:
                raise cua_tests.HostRejected(503, "CUA_SOURCE_UNAVAILABLE")
        return original_readable(principal, sources)
    authority.readable_sources = readable
    def storage_fault(stage):
        data = authority._data()
        fault = data.get("save_fault", {})
        if fault.get("stage") == stage and fault.get("remaining", 0) > 0:
            fault["remaining"] -= 1
            Path(path).write_text(json.dumps(data))
            if fault["remaining"] == 0:
                raise OSError("合成保存故障")
    original_store = module.CompanyStore
    module.CompanyStore = lambda directory: original_store(directory, fault=storage_fault)
    class RecordingClient(FakeEvaluationClient):
        def complete(self, **request):
            with (Path(path).parent / "model-calls.jsonl").open("a") as output:
                output.write(json.dumps(request, ensure_ascii=False) + "\n")
            result = super().complete(**request)
            data = authority._data()
            if data.get("revoke_use_during_model"):
                data["evaluation_allowed"] = False
                Path(path).write_text(json.dumps(data))
            return result
    def authorize(principal, _request):
        authority.current(principal)
        data = authority._data()
        if data.get("evaluation_outage"):
            raise cua_tests.HostRejected(503, "MODEL_USE_UNAVAILABLE")
        return data.get("evaluation_allowed") is True
    raise SystemExit(module.main(["--store", store, "--scope", "COMPANY", "--tokenizer", tokenizer, "--port", "0"],
        authority=authority, evaluation_client=RecordingClient(), evaluation_model="synthetic-evaluation",
        evaluation_authorize=authorize))
elif __name__ == "__main__":
    unittest.main()
