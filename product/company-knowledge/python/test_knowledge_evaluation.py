"""同一查用案例的模型評估、未知與中斷收件；資料及模型均為合成。"""

import copy
import json
import subprocess
import sys
import unittest
from pathlib import Path

import test_knowledge_usage as usage_tests
import test_service_recovery as recovery
from company_store import CompanyStore
from knowledge_evaluation import EvaluationRejected, evaluate_usage, prepare_evaluation


class FakeEvaluationClient:
    def __init__(self, *, hook=None, invalid_quote=False):
        self.calls = 0
        self.hook = hook
        self.invalid_quote = invalid_quote
        self.request = None

    def complete(self, **request):
        self.calls += 1
        self.request = copy.deepcopy(request)
        packet = json.loads(request["input"])
        sources = {entry["ref"]: entry for entry in packet["sources"]}
        cases = []
        for case in packet["cases"]:
            ref = case["source_refs"][0]
            cases.append({"query_id": case["query_id"], "revision": case["revision"],
                "findings": [{"kind": "UNKNOWN", "summary": "仍需核對實際佐證。", "next_step": "核對已獲准提交的操作紀錄。", "evidence": [{
                    "ref": ref, "quote": "捏造引文" if self.invalid_quote else sources[ref]["text"][:8]}]}],
                "unknowns": []})
        if self.hook:
            self.hook()
        return {"text": json.dumps({"cases": cases}, ensure_ascii=False), "usage": {"input_tokens": 10, "output_tokens": 8},
                "model_calls": 1, "api_calls": 0, "cleanup_status": "CONFIRMED"}


