"""分類回饋、原位置及原知識版本的正常 Store 回歸。"""

import tempfile
import unittest
from pathlib import Path

from company_store import CompanyStore, StoreRejected
from test_company_store import _proposal


class ReviewClassificationTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.store = CompanyStore(Path(self.temp.name) / "private")

    def tearDown(self):
        self.temp.cleanup()

    def approve(self, row, revision=1, **kw):
        return self.store.review(id=row["id"], scope="SSP", expected_revision=revision,
                                 reviewer="Owner", decision="APPROVE", **kw)

    def test_no_suggestion_and_empty_unmatched_do_not_block_approval_or_replay(self):
        request = _proposal("已查證內容", "unmatched")
        request["submission_context"] = {"group": "營運", "primary_owner": "跨組主責"}
        row = self.store.propose(request)
        feedback = {"disposition": "unmatched", "note": ""}
        receipt = self.approve(row, classification_feedback=feedback)
        self.assertEqual(receipt, self.approve(row, classification_feedback=feedback))
        restarted = CompanyStore(self.store.directory)
        actual = restarted.get(id=row["id"], scope="SSP", reviewed_revision=2)
        self.assertEqual("跨組主責", actual["submission_context"]["primary_owner"])
        classification = actual["classification"]
        self.assertEqual("公司 KM / 待 LLM 整理", classification["storage_path"])
        self.assertEqual(("Owner", 1, ""), tuple(classification["feedback"][key] for key in ("actor", "reviewed_revision", "note")))
        self.assertTrue(classification["pending_organization"])
        self.assertEqual(row, restarted.propose(request))

    def test_suggestion_original_feedback_history_and_update_keeps_original_location(self):
        request = _proposal("已核准內容", "classified")
        suggestion = {"category": "維運", "path": "公司 KM / 維運", "source_ref": "合成建議收據-1"}
        request["classification_suggestion"] = suggestion
        old = self.store.propose(request)
        self.approve(old)
        new_request = _proposal("更新內容", "update", supersedes=old["id"])
        new_request["classification_suggestion"] = {**suggestion, "path": "公司 KM / 其他"}
        row = self.store.propose(new_request)
        args = dict(id=row["id"], scope="SSP", expected_revision=1, actor="Owner", operation_id="feedback-1",
                    feedback={"disposition": "unmatched", "note": ""})
        receipt = self.store.feedback_classification(**args)
        self.assertEqual(receipt, self.store.feedback_classification(**args))
        before = self.store.path.read_bytes()
        with self.assertRaises(StoreRejected):
            self.approve(row)
        self.assertEqual(before, self.store.path.read_bytes())
        self.approve(row, 2)
        actual = self.store.get(id=row["id"], scope="SSP", reviewed_revision=3)
        self.assertEqual("公司 KM / 維運", actual["classification"]["storage_path"])
        self.assertEqual("公司 KM / 其他", actual["classification_suggestion"]["path"])
        self.assertEqual(receipt, self.store.feedback_classification(**args))
        self.assertEqual("已核准內容", self.store.get(id=old["id"], scope="SSP", reviewed_revision=2)["body"])

    def test_feedback_cannot_clear_supplement_or_stale_revision(self):
        row = self.store.propose(_proposal("欠來源佐證", "needs-proof"))
        self.store.request_supplement(id=row["id"], scope="SSP", expected_revision=1,
            actor="Owner", operation_id="supplement", reason="請補測試")
        before = self.store.path.read_bytes()
        with self.assertRaises(StoreRejected):
            self.approve(row, 2, classification_feedback={"disposition": "unmatched", "note": ""})
        self.assertEqual(before, self.store.path.read_bytes())
        with self.assertRaises(StoreRejected):
            self.store.feedback_classification(id=row["id"], scope="SSP", expected_revision=1,
                actor="Owner", operation_id="stale", feedback={"disposition": "unmatched", "note": ""})

    def test_update_must_rebase_explicitly_after_source_aspect_revision(self):
        request = _proposal("原主文", "source")
        request["aspects"] = [{"id": "main", "title": "步驟", "body": "原步驟", "source_refs": request["source_refs"]}]
        old = self.store.propose(request)
        self.approve(old)
        pending = self.store.propose(_proposal("新的主文", "pending", supersedes=old["id"]))
        reply = self.store.propose_aspect_reply(id=old["id"], scope="SSP", expected_revision=2,
            aspect_id="main", body="修正步驟", source_refs=request["source_refs"], proposer="其他同仁")
        self.approve(reply)
        before = self.store.path.read_bytes()
        with self.assertRaises(StoreRejected):
            self.approve(pending)
        self.assertEqual(before, self.store.path.read_bytes())
        args = dict(id=pending["id"], scope="SSP", expected_revision=1, title="查詢規則", body="新的主文",
                    editor="Owner", edit_id="rebase", expected_supersedes_revision=3)
        result = self.store.revise_proposal(**args)
        self.assertEqual(2, result["revision"])
        self.assertEqual(result, self.store.revise_proposal(**args))
        self.approve(pending, 2)
        for revision, expected in ((2, "原步驟"), (3, "修正步驟")):
            self.assertEqual(expected, self.store.get(id=old["id"], scope="SSP", reviewed_revision=revision)["aspects"][0]["body"])

    def test_classification_cannot_resolve_conflict_and_approval_feedback_is_atomic(self):
        from test_review_workflow import source
        row = self.store.propose(_proposal("依條件確認", "classification-conflict"))
        base = dict(id=row["id"], scope="SSP", actor="Owner")
        sides = {key: {"title": key, "body": body, "conditions": condition, "source_refs": source("DEMO-" + key, body)}
                 for key, body, condition in (("A", "舊版立即生效", "舊系統"), ("B", "新版整點生效", "新系統"))}
        self.store.set_proposal_conflict(**base, expected_revision=1, operation_id="record-conflict", sides=sides)
        feedback = {"disposition": "unmatched", "note": ""}
        self.store.feedback_classification(**base, expected_revision=2, operation_id="feedback-before", feedback=feedback)
        with self.assertRaises(StoreRejected):
            self.approve(row, 3, classification_feedback=feedback)
        self.store.resolve_proposal_conflict(**base, expected_revision=3, operation_id="resolve",
                                            choice="both", reason="依新舊系統分開適用")
        self.store.feedback_classification(**base, expected_revision=4, operation_id="feedback-after", feedback=feedback)
        current = self.store.proposal_workspace(scope="SSP")[0]
        self.assertEqual("依新舊系統分開適用", current["review_context"]["conflict"]["reason"])
        with self.assertRaises(StoreRejected):
            self.approve(row, 5)
        self.store.resolve_proposal_conflict(**base, expected_revision=5, operation_id="resolve-current",
                                            choice="both", reason="核對分類回饋後的精確版本")
        self.assertEqual(7, self.approve(row, 6, classification_feedback=feedback)["revision"])

    def test_empty_review_note_replay_and_invalid_type(self):
        row = self.store.propose(_proposal("空註記重送", "empty-note"))
        before = self.store.path.read_bytes()
        with self.assertRaises(StoreRejected):
            self.approve(row, review_note=[])
        self.assertEqual(before, self.store.path.read_bytes())
        first = self.approve(row, review_note="")
        self.assertEqual(first, self.approve(row, review_note=""))

    def test_legacy_exact_version_uses_only_proven_unchanged_history(self):
        import json
        row = self.store.propose(_proposal("舊格式原文", "legacy-exact"))
        self.approve(row)
        data = json.loads(self.store.path.read_text())
        data["records"][0].pop("approved_snapshot")
        self.store.path.write_text(json.dumps(data))
        base = dict(id=row["id"], scope="SSP", reviewed_revision=2)
        self.assertEqual("LEGACY_HISTORY_DERIVED", self.store.get(**base)["version_basis"])
        update = self.store.propose(_proposal("新內容", "legacy-update", supersedes=row["id"]))
        self.approve(update)
        self.assertEqual("舊格式原文", self.store.get(**base)["body"])
        data = json.loads(self.store.path.read_text())
        data["records"][0]["history"][1].pop("actor")
        self.store.path.write_text(json.dumps(data))
        with self.assertRaises(StoreRejected):
            self.store.get(**base)

    def test_legacy_without_reviewer_cannot_gain_an_aspect_revision(self):
        import json
        request = _proposal("舊主文", "legacy-no-owner")
        request["aspects"] = [{"id": "main", "title": "原面向", "body": "原內容", "source_refs": request["source_refs"]}]
        row = self.store.propose(request); self.approve(row)
        data = json.loads(self.store.path.read_text())
        data["records"][0].pop("approved_snapshot"); data["records"][0]["history"][1].pop("actor")
        self.store.path.write_text(json.dumps(data))
        reply = self.store.propose_aspect_reply(id=row["id"], scope="SSP", expected_revision=2,
            aspect_id="main", body="修改內容", source_refs=request["source_refs"], proposer="另一位同仁")
        before = self.store.path.read_bytes()
        with self.assertRaisesRegex(StoreRejected, "缺原核准人紀錄"):
            self.approve(reply)
        self.assertEqual(before, self.store.path.read_bytes())

    def test_cli_feedback_approval_note_replay_and_unknown_mapping_fields(self):
        import json
        import subprocess
        import sys
        cli = Path(__file__).resolve().parents[1] / "bin/knowledge.py"
        row = self.store.propose(_proposal("正常 CLI 分類", "cli-feedback"))
        packet = Path(self.temp.name) / "input.json"
        def call(command, *args):
            return subprocess.run([sys.executable, "-B", str(cli), command, "--store", str(self.store.directory), *args],
                                  capture_output=True, text=True)
        feedback = {"disposition": "unmatched", "note": ""}
        packet.write_text(json.dumps(dict(id=row["id"], scope="SSP", expected_revision=1,
            actor="Owner", operation_id="cli-classification", feedback=feedback)));packet.chmod(0o600)
        self.assertEqual(0, call("classification-feedback", "--input", str(packet)).returncode)
        packet.write_text(json.dumps({"classification_feedback": feedback}))
        args = ("--id", row["id"], "--scope", "SSP", "--revision", "2", "--reviewer", "Owner",
                "--decision", "APPROVE", "--note", "內容已核對", "--input", str(packet))
        first, replay = call("review", *args), call("review", *args)
        self.assertEqual(0, first.returncode, first.stderr)
        self.assertEqual(first.stdout, replay.stdout)
        actual = self.store.get(id=row["id"], scope="SSP", reviewed_revision=3)
        self.assertEqual("unmatched", actual["classification"]["feedback"]["disposition"])
        packet.write_text(json.dumps({"anchors": [], "envelopes": [], "representation": {}}))
        self.assertEqual(2, call("map-jira-sources", "--id", row["id"], "--scope", "SSP", "--input", str(packet)).returncode)

