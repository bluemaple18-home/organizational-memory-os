接續原公司知識庫雙審。Owner最新明示「先把SSP-361的前置做完，再把SSP-358、365驗完關單。CUA先用假資料，不再接MCP，不逐段停等」。因此本批先核SSP360既有ReadyQA前置，再補361缺口，驗358/365；以本輪假CUA限定前景服務階段判定，不把已延後的正式CUA／production自啟強塞成本輪前置。請獨立檢查此範圍是否確實達成，缺必要成果仍NO_GO。沒有變更權限scope／建新MCP。
原2c1fb67的CUA查用／回報／評估同版兩方GO，無blocking；這次沿已接受核心，只改CompanyServer原入口容量／生命週期／health與新驗收測試，沒有新DB／writer／registry／scheduler。原Store單一knowledge.json原子lock/replace不變。SSP360入庫／舊引用／CLI及相容測試仍在本版223項中通過，核心檔案未改，既有真模型整理證據沿原SSP361收件，不重新做個人既交付功能。
本次缺口：原正常CompanyServer無總期限、容量准入／停損／health。新增storage_capacity核實際Store filesystem max(20GiB,10%)保留與projected兩份Store＋64MiB模型有界輸出，default Store16MiB；main bind前准入，--check-only驗既有Store不bind／不改原件；正常default900秒可縮短，native service_actions及每請求前檢容量與時間，超限／卷改變停止，保留原件。期限在當前有界請求完成後停止接新件，已配置CodexClient有180秒deadline與子程序cleanup；不冒充硬中斷任意trusted client。非loopback仍強制TLS。health先authenticate/current，驗Store可讀，只回READY/storage/model，不吐路徑／知識內容。容量故障→503並記stop_reason，下次native週期退出3；期限退出0。沒有開機自啟／production部署。
實測223 tests PASS/65.181s；新六項服務測試再加CUA暫時故障恢復仍活著，專用另附log。原11項CUA回報／撤權／用途／保存錯誤與兩階段修正均在223項內。新TLS整合17.791秒PASS：目前本機NIC（不是只loopback），兩獨立TCP請求的rd/finance假身分各只見common+自己的資料，empty無結果。這是同一機器的兩身分，未冒稱兩台實機。正常POST query→report→固定來源實際原生Codex一次評估→SIGKILL→同port重啟→三類原receipt／event不變，未重呼模型；撤權舊引用404／復權200；Store bytes重啟不變。真模型gpt-5.6-luna，只有固定合成知識字面值／固定report可送，authorize exact固定request；並保留實際usage、warning與模型來源標記，implementation_result仍UNKNOWN。機器容量正常負載實測，沒有壓力填磁碟或swap。
Jira既有網頁已登入且可供結案，不用MCP；尚未改票、push或正式部署。請核是否能在本輪Owner假CUA階段完成SSP360前置與SSP361/358/365，正式工程師adapter／常駐啟用另交接。不要把production NO_GO混作本輪功能結案。必要未驗就具體指出，不能只因是fake身份否定Owner明示範圍。
請單一JSON含candidate_sha256、commit、phase_verdict(GO/NO_GO)、ticket_verdicts（360/361/358/365各GO/NO_GO與reason）、production_verdict、blocking_findings(path:line/symbol,cause,impact,evidence,minimum_fix,verification)、nonblocking_findings、coverage、failure_recovery、unverified。只讀內嵌來源，不可執行任何工具或冒稱重跑；不附另一方結論。複核此次delta與受影響caller，原同hash的有效審查沿用，不重掃無關已接受模組。

固定候選
{
  "commit": "fb126314535ce675b64d1302fd3f5f07d3d49142",
  "files": [
    {
      "path": "product/company-knowledge/python/company_host.py",
      "sha256": "3625ce14c40bb1b3870997976e361793def0c451f4a6a0b54a5af388c67742cb"
    },
    {
      "path": "product/company-knowledge/bin/knowledge_server.py",
      "sha256": "1c13a55b82610e6adeeb96f9ce29dc366d5f3a50bce846aa50804f348ed0f82a"
    },
    {
      "path": "product/company-knowledge/python/test_cua_usage.py",
      "sha256": "362f60a25cd926e16376c34eb9475841f432caca8585cc473e6ad7baf58aa2bc"
    },
    {
      "path": "product/company-knowledge/README.md",
      "sha256": "7841bd1491ad31d6ce8de97cb3c78a65c47b89b399728cf78b00501a5805ee23"
    },
    {
      "path": "product/company-knowledge/python/knowledge_evaluation.py",
      "sha256": "2dc91d984b280ff673fadeea19efc1366438a91b2abf33ece03d1860723bb60a"
    },
    {
      "path": "product/company-knowledge/python/knowledge_usage.py",
      "sha256": "5ee3554b56579ae414140217e9ea5c62aa3ce0576d34d135876ccd8de12eef83"
    },
    {
      "path": "product/company-knowledge/python/knowledge_read.py",
      "sha256": "0e1d64af29ca54604e0e60023f00953062dfff236eb17a7114717366df8ecfd9"
    },
    {
      "path": "product/company-knowledge/python/company_store.py",
      "sha256": "16f369d963ad2bedfb999ee015eb67f928a4420a587e18ac8ba922d75b6e9896"
    },
    {
      "path": "product/company-knowledge/python/test_cua_permissions.py",
      "sha256": "76a4d32176fb65afdae76298864826ce3f72f2e7423d1931ef897d98ecbc6fd6"
    },
    {
      "path": "product/company-knowledge/python/test_knowledge_evaluation.py",
      "sha256": "02de554e52ce545c0ac169487e04f21f0a9847dd760b688922dcb4593b56ecc8"
    },
    {
      "path": "product/company-knowledge/python/test_company_service.py",
      "sha256": "d2da02356a121cec64bfc43bc31ab62246e36c3ebd9d124a6d8ae59f5a09cdc0"
    },
    {
      "path": ".work/JIRA-KNOWLEDGE-20261005/reviews/SSP-361-358-365-SERVICE-20261223/service_acceptance.py",
      "sha256": "fbc3ad073d93284b75e56d3a9286bf8b6c69ae75bafceb6c8deed74991eadf0f"
    }
  ],
  "candidate_sha256": "701e58c160624f957def758452100f2a5ca6c51a5d6600cb65860cbd36acc78d"
}
DIFF
diff --git a/product/company-knowledge/README.md b/product/company-knowledge/README.md
index 8c22313..61b02bc 100644
--- a/product/company-knowledge/README.md
+++ b/product/company-knowledge/README.md
@@ -68,6 +68,12 @@ product/company-knowledge/.venv/bin/python -B -m unittest discover -s product/co
 
 ## 公司查用收件與評估接點
 
+公司入口新增 `--check-only`，只驗已初始化的私有 Store、tokenizer、注入接點與容量，不綁定連接埠或改知識原件。正常啟動預設前景900秒，可用 `--max-seconds` 縮短；到期後在目前有界請求結束時停止接新件。模型 client 必須保留自己的 deadline，既有 CodexClient 會回收逾時子程序，未完成評估沿原 attempt 留存，不自動重呼。
+
+啟動、每次請求前及原生服務週期都核對實際寫入卷，保留 `max(20 GiB, filesystem容量10%)` 並預扣 Store 原件／暫存與模型有界輸出。Store 預算預設16 MiB，`--max-store-bytes` 可明示調整；容量不足、超限或寫入卷改變時停止，原件保留、不清除其他專案資料。執行期間的 `GET /api/health` 須先通過 CUA，回可用狀態及評估模型是否設定，不回儲存路徑或知識內容。
+
+假 CUA 驗收由既有可信測試程式注入，正式 adapter 留公司工程師接線。公司 NIC 監聽仍須 TLS；本批以目前機器的 NIC 上兩個獨立 TCP 請求驗兩個假身分，未冒稱兩台實體電腦。沒有安裝開機自啟或常駐排程，production 啟用另依實際部署驗收。
+
 CUA Host 沿用同一 Store 的查詢／回覆識別。`POST /api/usage-report` 接受原 `report_id`／`cases` 格式；`GET /api/usage` 可帶單一 `status=PENDING` 或 `COMPLETE`。這兩個入口只處理 CUA 本人、Host 固定 scope 的案例，caller 不能指定身分或權限。初步進度仍待回報；同仁回報的已解決不代表實作證據已核驗。
 
 Store 的 I/O 故障回 `503 SERVICE_UNAVAILABLE`，並保留 `outcome_unknown`。呼叫端須以原查詢、回報或評估識別重送對帳。評估收件已保存、模型結果尚未落盤時，同 attempt 只回原待處理收件，不能當成已評估，也不自動再叫模型；新嘗試仍須明示新識別。
diff --git a/product/company-knowledge/bin/knowledge_server.py b/product/company-knowledge/bin/knowledge_server.py
index aeb1ffe..2ab3541 100644
--- a/product/company-knowledge/bin/knowledge_server.py
+++ b/product/company-knowledge/bin/knowledge_server.py
@@ -7,8 +7,10 @@ import argparse
 import ipaddress
 import json
 import re
+import shutil
 import ssl
 import sys
+import time
 from http.server import BaseHTTPRequestHandler, HTTPServer
 from pathlib import Path
 from urllib.parse import parse_qs, urlsplit
@@ -20,6 +22,28 @@ from knowledge_retrieval import RetrievalRejected
 from synthetic_model import _constant, _pairs
 
 
