"""公司查用受理、必回報與同 Store 中斷恢復；僅合成資料。"""

import copy
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier

from company_store import CompanyStore, StoreRejected
from test_knowledge_test_server import server_module


class KnowledgeUsageTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.demo = server_module.create_demo(Path(self.temp.name) / "store")

    def tearDown(self):
        self.temp.cleanup()

    def query(self, request_id="query-1", query="通知信", token="demo-submitter"):
        return self.demo.accept_query({"request_id": request_id, "scope": "DEMO", "task_ref": "任務一", "query": query}, token)

    def case(self, response, outcome="VERIFYING", *, used=True):
        receipt = response["receipt"]
        results = receipt["reply_metadata"]["result_versions"]
        selections = [{"id": row["id"], "revision": row["revision"], "selected_sections": row["sections"]} for row in results]
        return {"query_id": receipt["query_id"], "reply_id": receipt["reply_id"], "expected_revision": 1,
                "outcome": outcome, "notes": "依本次紀錄回報，尚未核對證據。", "reason": "尚待驗證",
                "used": selections[:1] if used else [], "unused": selections[1:] if used else selections,
                "evidence": [{"kind": "SELF_REPORTED", "refs": ["DEMO-task-1"], "notes": "同仁回報"}]}

    def report(self, case, report_id="report-1", token="demo-submitter"):
        return self.demo.usage_report({"report_id": report_id, "cases": [case]}, token)

    def test_first_reply_saved_retry_keeps_ids_and_never_resends_body(self):
        first = self.query()
        self.assertIn("reply", first)
        self.assertTrue(first["reply"]["trace_persisted"])
        self.assertEqual(first["receipt"]["query_id"], first["reply"]["query_id"])
        with patch.object(self.demo, "retrieve", side_effect=AssertionError("重送不再查正文")):
            repeated = self.query()
        self.assertEqual(first["receipt"], repeated["receipt"])
        self.assertNotIn("reply", repeated)
        self.assertEqual(1, self.demo.usage("demo-owner")["count"])
        with self.assertRaises(StoreRejected):
            self.query(query="其他問題")

    def test_hit_and_no_hit_both_pending_and_identity_isolation(self):
        self.query()
        empty = self.query("query-empty", "不存在的火星制度")
        other = self.query("query-1", token="demo-reader")
        self.assertEqual("NO_TRUSTED_ANSWER", empty["reply"]["status"])
        self.assertEqual(2, self.demo.usage("demo-submitter")["pending"])
        self.assertEqual(1, self.demo.usage("demo-reader")["count"])
        self.assertEqual(3, self.demo.usage("demo-owner")["count"])
        self.assertNotEqual(other["receipt"]["query_id"], empty["receipt"]["query_id"])
        with self.assertRaises(StoreRejected):
            self.report(self.case(empty, "NO_USABLE_KNOWLEDGE", used=False), token="demo-reader")
        self.assertNotIn('"context":', json.dumps(self.demo.usage("demo-owner")))

    def test_progress_final_revision_and_replay_preserve_one_case(self):
        query = self.query()
        progress = self.case(query)
        received = self.report(progress)
        self.assertEqual("PENDING", received["receipt"]["cases"][0]["status"])
        final = {**progress, "expected_revision": 2, "outcome": "UNSOLVED"}
        self.report(final, "report-2")
        improved = {**final, "expected_revision": 3, "outcome": "SOLVED",
                    "used_at": "2026-12-15T11:00:00+08:00", "verified_at": None}
        self.report(improved, "report-3")
        self.assertEqual(received["receipt"], self.report(progress)["receipt"])
        row = self.demo.usage("demo-submitter")["items"][0]
        self.assertEqual(("COMPLETE", 4, 3), (row["status"], row["revision"], len(row["history"])))
        self.assertEqual("UNSOLVED", row["history"][1]["case"]["outcome"])
        self.assertEqual("REPORTED", row["latest"]["result_basis"])
        self.assertFalse(row["latest"]["evidence_verified"])
        self.assertEqual(1, self.demo.usage("demo-submitter")["reported_solved"])
        with self.assertRaises(StoreRejected):
            self.report({**progress, "notes": "不同內容"})
        with self.assertRaises(StoreRejected):
            self.report(final, "new-stale")

    def test_batch_atomic_missing_case_remains_pending_and_no_fake_success(self):
        first, second = self.query(), self.query("query-2")
        bad = self.case(second, "NOT_ADOPTED", used=False)
        bad["reason"] = ""
        with self.assertRaises(StoreRejected):
            self.demo.usage_report({"report_id": "batch", "cases": [self.case(first, "SOLVED"), bad]}, "demo-submitter")
        self.assertEqual(2, self.demo.usage("demo-submitter")["pending"])
        self.report(self.case(first, "SOLVED", used=False))
        listing = self.demo.usage("demo-submitter")
        self.assertEqual((1, 0), (listing["pending"], listing["reported_solved"]))
        self.report(self.case(second, "NOT_ADOPTED", used=False), "report-2")
        self.assertEqual(0, self.demo.usage("demo-submitter")["pending"])

    def test_no_result_reason_closeout_and_later_followup(self):
        query = self.query(query="不存在的火星制度")
        case = self.case(query, "NO_USABLE_KNOWLEDGE", used=False)
        with self.assertRaises(StoreRejected):
            self.report({**case, "reason": ""})
        with self.assertRaises(StoreRejected):
            self.report({**case, "outcome": "CLOSED_UNVERIFIED"})
        case.update(outcome="CLOSED_UNVERIFIED", explicit_closeout={
            "query_id": case["query_id"], "reply_id": case["reply_id"], "evidence_ref": "DEMO-task-1", "notes": "使用者明示本案收尾"})
        self.report(case)
        self.assertEqual(0, self.demo.usage("demo-submitter")["pending"])
        followup = {**case, "expected_revision": 2, "outcome": "VERIFYING"}
        followup.pop("explicit_closeout")
        self.report(followup, "resumed")
        self.assertEqual(1, self.demo.usage("demo-submitter")["pending"])

    def test_exact_selection_and_reported_times_are_not_coerced(self):
        query = self.query()
        case = self.case(query)
        invalid = copy.deepcopy(case)
        invalid["used"][0]["selected_sections"][0]["start"] = False
        with self.assertRaises(StoreRejected):
            self.report(invalid)
        for value in ("無時間", "2026-12-15T11:00:00", True):
            with self.assertRaises(StoreRejected):
                self.report({**case, "used_at": value})
        changed = copy.deepcopy(case)
        changed["used"][0]["revision"] += 1
        with self.assertRaises(StoreRejected):
            self.report(changed)

    def test_v2_use_survives_v3_publication_without_changing_knowledge_or_weekly(self):
        query = self.query(query="DEMO-1")
        row_id = query["reply"]["results"][0]["id"]
        row = self.demo.get(row_id, "demo-submitter")
        aspect = row["aspects"][0]
        update = self.demo.store.propose_aspect_reply(id=row_id, scope="DEMO", expected_revision=2,
            aspect_id=aspect["id"], body="新版維運說明", source_refs=aspect["source_refs"], proposer="修訂者")
        self.demo.store.review(id=update["id"], scope="DEMO", expected_revision=1, reviewer="Owner", decision="APPROVE")
        before = json.loads(self.demo.store.path.read_text())["records"]
        self.report(self.case(query, "SOLVED"))
        saved = self.demo.usage("demo-submitter")["items"][0]
        self.assertEqual(2, saved["latest"]["used"][0]["revision"])
        self.assertEqual(before, json.loads(self.demo.store.path.read_text())["records"])
        self.assertNotIn("weekly", json.dumps(saved))

    def test_save_failure_and_process_crash_reconcile_same_receipt(self):
        query = self.query()
        case = self.case(query, "SOLVED")
        payload = {"report_id": "crash-report", "cases": [case]}
        directory = str(self.demo.store.directory)
        script = """import json,sys,os
from pathlib import Path
from company_store import CompanyStore
packet=json.loads(sys.stdin.read())
def fault(stage):
 if stage==packet['stage']:os._exit(73)
CompanyStore(Path(packet['directory']),fault=fault).report_usage(identity='示範同仁',scope='DEMO',payload=packet['payload'])
"""
        for stage in ("before_replace", "after_replace"):
            result = subprocess.run([sys.executable, "-B", "-c", script], input=json.dumps({
                "stage": stage, "directory": directory, "payload": payload}), text=True, capture_output=True,
                env={"PYTHONPATH": str(Path(__file__).parent)}, timeout=20)
            self.assertEqual(73, result.returncode, result.stderr)
            self.demo.store = CompanyStore(Path(directory))
            self.assertEqual(1 if stage == "before_replace" else 0, self.demo.usage("demo-submitter")["pending"])
        receipt = self.demo.usage_report(payload, "demo-submitter")
        self.assertTrue(receipt["replayed"])
        self.assertEqual(1, len(self.demo.usage("demo-submitter")["items"][0]["history"]))

    def test_query_crash_before_and_after_replace_never_creates_two_cases(self):
        reply = self.demo.retrieve("通知信", "demo-submitter")
        script = """import json,sys,os
from pathlib import Path
from company_store import CompanyStore
p=json.loads(sys.stdin.read())
def fault(stage):
 if stage==p['stage']:os._exit(73)
CompanyStore(Path(p['directory']),fault=fault).accept_query(request_id='crash-query',identity='示範同仁',group='研發',scope='DEMO',task_ref='任務',query='通知信',retrieve_reply=lambda:p['reply'])
"""
        for stage in ("before_replace", "after_replace"):
            result = subprocess.run([sys.executable, "-B", "-c", script], input=json.dumps({
                "stage": stage, "directory": str(self.demo.store.directory), "reply": reply}), text=True, capture_output=True,
                env={"PYTHONPATH": str(Path(__file__).parent)}, timeout=20)
            self.assertEqual(73, result.returncode, result.stderr)
            self.assertEqual(0 if stage == "before_replace" else 1, self.demo.usage("demo-submitter")["count"])
        replay = self.demo.store.accept_query(request_id="crash-query", identity="示範同仁", group="研發", scope="DEMO",
            task_ref="任務", query="通知信", retrieve_reply=lambda: self.fail("重送不得查正文"))
        self.assertTrue(replay["replayed"])

    def test_save_errors_do_not_claim_delivery_and_retry_reconciles(self):
        for stage in ("before_replace", "after_replace"):
            with self.subTest(stage=stage):
                directory = Path(self.temp.name) / stage
                self.demo = server_module.create_demo(directory)
                def fault(point):
                    if point == stage:
                        raise OSError("模擬保存中斷")
                self.demo.store = CompanyStore(directory, fault=fault)
                with self.assertRaises(StoreRejected) as caught:
                    self.query()
                self.assertEqual(stage == "after_replace", caught.exception.outcome_unknown)
                self.demo.store = CompanyStore(directory)
                result = self.query()
                self.assertEqual(stage == "after_replace", result["replayed"])
                self.assertEqual(1, self.demo.usage("demo-submitter")["count"])

    def test_policy_change_after_save_returns_receipt_without_old_content(self):
        def fault(point):
            if point == "after_replace":
                self.demo.permissions["demo-submitter"] = frozenset()
        self.demo.store = CompanyStore(self.demo.store.directory, fault=fault)
        accepted = self.query()
        self.assertNotIn("reply", accepted)
        self.assertEqual("CURRENT_POLICY_OR_VERSION_CHANGED", accepted["reply_unavailable"])
        self.assertEqual(1, self.demo.usage("demo-submitter")["pending"])

    def test_concurrent_retry_saves_one_query_and_one_report(self):
        original = self.demo.retrieve("通知信", "demo-submitter")
        barrier = Barrier(2)
        def retrieve():
            reply = copy.deepcopy(original)
            reply.update(query_id=str(uuid4()), reply_id=str(uuid4()))
            barrier.wait(timeout=10)
            return reply
        def accept(_):
            return self.demo.store.accept_query(request_id="concurrent", identity="示範同仁", group="研發", scope="DEMO",
                task_ref="任務", query="通知信", retrieve_reply=retrieve)
        with ThreadPoolExecutor(max_workers=2) as pool:
            queries = list(pool.map(accept, range(2)))
        self.assertEqual(queries[0]["receipt"], queries[1]["receipt"])
        self.assertEqual([False, True], sorted(query["replayed"] for query in queries))
        case = self.case(queries[0], "SOLVED")
        with ThreadPoolExecutor(max_workers=2) as pool:
            reports = list(pool.map(lambda _: self.report(case), range(2)))
        self.assertEqual(reports[0]["receipt"], reports[1]["receipt"])
        self.assertEqual(1, self.demo.usage("demo-submitter")["count"])
        self.assertEqual(1, len(self.demo.usage("demo-submitter")["items"][0]["history"]))


if __name__ == "__main__":
    unittest.main()
