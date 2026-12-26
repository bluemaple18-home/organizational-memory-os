"""原公司入口的容量准入、健康檢查與有限前景生命週期。"""

import contextlib
import io
import json
from pathlib import Path
import selectors
import socket
import subprocess
import sys
import unittest
from unittest.mock import patch

import test_cua_permissions as fixtures
from test_company_host import load_server, TOKENIZER
from test_knowledge_evaluation import FakeEvaluationClient
from codex_client import CodexUnavailable


class CompanyServiceTest(unittest.TestCase):
    def setUp(self):
        self.helper = fixtures.CuaGroupHTTPTest()
        self.addCleanup(self.helper.doCleanups)
        self.helper.setUp()
        self.helper.stop()

    def start(self, extra=()):
        helper = self.helper
        helper.process = subprocess.Popen([sys.executable, "-B", str(Path(__file__).resolve()), "--serve-fixture",
            str(helper.directory / "store"), str(helper.authority_path), str(TOKENIZER), *extra],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        with selectors.DefaultSelector() as selector:
            selector.register(helper.process.stdout, selectors.EVENT_READ)
            self.assertTrue(selector.select(timeout=10), "服務入口未就緒")
            line = helper.process.stdout.readline()
        ready = json.loads(line)
        self.assertEqual("READY", ready["status"])
        self.ready = ready
        helper.url = "http://127.0.0.1:" + str(ready["address"][1])

    def test_capacity_and_store_budget_reject_before_binding_or_creating_new_store(self):
        module = load_server()
        target = self.helper.directory / "not-created"
        argv = ["--store", str(target), "--scope", "COMPANY", "--tokenizer", str(TOKENIZER), "--port", "0"]
        low = module.shutil._ntuple_diskusage(100 * 1024 ** 3, 99 * 1024 ** 3, 1024 ** 3)
        with patch.object(module.shutil, "disk_usage", return_value=low), patch.object(module, "CompanyServer") as server:
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(3, module.main(argv, authority=fixtures.FakeCuaAuthority(self.helper.authority_path)))
            server.assert_not_called()
        self.assertFalse(target.exists())
        before = self.helper.store.path.read_bytes()
        argv[1] = str(self.helper.directory / "store")
        with patch.object(module, "CompanyServer") as server, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(3, module.main([*argv, "--max-store-bytes", "1"],
                authority=fixtures.FakeCuaAuthority(self.helper.authority_path)))
            server.assert_not_called()
        self.assertEqual(before, self.helper.store.path.read_bytes())

    def test_check_only_reads_existing_store_without_binding_or_changing_bytes(self):
        module = load_server()
        argv = ["--store", str(self.helper.directory / "store"), "--scope", "COMPANY",
                "--tokenizer", str(TOKENIZER), "--check-only"]
        before = self.helper.store.path.read_bytes()
        output = io.StringIO()
        with patch.object(module, "CompanyServer") as server, contextlib.redirect_stdout(output):
            self.assertEqual(0, module.main(argv, authority=fixtures.FakeCuaAuthority(self.helper.authority_path)))
            server.assert_not_called()
        self.assertEqual("CHECKED", json.loads(output.getvalue())["status"])
        self.assertEqual(before, self.helper.store.path.read_bytes())

    def test_health_requires_identity_and_exposes_no_knowledge_or_storage_path(self):
        self.start()
        status, health = self.helper.request("/api/health")
        self.assertEqual((200, "READY", "AVAILABLE", "CONFIGURED"),
                         (status, health["status"], health["storage"], health["model"]))
        self.assertNotIn(str(self.helper.directory), json.dumps(health))
        self.assertNotIn("employee", json.dumps(health))
        self.assertEqual(401, self.helper.request("/api/health", "unknown")[0])
        self.helper.state["unavailable"] = True
        self.helper.save_state()
        self.assertEqual(503, self.helper.request("/api/health")[0])
        with self.assertRaises(subprocess.TimeoutExpired):
            self.helper.process.wait(timeout=0.6)
        self.helper.state["unavailable"] = False
        self.helper.save_state()
        self.assertEqual(200, self.helper.request("/api/health")[0])

    def test_deadline_stops_cleanly_releases_port_and_keeps_store_bytes(self):
        before = self.helper.store.path.read_bytes()
        self.start(("--max-seconds", "1"))
        process = self.helper.process
        stdout, stderr = process.communicate(timeout=6)
        self.assertEqual(0, process.returncode, stderr)
        self.assertEqual("TIME_LIMIT", json.loads(stdout)["reason"])
        self.assertEqual(before, self.helper.store.path.read_bytes())
        with socket.socket() as client:
            self.assertNotEqual(0, client.connect_ex(("127.0.0.1", self.ready["address"][1])))
        self.helper.process = None

    def test_low_storage_during_service_stops_without_new_writes(self):
        self.start()
        before = self.helper.store.path.read_bytes()
        self.helper.state["low_storage"] = True
        self.helper.save_state()
        process = self.helper.process
        stdout, stderr = process.communicate(timeout=6)
        self.assertEqual(3, process.returncode, stderr)
        self.assertEqual("LOW_STORAGE", json.loads(stdout)["reason"])
        self.assertEqual(before, self.helper.store.path.read_bytes())
        self.helper.process = None

    def test_timeout_or_quota_keeps_failure_and_restart_does_not_repeat_model(self):
        self.start()
        status, query = self.helper.query()
        self.assertEqual(200, status)
        payload = {"query_id": query["receipt"]["query_id"], "attempt_id": "failed-timeout"}
        self.helper.state["model_failure"] = "TIMEOUT"
        self.helper.save_state()
        status, failure = self.helper.request("/api/usage-evaluation", payload=payload)
        self.assertEqual(200, status)
        event = failure["attempts"][0]
        self.assertIsNone(event["result"])
        self.assertEqual("CODEX_TIMEOUT", event["error"])
        self.assertEqual("REAPED", event["model_metadata"]["process_reap_status"])
        self.helper.stop()
        self.start()
        self.assertEqual(event, self.helper.request("/api/usage-evaluation", payload=payload)[1]["attempts"][0])
        self.helper.state["model_failure"] = "QUOTA"
        self.helper.save_state()
        payload["attempt_id"] = "failed-quota"
        status, quota = self.helper.request("/api/usage-evaluation", payload=payload)
        self.assertEqual(200, status)
        self.assertEqual("QUOTA", quota["attempts"][0]["model_metadata"]["failure_category"])
        self.assertEqual(2, len((self.helper.directory / "calls.jsonl").read_text().splitlines()))


if __name__ == "__main__" and len(sys.argv) > 1 and sys.argv[1] == "--serve-fixture":
    module = load_server()
    store, path, tokenizer = sys.argv[2:5]
    authority = fixtures.FakeCuaAuthority(path)
    disk_usage = module.shutil.disk_usage
    def disk(location):
        if json.loads(Path(path).read_text()).get("low_storage"):
            return module.shutil._ntuple_diskusage(100 * 1024 ** 3, 99 * 1024 ** 3, 1024 ** 3)
        return disk_usage(location)
    module.shutil.disk_usage = disk
    class Client(FakeEvaluationClient):
        def complete(self, **request):
            with (Path(path).parent / "calls.jsonl").open("a") as output:
                output.write("called\n")
            failure = authority._data().get("model_failure")
            if failure:
                raise CodexUnavailable("CODEX_TIMEOUT" if failure == "TIMEOUT" else "CODEX_EXIT_FAILED",
                    {"failure_category": failure, "model_calls": 1, "api_calls": 0,
                     "cleanup_status": "CONFIRMED", "process_reap_status": "REAPED"})
            return super().complete(**request)
    raise SystemExit(module.main(["--store", store, "--scope", "COMPANY", "--tokenizer", tokenizer,
        "--port", "0", *sys.argv[5:]], authority=authority, evaluation_client=Client(),
        evaluation_model="synthetic-evaluation", evaluation_authorize=lambda _principal, _request: True))
elif __name__ == "__main__":
    unittest.main()