class KnowledgeEvaluationTest(unittest.TestCase):
    def setUp(self):
        self.helper = usage_tests.KnowledgeUsageTest()
        self.helper.setUp()
        self.demo = self.helper.demo
        self.query = self.helper.query()
        self.query_id = self.query["receipt"]["query_id"]
        self.arguments = {"query_ids": [self.query_id], "scope": "DEMO", "model": "synthetic-evaluation",
            "can_evaluate_case": lambda _: True, "readable_knowledge": lambda _: True,
            "readable_aspect": lambda *_: True}

    def tearDown(self):
        self.helper.tearDown()

    def run_evaluation(self, client=None, *, attempt_id="evaluation-1", **arguments):
        return evaluate_usage(self.demo.store, client or FakeEvaluationClient(), attempt_id=attempt_id,
            authorize=lambda _: True, **{**self.arguments, **arguments})

    def test_unknowns_and_grounded_quotes_never_become_implementation_success(self):
        self.helper.report(self.helper.case(self.query, "SOLVED"))
        result = self.run_evaluation()
        event = result["attempts"][0]
        self.assertIsNone(event["error"])
        self.assertTrue(event["current_at_save"])
        self.assertEqual("SOLVED", event["result"]["reported_outcome"])
        self.assertEqual("UNKNOWN", event["result"]["implementation_result"])
        self.assertEqual("NOT_PROVIDED", event["result"]["personal_final_answer"])
        self.assertIn("IMPLEMENTATION_EVIDENCE_NOT_VERIFIED", event["result"]["unknowns"])
        proof = event["result"]["findings"][0]["evidence"][0]
        self.assertEqual(proof["quote"], "通知信"[proof["start"]:proof["end"]])
        self.assertEqual(10, event["model_metadata"]["usage"]["input_tokens"])
        self.assertEqual("REVIEW_REQUIRED", result["improvement_candidates"][0]["disposition"])
        self.assertFalse(result["improvement_candidates"][0]["applied"])

    def test_source_use_and_case_denial_never_call_model(self):
        client = FakeEvaluationClient()
        before = self.demo.store.path.read_bytes()
        with self.assertRaises(EvaluationRejected):
            evaluate_usage(self.demo.store, client, attempt_id="denied", authorize=lambda _: False, **self.arguments)
        with self.assertRaises(EvaluationRejected):
            self.run_evaluation(client, can_evaluate_case=lambda _: False)
        self.assertEqual(0, client.calls)
        self.assertEqual(before, self.demo.store.path.read_bytes())

    def test_hidden_facet_is_not_in_model_input_or_result(self):
        client = FakeEvaluationClient()
        result = self.run_evaluation(client, readable_aspect=lambda _id, aspect: aspect != "duty")
        self.assertNotIn("facet-duty@example.invalid", client.request["input"])
        self.assertNotIn("facet-duty@example.invalid", json.dumps(result))
        self.assertNotIn('"context":', client.request["input"])

    def test_invalid_model_quote_preserves_failure_usage_and_retry_does_not_recall(self):
        client = FakeEvaluationClient(invalid_quote=True)
        result = self.run_evaluation(client)
        self.assertEqual("模型引文不是逐字來源", result["attempts"][0]["error"])
        self.assertIsNone(result["attempts"][0]["result"])
        self.assertEqual(1, result["attempts"][0]["model_metadata"]["model_calls"])
        replay = self.run_evaluation(client)
        self.assertTrue(replay["replayed"])
        self.assertEqual(1, client.calls)

    def test_case_revision_during_model_keeps_old_evaluation_and_new_attempt(self):
        first = self.helper.case(self.query, "UNSOLVED")
        self.helper.report(first)
        def revise():
            self.helper.report({**first, "expected_revision": 2, "outcome": "SOLVED"}, "revision-2")
        result = self.run_evaluation(FakeEvaluationClient(hook=revise))
        event = result["attempts"][0]
        self.assertFalse(event["current_at_save"])
        self.assertEqual((2, "UNSOLVED"), (event["input_revision"], event["result"]["reported_outcome"]))
        newer = self.run_evaluation(attempt_id="evaluation-2")
        self.assertEqual(3, newer["attempts"][0]["input_revision"])
        self.assertEqual(1, self.demo.usage("demo-submitter")["count"])
        self.assertEqual(2, len(self.demo.store.usage_evaluation_case(query_id=self.query_id, scope="DEMO")["evaluations"]))

    def test_http_report_revised_during_authorization_is_not_sent_and_can_resume(self):
        http = recovery.ServiceRecoveryTest()
        http.setUp()
        self.addCleanup(http.doCleanups)
        process = http.start()
        query = {"request_id": "usage-evaluation-http", "scope": "DEMO",
                 "task_ref": "合成任務", "query": "通知信"}
        status, accepted = http.request("/api/query", "demo-submitter", query)
        self.assertEqual(200, status)
        first = self.helper.case(accepted, "VERIFYING")
        status, initial = http.request("/api/usage-report", "demo-submitter",
                                       {"report_id": "eval-http-initial", "cases": [first]})
        self.assertEqual(200, status)
        final = {"report_id": "eval-http-final", "cases": [
            {**first, "expected_revision": 2, "outcome": "SOLVED"},
        ]}
        model = FakeEvaluationClient()
        checks = 0
        def authorize(_request):
            nonlocal checks
            checks += 1
            if checks == 2:
                code, _ = http.request("/api/usage-report", "demo-submitter", final)
                self.assertEqual(200, code)
            return True

        store = CompanyStore(http.directory)
        arguments = {**self.arguments, "query_ids": [first["query_id"]]}
        blocked = evaluate_usage(store, model, attempt_id="eval-before-revision", authorize=authorize, **arguments)
        self.assertEqual(2, checks)
        self.assertEqual(0, model.calls)
        self.assertIsNone(blocked["attempts"][0]["result"])
        self.assertFalse(blocked["attempts"][0]["current_at_save"])
        self.assertEqual("評估來源或用途已變更", blocked["attempts"][0]["error"])
        finished = evaluate_usage(store, model, attempt_id="eval-after-revision", authorize=lambda _: True, **arguments)
        event = finished["attempts"][0]
        self.assertIsNone(event["error"])
        self.assertEqual((3, "SOLVED"), (event["input_revision"], event["result"]["reported_outcome"]))
        self.assertEqual("UNKNOWN", event["result"]["implementation_result"])
        self.assertEqual(1, model.calls)
        process.kill()
        process.wait(timeout=5)
        http.start()
        code, resumed = http.request("/api/query", "demo-submitter", query)
        self.assertEqual(200, code)
        self.assertEqual(accepted["receipt"], resumed["receipt"])
        self.assertNotIn("reply", resumed)
        code, repeated = http.request("/api/usage-report", "demo-submitter",
                                      {"report_id": "eval-http-initial", "cases": [first]})
        self.assertEqual(200, code)
        self.assertEqual(initial["receipt"], repeated["receipt"])
        code, listing = http.request("/api/usage", "demo-submitter")
        self.assertEqual(200, code)
        self.assertEqual(1, listing["count"])
        self.assertEqual(1, listing["reported_solved"])
        reopened = CompanyStore(http.directory)
        replay = evaluate_usage(reopened, model, attempt_id="eval-after-revision", authorize=lambda _: True, **arguments)
        self.assertTrue(replay["replayed"])
        self.assertEqual([event], replay["attempts"])
        self.assertEqual(1, model.calls)

    def test_policy_changes_after_intake_or_model_produce_no_source_result(self):
        visible = True
        def change(point):
            nonlocal visible
            if point == "after_replace":
                visible = False
        self.demo.store = CompanyStore(self.demo.store.directory, fault=change)
        client = FakeEvaluationClient()
        result = self.run_evaluation(client, readable_knowledge=lambda _: visible)
        self.assertEqual(0, client.calls)
        self.assertIsNotNone(result["attempts"][0]["error"])
        self.demo.store = CompanyStore(self.demo.store.directory)
        visible = True
        def after_call():
            nonlocal visible
            visible = False
        result = self.run_evaluation(FakeEvaluationClient(hook=after_call), attempt_id="after-model",
                                     readable_knowledge=lambda _: visible)
        self.assertIsNone(result["attempts"][0]["result"])

    def test_interrupted_intake_restarts_without_unobserved_second_call(self):
        prepared = prepare_evaluation(self.demo.store, **self.arguments)
        request = {"attempt_id": "interrupted", "model": self.arguments["model"], "inputs": prepared["inputs"],
                   "request_digest": prepared["request_digest"]}
        script = """import json,sys,os
from pathlib import Path
from company_store import CompanyStore
p=json.loads(sys.stdin.read())
def fault(stage):
 if stage==p['stage']:os._exit(73)
CompanyStore(Path(p['directory']),fault=fault).begin_usage_evaluation(**p['request'])
"""
        for stage in ("before_replace", "after_replace"):
            completed = subprocess.run([sys.executable, "-B", "-c", script], input=json.dumps({
                "stage": stage, "directory": str(self.demo.store.directory), "request": request}),
                text=True, capture_output=True, env={"PYTHONPATH": str(Path(__file__).parent)}, timeout=20)
            self.assertEqual(73, completed.returncode, completed.stderr)
        self.demo.store = CompanyStore(self.demo.store.directory)
        client = FakeEvaluationClient()
        replay = self.run_evaluation(client, attempt_id="interrupted")
        self.assertEqual(0, client.calls)
        self.assertIsNone(replay["attempts"][0]["finished_at"])
        self.assertIsNone(replay["attempts"][0]["result"])

    def test_conflict_sources_require_separate_current_side_permission(self):
        self.demo.seed_review_workflow()
        query = self.helper.query("conflict-query", "預算", "demo-owner")
        query_id = query["receipt"]["query_id"]
        client = FakeEvaluationClient()
        result = self.run_evaluation(client, query_ids=[query_id], readable_conflict=lambda _id, side: side == "A")
        self.assertIsNone(result["attempts"][0]["error"])
        packet = json.loads(client.request["input"])
        self.assertEqual(1, len(packet["cases"][0]["readable_conflicts"]))
        self.assertNotIn("新版投放端在下一整點載入", client.request["input"])
        self.assertIn("UNREVIEWED_CONFLICT_EVIDENCE", client.request["input"])

    def test_reported_outcome_matrix_is_not_counted_as_verified_success(self):
        ids = []
        outcomes = ["SOLVED", "PARTIAL", "UNSOLVED", "NOT_ADOPTED", "NO_USABLE_KNOWLEDGE", "VERIFYING", "CLOSED_UNVERIFIED", "NOT_USED_YET"]
        for index, outcome in enumerate(outcomes):
            query = self.helper.query(f"matrix-{index}", "不存在的火星制度" if outcome == "NO_USABLE_KNOWLEDGE" else "通知信")
            case = self.helper.case(query, outcome, used=outcome not in ("NOT_ADOPTED", "NO_USABLE_KNOWLEDGE", "NOT_USED_YET"))
            if outcome == "CLOSED_UNVERIFIED":
                case["explicit_closeout"] = {"query_id": case["query_id"], "reply_id": case["reply_id"],
                    "evidence_ref": "DEMO-task-1", "notes": "使用者明確收尾"}
            self.helper.report(case, f"matrix-report-{index}")
            ids.append(case["query_id"])
        result = self.run_evaluation(query_ids=ids)
        self.assertEqual(outcomes, [event["result"]["reported_outcome"] for event in result["attempts"]])
        self.assertTrue(all(event["result"]["implementation_result"] == "UNKNOWN" for event in result["attempts"]))
        self.assertEqual(1, self.demo.usage("demo-submitter")["reported_solved"])
        self.assertEqual(9, self.demo.usage("demo-submitter")["count"])
        self.assertEqual(8, result["improvement_candidates"][0]["case_count"])

    def test_main_named_facet_cannot_replace_body_catalog_entry(self):
        refs = self.demo.get(self.demo.ids[0], "demo-submitter")["source_refs"]
        proposed = self.demo.store.propose({"title": "同名面向", "body": "根本文字", "scope": "DEMO", "source_refs": refs,
            "proposer": "同仁", "idempotency_key": "main-facet", "aspects": [
                {"id": "main", "title": "同名面向", "body": "面向文字", "source_refs": refs}]})
        self.demo.review({"id": proposed["id"], "revision": 1, "decision": "APPROVE"})
        self.demo.aspect_permissions["demo-submitter"] |= {"main"}
        query = self.helper.query("main-collision", "同名面向")
        prepared = prepare_evaluation(self.demo.store, **{**self.arguments, "query_ids": [query["receipt"]["query_id"]]})
        knowledge = [entry for entry in prepared["catalog"].values() if entry.get("knowledge_id") == proposed["id"]]
        self.assertEqual({"根本文字", "面向文字"}, {entry["text"] for entry in knowledge})
        self.assertEqual(2, len(knowledge))
        self.assertEqual(2, len({entry["ref"] for entry in knowledge}))

    def test_personal_problem_or_answer_only_evaluated_when_explicitly_shared(self):
        from company_store import StoreRejected
        case = self.helper.case(self.query, "SOLVED")
        case["original_problem"] = {"text": "獲准提交的合成原問題。", "evidence_refs": ["UNKNOWN-SOURCE"]}
        with self.assertRaises(StoreRejected):
            self.helper.report(case)
        case["original_problem"]["evidence_refs"] = ["DEMO-task-1"]
        case["personal_final_answer"] = {"text": "獲准提交的合成最終答案。", "evidence_refs": ["DEMO-task-1"]}
        self.helper.report(case)
        client = FakeEvaluationClient()
        result = self.run_evaluation(client)
        evaluation = result["attempts"][0]["result"]
        self.assertEqual(("PROVIDED_SHARED", "PROVIDED_SHARED"), (evaluation["original_problem"], evaluation["personal_final_answer"]))
        self.assertIn("獲准提交的合成原問題", client.request["input"])
        self.assertNotIn("ORIGINAL_PROBLEM_NOT_PROVIDED", evaluation["unknowns"])
        self.assertNotIn("PERSONAL_FINAL_ANSWER_NOT_PROVIDED", evaluation["unknowns"])
        self.assertEqual("UNKNOWN", evaluation["implementation_result"])

    def test_unmatched_candidates_can_be_checked_without_becoming_adopted_results(self):
        query = self.helper.query("semantic-miss", "網站申請的電子郵件沒有寄來該怎麼排查？")
        self.assertEqual("NO_TRUSTED_ANSWER", query["reply"]["status"])
        self.assertTrue(query["reply"]["candidates"])
        prepared = prepare_evaluation(self.demo.store, **{**self.arguments, "query_ids": [query["receipt"]["query_id"]]})
        case = prepared["cases"][0]
        self.assertEqual([], case["matched_knowledge"])
        self.assertTrue(case["candidate_knowledge"])
        self.assertTrue(all(item["basis"] == "CANDIDATE_NOT_MATCHED" for item in case["candidate_knowledge"]))
        hidden = prepare_evaluation(self.demo.store, **{**self.arguments, "query_ids": [query["receipt"]["query_id"]],
            "readable_knowledge": lambda _: False})
        self.assertEqual([], hidden["cases"][0]["candidate_knowledge"])
        self.assertNotIn("facet-duty@example.invalid", hidden["request"]["input"])

    def test_knowledge_update_during_model_keeps_historical_evaluation_out_of_current_suggestions(self):
        row_id = self.query["reply"]["results"][0]["id"]
        original = self.demo.get(row_id, "demo-submitter")
        aspect = original["aspects"][0]
        def update():
            proposal = self.demo.store.propose_aspect_reply(id=row_id, scope="DEMO", expected_revision=2,
                aspect_id=aspect["id"], body="新版排查說明", source_refs=aspect["source_refs"], proposer="修訂者")
            self.demo.store.review(id=proposal["id"], scope="DEMO", expected_revision=1, reviewer="Owner", decision="APPROVE")
        result = self.run_evaluation(FakeEvaluationClient(hook=update))
        self.assertIsNone(result["attempts"][0]["error"])
        self.assertFalse(result["attempts"][0]["source_current_at_save"])
        self.assertFalse(result["attempts"][0]["current_at_save"])
        self.assertEqual([], result["improvement_candidates"])

    def test_knowledge_change_after_last_read_is_checked_inside_finish_lock(self):
        from unittest.mock import patch
        row_id = self.query["reply"]["results"][0]["id"]
        aspect = self.demo.get(row_id, "demo-submitter")["aspects"][0]
        finish = self.demo.store.finish_usage_evaluation
        def finish_after_update(**response):
            update = self.demo.store.propose_aspect_reply(id=row_id, scope="DEMO", expected_revision=2,
                aspect_id=aspect["id"], body="保存前剛發布的新版", source_refs=aspect["source_refs"], proposer="修訂者")
            self.demo.store.review(id=update["id"], scope="DEMO", expected_revision=1, reviewer="Owner", decision="APPROVE")
            return finish(**response)
        with patch.object(self.demo.store, "finish_usage_evaluation", side_effect=finish_after_update):
            result = self.run_evaluation()
        self.assertFalse(result["attempts"][0]["current_at_save"])
        self.assertFalse(result["attempts"][0]["source_current_at_save"])
        self.assertIsNotNone(result["attempts"][0]["result"])
        self.assertEqual([], result["improvement_candidates"])

    def test_unmatched_candidate_limit_applies_after_matched_rows_are_removed(self):
        refs = self.demo.get(self.demo.ids[0], "demo-submitter")["source_refs"]
        ids = []
        for index, body in enumerate(("alpha beta", "alpha beta", "alpha beta", "alpha other beta")):
            row = self.demo.store.propose({"title": f"比較候選{index}", "body": body, "scope": "DEMO", "source_refs": refs,
                "proposer": "同仁", "idempotency_key": f"rank-{index}"})
            self.demo.review({"id": row["id"], "revision": 1, "decision": "APPROVE"})
            ids.append(row["id"])
        query = self.helper.query("rank-candidates", "alpha beta")
        matched = {item["id"] for item in query["reply"]["results"]}
        self.assertTrue(all(item["id"] in matched for item in query["reply"]["candidates"][:3]))
        self.assertNotIn(ids[3], matched)
        prepared = prepare_evaluation(self.demo.store, **{**self.arguments, "query_ids": [query["receipt"]["query_id"]]})
        self.assertIn(ids[3], [item["id"] for item in prepared["cases"][0]["candidate_knowledge"]])


if __name__ == "__main__":
    unittest.main()
