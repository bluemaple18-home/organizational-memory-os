"""主文補件與裁決沿原 Store；重送、版本及歷史不可分叉。"""

import copy
import hashlib
import tempfile
import json
import subprocess
import sys
import unittest
from pathlib import Path

from company_store import CompanyStore, StoreRejected


def source(ref, text):
    return [{"ref": ref, "digest": hashlib.sha256(text.encode()).hexdigest()}]


class ReviewWorkflowTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.store = CompanyStore(Path(self.temp.name) / "private")
        self.original = {"title": "通知信排查", "body": "尚缺實際驗證",
                         "scope": "DEMO", "source_refs": source("DEMO-1", "尚缺實際驗證"),
                         "proposer": "同仁", "idempotency_key": "workflow"}
        self.created = self.store.propose(self.original)
        self.base = {"id": self.created["id"], "scope": "DEMO"}

    def tearDown(self):
        self.temp.cleanup()

    def row(self):
        return self.store.proposal_workspace(scope="DEMO")[0]

    def review(self, revision):
        return self.store.review(**self.base, expected_revision=revision,
                                 reviewer="Owner", decision="APPROVE")

    def request(self, revision=1, operation_id="request-1"):
        return self.store.request_supplement(**self.base, expected_revision=revision,
                    actor="Owner", operation_id=operation_id, reason="請補寄送測試佐證")

    def conflict(self, revision=1):
        return self.store.set_proposal_conflict(**self.base, expected_revision=revision,
                    actor="Owner", operation_id="conflict-1", sides={
                        "A": {"title": "舊版", "body": "即時生效", "conditions": "舊系統",
                              "source_refs": source("DEMO-A", "即時生效")},
                        "B": {"title": "新版", "body": "整點生效", "conditions": "新系統",
                              "source_refs": source("DEMO-B", "整點生效")}})

    def test_supplement_returns_same_proposal_and_requires_original_submitter(self):
        requested = self.request()
        self.assertEqual((self.created["id"], 2), (requested["id"], requested["revision"]))
        self.assertEqual(requested, self.request())
        with self.assertRaises(StoreRejected):
            self.review(2)
        args = {**self.base, "expected_revision": 2, "actor": "同仁", "operation_id": "response-1",
                "body": "已完成合成寄送測試", "source_refs": source("DEMO-2", "測試成功"), "note": "補上測試結果"}
        before = self.store.path.read_bytes()
        with self.assertRaises(StoreRejected):
            self.store.respond_supplement(**{**args, "actor": "其他同仁"})
        self.assertEqual(before, self.store.path.read_bytes())
        replied = self.store.respond_supplement(**args)
        self.assertEqual(3, replied["revision"])
        self.assertEqual(replied, self.store.respond_supplement(**args))
        self.assertEqual(self.original["body"], self.row()["history"][-1]["previous"]["body"])
        self.assertEqual(2, len(self.row()["source_refs"]))
        with self.assertRaises(StoreRejected):
            self.review(2)
        self.assertEqual(4, self.review(3)["revision"])
        self.assertEqual(replied, self.store.respond_supplement(**args))
        self.assertEqual(self.created, self.store.propose(self.original))
        self.assertEqual("已完成合成寄送測試", self.store.get(**self.base, reviewed_revision=4)["body"])

    def test_conflict_requires_resolution_and_preserves_both_sides(self):
        for choice in ("A", "B", "both"):
            with self.subTest(choice=choice):
                if choice != "A":
                    self.tearDown(); self.setUp()
                self.conflict()
                with self.assertRaises(StoreRejected):
                    self.review(2)
                args = {**self.base, "expected_revision": 2, "actor": "Owner",
                        "operation_id": "resolve-1", "choice": choice, "reason": "依版本區分已核對的行為"}
                with self.assertRaises(StoreRejected):
                    self.store.resolve_proposal_conflict(**{**args, "reason": " "})
                resolved = self.store.resolve_proposal_conflict(**args)
                self.assertEqual(3, resolved["revision"])
                self.assertEqual(resolved, self.store.resolve_proposal_conflict(**args))
                context = self.row()["review_context"]["conflict"]
                self.assertEqual({"A", "B"}, set(context["sides"]))
                self.assertEqual("即時生效", context["sides"]["A"]["body"])
                if choice == "both":
                    self.assertIn("舊系統", self.row()["body"])
                    self.assertIn("新系統", self.row()["body"])
                self.review(3)
                self.assertEqual(resolved, self.store.resolve_proposal_conflict(**args))

    def test_edit_and_supplement_invalidate_resolved_conflict(self):
        self.conflict()
        self.store.resolve_proposal_conflict(**self.base, expected_revision=2, actor="Owner",
                    operation_id="resolve", choice="A", reason="已核對")
        self.store.revise_proposal(**self.base, expected_revision=3, title="改標題", body="修改說法",
                                   editor="Owner", edit_id="edit-1")
        with self.assertRaises(StoreRejected):
            self.review(4)
        self.store.resolve_proposal_conflict(**self.base, expected_revision=4, actor="Owner",
                    operation_id="resolve-2", choice="B", reason="重新核對")
        self.request(5, "request-2")
        self.assertNotIn("resolution", self.row()["review_context"]["conflict"])
        with self.assertRaises(StoreRejected):
            self.review(6)

    def test_operation_key_cannot_be_reused_and_wrong_inputs_do_not_write(self):
        self.request()
        before = self.store.path.read_bytes()
        for changed in ({"reason": "不同理由"}, {"expected_revision": True}, {"scope": "OTHER"},
                        {"reason": ""}, {"operation_id": "fresh", "expected_revision": 1}, {"actor": "同仁"}):
            args = {**self.base, "expected_revision": 1, "actor": "Owner", "operation_id": "request-1",
                    "reason": "請補寄送測試佐證", **changed}
            with self.subTest(changed=changed), self.assertRaises(StoreRejected):
                self.store.request_supplement(**args)
            self.assertEqual(before, self.store.path.read_bytes())

    def test_normal_cli_and_real_process_exit_recover_the_full_review_chain(self):
        cli = Path(__file__).resolve().parents[1] / "bin/knowledge"
        for phase in ("before_replace", "after_replace"):
            with self.subTest(phase=phase), tempfile.TemporaryDirectory() as root:
                directory, packet = Path(root) / "private", Path(root) / "input.json"
                def call(command, payload=None, *args, success=True):
                    if payload is not None:
                        packet.write_text(json.dumps(payload, ensure_ascii=False))
                        packet.chmod(0o600)
                    argv = [str(cli), command, "--store", str(directory), *args]
                    if payload is not None:
                        argv += ["--input", str(packet)]
                    result = subprocess.run(argv, capture_output=True, text=True)
                    self.assertEqual(0 if success else 2, result.returncode, result.stderr)
                    return json.loads(result.stdout) if success else None
                created = call("propose", self.original)
                common = {"id": created["id"], "scope": "DEMO", "actor": "Owner"}
                request = {**common, "expected_revision": 1, "operation_id": "request", "reason": "補驗證"}
                packet.write_text(json.dumps(request, ensure_ascii=False)); packet.chmod(0o600)
                bootstrap = """import os,runpy,sys
from pathlib import Path
sys.path.insert(0,str(Path(sys.argv[1]).resolve().parents[1]/'python'))
from company_store import CompanyStore
original=CompanyStore.__init__
phase=sys.argv[2]
def interrupted(self,directory):
    original(self,directory,fault=lambda point:os._exit(73) if point==phase else None)
CompanyStore.__init__=interrupted
script=sys.argv[1]
sys.argv=[script,*sys.argv[3:]]
runpy.run_path(script,run_name='__main__')
"""
                result = subprocess.run([sys.executable, "-B", "-c", bootstrap, str(cli.with_suffix(".py")), phase,
                    "request-supplement", "--store", str(directory), "--input", str(packet)], capture_output=True, text=True)
                self.assertEqual((73, ""), (result.returncode, result.stdout), result.stderr)
                receipts = [("request-supplement", request, call("request-supplement", request))]
                response = {**common, "actor": "同仁", "expected_revision": 2, "operation_id": "reply",
                            "body": "有寄送測試結果", "source_refs": source("DEMO-test", "成功"), "note": "補齊"}
                receipts.append(("respond-supplement", response, call("respond-supplement", response)))
                sides = {key: {"title": key, "body": key + "說法", "conditions": key + "條件",
                               "source_refs": source("DEMO-" + key, key)} for key in ("A", "B")}
                conflict = {**common, "expected_revision": 3, "operation_id": "conflict", "sides": sides}
                receipts.append(("set-conflict", conflict, call("set-conflict", conflict)))
                resolution = {**common, "expected_revision": 4, "operation_id": "resolve", "choice": "both", "reason": "依條件並存"}
                receipts.append(("resolve-conflict", resolution, call("resolve-conflict", resolution)))
                review = ("--id", created["id"], "--scope", "DEMO", "--reviewer", "Owner", "--decision", "APPROVE")
                call("review", None, *review, "--revision", "4", success=False)
                self.assertEqual(6, call("review", None, *review, "--revision", "5")["revision"])
                exact = call("get", None, "--id", created["id"], "--scope", "DEMO", "--revision", "6")
                self.assertTrue(all(text in exact["body"] for text in ("A說法", "B說法", "A條件", "B條件")))
                before = (directory / "knowledge.json").read_bytes()
                for command, payload, receipt in receipts:
                    self.assertEqual(receipt, call(command, payload))
                self.assertEqual(created, call("propose", self.original))
                self.assertEqual(before, (directory / "knowledge.json").read_bytes())
                rows = CompanyStore(directory).proposal_workspace(scope="DEMO")
                self.assertEqual((1, 6, 6), (len(rows), rows[0]["revision"], len(rows[0]["history"])))

    def test_corrupt_review_context_and_receipts_fail_closed_without_writes(self):
        self.request()
        original = json.loads(self.store.path.read_text())
        for value in (None, {}, {"revision": 1.0}, {"revision": True}):
            bad = copy.deepcopy(original)
            bad["records"][0]["history"][-1]["previous"] = value
            self.store.path.write_text(json.dumps(bad))
            before = self.store.path.read_bytes()
            with self.subTest(previous=value), self.assertRaises(StoreRejected):
                self.request()
            self.assertEqual(before, self.store.path.read_bytes())
        for change in (lambda row: row["review_context"]["supplement"].update(response={}),
                       lambda row: row["review_context"].update(conflict={}),
                       lambda row: row["review_context"]["supplement"].update(request_revision=True),
                       lambda row: row["history"].clear()):
            bad = copy.deepcopy(original)
            change(bad["records"][0])
            self.store.path.write_text(json.dumps(bad))
            before = self.store.path.read_bytes()
            with self.assertRaises(StoreRejected):
                self.review(2)
            self.assertEqual(before, self.store.path.read_bytes())

    def test_confirmed_part_is_separately_reviewed_parent_conflict_survives_and_replay_is_atomic(self):
        old_fields = ("title", "body", "scope", "source_refs", "proposer", "supersedes", "aspects")
        old_digest = hashlib.sha256(json.dumps({key: self.original.get(key) for key in sorted(old_fields)},
            ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()).hexdigest()
        self.assertEqual(old_digest, self.row()["proposal_request_digest"])
        self.conflict()
        parent = self.row()
        part = {"title": "可獨立確認的生效流程", "body": "須按投放流程版本核對設定。", "scope": "DEMO",
                "source_refs": parent["source_refs"], "proposer": "同仁", "idempotency_key": "confirmed-part",
                "derived_from": {"id": parent["id"], "revision": 2, "actor": "Owner", "reason": "這段不依賴日預算生效時間裁決"}}
        receipt = self.store.propose(part)
        self.assertEqual(2, len(self.store.proposal_workspace(scope="DEMO")))
        self.assertEqual(3, self.row()["revision"])
        self.assertEqual("PROPOSAL", self.row()["state"])
        self.assertNotIn("resolution", self.row()["review_context"]["conflict"])
        self.store.review(id=receipt["id"], scope="DEMO", expected_revision=1, reviewer="Owner", decision="APPROVE")
        before = self.store.path.read_bytes()
        self.assertEqual(receipt, self.store.propose(part))
        self.assertEqual(before, self.store.path.read_bytes())
        self.assertEqual([receipt["id"]], [row["id"] for row in self.store.search(query="核對設定", scope="DEMO")])
        with self.assertRaises(StoreRejected):
            self.review(3)
        for changed in ({"scope": "OTHER"}, {"source_refs": source("DEMO-unknown", "未知")},
                        {"derived_from": {**part["derived_from"], "revision": 3, "actor": "同仁"}}):
            with self.subTest(changed=changed), self.assertRaises(StoreRejected):
                self.store.propose({**part, "idempotency_key": "other-part", **changed})
            self.assertEqual(before, self.store.path.read_bytes())

    def test_confirmed_part_save_failures_never_leave_a_half_parent_child_pair(self):
        for phase in ("before_replace", "after_replace"):
            with self.subTest(phase=phase), tempfile.TemporaryDirectory() as root:
                store = CompanyStore(Path(root) / "private")
                parent = store.propose(self.original)
                store.set_proposal_conflict(id=parent["id"], scope="DEMO", expected_revision=1,
                    actor="Owner", operation_id="conflict", sides={key: {"title": key, "body": "說法" + key,
                    "conditions": "條件" + key, "source_refs": self.original["source_refs"]} for key in ("A", "B")})
                part = {**self.original, "idempotency_key": "part", "body": "可獨立確認的內容",
                        "derived_from": {"id": parent["id"], "revision": 2, "actor": "Owner", "reason": "獨立條件"}}
                def fault(point):
                    if point == phase:
                        raise OSError("合成保存失敗")
                with self.assertRaises(StoreRejected):
                    CompanyStore(store.directory, fault=fault).propose(part)
                rows = store.proposal_workspace(scope="DEMO")
                self.assertEqual(1 if phase == "before_replace" else 2, len(rows))
                self.assertEqual(2 if phase == "before_replace" else 3, rows[0]["revision"])
                receipt = store.propose(part)
                self.assertEqual(receipt, store.propose(part))
                rows = store.proposal_workspace(scope="DEMO")
                self.assertEqual((2, 3), (len(rows), rows[0]["revision"]))
                self.assertEqual([receipt["id"]], [event["child_id"] for event in rows[0]["history"]
                                                   if event["action"] == "CONFIRMED_PART_EXTRACTED"])
if __name__ == "__main__":
    unittest.main()
