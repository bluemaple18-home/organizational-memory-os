"""同一正常HTTP檢索入口驗現行／歷史與衝突更新；僅使用私有合成資料。"""

import hashlib
import unittest
from urllib.parse import quote

from company_store import CompanyStore
import test_service_recovery as recovery


class RetrievalHttpConsistencyTest(unittest.TestCase):
    def setUp(self):
        self.http = recovery.ServiceRecoveryTest()
        self.http.setUp()
        self.addCleanup(self.http.doCleanups)
        self.process = self.http.start()
        self.store = CompanyStore(self.http.directory)

    def query(self, token="demo-reader"):
        status, result = self.http.request("/retrieve?q=" + quote("SYNTH-900"), token)
        self.assertEqual(200, status)
        return result

    def assert_empty(self, response):
        self.assertEqual("NO_TRUSTED_ANSWER", response["status"])
        self.assertEqual([], response["results"])
        self.assertEqual([], response["candidates"])
        self.assertEqual("", response["context"])

    def proposal(self, key, body, supersedes=None):
        return self.store.propose({"title": "索引一致性", "body": body, "scope": "DEMO",
            "source_refs": [{"ref": "SYNTH-900#/fields/description",
                             "digest": hashlib.sha256(body.encode()).hexdigest()}],
            "proposer": "示範同仁", "idempotency_key": key, "supersedes": supersedes,
            "submission_context": {"group": "RD", "primary_owner": "示範 Owner"}})

    def approve(self, row, revision=1):
        status, receipt = self.http.request("/api/hub/review", payload={
            "id": row["id"], "revision": revision, "decision": "APPROVE"})
        self.assertEqual(200, status)
        return receipt

    def test_pending_approval_archive_and_restart_do_not_serve_stale_projection(self):
        draft = self.proposal("new", "尚未核准內容")
        self.assert_empty(self.query())
        approved = self.approve(draft)
        reply = self.query()
        self.assertEqual([(draft["id"], 2)], [(x["id"], x["revision"]) for x in reply["results"]])
        self.assert_empty(self.query("demo-limited"))
        self.store.archive(id=draft["id"], expected_revision=approved["revision"], actor="示範 Owner")
        self.assert_empty(self.query())
        archived = self.http.request("/knowledge/" + draft["id"] + "?revision=2")
        self.assertEqual(404, archived[0])
        self.assertNotIn("尚未核准內容", str(archived[1]))
        self.process.kill()
        self.process.wait(timeout=5)
        self.process = self.http.start()
        self.assert_empty(self.query())
        self.assertEqual(archived, self.http.request("/knowledge/" + draft["id"] + "?revision=2"))

    def test_conflict_resolution_replacement_and_historical_reference_use_same_http_entry(self):
        old = self.proposal("old", "立即生效，只限舊版流程")
        self.approve(old)
        draft = self.proposal("replacement", "整點生效，只限新版流程", old["id"])
        sides = {"A": {"title": "立即", "body": "立即生效，只限舊版流程", "conditions": "舊版",
                       "source_refs": [{"ref": "SYNTH-900", "digest": "a" * 64}]},
                 "B": {"title": "整點", "body": "整點生效，只限新版流程", "conditions": "新版",
                       "source_refs": [{"ref": "SYNTH-901", "digest": "b" * 64}]}}
        self.store.set_proposal_conflict(id=draft["id"], scope="DEMO", expected_revision=1,
            actor="示範 Owner", operation_id="conflict", sides=sides)
        owner = self.query("demo-owner")
        conflict = owner["results"][0]["conflicts"][0]
        self.assertEqual({"A", "B"}, set(conflict["sides"]))
        self.assertEqual("示範 Owner", conflict["responsible_owner"])
        visible = self.query("demo-reader")
        self.assertEqual("CITED_RESULTS", visible["status"])
        self.assertEqual([old["id"]], [row["id"] for row in visible["results"]])
        for secret in (draft["id"], "整點生效", "SYNTH-901", "新版"):
            self.assertNotIn(secret, str(visible))
        self.store.resolve_proposal_conflict(id=draft["id"], scope="DEMO", expected_revision=2,
            actor="示範 Owner", operation_id="resolve", choice="both", reason="依版本適用")
        self.assertEqual("AWAITING_APPROVAL", self.query("demo-owner")["results"][0]["conflicts"][0]["status"])
        self.assertEqual([old["id"]], [row["id"] for row in self.query("demo-owner")["results"]])
        self.approve(draft, 3)
        result = self.query()
        self.assertEqual([draft["id"]], [x["id"] for x in result["results"]])
        self.assertEqual([], result["results"][0]["conflicts"])
        self.assertEqual(4, result["results"][0]["revision"])
        self.assertIn("整點生效，只限新版流程", result["context"])
        before = self.http.request("/knowledge/" + old["id"] + "?revision=2", "demo-reader")
        self.assertEqual(200, before[0])
        self.assertEqual("立即生效，只限舊版流程", before[1]["body"])
        self.assertEqual(2, before[1]["revision"])
        self.assertEqual("SUPERSEDED", before[1]["current_state"])
        self.process.kill()
        self.process.wait(timeout=5)
        self.process = self.http.start()
        self.assertEqual(before, self.http.request("/knowledge/" + old["id"] + "?revision=2", "demo-reader"))
        self.assertEqual([draft["id"]], [x["id"] for x in self.query()["results"]])


if __name__ == "__main__":
    unittest.main()
