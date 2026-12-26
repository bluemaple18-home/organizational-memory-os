"""只用程式內固定假 CUA 與合成知識驗本機 NIC、真模型及重啟回執。"""

import copy
import hashlib
import json
import os
from pathlib import Path
import resource
import selectors
import ssl
import subprocess
import sys
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / "product/company-knowledge/python"))
import test_cua_permissions as fixtures
from test_company_host import load_server, TOKENIZER
from test_knowledge_evaluation import FakeEvaluationClient
from company_host import CompanyHost
from codex_client import CodexClient
from knowledge_evaluation import prepare_evaluation
from tokenizers import Tokenizer

OUT = Path(__file__).resolve().parent
MODEL = "gpt-5.6-luna"
NOTES = "固定合成驗收，尚未獨立驗證實作結果。"
EVIDENCE = [{"kind": "SELF_REPORTED", "refs": ["CUA-synthetic-task"], "notes": "固定合成同仁回報"}]


def assert_synthetic(request):
    packet = json.loads(request["input"])
    for entry in packet["sources"]:
        if entry["ref"].startswith("query/"):
            assert entry["text"] == "權限驗收"
        elif entry["ref"].startswith("report/"):
            report = json.loads(entry["text"])
            assert report["notes"] == NOTES and report["reason"] == "固定合成情境"
            assert report["evidence"] == EVIDENCE
            assert report["original_problem"] is None and report["personal_final_answer"] is None
        else:
            assert entry["text"] in {"權限驗收正文 common", "權限驗收正文 rd", "權限驗收正文 finance"}


def serve():
    store, fixture, certificate, key, address, port, mode = sys.argv[2:]
    module = load_server()
    path = Path(fixture)
    authority = fixtures.FakeCuaAuthority(path)
    original_store = module.CompanyStore
    def metrics(stage):
        size = sum(item.stat().st_size for item in Path(store).iterdir() if item.is_file())
        with (path.parent / "sizes.jsonl").open("a") as output:
            output.write(json.dumps({"stage": stage, "disk_bytes": size}) + "\n")
    module.CompanyStore = lambda directory: original_store(directory, fault=metrics)
    class Client:
        def complete(self, **request):
            assert_synthetic(request)
            with (path.parent / "calls.jsonl").open("a") as output:
                output.write(json.dumps({"model": request["model"]}) + "\n")
            if mode == "real":
                return CodexClient("/usr/local/bin/codex", reasoning_effort="medium", timeout_seconds=180).complete(**request)
            return FakeEvaluationClient().complete(**request)
    def authorize(principal, request):
        authority.current(principal)
        if principal.account_id != "employee-rd":
            return False
        fixed = path.parent / "fixed-request.json"
        if not fixed.exists():
            return False
        assert_synthetic(request)
        return request == json.loads(fixed.read_text())
    return module.main(["--store", store, "--scope", "COMPANY", "--tokenizer", str(TOKENIZER),
        "--listen", address, "--port", port, "--tls-cert", certificate, "--tls-key", key,
        "--max-seconds", "240"], authority=authority, evaluation_client=Client(),
        evaluation_model=MODEL, evaluation_authorize=authorize)


