"""以限時loopback真程序驗證合成服務重啟，不接正式網路或模型。"""

import hashlib
import io
import http.client
import json
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import tempfile
import unittest
from urllib.parse import urlsplit
from unittest.mock import patch

from company_store import CompanyStore, StoreRejected
import test_knowledge_test_server as fixtures

server_module, SERVER_PATH = fixtures.server_module, fixtures.SERVER_PATH


class ServiceRecoveryTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.directory = self.root / "synthetic"
        self.processes = []
        self.addCleanup(self.stop_all)

    def stop_all(self):
        for process in self.processes:
            if process.poll() is None:
                process.send_signal(signal.SIGINT)
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)
            process.stdout.close()
            process.stderr.close()

    def start(self, port=0, extra=()):
        process = subprocess.Popen([sys.executable, "-B", str(SERVER_PATH), str(port),
            "--store-directory", str(self.directory), *extra], stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True)
        self.processes.append(process)
        ready, _, _ = select.select([process.stdout], [], [], 8)
        self.assertTrue(ready, "限時等待服務啟動")
        line = process.stdout.readline()
        self.assertTrue(line, "服務須明確宣告成功，不能提前退出")
        announcement = json.loads(line)
        self.assertEqual("PERSISTENT_SYNTHETIC", announcement["storage_mode"])
        self.assertFalse(announcement["authority_attested"])
        self.assertEqual(900, announcement["expires_in_seconds"])
        url = urlsplit(announcement["url"])
        self.assertEqual("127.0.0.1", url.hostname)
        self.port = url.port
        return process

    def request(self, path, token="demo-owner", payload=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=3)
        try:
            body = None if payload is None else json.dumps(payload)
            connection.request("GET" if payload is None else "POST", path, body,
                {"Authorization": "Bearer " + token, "Content-Type": "application/json"})
            response = connection.getresponse()
            return response.status, json.loads(response.read())
        finally:
            connection.close()

    def test_http_restart_preserves_submission_approval_replay_and_denial(self):
        process = self.start()
        payload = {"title": "重啟合成測試", "body": "保留原提交及核准版本",
                   "submission_id": "12345678-1234-4234-8234-123456789abc"}
        status, draft = self.request("/api/hub/submit", "demo-submitter", payload)
        self.assertEqual(200, status)
        review = {"id": draft["id"], "revision": 1, "decision": "APPROVE"}
        status, approved = self.request("/api/hub/review", payload=review)
        self.assertEqual(200, status)
        self.assertEqual(403, self.request("/api/hub/review", "demo-limited", review)[0])
        snapshot = (self.directory / "knowledge.json").read_bytes()
        port = self.port
        process.kill()
        process.wait(timeout=5)
        self.start(port)
        # 先查讀者，不得先重播核准而掩蓋記憶體權限遺失。
        for token in ("demo-reader", "demo-submitter", "demo-owner"):
            self.assertEqual(200, self.request("/knowledge/" + draft["id"], token)[0])
            self.assertEqual(200, self.request("/knowledge/" + draft["id"] + "?revision=2", token)[0])
            self.assertIn(draft["id"], [row["id"] for row in self.request("/api/hub/state", token)[1]["approved"]])
        self.assertEqual(404, self.request("/knowledge/" + draft["id"], "demo-limited")[0])
        self.assertEqual((200, draft), self.request("/api/hub/submit", "demo-submitter", payload))
        self.assertEqual((200, approved), self.request("/api/hub/review", payload=review))
        self.assertEqual(snapshot, (self.directory / "knowledge.json").read_bytes())
        self.assertEqual(401, self.request("/api/hub/state", "unknown")[0])
        self.assertEqual(403, self.request("/api/hub/review", "demo-limited", review)[0])
        self.assertEqual(200, self.request("/knowledge/" + draft["id"], "demo-owner")[0])
        self.assertEqual(0o700, self.directory.stat().st_mode & 0o777)
        self.assertEqual(0o600, (self.directory / "knowledge.json").stat().st_mode & 0o777)

    def rejected_start(self, expected_path):
        before = hashlib.sha256(expected_path.read_bytes()).digest() if expected_path.is_file() else None
        result = subprocess.run([sys.executable, "-B", str(SERVER_PATH), "0",
            "--store-directory", str(self.directory)], capture_output=True, text=True, timeout=8)
        self.assertEqual(2, result.returncode)
        self.assertEqual("", result.stdout)
        self.assertNotIn("Traceback", result.stderr)
        if before is not None:
            self.assertEqual(before, hashlib.sha256(expected_path.read_bytes()).digest())

    def test_foreign_or_corrupt_store_is_not_adopted(self):
        CompanyStore(self.directory)._with_data(True, lambda data: (None, True))
        self.rejected_start(self.directory / "knowledge.json")
        (self.directory / "knowledge.json").write_text("{損壞資料")
        self.rejected_start(self.directory / "knowledge.json")

    def test_open_permissions_symlink_and_wrong_scope_are_rejected(self):
        server_module.open_persistent_demo(self.directory)
        self.directory.chmod(0o755)
        self.rejected_start(self.directory / "knowledge.json")
        self.directory.chmod(0o700)
        linked = self.root / "linked"
        linked.symlink_to(self.directory, target_is_directory=True)
        original = self.directory
        self.directory = linked
        self.rejected_start(original / "knowledge.json")
        self.directory = original
        data = json.loads((original / "knowledge.json").read_text())
        data["records"][0]["scope"] = "COMPANY"
        (original / "knowledge.json").write_text(json.dumps(data))
        self.rejected_start(original / "knowledge.json")

    def test_model_evidence_survives_process_restart_without_reseeding(self):
        fixture = fixtures.KnowledgeTestServerTest()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)
        saved = fixture.saved_run()
        process = self.start(extra=("--model-run-directory", str(saved)))
        snapshot = (self.directory / "knowledge.json").read_bytes()
        evidence = json.loads(snapshot)["demo_service"]["model_evidence"]
        self.assertTrue(evidence)
        process.send_signal(signal.SIGINT)
        self.assertEqual(0, process.wait(timeout=5))
        self.start()
        self.assertEqual(snapshot, (self.directory / "knowledge.json").read_bytes())
        restored = server_module.open_persistent_demo(self.directory)
        self.assertEqual(evidence, restored.model_evidence)

    def test_evidence_save_failure_can_replay_same_run_without_duplicate_proposals(self):
        fixture = fixtures.KnowledgeTestServerTest()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)
        saved = fixture.saved_run()
        demo = server_module.open_persistent_demo(self.directory)
        demo.seed_model_run(saved)
        before = (self.directory / "knowledge.json").read_bytes()
        expected = dict(demo.model_evidence)
        def fail(phase):
            if phase == "before_replace":
                raise OSError("合成磁碟保存失敗")
        demo.store._fault = fail
        with self.assertRaises(StoreRejected):
            demo.persist_model_evidence()
        self.assertEqual(before, (self.directory / "knowledge.json").read_bytes())
        restored = server_module.open_persistent_demo(self.directory)
        self.assertFalse(restored.model_evidence)
        restored.seed_model_run(saved)
        restored.persist_model_evidence()
        self.assertEqual(expected, server_module.open_persistent_demo(self.directory).model_evidence)
        self.assertEqual(len(json.loads(before)["records"]),
                         len(json.loads((self.directory / "knowledge.json").read_bytes())["records"]))

    def test_evidence_writers_merge_instead_of_overwriting_existing_evidence(self):
        first = server_module.open_persistent_demo(self.directory)
        second = server_module.open_persistent_demo(self.directory)
        first.model_evidence["synthetic-a"] = {"test": "A"}
        second.model_evidence["synthetic-b"] = {"test": "B"}
        first.persist_model_evidence()
        second.persist_model_evidence()
        self.assertEqual({"synthetic-a": {"test": "A"}, "synthetic-b": {"test": "B"}},
                         server_module.open_persistent_demo(self.directory).model_evidence)

    def test_superseded_seed_stays_out_of_current_ids_but_history_remains_readable(self):
        demo = server_module.open_persistent_demo(self.directory)
        old_id = demo.ids[0]
        old = demo.store.get(id=old_id, scope="DEMO")
        draft = demo.store.propose({"title": "更新合成種子", "body": "更新後內容",
            "scope": "DEMO", "source_refs": old["source_refs"], "proposer": "示範同仁",
            "idempotency_key": "replace-synthetic-seed", "supersedes": old_id})
        demo.review({"id": draft["id"], "revision": 1, "decision": "APPROVE"})
        restored = server_module.open_persistent_demo(self.directory)
        self.assertNotIn(old_id, restored.ids)
        self.assertIn(draft["id"], restored.ids)
        self.assertEqual(2, restored.get(old_id, "demo-reader", revision=2)["revision"])
        self.assertEqual(draft["id"], restored.get(draft["id"], "demo-reader")["id"])
        with self.assertRaises(StoreRejected):
            restored.get(draft["id"], "demo-limited")

    def test_cli_evidence_save_failure_prints_replay_instruction_before_binding(self):
        fixture = fixtures.KnowledgeTestServerTest()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)
        saved = fixture.saved_run()
        stderr = io.StringIO()
        with patch.object(sys, "argv", [str(SERVER_PATH), "0", "--store-directory",
                str(self.directory), "--model-run-directory", str(saved)]), \
             patch.object(server_module.Demo, "persist_model_evidence", side_effect=StoreRejected("合成失敗")), \
             patch.object(server_module, "HTTPServer") as bind, patch.object(sys, "stderr", stderr):
            with self.assertRaises(SystemExit) as raised:
                server_module.main()
        self.assertEqual(2, raised.exception.code)
        self.assertIn("--model-run-directory", stderr.getvalue())
        bind.assert_not_called()


if __name__ == "__main__":
    unittest.main()
