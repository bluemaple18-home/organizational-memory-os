"""合成 HTTP handler 驗證；不綁定 socket，也不存取外部資料。"""

import importlib.util
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from synthetic_model import prepare_fixed_synthetic, run_fixed_synthetic
from test_synthetic_model import FakeClient, invalid_saved_runs

SERVER_PATH = Path(__file__).resolve().parents[1] / "bin" / "knowledge_test_server.py"
SPEC = importlib.util.spec_from_file_location("knowledge_test_server", SERVER_PATH)
server_module = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(server_module)


class KnowledgeTestServerTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.demo = server_module.create_demo(Path(self.temp.name) / "synthetic")

    def tearDown(self) -> None:
        self.temp.cleanup()

    def test_approved_projection_uses_recorded_reviewer(self):
        rows = self.demo.state("demo-owner")["approved"]
        self.assertTrue(rows)
        self.assertTrue(all(row["approved_by"] == "測試審核人" for row in rows))

    def test_classification_http_persists_and_cannot_bypass_supplement(self):
        payload = {"title": "分類驗收", "body": "合成且有來源的內容", "submission_id": "12345678-1234-4234-8234-123456789abc"}
        status, draft, _ = self.request("/api/hub/submit", "demo-submitter", "POST", payload)
        self.assertEqual(200, status)
        feedback = {"id": draft["id"], "revision": 1, "operation_id": "classification-http",
                    "feedback": {"disposition": "unmatched", "note": ""}}
        self.assertEqual(403, self.request("/api/hub/classification-feedback", "demo-submitter", "POST", feedback)[0])
        self.assertEqual(200, self.request("/api/hub/classification-feedback", "demo-owner", "POST", feedback)[0])
        state = self.request("/api/hub/state", "demo-owner")[1]
        row = next(item for item in state["pending"] if item["id"] == draft["id"])
        self.assertEqual(("RD", "示範 Owner"), tuple(row["submission_context"].values()))
        self.assertEqual(1, row["classification"]["feedback"]["reviewed_revision"])
        review = {"id": draft["id"], "revision": 2, "decision": "APPROVE", "classification_feedback": feedback["feedback"]}
        self.assertEqual(200, self.request("/api/hub/review", "demo-owner", "POST", review)[0])
        actual = self.request("/knowledge/" + draft["id"] + "?revision=3", "demo-reader")[1]
        self.assertEqual("公司 KM / 待 LLM 整理", actual["classification"]["storage_path"])
        self.assertEqual(2, actual["classification"]["feedback"]["reviewed_revision"])

    def test_usage_http_batch_two_cases_and_exact_reference_readback(self):
        from test_knowledge_usage import KnowledgeUsageTest
        responses = [self.request("/api/query", "demo-submitter", "POST", {
            "request_id": "batch-http-" + str(i), "scope": "DEMO", "task_ref": "批次回報驗收", "query": "通知信"})[1] for i in range(3)]
        case_builder = KnowledgeUsageTest.case
        cases = [case_builder(self, responses[0], "SOLVED"), case_builder(self, responses[1], "NOT_ADOPTED", used=False)]
        payload = {"report_id": "batch-two-http", "cases": cases}
        status, saved, _ = self.request("/api/usage-report", "demo-submitter", "POST", payload)
        self.assertEqual(200, status)
        self.assertEqual(saved["receipt"], self.request("/api/usage-report", "demo-submitter", "POST", payload)[1]["receipt"])
        listing = self.request("/api/usage", "demo-owner")[1]
        self.assertEqual((3, 1, 1), (listing["count"], listing["pending"], listing["reported_solved"]))
        query_id = responses[0]["receipt"]["query_id"]
        path = "/api/usage-references?query_id=" + query_id
        status, actual, _ = self.request(path, "demo-submitter")
        self.assertEqual(200, status)
        self.assertEqual(responses[0]["receipt"]["reply_id"], actual["reply_id"])
        self.assertTrue(actual["results"])
        self.assertEqual(404, self.request(path, "demo-reader")[0])
        self.demo.permissions["demo-submitter"] = set()
        self.assertEqual(404, self.request(path, "demo-submitter")[0])

    def test_normal_query_matcher_injection_rechecks_revocation_before_sending(self):
        from knowledge_matching import MatchRejected
        from knowledge_retrieval import RetrievalRejected

        class FixedClient:
            def __init__(client):
                client.calls = 0

            def complete(client, **request):
                client.calls += 1
                packet = json.loads(request["input"])
                query = packet["queries"][0]
                candidate = packet["catalog"][0]
                section = candidate["sections"][0]
                matches = [] if "火星" in query["query"] else [{"knowledge_id": candidate["knowledge_id"],
                    "revision": candidate["revision"], "aspect_id": section["aspect_id"], "quote": section["content"][:12]}]
                return {"text": json.dumps({"queries": [{"query_id": query["query_id"], "matches": matches}]})}

        client = FixedClient()
        self.demo.match_client, self.demo.match_model = client, "FAKE_TEST_ONLY"
        with patch.object(self.demo.store, "get", side_effect=AssertionError("缺用途判定不可讀 Store")):
            with self.assertRaises(MatchRejected):
                self.demo.retrieve("申請建立後如何查通知信是否成功？", "demo-submitter")
        self.assertEqual(0, client.calls)
        self.demo.match_authorize = lambda _request: True
        status, response, _ = self.request("/api/query", "demo-submitter", "POST", {
            "request_id": "matched-normal", "scope": "DEMO", "task_ref": "自然問句接線", "query": "申請建立後如何查通知信是否成功？"})
        self.assertEqual(200, status)
        self.assertEqual(1, len(response["reply"]["results"]))
        negative = self.demo.retrieve("通知信可以設定火星移民稅率嗎？", "demo-submitter")
        self.assertEqual([], negative["results"])
        self.assertEqual(2, client.calls)

        def revoke(_request):
            self.demo.permissions["demo-submitter"] = set()
            return True

        self.demo.match_authorize = revoke
        with self.assertRaises(RetrievalRejected):
            self.demo.retrieve("申請建立後如何查通知信是否成功？", "demo-submitter")
        self.assertEqual(2, client.calls)

    def test_usage_http_real_query_report_and_reload_without_weekly_side_effects(self):
        query = {"request_id": "http-query", "scope": "DEMO", "task_ref": "任務", "query": "通知信"}
        status, accepted, _ = self.request("/api/query", "demo-submitter", "POST", query)
        self.assertEqual(200, status)
        self.assertIn("reply", accepted)
        self.assertTrue(accepted["reply"]["trace_persisted"])
        repeated = self.request("/api/query", "demo-submitter", "POST", query)[1]
        self.assertEqual(accepted["receipt"], repeated["receipt"])
        self.assertNotIn("reply", repeated)
        receipt = accepted["receipt"]
        case = {"query_id": receipt["query_id"], "reply_id": receipt["reply_id"], "expected_revision": 1,
                "outcome": "VERIFYING", "notes": "實作進行中", "reason": "", "used": [], "unused": [], "evidence": []}
        payload = {"report_id": "http-report", "cases": [case]}
        self.assertEqual(409, self.request("/api/usage-report", "demo-reader", "POST", payload)[0])
        self.assertEqual(200, self.request("/api/usage-report", "demo-submitter", "POST", payload)[0])
        listing = self.request("/api/usage?status=PENDING", "demo-owner")[1]
        self.assertEqual((1, 1), (listing["count"], listing["pending"]))
        self.assertEqual("VERIFYING", listing["items"][0]["latest"]["outcome"])
        self.assertEqual(0, self.request("/api/usage", "demo-reader")[1]["count"])
        self.assertEqual(400, self.request("/api/usage?identity=示範同仁", "demo-owner")[0])
        self.assertEqual(401, self.request("/api/query", None, "POST", query)[0])
        self.assertEqual(400, self.request("/api/query", "demo-submitter", "POST", {**query, "identity": "Owner"})[0])
        self.assertEqual(400, self.request("/api/usage-report", "demo-submitter", "POST", {
            "report_id": "large", "cases": [], "padding": "x" * 33000})[0])

    def test_exact_historical_http_uses_current_permissions_and_never_falls_back(self):
        row_id = self.demo.ids[0]
        original = self.demo.get(row_id, "demo-reader")
        self.assertEqual(200, self.request(f"/knowledge/{row_id}?revision=2")[0])
        exact = self.request(f"/knowledge/{row_id}?revision=2")[1]
        self.assertEqual(original["body"], exact["body"])
        self.assertNotIn("history", exact)
        for query in ("revision=0", "revision=2&revision=2", "revision=true", "include_archived=true"):
            self.assertEqual(400, self.request(f"/knowledge/{row_id}?{query}")[0])
        self.assertEqual(404, self.request(f"/knowledge/{row_id}?revision=999")[0])
        self.demo.permissions["demo-reader"] = self.demo.permissions["demo-reader"] - {row_id}
        self.assertEqual(404, self.request(f"/knowledge/{row_id}?revision=2")[0])
        self.demo.store.archive(id=row_id, expected_revision=2, actor="Owner")
        self.assertEqual(404, self.request(f"/knowledge/{row_id}?revision=2", "demo-owner")[0])

    def test_partial_confirmation_preserves_conflict_and_requires_separate_approval(self):
        self.demo.seed_review_workflow()
        parent = next(row for row in self.demo.state("demo-owner")["pending"] if row["review_context"].get("conflict"))
        payload = {"id": parent["id"], "revision": parent["revision"], "operation_id": "partial-1",
                   "title": "共同前提", "body": "須先核對實際投放流程版本。", "source_refs": parent["source_refs"],
                   "reason": "可獨立於立即或整點生效的衝突理解"}
        for role in ("demo-reader", "demo-submitter", "demo-limited"):
            self.assertEqual(403, self.request("/api/hub/confirmed-part", role, "POST", payload)[0])
        status, part, _ = self.request("/api/hub/confirmed-part", "demo-owner", "POST", payload)
        self.assertEqual((200, "PROPOSAL", 1), (status, part["state"], part["revision"]))
        self.assertEqual(part, self.request("/api/hub/confirmed-part", "demo-owner", "POST", payload)[1])
        owner = self.demo.state("demo-owner")
        remaining = next(row for row in owner["pending"] if row["id"] == parent["id"])
        self.assertEqual(parent["revision"] + 1, remaining["revision"])
        self.assertNotIn("resolution", remaining["review_context"]["conflict"])
        child = next(row for row in owner["pending"] if row["id"] == part["id"])
        self.assertEqual(parent["id"], child["derived_from"]["id"])
        self.assertEqual(parent["submission_context"], child["submission_context"])
        self.assertEqual("RD", child["submission_context"]["group"])
        self.assertEqual(200, self.request("/api/hub/review", "demo-owner", "POST", {
            "id": part["id"], "revision": 1, "decision": "APPROVE"})[0])
        reader = self.demo.state("demo-reader")
        self.assertIn(part["id"], [row["id"] for row in reader["approved"]])
        published = next(row for row in reader["approved"] if row["id"] == part["id"])
        self.assertEqual(parent["submission_context"], published["submission_context"])
        self.assertNotIn(parent["id"], json.dumps(reader))
        self.assertNotIn("derived_from", json.dumps(reader))
        self.assertEqual(409, self.request("/api/hub/review", "demo-owner", "POST", {
            "id": parent["id"], "revision": remaining["revision"], "decision": "APPROVE"})[0])

    def test_retrieve_uses_role_before_chunking_and_does_not_export_private_facets(self):
        with patch("socket.socket.connect", side_effect=AssertionError("檢索不可自行連網")):
            status, reader, _ = self.request("/retrieve?q=DEMO-2")
            self.assertEqual(200, status)
            self.assertEqual("CITED_RESULTS", reader["status"])
            self.assertIn("facet-duty@example.invalid", json.dumps(reader))
            status, limited, _ = self.request("/retrieve?q=DEMO-2", "demo-limited")
            self.assertEqual((200, "NO_TRUSTED_ANSWER", []), (status, limited["status"], limited["results"]))
            self.assertNotIn("facet-duty@example.invalid", json.dumps(limited))
            self.assertNotIn("history", json.dumps(reader))
            self.assertEqual("DEMO_SYNTHETIC_ONLY", reader["access_mode"])
        self.assertEqual(401, self.request("/retrieve?q=DEMO-2", None)[0])
        self.assertEqual(400, self.request("/retrieve?q=")[0])

    def test_supplement_http_roles_same_id_history_and_approval(self):
        created = self.demo.submit({"title": "補件流程", "body": "舊稿特徵不得公開",
                                   "submission_id": "019b0000-0000-7000-8000-000000000031"})
        base = {"id": created["id"], "revision": 1, "operation_id": "request"}
        request = {**base, "reason": "內部補件要求特徵"}
        for token, status in ((None, 401), ("demo-reader", 403), ("demo-submitter", 403)):
            self.assertEqual(status, self.request("/api/hub/supplement-request", token, "POST", request)[0])
        result = self.request("/api/hub/supplement-request", "demo-owner", "POST", request)
        self.assertEqual((200, 2), (result[0], result[1]["revision"]))
        self.assertEqual(result[1], self.request("/api/hub/supplement-request", "demo-owner", "POST", request)[1])
        self.assertEqual([], self.demo.state("demo-reader")["pending"])
        self.assertIsNone(self.demo.state("demo-submitter")["pending"][0]["review_context"]["supplement"]["response"])
        decision = {"id": created["id"], "revision": 2, "decision": "APPROVE"}
        self.assertEqual(409, self.request("/api/hub/review", "demo-owner", "POST", decision)[0])
        response = {**base, "revision": 2, "operation_id": "response", "body": "已驗證可公開的新內容", "note": "內部補充說明特徵"}
        self.assertEqual(403, self.request("/api/hub/supplement-response", "demo-owner", "POST", response)[0])
        result = self.request("/api/hub/supplement-response", "demo-submitter", "POST", response)
        self.assertEqual((200, 3), (result[0], result[1]["revision"]))
        self.assertEqual(200, self.request("/api/hub/review", "demo-owner", "POST", {**decision, "revision": 3})[0])
        for token in ("demo-reader", "demo-limited", "demo-submitter"):
            for path in ("/api/hub/state", "/topic/notification", "/answer?q=補件", "/knowledge/" + created["id"]):
                _, data, _ = self.request(path, token)
                text = json.dumps(data, ensure_ascii=False)
                for secret in ("舊稿特徵不得公開", "內部補件要求特徵", "內部補充說明特徵", "review_context", "previous", "operation_id"):
                    self.assertNotIn(secret, text)

    def test_conflict_resolution_stays_pending_and_replacement_keeps_queries_working(self):
        self.demo.seed_review_workflow()
        conflict = next(row for row in self.demo.state("demo-owner")["pending"] if "conflict" in row["review_context"])
        base = {"id": conflict["id"], "revision": conflict["revision"]}
        self.assertEqual(409, self.request("/api/hub/review", "demo-owner", "POST", {**base, "decision": "APPROVE"})[0])
        payload = {**base, "operation_id": "resolve-both", "choice": "both", "reason": "按新舊投放流程區分"}
        self.assertEqual(403, self.request("/api/hub/resolve-conflict", "demo-submitter", "POST", payload)[0])
        receipt = self.request("/api/hub/resolve-conflict", "demo-owner", "POST", payload)[1]
        self.assertEqual(3, receipt["revision"])
        pending = next(row for row in self.demo.state("demo-owner")["pending"] if row["id"] == base["id"])
        self.assertEqual("PROPOSAL", pending["state"])
        self.assertNotIn(base["id"], [row["id"] for row in self.demo.state("demo-reader")["approved"]])
        self.assertEqual(409, self.request("/api/hub/review", "demo-owner", "POST", {**base, "decision": "APPROVE"})[0])
        self.assertEqual(200, self.request("/api/hub/review", "demo-owner", "POST", {**base, "revision": 3, "decision": "APPROVE"})[0])
        status, topic, _ = self.request("/topic/notification")
        self.assertEqual(200, status)
        actual = next(row for row in topic["results"] if row["id"] == base["id"])
        self.assertIn("舊版投放流程", actual["body"])
        self.assertIn("新版投放流程", actual["body"])
        self.assertEqual("CITED_RESULTS", self.request("/answer?q=預算")[1]["status"])
        self.assertNotIn(base["id"], json.dumps(self.demo.state("demo-limited")))

    def test_owner_revises_plain_draft_and_reader_never_receives_unapproved_history(self) -> None:
        original = {"title": "不可外洩舊標題", "body": "未核准舊稿特徵字串",
                    "submission_id": "019b0000-0000-7000-8000-000000000021"}
        created = self.request("/api/hub/submit", "demo-submitter", "POST", original)[1]
        row = self.demo.state("demo-owner")["pending"][0]
        payload = {"id": created["id"], "revision": 1, "title": "已改稿標題",
                   "body": "改稿後可公開的新正文", "edit_id": "owner-edit-1"}
        before = self.demo.store.path.read_bytes()
        for token, expected in ((None, 401), ("demo-reader", 403), ("demo-limited", 403), ("demo-submitter", 403)):
            with self.subTest(token=token):
                self.assertEqual(expected, self.request("/api/hub/revise", token, "POST", payload)[0])
                self.assertEqual(before, self.demo.store.path.read_bytes())
        status, revised, _ = self.request("/api/hub/revise", "demo-owner", "POST", payload)
        self.assertEqual((200, 2, created["id"]), (status, revised["revision"], revised["id"]))
        self.assertEqual(revised, self.request("/api/hub/revise", "demo-owner", "POST", payload)[1])
        owner = self.demo.state("demo-owner")
        pending = next(item for item in owner["pending"] if item["id"] == created["id"])
        self.assertEqual([{"revision": 1, "title": original["title"], "body": original["body"],
                           "source_refs": row["source_refs"]}], pending["draft_versions"])
        self.assertEqual(row["source_refs"], pending["source_refs"])
        log = next(event for event in owner["review_log"] if event["action"] == "PROPOSAL_REVISED")
        self.assertEqual({"id", "title", "action", "actor", "at", "note", "group"}, set(log))
        decision = {"id": created["id"], "revision": 1, "decision": "APPROVE"}
        self.assertEqual(409, self.request("/api/hub/review", "demo-owner", "POST", decision)[0])
        self.assertEqual(200, self.request("/api/hub/review", "demo-owner", "POST", {**decision, "revision": 2})[0])
        self.assertEqual(revised, self.request("/api/hub/revise", "demo-owner", "POST", payload)[1])
        private = self.demo.store.get(id=created["id"], scope="DEMO")
        self.assertEqual(original["body"], private["history"][1]["previous"]["body"])
        for token in ("demo-reader", "demo-limited", "demo-submitter"):
            for path in ("/api/hub/state", "/topic/notification", "/answer?q=改稿", f"/knowledge/{created['id']}"):
                status, response, _ = self.request(path, token)
                self.assertEqual(404 if token == "demo-limited" and path.startswith("/knowledge/") else 200, status)
                text = json.dumps(response, ensure_ascii=False)
                for forbidden in (original["title"], original["body"], "previous", "request_digest", "edit_id", "draft_versions", "receipt"):
                    self.assertNotIn(forbidden, text)
        visible = self.request(f"/knowledge/{created['id']}")[1]
        self.assertEqual(payload["body"], visible["body"])
        self.assertEqual(["PROPOSED", "PROPOSAL_REVISED", "APPROVED"],
                         [event["action"] for event in visible["history"]])
        self.assertTrue(all(set(event) <= {"action", "actor", "at", "note"} for event in visible["history"]))

    def test_revised_model_proof_remains_owner_only_after_approval(self) -> None:
        self.demo.seed_model_run(self.saved_run())
        original = self.demo.state("demo-owner")["pending"][0]
        payload = {"id": original["id"], "revision": 1, "title": "Owner 改稿標題",
                   "body": "改稿後僅保留新的正文。", "edit_id": "model-edit-1"}
        self.assertEqual(200, self.request("/api/hub/revise", "demo-owner", "POST", payload)[0])
        for role in ("demo-reader", "demo-submitter", "demo-limited"):
            self.assertNotIn("model_evidence", json.dumps(self.demo.state(role)))
        self.assertEqual(200, self.request("/api/hub/review", "demo-owner", "POST", {
            "id": original["id"], "revision": 2, "decision": "APPROVE"})[0])
        owner_row = next(row for row in self.demo.state("demo-owner")["approved"] if row["id"] == original["id"])
        self.assertEqual(original["model_evidence"], owner_row["model_evidence"])
        self.assertEqual(original["body"], owner_row["draft_versions"][0]["body"])
        for role in ("demo-reader", "demo-submitter", "demo-limited"):
            for path in ("/api/hub/state", "/topic/notification", "/answer?q=改稿", f"/knowledge/{original['id']}"):
                response = self.request(path, role)[1]
                text = json.dumps(response, ensure_ascii=False)
                for forbidden in (original["body"], "合成來源的待審觀察", "model_evidence", "draft_versions", "previous", "request_digest", "edit_id"):
                    self.assertNotIn(forbidden, text)
        reader = self.request("/api/hub/state")[1]
        self.assertEqual(payload["body"], next(row for row in reader["approved"] if row["id"] == original["id"])["body"])
        # 未改稿模型仍沿既有已核准證據投影，不擴張 limited 權限。
        untouched = self.demo.state("demo-owner")["pending"][0]
        self.demo.review({"id": untouched["id"], "revision": 1, "decision": "APPROVE"})
        self.assertIn("model_evidence", next(row for row in self.demo.state("demo-reader")["approved"]
                                             if row["id"] == untouched["id"]))

    def test_revise_http_closed_fields_bounds_and_32kib_json(self) -> None:
        created = self.demo.submit({"title": "原標題", "body": "原主文",
                                    "submission_id": "019b0000-0000-7000-8000-000000000022"})
        payload = {"id": created["id"], "revision": 1, "title": "字" * 120,
                   "body": "文" * 4096, "edit_id": "bounded-edit"}
        self.assertTrue(8192 < len(json.dumps(payload).encode()) < 32 * 1024)
        status, receipt, _ = self.request("/api/hub/revise", "demo-owner", "POST", payload, ascii_json=True)
        self.assertEqual((200, 2), (status, receipt["revision"]))
        self.assertEqual(payload["body"], self.demo.state("demo-owner")["pending"][0]["body"])
        before = self.demo.store.path.read_bytes()
        invalid = [({**payload, "source_refs": []}, 400),
                   ({key: value for key, value in payload.items() if key != "edit_id"}, 400),
                   ({**payload, "body": "文" * 4097}, 409), ({**payload, "title": "字" * 121}, 409),
                   ({**payload, "revision": True}, 409), ({**payload, "edit_id": "異鍵過期"}, 409),
                   ({**payload, "body": "空" * (32 * 1024)}, 400)]
        for bad, expected in invalid:
            with self.subTest(expected=expected):
                self.assertEqual(expected, self.request("/api/hub/revise", "demo-owner", "POST", bad)[0])
                self.assertEqual(before, self.demo.store.path.read_bytes())
        # 原始三筆皆含面向，不能藉 Owner 改稿繞過既有面向流程。
        self.assertEqual(409, self.request("/api/hub/revise", "demo-owner", "POST", {
            **payload, "id": self.demo.ids[0], "revision": 2})[0])
        self.assertEqual(before, self.demo.store.path.read_bytes())

    def saved_run(self, request=..., result=...) -> Path:
        directory = Path(self.temp.name) / "model-run"
        directory.mkdir(mode=0o700, exist_ok=True)
        documents = (prepare_fixed_synthetic("test-model")["request"] if request is ... else request,
                     run_fixed_synthetic(FakeClient(), "test-model") if result is ... else result)
        for name, value in zip(("request.json", "result.json"), documents):
            path = directory / name
            path.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
            path.chmod(0o600)
        return directory

    def test_model_seed_pending_replay_and_role_isolation(self) -> None:
        directory = self.saved_run()
        self.demo.seed_model_run(directory)
        owner = self.request("/api/hub/state", "demo-owner")[1]
        self.assertEqual((7, 3), (len(owner["pending"]), len(owner["approved"])))
        self.assertTrue(all(row["state"] == "PROPOSAL" and "model_evidence" in row
                            for row in owner["pending"]))
        self.assertTrue(all("model_evidence" not in row for row in owner["approved"]))
        pending_ids = {row["id"] for row in owner["pending"]}
        self.assertTrue(pending_ids.isdisjoint(self.demo.ids))
        self.demo.seed_model_run(directory)
        self.assertEqual(owner, self.request("/api/hub/state", "demo-owner")[1])
        for role in ("demo-reader", "demo-limited", "demo-submitter"):
            state = self.request("/api/hub/state", role)[1]
            self.assertEqual([], state["pending"])
            self.assertTrue(pending_ids.isdisjoint(row["id"] for row in state["review_log"]))
            self.assertNotIn("model_evidence", json.dumps(state))
            self.assertNotIn("合成來源的待審觀察", json.dumps(state, ensure_ascii=False))
        self.demo.model_evidence[self.demo.ids[1]] = {"不可見證據": "不得外洩"}
        self.assertNotIn("不得外洩", json.dumps(self.demo.state("demo-limited"), ensure_ascii=False))

    def test_model_review_approval_rejection_and_history_projection(self) -> None:
        directory = self.saved_run()
        self.demo.seed_model_run(directory)
        pending = self.demo.state("demo-owner")["pending"]
        approve, reject = pending[:2]
        for row, decision, note in ((approve, "APPROVE", "已核對合成來源"),
                                    (reject, "REJECT", "僅 Owner 可見的退回原因")):
            status, _, _ = self.request("/api/hub/review", "demo-owner", "POST", {
                "id": row["id"], "revision": row["revision"], "decision": decision, "note": note})
            self.assertEqual(200, status)
        owner = self.demo.state("demo-owner")
        self.assertEqual(5, len(owner["pending"]))
        events = [event for event in owner["review_log"] if event["id"] == reject["id"]]
        self.assertEqual(["PROPOSED", "REJECTED"], [event["action"] for event in events])
        self.assertEqual("僅 Owner 可見的退回原因", events[-1]["note"])
        self.assertTrue(all(set(event) == {"id", "title", "action", "actor", "at", "note", "group"}
                            for event in owner["review_log"]))
        reader = self.demo.state("demo-reader")
        approved = next(row for row in reader["approved"] if row["id"] == approve["id"])
        self.assertEqual(approve["model_evidence"], approved["model_evidence"])
        self.assertEqual(["PROPOSED", "APPROVED"], [event["action"] for event in reader["review_log"]
                                                  if event["id"] == approve["id"]])
        for role in ("demo-reader", "demo-limited", "demo-submitter"):
            state = self.demo.state(role)
            self.assertTrue(all(event["id"] in self.demo.permissions[role] for event in state["review_log"]))
            self.assertNotIn(reject["id"], json.dumps(state))
            self.assertNotIn("僅 Owner 可見", json.dumps(state, ensure_ascii=False))
        self.assertNotIn(approve["id"], json.dumps(self.demo.state("demo-limited")))
        with patch.object(self.demo.store, "propose", wraps=self.demo.store.propose) as propose:
            self.demo.seed_model_run(directory)
        self.assertEqual(7, propose.call_count)
        self.assertEqual(owner, self.demo.state("demo-owner"))

    def test_model_bad_runs_validate_entire_batch_before_any_write(self) -> None:
        before = self.demo.store.path.read_bytes()
        for label, request, result in invalid_saved_runs():
            with self.subTest(label=label):
                directory = self.saved_run(request, result)
                with patch.object(self.demo.store, "propose", side_effect=AssertionError("驗證前不可寫入")) as propose:
                    with self.assertRaisesRegex(ValueError, "固定合成產物無法載入或驗證"):
                        self.demo.seed_model_run(directory)
                    propose.assert_not_called()
                self.assertEqual(before, self.demo.store.path.read_bytes())
                self.assertEqual({}, self.demo.model_evidence)

    def test_model_private_files_reject_permissions_owner_links_size_and_bad_json(self) -> None:
        directory = self.saved_run()
        before = self.demo.store.path.read_bytes()
        def rejected():
            with patch.object(self.demo.store, "propose", side_effect=AssertionError("不可寫入")) as propose:
                with self.assertRaisesRegex(ValueError, "固定合成產物無法載入或驗證"):
                    self.demo.seed_model_run(directory)
                propose.assert_not_called()
            self.assertEqual(before, self.demo.store.path.read_bytes())
        for mode in (0o755, 0o500):
            directory.chmod(mode)
            rejected()
        directory.chmod(0o700)
        with patch.object(server_module.os, "geteuid", return_value=os.geteuid() + 1):
            rejected()
        link = Path(self.temp.name) / "linked-run"
        link.symlink_to(directory, target_is_directory=True)
        with self.assertRaises(ValueError):
            self.demo.seed_model_run(link)
        for name in ("request.json", "result.json"):
            path = directory / name
            for mode in (0o644, 0o400, 0o700):
                path.chmod(mode)
                rejected()
            path.chmod(0o600)
            original = path.read_bytes()
            path.unlink()
            path.symlink_to(directory / ("result.json" if name == "request.json" else "request.json"))
            rejected()
            path.unlink()
            os.mkfifo(path, mode=0o600)
            rejected()
            path.unlink()
            for raw in (b" " * (1024 * 1024 + 1), b'{"model":"test-model","model":"duplicate"}',
                        b'{"model":NaN}', b"\xff", b"[]", b"null", "{不得外洩原文".encode()):
                path.write_bytes(raw)
                path.chmod(0o600)
                rejected()
            path.write_bytes(original)
            path.chmod(0o600)

    def test_model_cli_rejects_before_bind_and_cleans_temporary_store(self) -> None:
        paths = []
        original_create = server_module.create_demo
        def create(directory):
            paths.append(directory)
            return original_create(directory)
        with patch.object(sys, "argv", [str(SERVER_PATH), "--model-run-directory", "/不得外洩原始路徑"]), \
             patch.object(server_module, "create_demo", side_effect=create), \
             patch.object(server_module, "HTTPServer") as bind, \
             patch.object(sys, "stderr", new_callable=io.StringIO) as stderr, \
             patch.object(sys, "stdout", new_callable=io.StringIO) as stdout:
            with self.assertRaises(SystemExit) as raised:
                server_module.main()
            self.assertEqual(2, raised.exception.code)
            bind.assert_not_called()
            self.assertEqual("固定合成產物無法載入或驗證\n", stderr.getvalue())
            self.assertEqual("", stdout.getvalue())
        self.assertTrue(paths)
        self.assertTrue(all(not path.exists() for path in paths))

    def test_cli_default_and_model_seed_keep_loopback_and_deadline(self) -> None:
        for directory in (None, self.saved_run()):
            argv = [str(SERVER_PATH), "0"]
            if directory is not None:
                argv += ["--model-run-directory", str(directory)]
            with patch.object(sys, "argv", argv), patch.object(server_module, "HTTPServer") as bind, \
                 patch.object(server_module.threading, "Timer") as timer, \
                 patch.object(sys, "stdout", new_callable=io.StringIO):
                bind.return_value.server_port = 12345
                states = []
                bind.return_value.serve_forever.side_effect = lambda **kwargs: states.append(
                    bind.return_value.demo.state("demo-owner"))
                server_module.main()
                bind.assert_called_once_with(("127.0.0.1", 0), server_module.DemoHandler)
                timer.assert_called_once_with(900, bind.return_value.shutdown)
                self.assertEqual((3, 0 if directory is None else 7),
                                 (len(states[0]["approved"]), len(states[0]["pending"])))
                bind.return_value.server_close.assert_called_once()

    def request(self, path: str, token: str | None = "demo-reader", method: str = "GET",
                payload: dict | None = None, *, ascii_json: bool = False) -> tuple[int, dict, dict]:
        handler = object.__new__(server_module.DemoHandler)
        handler.server = SimpleNamespace(demo=self.demo)
        handler.path = path
        handler.headers = {} if token is None else {"Authorization": f"Bearer {token}"}
        if payload is not None:
            raw = json.dumps(payload, ensure_ascii=ascii_json).encode("utf-8")
            handler.headers.update({"Content-Type": "application/json", "Content-Length": str(len(raw))})
            handler.rfile = io.BytesIO(raw)
        handler.wfile = io.BytesIO()
        handler.request_version = "HTTP/1.1"
        handler.requestline = f"{method} {path} HTTP/1.1"
        getattr(handler, f"do_{method}")()
        head, body = handler.wfile.getvalue().split(b"\r\n\r\n", 1)
        lines = head.decode("ascii").split("\r\n")
        status = int(lines[0].split()[1])
        headers = dict(line.split(": ", 1) for line in lines[1:])
        return status, json.loads(body), headers

    def test_hub_submission_review_and_visible_knowledge(self) -> None:
        key = "019b0000-0000-7000-8000-000000000001"
        submission = {"title": "合成值班排查", "body": "先檢查通知是否送達。", "submission_id": key}
        path = "/api/hub/submit"
        first = self.request(path, "demo-submitter", "POST", submission)
        self.assertEqual(200, first[0])
        self.assertEqual(first[1], self.request(path, "demo-submitter", "POST", submission)[1])
        pending = self.request("/api/hub/state", "demo-owner")[1]["pending"]
        self.assertEqual(1, len([row for row in pending if row["id"] == first[1]["id"]]))
        reader = self.request("/api/hub/state")[1]
        self.assertEqual([], reader["pending"])
        self.assertNotIn(submission["body"], json.dumps(reader, ensure_ascii=False))

        decision = {"id": first[1]["id"], "revision": first[1]["revision"],
                    "decision": "APPROVE", "note": "已核對合成來源"}
        self.assertEqual(403, self.request("/api/hub/review", "demo-submitter", "POST", decision)[0])
        self.assertEqual(403, self.request("/api/hub/review", "demo-reader", "POST", decision)[0])
        approved = self.request("/api/hub/review", "demo-owner", "POST", decision)
        self.assertEqual((200, "APPROVED"), (approved[0], approved[1]["state"]))
        self.assertEqual(approved[1], self.request("/api/hub/review", "demo-owner", "POST", decision)[1])
        reader = self.request("/api/hub/state")[1]
        self.assertIn(first[1]["id"], [row["id"] for row in reader["approved"]])
        self.assertEqual("已核對合成來源", next(row["review_note"] for row in reader["approved"]
                                           if row["id"] == first[1]["id"]))
        self.assertEqual("CITED_RESULTS", self.request("/answer?q=合成值班排查")[1]["status"])

    def test_hub_rejects_bad_submission_without_writing(self) -> None:
        before = len(self.request("/api/hub/state", "demo-owner")[1]["pending"])
        bad = {"title": "不合法", "body": "內容", "submission_id": "not-a-uuid"}
        self.assertEqual(400, self.request("/api/hub/submit", "demo-submitter", "POST", bad)[0])
        self.assertEqual(403, self.request("/api/hub/submit", "demo-owner", "POST", bad)[0])
        self.assertEqual(before, len(self.request("/api/hub/state", "demo-owner")[1]["pending"]))

    def test_hub_owner_can_return_submission_without_publishing(self) -> None:
        submission = {"title": "退回的合成知識", "body": "這段不能進查用清單。",
                      "submission_id": "019b0000-0000-7000-8000-000000000002"}
        receipt = self.request("/api/hub/submit", "demo-submitter", "POST", submission)[1]
        decision = {"id": receipt["id"], "revision": receipt["revision"], "decision": "REJECT",
                    "note": "示範來源仍需補充"}
        status, result, _ = self.request("/api/hub/review", "demo-owner", "POST", decision)
        self.assertEqual((200, "REJECTED"), (status, result["state"]))
        self.assertEqual([], [row for row in self.request("/api/hub/state", "demo-owner")[1]["pending"]
                              if row["id"] == receipt["id"]])
        self.assertNotIn(receipt["id"], [row["id"] for row in self.request("/api/hub/state")[1]["approved"]])
        self.assertEqual("NO_TRUSTED_ANSWER", self.request("/answer?q=退回的合成知識")[1]["status"])

    def test_hub_requires_reason_for_return(self) -> None:
        submission = {"title": "待退回知識", "body": "需要理由。",
                      "submission_id": "019b0000-0000-7000-8000-000000000003"}
        receipt = self.request("/api/hub/submit", "demo-submitter", "POST", submission)[1]
        decision = {"id": receipt["id"], "revision": receipt["revision"], "decision": "REJECT"}
        self.assertEqual(400, self.request("/api/hub/review", "demo-owner", "POST", decision)[0])
        self.assertIn(receipt["id"], [row["id"] for row in self.request("/api/hub/state", "demo-owner")[1]["pending"]])

    def test_reader_and_limited_knowledge_and_aspects(self) -> None:
        first, restricted, shared = self.demo.ids
        status, topic, headers = self.request("/topic/notification")
        self.assertEqual(200, status)
        self.assertEqual("no-store", headers["Cache-Control"])
        self.assertEqual([first, restricted, shared], [row["id"] for row in topic["results"]])
        self.assertEqual(["operations", "duty"],
                         [aspect["id"] for aspect in topic["results"][2]["aspects"]])

        status, limited, _ = self.request("/topic/notification", "demo-limited")
        self.assertEqual(200, status)
        self.assertEqual([first, shared], [row["id"] for row in limited["results"]])
        self.assertEqual(["operations"],
                         [aspect["id"] for aspect in limited["results"][1]["aspects"]])
        self.assertNotIn("facet-duty@example.invalid", json.dumps(limited, ensure_ascii=False))
        self.assertEqual(404, self.request(f"/knowledge/{restricted}", "demo-limited")[0])
        self.assertEqual(200, self.request(f"/knowledge/{shared}", "demo-limited")[0])
        self.assertEqual(404, self.request("/knowledge/00000000-0000-0000-0000-000000000000")[0])

    def test_answer_matches_only_visible_content(self) -> None:
        self.assertEqual("CITED_RESULTS", self.request("/answer?q=%E9%80%9A%E7%9F%A5%E4%BF%A1")[1]["status"])
        self.assertEqual("NO_TRUSTED_ANSWER",
                         self.request("/answer?q=facet-duty%40example.invalid", "demo-limited")[1]["status"])
        self.assertEqual("CITED_RESULTS",
                         self.request("/answer?q=facet-duty%40example.invalid")[1]["status"])
        self.assertEqual("NO_TRUSTED_ANSWER",
                         self.request("/answer?q=km-duty%40example.invalid", "demo-limited")[1]["status"])
        with patch.object(self.demo.store, "search", side_effect=AssertionError("內部搜尋不可公開")), \
             patch.object(self.demo.store, "answer", side_effect=AssertionError("內部回答不可公開")), \
             patch.object(self.demo.store, "jira_graph", side_effect=AssertionError("不可查 Jira")):
            self.assertEqual(200, self.request("/answer?q=%E4%B8%80%E8%88%AC%E6%8E%92%E6%9F%A5")[0])

    def test_rejects_unauthorized_invalid_queries_and_non_get(self) -> None:
        self.assertEqual(401, self.request("/answer?q=通知信", None)[0])
        self.assertEqual(401, self.request("/topic/notification", "unknown")[0])
        self.assertEqual(401, self.request("/knowledge/x", None)[0])
        for path in ("/answer", "/answer?q=", "/answer?q=%20", "/answer?q=a&q=b",
                     "/answer?q=%FF", "/answer?q=" + "x" * 513):
            self.assertEqual(400, self.request(path)[0], path)
        for method in ("POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "TRACE", "CONNECT"):
            status, payload, headers = self.request("/answer?q=通知信", method=method)
            self.assertEqual((405, "METHOD_NOT_ALLOWED", "GET"),
                             (status, payload["status"], headers["Allow"]))
        self.assertEqual(404, self.request("/unlisted")[0])

    def test_unauthorized_request_never_reads_store(self) -> None:
        with patch.object(self.demo.store, "get", side_effect=AssertionError("不得回讀")):
            self.assertEqual(401, self.request("/topic/notification", None)[0])
            self.assertEqual(401, self.request(f"/knowledge/{self.demo.ids[0]}", "unknown")[0])

    def test_store_api_drift_fails_closed(self) -> None:
        with patch.object(self.demo.store, "get", side_effect=TypeError("API changed")):
            status, payload, _ = self.request("/topic/notification")
        self.assertEqual((503, "STORE_UNAVAILABLE"), (status, payload["status"]))


if __name__ == "__main__":
    unittest.main()