+class ServiceStopped(Exception):
+    """有限前景服務在原生週期停止，不增加背景執行引擎。"""
+
+
+def storage_capacity(path, max_store_bytes):
+    """只算實際寫入卷，預留原件／原子暫存與既有模型有界輸出。"""
+    root = path.absolute()
+    while not root.exists():
+        root = root.parent
+    usage = shutil.disk_usage(root)
+    reserve = max(20 * 1024 ** 3, usage.total // 10)
+    projected = 2 * max_store_bytes + 64 * 1024 ** 2
+    file = path / "knowledge.json"
+    size = file.stat().st_size if file.exists() else 0
+    if usage.free - projected < reserve:
+        raise ServiceStopped("LOW_STORAGE")
+    if size > max_store_bytes:
+        raise ServiceStopped("STORE_BUDGET_EXCEEDED")
+    return {"device": root.stat().st_dev, "total_bytes": usage.total, "free_bytes": usage.free,
+            "reserve_bytes": reserve, "projected_bytes": projected, "store_bytes": size}
+
+
 class CompanyHandler(BaseHTTPRequestHandler):
     """身分取自可信 CUA，JSON 僅提供查用內容與原案例識別。"""
 
@@ -52,6 +76,7 @@ class CompanyHandler(BaseHTTPRequestHandler):
                 raise HostRejected(401, "UNAUTHENTICATED")
             host = self.server.host
             principal = host.authority.authenticate(self.headers["Authorization"])
+            self.server.check_resources()
             url = urlsplit(self.path)
             params = parse_qs(url.query, keep_blank_values=True, errors="strict")
             if post:
@@ -73,6 +98,11 @@ class CompanyHandler(BaseHTTPRequestHandler):
             elif url.path == "/api/session" and not params:
                 result = {"identity": principal.account_id, "scope": host.scope,
                           "identity_basis": host.identity_basis}
+            elif url.path == "/api/health" and not params:
+                host.authority.current(principal)
+                host.store.approved_revisions(scope=host.scope)
+                result = {"status": "READY", "storage": "AVAILABLE",
+                          "model": "CONFIGURED" if host.evaluation_client is not None else "DISABLED"}
             elif url.path == "/retrieve" and set(params) == {"q"} and len(params["q"]) == 1:
                 result = host.retrieve(principal, params["q"][0])
             elif url.path == "/api/usage":
@@ -95,9 +125,13 @@ class CompanyHandler(BaseHTTPRequestHandler):
         except HostRejected as error:
             self._reply(error.status, {"status": error.code})
             return
+        except ServiceStopped as error:
+            self.server.stop_reason = str(error)
+            self._reply(503, {"status": "SERVICE_UNAVAILABLE"})
+            return
         except StoreRejected as error:
             # 原 Store 以 cause 保留 I/O 故障；業務拒絕仍不洩漏案件是否存在。
-            if isinstance(error.__cause__, OSError):
+            if self.path == "/api/health" or isinstance(error.__cause__, OSError):
                 self._reply(503, {"status": "SERVICE_UNAVAILABLE", "outcome_unknown": error.outcome_unknown})
             else:
                 self._reply(404, {"status": "NOT_FOUND"})
@@ -119,6 +153,25 @@ class CompanyServer(HTTPServer):
 
     connection_timeout = 30
 
+    def check_resources(self):
+        """每個請求前及原生idle週期重核，不在低容量時接新寫入。"""
+        if not hasattr(self, "capacity"):
+            return
+        if getattr(self, "stop_reason", None):
+            raise ServiceStopped(self.stop_reason)
+        if time.monotonic() >= self.deadline:
+            raise ServiceStopped("TIME_LIMIT")
+        current = storage_capacity(self.host.store.directory, self.max_store_bytes)
+        if current["device"] != self.capacity["device"]:
+            raise ServiceStopped("FILESYSTEM_CHANGED")
+
+    def service_actions(self):
+        if not hasattr(self, "deadline"):
+            return
+        self.check_resources()
+        if time.monotonic() >= self.deadline:
+            raise ServiceStopped("TIME_LIMIT")
+
     def get_request(self):
         connection, address = super().get_request()
         connection.settimeout(self.connection_timeout)
@@ -140,9 +193,14 @@ def main(argv=None, *, authority=None, evaluation_client=None, evaluation_model=
     parser.add_argument("--port", type=int, default=8765)
     parser.add_argument("--tls-cert", type=Path)
     parser.add_argument("--tls-key", type=Path)
+    parser.add_argument("--max-seconds", type=float, default=900)
+    parser.add_argument("--max-store-bytes", type=int, default=16 * 1024 ** 2)
+    parser.add_argument("--check-only", action="store_true")
     args = parser.parse_args(argv)
     if not 0 <= args.port <= 65535:
         parser.error("連接埠須為 0 至 65535")
+    if not 0 < args.max_seconds <= 900 or not 1 <= args.max_store_bytes <= 1024 ** 3:
+        parser.error("服務期限須在900秒內，Store預算須在1 byte至1 GiB內")
     try:
         address = ipaddress.ip_address(args.listen)
         if address.version != 4:
@@ -157,22 +215,35 @@ def main(argv=None, *, authority=None, evaluation_client=None, evaluation_model=
         return 2
     try:
         from tokenizers import Tokenizer
+        capacity = storage_capacity(args.store, args.max_store_bytes)
+        if args.check_only and not (args.store / "knowledge.json").is_file():
+            raise ValueError("check-only須指定已初始化Store")
         store = CompanyStore(args.store)
         # 唯讀驗既有原件，啟動不播種合成資料。
         store.approved_revisions(scope=args.scope)
         host = CompanyHost(store, scope=args.scope, tokenizer=Tokenizer.from_file(str(args.tokenizer)),
                            authority=authority, evaluation_client=evaluation_client, evaluation_model=evaluation_model,
                            evaluation_authorize=evaluation_authorize)
+        if args.check_only:
+            print(json.dumps({"status": "CHECKED", "capacity": capacity, "scope": args.scope}), flush=True)
+            return 0
         with CompanyServer((args.listen, args.port), CompanyHandler) as server:
             server.host = host
+            server.capacity = capacity
+            server.max_store_bytes = args.max_store_bytes
+            server.deadline = time.monotonic() + args.max_seconds
             if args.tls_cert:
                 context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
                 context.minimum_version = ssl.TLSVersion.TLSv1_2
                 context.load_cert_chain(args.tls_cert, args.tls_key)
                 server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
             print(json.dumps({"status": "READY", "address": server.server_address,
-                              "scope": args.scope, "identity_provider": host.identity_basis}), flush=True)
-            server.serve_forever()
+                              "scope": args.scope, "identity_provider": host.identity_basis,
+                              "max_seconds": args.max_seconds, "capacity": capacity}), flush=True)
+            server.serve_forever(poll_interval=0.2)
+    except ServiceStopped as error:
+        print(json.dumps({"status": "STOPPED", "reason": str(error)}), flush=True)
+        return 0 if str(error) == "TIME_LIMIT" else 3
     except (OSError, ValueError, StoreRejected):
         print("公司服務無法開啟，請核對私有 Store、tokenizer 及 TLS 設定", file=sys.stderr)
         return 2
