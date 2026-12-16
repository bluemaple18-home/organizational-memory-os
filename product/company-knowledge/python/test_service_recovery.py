"""以限時loopback真程序驗證合成服務重啟，不接正式網路或模型。"""

import hashlib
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


if __name__ == "__main__":
    unittest.main()