def run():
    helper = fixtures.CuaGroupHTTPTest()
    started = time.monotonic()
    summary = {"status": "RUNNING", "data": "FIXED_SYNTHETIC_ONLY", "identity_provider": "CUA_FIXTURE",
               "physical_clients": "同一台機器兩個獨立TCP請求，非兩台實體電腦", "model_calls": 0}
    try:
        helper.setUp()
        helper.stop()
        directory = helper.directory
        lan = subprocess.check_output(["/usr/sbin/ipconfig", "getifaddr", "en0"], text=True).strip()
        certificate, key = directory / "cert.pem", directory / "key.pem"
        config = directory / "tls.cnf"
        config.write_text("[req]\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\nCN=localhost\n"
            "[ext]\nsubjectAltName=@alt\n[alt]\nDNS.1=localhost\nIP.1=127.0.0.1\nIP.2=" + lan + "\n")
        subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", str(key), "-out", str(certificate), "-days", "1", "-subj", "/CN=localhost",
            "-config", str(config)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
        context = ssl.create_default_context(cafile=str(certificate))
        def start(mode, port=0):
            helper.process = subprocess.Popen([sys.executable, "-B", str(Path(__file__).resolve()), "--serve",
                str(directory / "store"), str(helper.authority_path), str(certificate), str(key), lan, str(port), mode],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            with selectors.DefaultSelector() as selector:
                selector.register(helper.process.stdout, selectors.EVENT_READ)
                assert selector.select(timeout=10), "限時公司入口未就緒"
                line = helper.process.stdout.readline()
            ready = json.loads(line)
            assert ready["status"] == "READY" and ready["identity_provider"] == "CUA_FIXTURE"
            summary["capacity"] = ready["capacity"]
            return ready["address"][1]
        port = start("real")
        def request(path, payload=None, token="cua-rd"):
            data = None if payload is None else json.dumps(payload, ensure_ascii=False).encode()
            req = Request("https://" + lan + ":" + str(port) + path, data=data,
                headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
            try:
                with urlopen(req, context=context, timeout=200) as response:
                    return response.status, json.load(response)
            except HTTPError as error:
                return error.code, json.load(error)
        assert request("/api/health")[0] == 200
        matrix = []
        for token, names in [("cua-rd", ["common", "rd"]), ("cua-finance", ["common", "finance"]), ("cua-empty", [])]:
            status, reply = request("/retrieve?q=" + __import__('urllib.parse', fromlist=['quote']).quote("權限驗收"), token=token)
            assert status == 200
            assert {row["id"] for row in reply["results"]} == {helper.ids[name] for name in names}
            matrix.append({"identity": token, "returned": names, "unauthorized_body": False})
        summary["tls_nic_matrix"] = matrix
        query = {"request_id": "service-acceptance-query", "task_ref": "固定合成服務任務", "query": "權限驗收"}
        status, received = request("/api/query", query)
        assert status == 200
        receipt = received["receipt"]
        choices = [{"id": row["id"], "revision": row["revision"], "selected_sections": row["sections"]}
                   for row in receipt["reply_metadata"]["result_versions"]]
        case = {"query_id": receipt["query_id"], "reply_id": receipt["reply_id"], "expected_revision": 1,
            "outcome": "SOLVED", "notes": NOTES, "reason": "固定合成情境", "used": choices[:1], "unused": choices[1:],
            "evidence": EVIDENCE}
        report = {"report_id": "service-acceptance-report", "cases": [case]}
        status, saved = request("/api/usage-report", report)
        assert status == 200
        store = helper.store
        authority = fixtures.FakeCuaAuthority(helper.authority_path)
        principal = authority.authenticate("Bearer cua-rd")
        host = CompanyHost(store, scope="COMPANY", tokenizer=Tokenizer.from_file(str(TOKENIZER)), authority=authority)
        versions = {row["id"]: row["revision"] for row in receipt["reply_metadata"]["result_versions"]}
        with host._access(principal, versions) as callbacks:
            arguments = {key: callbacks[key] for key in ("readable_knowledge", "readable_aspect", "readable_conflict")}
            fixed = prepare_evaluation(store, query_ids=[receipt["query_id"]], scope="COMPANY", model=MODEL,
                can_evaluate_case=lambda value: value == receipt["query_id"], **arguments)["request"]
        assert_synthetic(fixed)
        (directory / "fixed-request.json").write_text(json.dumps(fixed, ensure_ascii=False))
        (OUT / "model-request.json").write_text(json.dumps(fixed, ensure_ascii=False, indent=2))
        payload = {"query_id": receipt["query_id"], "attempt_id": "service-fixed-synthetic-model-1"}
        status, evaluated = request("/api/usage-evaluation", payload)
        assert status == 200
        event = evaluated["attempts"][0]
        summary["model_event"] = event
        summary["model_calls"] = len((directory / "calls.jsonl").read_text().splitlines())
        assert event["error"] is None, "真模型回件失敗，保留摘要，不自動重叫"
        assert event["result"]["implementation_result"] == "UNKNOWN"
        assert summary["model_calls"] == 1
        before = store.path.read_bytes()
        helper.stop()
        port = start("replay", port)
        assert store.path.read_bytes() == before
        assert request("/api/query", query)[1]["receipt"] == receipt
        assert request("/api/usage-report", report)[1]["receipt"] == saved["receipt"]
        assert request("/api/usage-evaluation", payload)[1]["attempts"] == evaluated["attempts"]
        assert len((directory / "calls.jsonl").read_text().splitlines()) == 1
        helper.state["identities"]["cua-rd"]["groups"] = ["staff"]
        helper.save_state()
        assert request("/api/usage-reference/" + receipt["query_id"])[0] == 404
        helper.state["identities"]["cua-rd"]["groups"] = ["staff", "rd"]
        helper.save_state()
        assert request("/api/usage-reference/" + receipt["query_id"])[0] == 200
        assert request("/api/usage")[1]["reported_solved"] == 1
        summary.update(status="PASS", query_id=receipt["query_id"], reply_id=receipt["reply_id"],
            restart_same_query_receipt=True, restart_same_report_receipt=True, restart_same_model_event=True,
            model_replay_calls=0, revoked_reference_status=404, restored_reference_status=200,
            restart_bytes_unchanged=True, source_version="原查詢精確核准版本",
            store_sha256=hashlib.sha256(store.path.read_bytes()).hexdigest())
        (OUT / "synthetic-store.json").write_bytes(store.path.read_bytes())
        (OUT / "sizes.jsonl").write_bytes((directory / "sizes.jsonl").read_bytes())
    finally:
        helper.doCleanups()
        summary["elapsed_seconds"] = round(time.monotonic() - started, 3)
        summary["waited_child_peak_rss"] = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
        (OUT / "integration.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2))
    print(json.dumps({key: summary[key] for key in ("status", "model_calls", "elapsed_seconds")}, ensure_ascii=False))


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--serve":
        raise SystemExit(serve())
    run()