diff --git a/product/company-knowledge/python/test_company_service.py b/product/company-knowledge/python/test_company_service.py
new file mode 100644
index 0000000..19f1502
--- /dev/null
+++ b/product/company-knowledge/python/test_company_service.py
@@ -0,0 +1,161 @@
+"""原公司入口的容量准入、健康檢查與有限前景生命週期。"""
+
+import contextlib
+import io
+import json
+from pathlib import Path
+import selectors
+import socket
+import subprocess
+import sys
+import unittest
+from unittest.mock import patch
+
+import test_cua_permissions as fixtures
+from test_company_host import load_server, TOKENIZER
+from test_knowledge_evaluation import FakeEvaluationClient
+from codex_client import CodexUnavailable
+
+
+class CompanyServiceTest(unittest.TestCase):
+    def setUp(self):
+        self.helper = fixtures.CuaGroupHTTPTest()
+        self.addCleanup(self.helper.doCleanups)
+        self.helper.setUp()
+        self.helper.stop()
+
+    def start(self, extra=()):
+        helper = self.helper
+        helper.process = subprocess.Popen([sys.executable, "-B", str(Path(__file__).resolve()), "--serve-fixture",
+            str(helper.directory / "store"), str(helper.authority_path), str(TOKENIZER), *extra],
+            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
+        with selectors.DefaultSelector() as selector:
+            selector.register(helper.process.stdout, selectors.EVENT_READ)
+            self.assertTrue(selector.select(timeout=10), "服務入口未就緒")
+            line = helper.process.stdout.readline()
+        ready = json.loads(line)
+        self.assertEqual("READY", ready["status"])
+        self.ready = ready
+        helper.url = "http://127.0.0.1:" + str(ready["address"][1])
+
+    def test_capacity_and_store_budget_reject_before_binding_or_creating_new_store(self):
+        module = load_server()
+        target = self.helper.directory / "not-created"
+        argv = ["--store", str(target), "--scope", "COMPANY", "--tokenizer", str(TOKENIZER), "--port", "0"]
+        low = module.shutil._ntuple_diskusage(100 * 1024 ** 3, 99 * 1024 ** 3, 1024 ** 3)
+        with patch.object(module.shutil, "disk_usage", return_value=low), patch.object(module, "CompanyServer") as server:
+            with contextlib.redirect_stdout(io.StringIO()):
+                self.assertEqual(3, module.main(argv, authority=fixtures.FakeCuaAuthority(self.helper.authority_path)))
+            server.assert_not_called()
+        self.assertFalse(target.exists())
+        before = self.helper.store.path.read_bytes()
+        argv[1] = str(self.helper.directory / "store")
+        with patch.object(module, "CompanyServer") as server, contextlib.redirect_stdout(io.StringIO()):
+            self.assertEqual(3, module.main([*argv, "--max-store-bytes", "1"],
+                authority=fixtures.FakeCuaAuthority(self.helper.authority_path)))
+            server.assert_not_called()
+        self.assertEqual(before, self.helper.store.path.read_bytes())
+
+    def test_check_only_reads_existing_store_without_binding_or_changing_bytes(self):
+        module = load_server()
+        argv = ["--store", str(self.helper.directory / "store"), "--scope", "COMPANY",
+                "--tokenizer", str(TOKENIZER), "--check-only"]
+        before = self.helper.store.path.read_bytes()
+        output = io.StringIO()
+        with patch.object(module, "CompanyServer") as server, contextlib.redirect_stdout(output):
+            self.assertEqual(0, module.main(argv, authority=fixtures.FakeCuaAuthority(self.helper.authority_path)))
+            server.assert_not_called()
+        self.assertEqual("CHECKED", json.loads(output.getvalue())["status"])
+        self.assertEqual(before, self.helper.store.path.read_bytes())
+
+    def test_health_requires_identity_and_exposes_no_knowledge_or_storage_path(self):
+        self.start()
+        status, health = self.helper.request("/api/health")
+        self.assertEqual((200, "READY", "AVAILABLE", "CONFIGURED"),
+                         (status, health["status"], health["storage"], health["model"]))
+        self.assertNotIn(str(self.helper.directory), json.dumps(health))
+        self.assertNotIn("employee", json.dumps(health))
+        self.assertEqual(401, self.helper.request("/api/health", "unknown")[0])
+        self.helper.state["unavailable"] = True
+        self.helper.save_state()
+        self.assertEqual(503, self.helper.request("/api/health")[0])
+        with self.assertRaises(subprocess.TimeoutExpired):
+            self.helper.process.wait(timeout=0.6)
+        self.helper.state["unavailable"] = False
+        self.helper.save_state()
+        self.assertEqual(200, self.helper.request("/api/health")[0])
+
+    def test_deadline_stops_cleanly_releases_port_and_keeps_store_bytes(self):
+        before = self.helper.store.path.read_bytes()
+        self.start(("--max-seconds", "1"))
+        process = self.helper.process
+        stdout, stderr = process.communicate(timeout=6)
+        self.assertEqual(0, process.returncode, stderr)
+        self.assertEqual("TIME_LIMIT", json.loads(stdout)["reason"])
+        self.assertEqual(before, self.helper.store.path.read_bytes())
+        with socket.socket() as client:
+            self.assertNotEqual(0, client.connect_ex(("127.0.0.1", self.ready["address"][1])))
+        self.helper.process = None
+
+    def test_low_storage_during_service_stops_without_new_writes(self):
+        self.start()
+        before = self.helper.store.path.read_bytes()
+        self.helper.state["low_storage"] = True
+        self.helper.save_state()
+        process = self.helper.process
+        stdout, stderr = process.communicate(timeout=6)
+        self.assertEqual(3, process.returncode, stderr)
+        self.assertEqual("LOW_STORAGE", json.loads(stdout)["reason"])
+        self.assertEqual(before, self.helper.store.path.read_bytes())
+        self.helper.process = None
+
+    def test_timeout_or_quota_keeps_failure_and_restart_does_not_repeat_model(self):
+        self.start()
+        status, query = self.helper.query()
+        self.assertEqual(200, status)
+        payload = {"query_id": query["receipt"]["query_id"], "attempt_id": "failed-timeout"}
+        self.helper.state["model_failure"] = "TIMEOUT"
+        self.helper.save_state()
+        status, failure = self.helper.request("/api/usage-evaluation", payload=payload)
+        self.assertEqual(200, status)
+        event = failure["attempts"][0]
+        self.assertIsNone(event["result"])
+        self.assertEqual("CODEX_TIMEOUT", event["error"])
+        self.assertEqual("REAPED", event["model_metadata"]["process_reap_status"])
+        self.helper.stop()
+        self.start()
+        self.assertEqual(event, self.helper.request("/api/usage-evaluation", payload=payload)[1]["attempts"][0])
+        self.helper.state["model_failure"] = "QUOTA"
+        self.helper.save_state()
+        payload["attempt_id"] = "failed-quota"
+        status, quota = self.helper.request("/api/usage-evaluation", payload=payload)
+        self.assertEqual(200, status)
+        self.assertEqual("QUOTA", quota["attempts"][0]["model_metadata"]["failure_category"])
+        self.assertEqual(2, len((self.helper.directory / "calls.jsonl").read_text().splitlines()))
+
+
+if __name__ == "__main__" and len(sys.argv) > 1 and sys.argv[1] == "--serve-fixture":
+    module = load_server()
+    store, path, tokenizer = sys.argv[2:5]
+    authority = fixtures.FakeCuaAuthority(path)
+    disk_usage = module.shutil.disk_usage
+    def disk(location):
+        if json.loads(Path(path).read_text()).get("low_storage"):
+            return module.shutil._ntuple_diskusage(100 * 1024 ** 3, 99 * 1024 ** 3, 1024 ** 3)
+        return disk_usage(location)
+    module.shutil.disk_usage = disk
+    class Client(FakeEvaluationClient):
+        def complete(self, **request):
+            with (Path(path).parent / "calls.jsonl").open("a") as output:
+                output.write("called\n")
+            failure = authority._data().get("model_failure")
+            if failure:
+                raise CodexUnavailable("CODEX_TIMEOUT" if failure == "TIMEOUT" else "CODEX_EXIT_FAILED",
+                    {"failure_category": failure, "model_calls": 1, "api_calls": 0,
+                     "cleanup_status": "CONFIRMED", "process_reap_status": "REAPED"})
+            return super().complete(**request)
+    raise SystemExit(module.main(["--store", store, "--scope", "COMPANY", "--tokenizer", tokenizer,
+        "--port", "0", *sys.argv[5:]], authority=authority, evaluation_client=Client(),
+        evaluation_model="synthetic-evaluation", evaluation_authorize=lambda _principal, _request: True))
+elif __name__ == "__main__":
+    unittest.main()

SOURCE product/company-knowledge/bin/knowledge_server.py
1: #!/usr/bin/env python3
2: """以現有 Python Store 與公司 CUA 接點提供知識查用入口。"""
3: 
4: from __future__ import annotations
5: 
6: import argparse
7: import ipaddress
8: import json
9: import re
10: import shutil
11: import ssl
12: import sys
13: import time
14: from http.server import BaseHTTPRequestHandler, HTTPServer
15: from pathlib import Path
16: from urllib.parse import parse_qs, urlsplit
17: 
18: sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))
19: from company_host import CompanyHost, HostRejected
20: from company_store import CompanyStore, StoreRejected
21: from knowledge_retrieval import RetrievalRejected
22: from synthetic_model import _constant, _pairs
23: 
24: 
25: class ServiceStopped(Exception):
26:     """有限前景服務在原生週期停止，不增加背景執行引擎。"""
27: 
28: 
29: def storage_capacity(path, max_store_bytes):
30:     """只算實際寫入卷，預留原件／原子暫存與既有模型有界輸出。"""
31:     root = path.absolute()
32:     while not root.exists():
33:         root = root.parent
34:     usage = shutil.disk_usage(root)
35:     reserve = max(20 * 1024 ** 3, usage.total // 10)
36:     projected = 2 * max_store_bytes + 64 * 1024 ** 2
37:     file = path / "knowledge.json"
38:     size = file.stat().st_size if file.exists() else 0
39:     if usage.free - projected < reserve:
40:         raise ServiceStopped("LOW_STORAGE")
41:     if size > max_store_bytes:
42:         raise ServiceStopped("STORE_BUDGET_EXCEEDED")
43:     return {"device": root.stat().st_dev, "total_bytes": usage.total, "free_bytes": usage.free,
44:             "reserve_bytes": reserve, "projected_bytes": projected, "store_bytes": size}
45: 
46: 
47: class CompanyHandler(BaseHTTPRequestHandler):
48:     """身分取自可信 CUA，JSON 僅提供查用內容與原案例識別。"""
49: 
50:     protocol_version = "HTTP/1.0"
51:     server_version = "CompanyKnowledge"
52: 
53:     def log_message(self, *_args):
54:         # 避免 URL 的查詢、來源或憑證進入通用 HTTP log。
55:         pass
56: 
57:     def _reply(self, status, payload):
58:         body = json.dumps(payload, ensure_ascii=False, allow_nan=False).encode("utf-8")
59:         self.send_response(status)
60:         self.send_header("Content-Type", "application/json; charset=utf-8")
61:         self.send_header("Content-Length", str(len(body)))
62:         self.send_header("Cache-Control", "no-store")
63:         self.send_header("X-Content-Type-Options", "nosniff")
64:         self.end_headers()
65:         self.wfile.write(body)
66: 
67:     def do_GET(self):
68:         self._dispatch(False)
69: 
70:     def do_POST(self):
71:         self._dispatch(True)
72: 
73:     def _dispatch(self, post):
74:         try:
75:             if len(self.headers.get_all("Authorization", [])) != 1:
76:                 raise HostRejected(401, "UNAUTHENTICATED")
77:             host = self.server.host
78:             principal = host.authority.authenticate(self.headers["Authorization"])
79:             self.server.check_resources()
80:             url = urlsplit(self.path)
81:             params = parse_qs(url.query, keep_blank_values=True, errors="strict")
82:             if post:
83:                 actions = {"/api/query": host.query, "/api/usage-report": host.report,
84:                            "/api/usage-evaluation": host.evaluate}
85:                 if url.path not in actions or params or self.headers.get("Transfer-Encoding"):
86:                     raise ValueError("請求路徑或傳輸格式無效")
87:                 if len(self.headers.get_all("Content-Length", [])) != 1:
88:                     raise ValueError("內容長度無效")
89:                 size = int(self.headers["Content-Length"])
90:                 if (self.headers.get_content_type() != "application/json"
91:                         or self.headers.get_content_charset("utf-8").lower() != "utf-8") or not 0 < size <= 32768:
92:                     raise ValueError("請求格式無效")
93:                 raw = self.rfile.read(size)
94:                 if len(raw) != size:
95:                     raise ValueError("請求不完整")
96:                 payload = json.loads(raw, object_pairs_hook=_pairs, parse_constant=_constant)
97:                 result = actions[url.path](principal, payload)
98:             elif url.path == "/api/session" and not params:
99:                 result = {"identity": principal.account_id, "scope": host.scope,
100:                           "identity_basis": host.identity_basis}
101:             elif url.path == "/api/health" and not params:
102:                 host.authority.current(principal)
103:                 host.store.approved_revisions(scope=host.scope)
104:                 result = {"status": "READY", "storage": "AVAILABLE",
105:                           "model": "CONFIGURED" if host.evaluation_client is not None else "DISABLED"}
106:             elif url.path == "/retrieve" and set(params) == {"q"} and len(params["q"]) == 1:
107:                 result = host.retrieve(principal, params["q"][0])
108:             elif url.path == "/api/usage":
109:                 if set(params) - {"status"} or "status" in params and (
110:                         len(params["status"]) != 1 or params["status"][0] not in ("PENDING", "COMPLETE")):
111:                     raise ValueError("待回報清單參數無效")
112:                 result = host.usage(principal, params.get("status", [None])[0])
113:             elif match := re.fullmatch(r"/knowledge/([0-9a-f-]{36})", url.path):
114:                 values = params.get("revision", [])
115:                 if set(params) != {"revision"} or len(values) != 1 or not re.fullmatch(r"[1-9][0-9]{0,8}", values[0]):
116:                     raise ValueError("需指定精確核准版本")
117:                 result = host.get(principal, match[1], int(values[0]))
118:             elif match := re.fullmatch(r"/api/usage-reference/([0-9a-f-]{36})", url.path):
119:                 if params:
120:                     raise ValueError("引用參數無效")
121:                 result = host.references(principal, match[1])
122:             else:
123:                 self._reply(404, {"status": "NOT_FOUND"})
124:                 return
125:         except HostRejected as error:
126:             self._reply(error.status, {"status": error.code})
127:             return
128:         except ServiceStopped as error:
129:             self.server.stop_reason = str(error)
130:             self._reply(503, {"status": "SERVICE_UNAVAILABLE"})
131:             return
132:         except StoreRejected as error:
133:             # 原 Store 以 cause 保留 I/O 故障；業務拒絕仍不洩漏案件是否存在。
134:             if self.path == "/api/health" or isinstance(error.__cause__, OSError):
135:                 self._reply(503, {"status": "SERVICE_UNAVAILABLE", "outcome_unknown": error.outcome_unknown})
136:             else:
137:                 self._reply(404, {"status": "NOT_FOUND"})
138:             return
139:         except RetrievalRejected:
140:             self._reply(503, {"status": "SERVICE_UNAVAILABLE"})
141:             return
142:         except (ValueError, UnicodeError, RecursionError):
143:             self._reply(400, {"status": "INVALID_REQUEST"})
144:             return
145:         except (OSError, AttributeError, KeyError, TypeError):
146:             self._reply(503, {"status": "SERVICE_UNAVAILABLE"})
147:             return
148:         self._reply(200, result)
149: 
150: 
151: class CompanyServer(HTTPServer):
152:     """每次只處理一個有界請求，沿 Store 原子鎖維持單一正式寫入。"""
153: 
154:     connection_timeout = 30
155: 
156:     def check_resources(self):
157:         """每個請求前及原生idle週期重核，不在低容量時接新寫入。"""
158:         if not hasattr(self, "capacity"):
159:             return
160:         if getattr(self, "stop_reason", None):
161:             raise ServiceStopped(self.stop_reason)
162:         if time.monotonic() >= self.deadline:
163:             raise ServiceStopped("TIME_LIMIT")
164:         current = storage_capacity(self.host.store.directory, self.max_store_bytes)
165:         if current["device"] != self.capacity["device"]:
166:             raise ServiceStopped("FILESYSTEM_CHANGED")
167: 
168:     def service_actions(self):
169:         if not hasattr(self, "deadline"):
170:             return
171:         self.check_resources()
172:         if time.monotonic() >= self.deadline:
173:             raise ServiceStopped("TIME_LIMIT")
174: 
175:     def get_request(self):
176:         connection, address = super().get_request()
177:         connection.settimeout(self.connection_timeout)
178:         try:
179:             if isinstance(connection, ssl.SSLSocket):
180:                 connection.do_handshake()
181:         except OSError:
182:             connection.close()
183:             raise
184:         return connection, address
185: 
186: 
187: def main(argv=None, *, authority=None, evaluation_client=None, evaluation_model=None, evaluation_authorize=None):
188:     parser = argparse.ArgumentParser(description=__doc__)
189:     parser.add_argument("--store", type=Path, required=True)
190:     parser.add_argument("--scope", required=True)
191:     parser.add_argument("--tokenizer", type=Path, required=True)
192:     parser.add_argument("--listen", default="127.0.0.1")
193:     parser.add_argument("--port", type=int, default=8765)
194:     parser.add_argument("--tls-cert", type=Path)
195:     parser.add_argument("--tls-key", type=Path)
196:     parser.add_argument("--max-seconds", type=float, default=900)
197:     parser.add_argument("--max-store-bytes", type=int, default=16 * 1024 ** 2)
198:     parser.add_argument("--check-only", action="store_true")
199:     args = parser.parse_args(argv)
200:     if not 0 <= args.port <= 65535:
201:         parser.error("連接埠須為 0 至 65535")
202:     if not 0 < args.max_seconds <= 900 or not 1 <= args.max_store_bytes <= 1024 ** 3:
203:         parser.error("服務期限須在900秒內，Store預算須在1 byte至1 GiB內")
204:     try:
205:         address = ipaddress.ip_address(args.listen)
206:         if address.version != 4:
207:             parser.error("目前監聽位置須為 IPv4")
208:         loopback = address.is_loopback
209:     except ValueError:
210:         parser.error("監聽位置須為明確 IP")
211:     if bool(args.tls_cert) != bool(args.tls_key) or not loopback and args.tls_cert is None:
212:         parser.error("公司網路監聽須同時提供 TLS certificate 與 private key")
213:     if authority is None:
214:         print("公司 CUA 接點待工程師接入；測試請由驗收程式注入假資料 authority", file=sys.stderr)
215:         return 2
216:     try:
217:         from tokenizers import Tokenizer
218:         capacity = storage_capacity(args.store, args.max_store_bytes)
219:         if args.check_only and not (args.store / "knowledge.json").is_file():
220:             raise ValueError("check-only須指定已初始化Store")
221:         store = CompanyStore(args.store)
222:         # 唯讀驗既有原件，啟動不播種合成資料。
223:         store.approved_revisions(scope=args.scope)
224:         host = CompanyHost(store, scope=args.scope, tokenizer=Tokenizer.from_file(str(args.tokenizer)),
225:                            authority=authority, evaluation_client=evaluation_client, evaluation_model=evaluation_model,
226:                            evaluation_authorize=evaluation_authorize)
227:         if args.check_only:
228:             print(json.dumps({"status": "CHECKED", "capacity": capacity, "scope": args.scope}), flush=True)
229:             return 0
230:         with CompanyServer((args.listen, args.port), CompanyHandler) as server:
231:             server.host = host
232:             server.capacity = capacity
233:             server.max_store_bytes = args.max_store_bytes
234:             server.deadline = time.monotonic() + args.max_seconds
235:             if args.tls_cert:
236:                 context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
237:                 context.minimum_version = ssl.TLSVersion.TLSv1_2
238:                 context.load_cert_chain(args.tls_cert, args.tls_key)
239:                 server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
240:             print(json.dumps({"status": "READY", "address": server.server_address,
241:                               "scope": args.scope, "identity_provider": host.identity_basis,
242:                               "max_seconds": args.max_seconds, "capacity": capacity}), flush=True)
243:             server.serve_forever(poll_interval=0.2)
244:     except ServiceStopped as error:
245:         print(json.dumps({"status": "STOPPED", "reason": str(error)}), flush=True)
246:         return 0 if str(error) == "TIME_LIMIT" else 3
247:     except (OSError, ValueError, StoreRejected):
248:         print("公司服務無法開啟，請核對私有 Store、tokenizer 及 TLS 設定", file=sys.stderr)
249:         return 2
250:     except KeyboardInterrupt:
251:         return 0
252:     return 0
253: 
254: 
255: if __name__ == "__main__":
256:     raise SystemExit(main())

SOURCE product/company-knowledge/python/test_company_service.py
1: """原公司入口的容量准入、健康檢查與有限前景生命週期。"""
2: 
3: import contextlib
4: import io
5: import json
6: from pathlib import Path
7: import selectors
8: import socket
9: import subprocess
10: import sys
11: import unittest
12: from unittest.mock import patch
13: 
14: import test_cua_permissions as fixtures
15: from test_company_host import load_server, TOKENIZER
16: from test_knowledge_evaluation import FakeEvaluationClient
17: from codex_client import CodexUnavailable
18: 
19: 
20: class CompanyServiceTest(unittest.TestCase):
21:     def setUp(self):
22:         self.helper = fixtures.CuaGroupHTTPTest()
23:         self.addCleanup(self.helper.doCleanups)
24:         self.helper.setUp()
25:         self.helper.stop()
26: 
27:     def start(self, extra=()):
28:         helper = self.helper
29:         helper.process = subprocess.Popen([sys.executable, "-B", str(Path(__file__).resolve()), "--serve-fixture",
30:             str(helper.directory / "store"), str(helper.authority_path), str(TOKENIZER), *extra],
31:             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
32:         with selectors.DefaultSelector() as selector:
33:             selector.register(helper.process.stdout, selectors.EVENT_READ)
34:             self.assertTrue(selector.select(timeout=10), "服務入口未就緒")
35:             line = helper.process.stdout.readline()
36:         ready = json.loads(line)
37:         self.assertEqual("READY", ready["status"])
38:         self.ready = ready
39:         helper.url = "http://127.0.0.1:" + str(ready["address"][1])
40: 
41:     def test_capacity_and_store_budget_reject_before_binding_or_creating_new_store(self):
42:         module = load_server()
43:         target = self.helper.directory / "not-created"
44:         argv = ["--store", str(target), "--scope", "COMPANY", "--tokenizer", str(TOKENIZER), "--port", "0"]
45:         low = module.shutil._ntuple_diskusage(100 * 1024 ** 3, 99 * 1024 ** 3, 1024 ** 3)
46:         with patch.object(module.shutil, "disk_usage", return_value=low), patch.object(module, "CompanyServer") as server:
47:             with contextlib.redirect_stdout(io.StringIO()):
48:                 self.assertEqual(3, module.main(argv, authority=fixtures.FakeCuaAuthority(self.helper.authority_path)))
49:             server.assert_not_called()
50:         self.assertFalse(target.exists())
51:         before = self.helper.store.path.read_bytes()
52:         argv[1] = str(self.helper.directory / "store")
53:         with patch.object(module, "CompanyServer") as server, contextlib.redirect_stdout(io.StringIO()):
54:             self.assertEqual(3, module.main([*argv, "--max-store-bytes", "1"],
55:                 authority=fixtures.FakeCuaAuthority(self.helper.authority_path)))
56:             server.assert_not_called()
57:         self.assertEqual(before, self.helper.store.path.read_bytes())
58: 
59:     def test_check_only_reads_existing_store_without_binding_or_changing_bytes(self):
60:         module = load_server()
61:         argv = ["--store", str(self.helper.directory / "store"), "--scope", "COMPANY",
62:                 "--tokenizer", str(TOKENIZER), "--check-only"]
63:         before = self.helper.store.path.read_bytes()
64:         output = io.StringIO()
65:         with patch.object(module, "CompanyServer") as server, contextlib.redirect_stdout(output):
66:             self.assertEqual(0, module.main(argv, authority=fixtures.FakeCuaAuthority(self.helper.authority_path)))
67:             server.assert_not_called()
68:         self.assertEqual("CHECKED", json.loads(output.getvalue())["status"])
69:         self.assertEqual(before, self.helper.store.path.read_bytes())
70: 
71:     def test_health_requires_identity_and_exposes_no_knowledge_or_storage_path(self):
72:         self.start()
73:         status, health = self.helper.request("/api/health")
74:         self.assertEqual((200, "READY", "AVAILABLE", "CONFIGURED"),
75:                          (status, health["status"], health["storage"], health["model"]))
76:         self.assertNotIn(str(self.helper.directory), json.dumps(health))
77:         self.assertNotIn("employee", json.dumps(health))
78:         self.assertEqual(401, self.helper.request("/api/health", "unknown")[0])
79:         self.helper.state["unavailable"] = True
80:         self.helper.save_state()
81:         self.assertEqual(503, self.helper.request("/api/health")[0])
82:         with self.assertRaises(subprocess.TimeoutExpired):
83:             self.helper.process.wait(timeout=0.6)
84:         self.helper.state["unavailable"] = False
85:         self.helper.save_state()
86:         self.assertEqual(200, self.helper.request("/api/health")[0])
87: 
88:     def test_deadline_stops_cleanly_releases_port_and_keeps_store_bytes(self):
89:         before = self.helper.store.path.read_bytes()
90:         self.start(("--max-seconds", "1"))
91:         process = self.helper.process
92:         stdout, stderr = process.communicate(timeout=6)
93:         self.assertEqual(0, process.returncode, stderr)
94:         self.assertEqual("TIME_LIMIT", json.loads(stdout)["reason"])
95:         self.assertEqual(before, self.helper.store.path.read_bytes())
96:         with socket.socket() as client:
97:             self.assertNotEqual(0, client.connect_ex(("127.0.0.1", self.ready["address"][1])))
98:         self.helper.process = None
99: 
100:     def test_low_storage_during_service_stops_without_new_writes(self):
101:         self.start()
102:         before = self.helper.store.path.read_bytes()
103:         self.helper.state["low_storage"] = True
104:         self.helper.save_state()
105:         process = self.helper.process
106:         stdout, stderr = process.communicate(timeout=6)
107:         self.assertEqual(3, process.returncode, stderr)
108:         self.assertEqual("LOW_STORAGE", json.loads(stdout)["reason"])
109:         self.assertEqual(before, self.helper.store.path.read_bytes())
110:         self.helper.process = None
111: 
112:     def test_timeout_or_quota_keeps_failure_and_restart_does_not_repeat_model(self):
113:         self.start()
114:         status, query = self.helper.query()
115:         self.assertEqual(200, status)
116:         payload = {"query_id": query["receipt"]["query_id"], "attempt_id": "failed-timeout"}
117:         self.helper.state["model_failure"] = "TIMEOUT"
118:         self.helper.save_state()
119:         status, failure = self.helper.request("/api/usage-evaluation", payload=payload)
120:         self.assertEqual(200, status)
121:         event = failure["attempts"][0]
122:         self.assertIsNone(event["result"])
123:         self.assertEqual("CODEX_TIMEOUT", event["error"])
124:         self.assertEqual("REAPED", event["model_metadata"]["process_reap_status"])
125:         self.helper.stop()
126:         self.start()
127:         self.assertEqual(event, self.helper.request("/api/usage-evaluation", payload=payload)[1]["attempts"][0])
128:         self.helper.state["model_failure"] = "QUOTA"
129:         self.helper.save_state()
130:         payload["attempt_id"] = "failed-quota"
131:         status, quota = self.helper.request("/api/usage-evaluation", payload=payload)
132:         self.assertEqual(200, status)
133:         self.assertEqual("QUOTA", quota["attempts"][0]["model_metadata"]["failure_category"])
134:         self.assertEqual(2, len((self.helper.directory / "calls.jsonl").read_text().splitlines()))
135: 
136: 
137: if __name__ == "__main__" and len(sys.argv) > 1 and sys.argv[1] == "--serve-fixture":
138:     module = load_server()
139:     store, path, tokenizer = sys.argv[2:5]
140:     authority = fixtures.FakeCuaAuthority(path)
141:     disk_usage = module.shutil.disk_usage
142:     def disk(location):
143:         if json.loads(Path(path).read_text()).get("low_storage"):
144:             return module.shutil._ntuple_diskusage(100 * 1024 ** 3, 99 * 1024 ** 3, 1024 ** 3)
145:         return disk_usage(location)
146:     module.shutil.disk_usage = disk
147:     class Client(FakeEvaluationClient):
148:         def complete(self, **request):
149:             with (Path(path).parent / "calls.jsonl").open("a") as output:
150:                 output.write("called\n")
151:             failure = authority._data().get("model_failure")
152:             if failure:
153:                 raise CodexUnavailable("CODEX_TIMEOUT" if failure == "TIMEOUT" else "CODEX_EXIT_FAILED",
154:                     {"failure_category": failure, "model_calls": 1, "api_calls": 0,
155:                      "cleanup_status": "CONFIRMED", "process_reap_status": "REAPED"})
156:             return super().complete(**request)
157:     raise SystemExit(module.main(["--store", store, "--scope", "COMPANY", "--tokenizer", tokenizer,
158:         "--port", "0", *sys.argv[5:]], authority=authority, evaluation_client=Client(),
159:         evaluation_model="synthetic-evaluation", evaluation_authorize=lambda _principal, _request: True))
160: elif __name__ == "__main__":
161:     unittest.main()

SOURCE .work/JIRA-KNOWLEDGE-20261005/reviews/SSP-361-358-365-SERVICE-20261223/service_acceptance.py
1: """只用程式內固定假 CUA 與合成知識驗本機 NIC、真模型及重啟回執。"""
2: 
3: import copy
4: import hashlib
5: import json
6: import os
7: from pathlib import Path
8: import resource
9: import selectors
10: import ssl
11: import subprocess
12: import sys
13: import time
14: from urllib.error import HTTPError
15: from urllib.request import Request, urlopen
16: 
17: ROOT = Path(__file__).resolve().parents[4]
18: sys.path.insert(0, str(ROOT / "product/company-knowledge/python"))
19: import test_cua_permissions as fixtures
20: from test_company_host import load_server, TOKENIZER
21: from test_knowledge_evaluation import FakeEvaluationClient
22: from company_host import CompanyHost
23: from codex_client import CodexClient
24: from knowledge_evaluation import prepare_evaluation
25: from tokenizers import Tokenizer
26: 
27: OUT = Path(__file__).resolve().parent
28: MODEL = "gpt-5.6-luna"
29: NOTES = "固定合成驗收，尚未獨立驗證實作結果。"
30: EVIDENCE = [{"kind": "SELF_REPORTED", "refs": ["CUA-synthetic-task"], "notes": "固定合成同仁回報"}]
31: 
32: 
33: def assert_synthetic(request):
34:     packet = json.loads(request["input"])
35:     for entry in packet["sources"]:
36:         if entry["ref"].startswith("query/"):
37:             assert entry["text"] == "權限驗收"
38:         elif entry["ref"].startswith("report/"):
39:             report = json.loads(entry["text"])
40:             assert report["notes"] == NOTES and report["reason"] == "固定合成情境"
41:             assert report["evidence"] == EVIDENCE
42:             assert report["original_problem"] is None and report["personal_final_answer"] is None
43:         else:
44:             assert entry["text"] in {"權限驗收正文 common", "權限驗收正文 rd", "權限驗收正文 finance"}
45: 
46: 
47: def serve():
48:     store, fixture, certificate, key, address, port, mode = sys.argv[2:]
49:     module = load_server()
50:     path = Path(fixture)
51:     authority = fixtures.FakeCuaAuthority(path)
52:     original_store = module.CompanyStore
53:     def metrics(stage):
54:         size = sum(item.stat().st_size for item in Path(store).iterdir() if item.is_file())
55:         with (path.parent / "sizes.jsonl").open("a") as output:
56:             output.write(json.dumps({"stage": stage, "disk_bytes": size}) + "\n")
57:     module.CompanyStore = lambda directory: original_store(directory, fault=metrics)
58:     class Client:
59:         def complete(self, **request):
60:             assert_synthetic(request)
61:             with (path.parent / "calls.jsonl").open("a") as output:
62:                 output.write(json.dumps({"model": request["model"]}) + "\n")
63:             if mode == "real":
64:                 return CodexClient("/usr/local/bin/codex", reasoning_effort="medium", timeout_seconds=180).complete(**request)
65:             return FakeEvaluationClient().complete(**request)
66:     def authorize(principal, request):
67:         authority.current(principal)
68:         if principal.account_id != "employee-rd":
69:             return False
70:         fixed = path.parent / "fixed-request.json"
71:         if not fixed.exists():
72:             return False
73:         assert_synthetic(request)
74:         return request == json.loads(fixed.read_text())
75:     return module.main(["--store", store, "--scope", "COMPANY", "--tokenizer", str(TOKENIZER),
76:         "--listen", address, "--port", port, "--tls-cert", certificate, "--tls-key", key,
77:         "--max-seconds", "240"], authority=authority, evaluation_client=Client(),
78:         evaluation_model=MODEL, evaluation_authorize=authorize)
79: 
80: 
81: def run():
82:     helper = fixtures.CuaGroupHTTPTest()
83:     started = time.monotonic()
84:     summary = {"status": "RUNNING", "data": "FIXED_SYNTHETIC_ONLY", "identity_provider": "CUA_FIXTURE",
85:                "physical_clients": "同一台機器兩個獨立TCP請求，非兩台實體電腦", "model_calls": 0}
86:     try:
87:         helper.setUp()
88:         helper.stop()
89:         directory = helper.directory
90:         lan = subprocess.check_output(["/usr/sbin/ipconfig", "getifaddr", "en0"], text=True).strip()
91:         certificate, key = directory / "cert.pem", directory / "key.pem"
92:         config = directory / "tls.cnf"
93:         config.write_text("[req]\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\nCN=localhost\n"
94:             "[ext]\nsubjectAltName=@alt\n[alt]\nDNS.1=localhost\nIP.1=127.0.0.1\nIP.2=" + lan + "\n")
95:         subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
96:             "-keyout", str(key), "-out", str(certificate), "-days", "1", "-subj", "/CN=localhost",
97:             "-config", str(config)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
98:         context = ssl.create_default_context(cafile=str(certificate))
99:         def start(mode, port=0):
100:             helper.process = subprocess.Popen([sys.executable, "-B", str(Path(__file__).resolve()), "--serve",
101:                 str(directory / "store"), str(helper.authority_path), str(certificate), str(key), lan, str(port), mode],
102:                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
103:             with selectors.DefaultSelector() as selector:
104:                 selector.register(helper.process.stdout, selectors.EVENT_READ)
105:                 assert selector.select(timeout=10), "限時公司入口未就緒"
106:                 line = helper.process.stdout.readline()
107:             ready = json.loads(line)
108:             assert ready["status"] == "READY" and ready["identity_provider"] == "CUA_FIXTURE"
109:             summary["capacity"] = ready["capacity"]
110:             return ready["address"][1]
111:         port = start("real")
112:         def request(path, payload=None, token="cua-rd"):
113:             data = None if payload is None else json.dumps(payload, ensure_ascii=False).encode()
114:             req = Request("https://" + lan + ":" + str(port) + path, data=data,
115:                 headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
116:             try:
117:                 with urlopen(req, context=context, timeout=200) as response:
118:                     return response.status, json.load(response)
119:             except HTTPError as error:
120:                 return error.code, json.load(error)
121:         assert request("/api/health")[0] == 200
122:         matrix = []
123:         for token, names in [("cua-rd", ["common", "rd"]), ("cua-finance", ["common", "finance"]), ("cua-empty", [])]:
124:             status, reply = request("/retrieve?q=" + __import__('urllib.parse', fromlist=['quote']).quote("權限驗收"), token=token)
125:             assert status == 200
126:             assert {row["id"] for row in reply["results"]} == {helper.ids[name] for name in names}
127:             matrix.append({"identity": token, "returned": names, "unauthorized_body": False})
128:         summary["tls_nic_matrix"] = matrix
129:         query = {"request_id": "service-acceptance-query", "task_ref": "固定合成服務任務", "query": "權限驗收"}
130:         status, received = request("/api/query", query)
131:         assert status == 200
132:         receipt = received["receipt"]
133:         choices = [{"id": row["id"], "revision": row["revision"], "selected_sections": row["sections"]}
134:                    for row in receipt["reply_metadata"]["result_versions"]]
135:         case = {"query_id": receipt["query_id"], "reply_id": receipt["reply_id"], "expected_revision": 1,
136:             "outcome": "SOLVED", "notes": NOTES, "reason": "固定合成情境", "used": choices[:1], "unused": choices[1:],
137:             "evidence": EVIDENCE}
138:         report = {"report_id": "service-acceptance-report", "cases": [case]}
139:         status, saved = request("/api/usage-report", report)
140:         assert status == 200
141:         store = helper.store
142:         authority = fixtures.FakeCuaAuthority(helper.authority_path)
143:         principal = authority.authenticate("Bearer cua-rd")
144:         host = CompanyHost(store, scope="COMPANY", tokenizer=Tokenizer.from_file(str(TOKENIZER)), authority=authority)
145:         versions = {row["id"]: row["revision"] for row in receipt["reply_metadata"]["result_versions"]}
146:         with host._access(principal, versions) as callbacks:
147:             arguments = {key: callbacks[key] for key in ("readable_knowledge", "readable_aspect", "readable_conflict")}
148:             fixed = prepare_evaluation(store, query_ids=[receipt["query_id"]], scope="COMPANY", model=MODEL,
149:                 can_evaluate_case=lambda value: value == receipt["query_id"], **arguments)["request"]
150:         assert_synthetic(fixed)
151:         (directory / "fixed-request.json").write_text(json.dumps(fixed, ensure_ascii=False))
152:         (OUT / "model-request.json").write_text(json.dumps(fixed, ensure_ascii=False, indent=2))
153:         payload = {"query_id": receipt["query_id"], "attempt_id": "service-fixed-synthetic-model-1"}
154:         status, evaluated = request("/api/usage-evaluation", payload)
155:         assert status == 200
156:         event = evaluated["attempts"][0]
157:         summary["model_event"] = event
158:         summary["model_calls"] = len((directory / "calls.jsonl").read_text().splitlines())
159:         assert event["error"] is None, "真模型回件失敗，保留摘要，不自動重叫"
160:         assert event["result"]["implementation_result"] == "UNKNOWN"
161:         assert summary["model_calls"] == 1
162:         before = store.path.read_bytes()
163:         helper.stop()
164:         port = start("replay", port)
165:         assert store.path.read_bytes() == before
166:         assert request("/api/query", query)[1]["receipt"] == receipt
167:         assert request("/api/usage-report", report)[1]["receipt"] == saved["receipt"]
168:         assert request("/api/usage-evaluation", payload)[1]["attempts"] == evaluated["attempts"]
169:         assert len((directory / "calls.jsonl").read_text().splitlines()) == 1
170:         helper.state["identities"]["cua-rd"]["groups"] = ["staff"]
171:         helper.save_state()
172:         assert request("/api/usage-reference/" + receipt["query_id"])[0] == 404
173:         helper.state["identities"]["cua-rd"]["groups"] = ["staff", "rd"]
174:         helper.save_state()
175:         assert request("/api/usage-reference/" + receipt["query_id"])[0] == 200
176:         assert request("/api/usage")[1]["reported_solved"] == 1
177:         summary.update(status="PASS", query_id=receipt["query_id"], reply_id=receipt["reply_id"],
178:             restart_same_query_receipt=True, restart_same_report_receipt=True, restart_same_model_event=True,
179:             model_replay_calls=0, revoked_reference_status=404, restored_reference_status=200,
180:             restart_bytes_unchanged=True, source_version="原查詢精確核准版本",
181:             store_sha256=hashlib.sha256(store.path.read_bytes()).hexdigest())
182:         (OUT / "synthetic-store.json").write_bytes(store.path.read_bytes())
183:         (OUT / "sizes.jsonl").write_bytes((directory / "sizes.jsonl").read_bytes())
184:     finally:
185:         helper.doCleanups()
186:         summary["elapsed_seconds"] = round(time.monotonic() - started, 3)
187:         summary["waited_child_peak_rss"] = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
188:         (OUT / "integration.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2))
189:     print(json.dumps({key: summary[key] for key in ("status", "model_calls", "elapsed_seconds")}, ensure_ascii=False))
190: 
191: 
192: if __name__ == "__main__":
193:     if len(sys.argv) > 1 and sys.argv[1] == "--serve":
194:         raise SystemExit(serve())
195:     run()

SOURCE product/company-knowledge/README.md
1: # 公司知識庫 Python 開發支線
2: 
3: 本次交付 SSP-360／SSP-355 的本機開發版本，保留既有審核工作台。公司產品只走 Python，使用 uv＋.venv。
4: 
5: ```sh
6: uv sync --locked --project product/company-knowledge
7: product/company-knowledge/bin/knowledge_test_server 0 --review-workflow-demo
8: ```
9: 
10: 服務只監聽127.0.0.1，使用合成資料，15分鐘後自清；輸出本次服務URL。正常知識CLI為 product/company-knowledge/bin/knowledge。核准／退回可帶 --note；分類回饋走 classification-feedback 私有JSON，核准附回饋走 --input，與Store同一版本及回執。
11: 
12: 驗收來源索引與官方 CC＋Gemini 同版 local GO 收件見 .work/JIRA-KNOWLEDGE-20261005/reviews/SSP-360-355-ACCEPTANCE-20261215.md。必要共用依賴一併版本化，其他票不因此視為完成；尚未交付的評估與改善模組未收入本支線。個人Python三個來源模組僅為同版producer測試的原樣依賴，未改其已交付功能。歷史Ruby基準fixture名稱保留，但測試只執行Python。
13: 
14: 完整原workspace的266項測試已通過；本支線另外驗證本次產品／來源映射／HTTP審核範圍。檢索回歸需另備既有 bge-small-zh tokenizer快取，未將模型快取、.venv、原始公司資料、憑證或模型對話trace推送。
15: 
16: 正式公司Host、真個人提交、正式KM寫入切換、乾淨發版與production仍未驗，release為NO_GO；此分支不是部署。
17: 
18: ## 明示保留合成驗收資料
19: 
20: SSP-361開發分支可讓同一工作台跨程序重啟驗證提交及審核回執。先建立新的私有目錄，再以原入口指定；只接受本入口建立的合成Store，拒絕接管既有knowledge.json。
21: 
22: ```sh
23: mkdir -m 700 /private/tmp/company-km-synthetic-example
24: product/company-knowledge/bin/knowledge_test_server 0 --store-directory /private/tmp/company-km-synthetic-example
25: ```
26: 
27: 仍只監聽127.0.0.1、15分鐘後停止。Ctrl-C退出保留該目錄；再次使用相同路徑即可恢復資料。不要與--review-workflow-demo併用，也不要填個人或正式公司Store。實際路徑若經symlink會拒絕；資料權限或內容無效時exit2並保留原檔。
28: 
29: 本機重啟回歸已通過；已用官方CLI內建型號gpt-5.6-sol完成固定合成真模型整理，並驗平台核准／回讀／重啟留存；本切片已收官方CC＋Gemini同版local GO。正式公司網路／兩既有身分仍按整合範圍驗收。詳細收件見.work/JIRA-KNOWLEDGE-20261005/reviews/SSP-361-20261216/acceptance.md。
30: 
31: ## SSP-362／363 檢索與一致性
32: 
33: 本分支沿既有BM25、真正tokenizer、有界組包與獨立可信匹配。來源key／逐字可驗匹配與僅排名候選分開；匹配caller須提供可信可讀／資料用途判定。正式公司模式不因本機flag而放寬。
34: 
35: ```sh
36: product/company-knowledge/.venv/bin/python -B -m unittest discover -s product/company-knowledge/python
37: product/company-knowledge/.venv/bin/python -B .work/JIRA-KNOWLEDGE-20261005/reviews/python-retrieval-benchmark-20261215.py --model gpt-5.6-sol --output /private/tmp/company-km-retrieval-offline
38: ```
39: 
40: 第二條預設只準備固定18＋8題合成benchmark，不呼叫模型；輸出目錄須是新目錄。需要原研究fixture與tokenizer快取，模型快取不納入Git。改善迴圈旗標屬後續SSP-366原工作，不納入本批支線驗收。
41: 
42: 166項回歸含真HTTP衝突／換版／封存／冷重啟；單側衝突不洩對立主責或裁決進度，歷史引用仍按目前權限精確回讀。四配置同26題比較已完成，選最低足夠BM25＋匹配判讀。修正版已通過 Claude Code 與 Gemini 同版雙審，正式公司環境仍待驗收；詳細證據與限制見.work/JIRA-KNOWLEDGE-20261005/reviews/SSP-362-363/acceptance.md。
43: 
44: 
45: ## 公司 CUA 身分與權限組接點
46: 
47: Owner 指定公司 CUA 提供身分與權限組，正式協定待工程師確認。目前使用假 CUA 資料驗正常公司 HTTP 查詢入口。公司 Host 接受可信啟動端明示注入 authority，呼叫端 JSON 只提供查詢，不能自填身分、權限組或擴大 scope。
48: 
49: CompanyHost 使用三個既有接點，authenticate 從可信登入回件取得 employee 身分，current 重核目前帳號狀態，readable_sources 依目前權限組核可讀來源。正式 adapter 由工程師接入。可讀面向、衝突側、歷史引用與結果回報沿同一 Store 與這些回呼處理。JiraAuthority 保留為既有來源 adapter，CompanyHost 不再預設以 Jira 登入。
50: 
51: 公司 server 的 main(argv, authority=...) 使用同一 CompanyHandler、Store 與 tokenizer。未提供 CUA adapter 時，啟動在綁定連接埠及建立資料前回 exit 2。假 CUA 僅存在驗收程式，採 loopback 子程序與私有合成 Store。正常應用頁面與原審核工作台保留。
52: 
53: ```sh
54: product/company-knowledge/.venv/bin/python -B -m unittest discover -s product/company-knowledge/python -p test_cua_permissions.py -v
55: ```
56: 
57: 同一查詢的假資料權限矩陣如下。
58: 
59: | 身分 | 權限組 | 可讀資料 |
60: | --- | --- | --- |
61: | 一般同仁 | staff | 共用 |
62: | 研發同仁 | staff、rd | 共用、研發 |
63: | 財務同仁 | staff、finance | 共用、財務 |
64: | 跨組同仁 | staff、rd、finance | 共用、研發、財務 |
65: | 無授權組同仁 | 空 | 空結果 |
66: 
67: 驗收另覆蓋不得自填組別擴權、跨身分引用拒絕、權限組與來源撤權、SIGKILL重啟後仍重核、復權後同回執續用、限權面向及A／B衝突各側。停用帳號回401，CUA故障回503。這份假資料與正式CUA接線的交接範圍見原票驗收紀錄。
68: 
69: ## 公司查用收件與評估接點
70: 
71: 公司入口新增 `--check-only`，只驗已初始化的私有 Store、tokenizer、注入接點與容量，不綁定連接埠或改知識原件。正常啟動預設前景900秒，可用 `--max-seconds` 縮短；到期後在目前有界請求結束時停止接新件。模型 client 必須保留自己的 deadline，既有 CodexClient 會回收逾時子程序，未完成評估沿原 attempt 留存，不自動重呼。
72: 
73: 啟動、每次請求前及原生服務週期都核對實際寫入卷，保留 `max(20 GiB, filesystem容量10%)` 並預扣 Store 原件／暫存與模型有界輸出。Store 預算預設16 MiB，`--max-store-bytes` 可明示調整；容量不足、超限或寫入卷改變時停止，原件保留、不清除其他專案資料。執行期間的 `GET /api/health` 須先通過 CUA，回可用狀態及評估模型是否設定，不回儲存路徑或知識內容。
74: 
75: 假 CUA 驗收由既有可信測試程式注入，正式 adapter 留公司工程師接線。公司 NIC 監聽仍須 TLS；本批以目前機器的 NIC 上兩個獨立 TCP 請求驗兩個假身分，未冒稱兩台實體電腦。沒有安裝開機自啟或常駐排程，production 啟用另依實際部署驗收。
76: 
77: CUA Host 沿用同一 Store 的查詢／回覆識別。`POST /api/usage-report` 接受原 `report_id`／`cases` 格式；`GET /api/usage` 可帶單一 `status=PENDING` 或 `COMPLETE`。這兩個入口只處理 CUA 本人、Host 固定 scope 的案例，caller 不能指定身分或權限。初步進度仍待回報；同仁回報的已解決不代表實作證據已核驗。
78: 
79: Store 的 I/O 故障回 `503 SERVICE_UNAVAILABLE`，並保留 `outcome_unknown`。呼叫端須以原查詢、回報或評估識別重送對帳。評估收件已保存、模型結果尚未落盤時，同 attempt 只回原待處理收件，不能當成已評估，也不自動再叫模型；新嘗試仍須明示新識別。
80: 
81: 本人查用清單保留原回執的知識識別、版本與來源中繼資料，供撤權後繼續回報；正文與模型資料仍依目前來源權限重核。來源權限服務部分故障也會阻斷模型呼叫，不以截短資料產生改善建議。`report_id`／`attempt_id` 沿原 Store 的全域去重契約，呼叫端應用 UUID 等唯一識別；不同人重用同一字串會拒絕，不會回傳別人的結果。
82: 
83: 可信啟動程式可在 `knowledge_server.main` 注入 `evaluation_client`、`evaluation_model`、`evaluation_authorize(principal, request)` 三者，並使用原 CUA authority。用途接點須明確回 `True` 才能送模型。未設定時 `POST /api/usage-evaluation` 回 `503 EVALUATION_UNAVAILABLE`。設定後此入口只接受 `{ "attempt_id": "原操作識別", "query_id": "本人原查詢識別" }`，每次明示處理一案，沿用既有一次模型呼叫、重送不重呼、逐字引文及精確舊版驗證。模型與來源用途不由 HTTP JSON 控制，模型結果只形成待審建議。
84: 
85: `test_cua_usage.py` 以五種既有假 CUA 身分、真 HTTP 與合成模型驗回報／評估接線，不代表正式公司 CUA 或常駐部署完成。SSP-365 的 SSP-361 前置仍依原票驗收；個人端 SSP-359 不在本批重做。讀 Jira 沿用個人已交付的 Python 唯讀連線，不需為產品新增 MCP，該唯讀連線也不執行 Jira 寫入。

EVIDENCE integration.json
{
  "status": "PASS",
  "data": "FIXED_SYNTHETIC_ONLY",
  "identity_provider": "CUA_FIXTURE",
  "physical_clients": "同一台機器兩個獨立TCP請求，非兩台實體電腦",
  "model_calls": 1,
  "capacity": {
    "device": 16777234,
    "total_bytes": 494384795648,
    "free_bytes": 57318830080,
    "reserve_bytes": 49438479564,
    "projected_bytes": 100663296,
    "store_bytes": 23727
  },
  "tls_nic_matrix": [
    {
      "identity": "cua-rd",
      "returned": [
        "common",
        "rd"
      ],
      "unauthorized_body": false
    },
    {
      "identity": "cua-finance",
      "returned": [
        "common",
        "finance"
      ],
      "unauthorized_body": false
    },
    {
      "identity": "cua-empty",
      "returned": [],
      "unauthorized_body": false
    }
  ],
  "model_event": {
    "attempt_id": "service-fixed-synthetic-model-1",
    "query_id": "cc8218da-addb-4da3-82a7-98190387c3a8",
    "input_revision": 2,
    "input_digest": "bc31284807b73199582f69f1c7e2b039186d021b682949e94be4e8d2cd4aab0f",
    "request_digest": "87c547648b52cf6e8086f532190f1c0b637c5af93311241ed382032bee891759",
    "model": "gpt-5.6-luna",
    "started_at": "2026-12-23T10:40:50.371040+00:00",
    "finished_at": "2026-12-23T10:41:06.050497+00:00",
    "result": {
      "query_id": "cc8218da-addb-4da3-82a7-98190387c3a8",
      "revision": 2,
      "findings": [
        {
          "kind": "UNKNOWN",
          "summary": "缺少個人原問題與最終答案，無法判定查詢是否適用、是否解決或是否存在漏檢。",
          "next_step": "補齊個人原問題與最終答案後重新比對。",
          "evidence": [
            {
              "ref": "report/cc8218da-addb-4da3-82a7-98190387c3a8/2",
              "quote": "\"original_problem\": null, \"personal_final_answer\": null",
              "start": 355,
              "end": 410,
              "source_digest": "ea0bcfb1ebfd5831d95b6cecdcc3b4b3e81c9687153d3a3a0798196fdd00e687"
            }
          ]
        },
        {
          "kind": "REPORTED_UNRESOLVED",
          "summary": "SOLVED僅為同仁回報，實作結果仍未知，不能確認已成功。",
          "next_step": "取得獨立實測結果或可核驗產物以確認實作是否成功。",
          "evidence": [
            {
              "ref": "report/cc8218da-addb-4da3-82a7-98190387c3a8/2",
              "quote": "固定合成驗收，尚未獨立驗證實作結果。",
              "start": 155,
              "end": 173,
              "source_digest": "ea0bcfb1ebfd5831d95b6cecdcc3b4b3e81c9687153d3a3a0798196fdd00e687"
            },
            {
              "ref": "report/cc8218da-addb-4da3-82a7-98190387c3a8/2",
              "quote": "\"evidence\": [{\"kind\": \"SELF_REPORTED\", \"refs\": [\"CUA-synthetic-task\"], \"notes\": \"固定合成同仁回報\"}]",
              "start": 196,
              "end": 288,
              "source_digest": "ea0bcfb1ebfd5831d95b6cecdcc3b4b3e81c9687153d3a3a0798196fdd00e687"
            }
          ]
        }
      ],
      "unknowns": [
        "無法確認兩筆已匹配知識是否適用於個人原問題。",
        "無法確認實作結果、使用時間與驗證時間。",
        "IMPLEMENTATION_EVIDENCE_NOT_VERIFIED",
        "ORIGINAL_PROBLEM_NOT_PROVIDED",
        "PERSONAL_FINAL_ANSWER_NOT_PROVIDED"
      ],
      "reply_id": "56254af0-ed89-42e7-b00b-8e908803c800",
      "reported_outcome": "SOLVED",
      "implementation_result": "UNKNOWN",
      "result_basis": "REPORTED",
      "original_problem": "NOT_PROVIDED",
      "personal_final_answer": "NOT_PROVIDED"
    },
    "error": null,
    "model_metadata": {
      "usage": {
        "input_tokens": 16279,
        "cached_input_tokens": 0,
        "output_tokens": 515
      },
      "raw_usage": {
        "input_tokens": 16279,
        "cached_input_tokens": 0,
        "cache_write_input_tokens": 0,
        "output_tokens": 515,
        "reasoning_output_tokens": 135
      },
      "response_id": "01a2a27d-50b0-7540-8508-7ac35818bf82:item_1",
      "response_id_source": "codex_runtime_thread_item",
      "response_model": "gpt-5.6-luna",
      "response_model_source": "requested_config",
      "runtime_warning_count": 1,
      "runtime_warnings": [
        {
          "id": "item_0",
          "category": "UNKNOWN"
        }
      ],
      "transport": "codex_cli",
      "model_calls": 1,
      "api_calls": 0,
      "cleanup_status": "CONFIRMED",
      "process_reap_status": "REAPED",
      "output_token_limit_enforcement": "prompt_only",
      "requested_max_output_tokens": 4096
    },
    "source_current_at_save": true,
    "current_at_save": true
  },
  "query_id": "cc8218da-addb-4da3-82a7-98190387c3a8",
  "reply_id": "56254af0-ed89-42e7-b00b-8e908803c800",
  "restart_same_query_receipt": true,
  "restart_same_report_receipt": true,
  "restart_same_model_event": true,
  "model_replay_calls": 0,
  "revoked_reference_status": 404,
  "restored_reference_status": 200,
  "restart_bytes_unchanged": true,
  "source_version": "原查詢精確核准版本",
  "store_sha256": "850b89cf30fca2cbb654bb9e9d8d50504dca0afdc50b15150942d1b8b970482b",
  "elapsed_seconds": 17.791,
  "waited_child_peak_rss": 138379264
}
EVIDENCE service-tests.log
test_capacity_and_store_budget_reject_before_binding_or_creating_new_store (test_company_service.CompanyServiceTest.test_capacity_and_store_budget_reject_before_binding_or_creating_new_store) ... ok
test_check_only_reads_existing_store_without_binding_or_changing_bytes (test_company_service.CompanyServiceTest.test_check_only_reads_existing_store_without_binding_or_changing_bytes) ... ok
test_deadline_stops_cleanly_releases_port_and_keeps_store_bytes (test_company_service.CompanyServiceTest.test_deadline_stops_cleanly_releases_port_and_keeps_store_bytes) ... ok
test_health_requires_identity_and_exposes_no_knowledge_or_storage_path (test_company_service.CompanyServiceTest.test_health_requires_identity_and_exposes_no_knowledge_or_storage_path) ... ok
test_low_storage_during_service_stops_without_new_writes (test_company_service.CompanyServiceTest.test_low_storage_during_service_stops_without_new_writes) ... ok
test_timeout_or_quota_keeps_failure_and_restart_does_not_repeat_model (test_company_service.CompanyServiceTest.test_timeout_or_quota_keeps_failure_and_restart_does_not_repeat_model) ... ok

----------------------------------------------------------------------
Ran 6 tests in 4.068s

OK

完整回歸log SHA256 5cfdd99fde1d2a2c2627ffcf0e457d60be5dce76e5d302f0ea162594bb98acee

----------------------------------------------------------------------
Ran 223 tests in 65.181s

OK