"""公司 Host 的正常 HTTP／Store 驗收；OAuth authority 使用明示 fixture。"""

import copy
import importlib.util
import json
import os
import socket
import ssl
import threading
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from dataclasses import replace
from unittest.mock import patch, MagicMock

import company_host
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

from company_host import API, RESOURCES, CompanyHost, HostRejected, JiraAuthority
from company_store import CompanyStore

ROOT = Path(__file__).resolve().parents[3]
TOKENIZER = ROOT / ".tools/company-rag-research-20261208/probe/models/bge-small-zh/tokenizer.json"


def load_server():
    spec = importlib.util.spec_from_file_location("company_server", ROOT / "product/company-knowledge/bin/knowledge_server.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class FixtureJira:
    """測試的可變來源權限，與正式 Atlassian 帳號驗收分開記錄。"""

    def __init__(self, path):
        self.path = Path(path)

    def __call__(self, url, token):
        data = json.loads(self.path.read_text())
        if data.get("unavailable"):
            raise HostRejected(503, "AUTHORITY_UNAVAILABLE")
        person = data["people"].get(token)
        if person is None:
            return 401, None
        if url == RESOURCES:
            from jira_queue import CLOUD_ID, SITE
            return 200, [{"id": person.get("cloud_id", CLOUD_ID), "url": SITE,
                          "scopes": person.get("scopes", ["read:jira-work", "read:jira-user"])}]
        if url == API + "/myself":
            return 200, {"accountId": person["identity"], "active": person.get("active", True), "accountType": "atlassian"}
        if data.get("source_unavailable"):
            raise HostRejected(503, "AUTHORITY_UNAVAILABLE")
        path = url.removeprefix(API + "/issue/")
        key = path.split("?")[0].split("/")[0]
        if key not in person["sources"]:
            return 404, None
        if "/comment/" in path:
            comment = path.split("/comment/")[1]
            return (200, {"id": comment}) if comment in person.get("comments", []) else (404, None)
        return 200, {"id": "10001", "key": key, "fields": {"updated": "2026-12-09T00:00:00Z"}}


class CompanyHostHTTPTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="company-host-qa-")
        self.directory = Path(self.temp.name)
        self.store = CompanyStore(self.directory / "store")
        self.state = {"people": {"qa-a": {"identity": "account-a", "sources": ["SYNTH-900", "SYNTH-901"]},
                                 "qa-b": {"identity": "account-b", "sources": ["SYNTH-900"]}}}
        self.state_path = self.directory / "authority.json"
        self.save_state()
        self.process = None
        self.counter = 0
        self.start()

    def tearDown(self):
        self.stop()
        self.temp.cleanup()

    def save_state(self):
        pending = self.state_path.with_suffix(".tmp")
        pending.write_text(json.dumps(self.state))
        pending.replace(self.state_path)

    def start(self):
        env = os.environ.copy()
        env["PYTHONPATH"] = str(Path(__file__).parent)
        self.process = subprocess.Popen([sys.executable, "-B", str(Path(__file__).resolve()), "--serve-fixture",
            str(self.directory / "store"), str(self.state_path), str(TOKENIZER)], env=env,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        line = self.process.stdout.readline()
        if not line:
            self.fail(self.process.stderr.read(2000))
        self.url = json.loads(line)["url"]

    def stop(self):
        if self.process is not None:
            self.process.kill()
            self.process.communicate(timeout=5)
            self.process = None

    def request(self, path, *, token="qa-a", payload=None, headers=None):
        actual = {"Authorization": "Bearer " + token} if token else {}
        if headers:
            actual.update(headers)
        data = None
        if payload is not None:
            data = json.dumps(payload).encode()
            actual["Content-Type"] = "application/json"
        request = Request(self.url + path, data=data, headers=actual)
        try:
            with urlopen(request, timeout=25) as response:
                self.assertEqual("no-store", response.headers.get("Cache-Control"))
                return response.status, json.load(response)
        except HTTPError as error:
            return error.code, json.load(error)

    def propose(self, key="SYNTH-900", *, supersedes=None, source=None, aspects=None, approved=True):
        self.counter += 1
        payload = {"title": "公司通知知識", "body": "通知信在整點寄出", "scope": "COMPANY",
                   "source_refs": [{"ref": source or key + "#/fields/description", "digest": "a" * 64}],
                   "proposer": "fixture-author", "idempotency_key": "host-qa-" + str(self.counter),
                   "submission_context": {"group": "RD", "primary_owner": "fixture-owner"}}
        if supersedes:
            payload["supersedes"] = supersedes
        if aspects:
            payload["aspects"] = aspects
        row = self.store.propose(payload)
        if approved:
            self.store.review(id=row["id"], scope="COMPANY", expected_revision=1, reviewer="fixture-owner", decision="APPROVE")
        return row["id"]

    def retrieve(self, token="qa-a", query="SYNTH-900"):
        return self.request("/retrieve?" + urlencode({"q": query}), token=token)

    def query(self, token="qa-a", **extra):
        return self.request("/api/query", token=token,
            payload={"request_id": "same-request", "task_ref": "qa-task", "query": "SYNTH-900", **extra})

    def test_two_identities_come_from_authority_and_invalid_tokens_are_denied(self):
        self.assertEqual("account-a", self.request("/api/session")[1]["identity"])
        self.assertEqual("account-b", self.request("/api/session", token="qa-b")[1]["identity"])
        self.assertEqual(200, self.query(scope="COMPANY")[0])
        for token in (None, "demo-owner", "unknown"):
            self.assertEqual(401, self.request("/api/session", token=token)[0])
        for extra in ({"identity": "account-a"}, {"scope": "OTHER"}, {"permissions": ["all"]}):
            self.assertEqual(400, self.query(**extra)[0])

    def test_wrong_site_scope_or_disabled_account_are_denied(self):
        for delta in ({"cloud_id": "wrong"}, {"scopes": ["read:jira-work"]}, {"active": False}):
            original = copy.deepcopy(self.state)
            self.state["people"]["qa-a"].update(delta)
            self.save_state()
            self.assertEqual(403, self.request("/api/session")[0])
            self.state = original
        self.save_state()
        authority = JiraAuthority(FixtureJira(self.state_path))
        principal = authority.authenticate("Bearer qa-a")
        self.assertNotIn("qa-a", repr(principal))

    def test_source_permissions_are_checked_for_search_and_exact_versions(self):
        row_id = self.propose("SYNTH-901")
        self.assertEqual([row_id], [x["id"] for x in self.retrieve(query="SYNTH-901")[1]["results"]])
        denied = self.retrieve(token="qa-b", query="SYNTH-901")
        self.assertEqual((200, []), (denied[0], denied[1]["results"]))
        self.assertNotIn("通知信在整點寄出", str(denied))
        self.assertEqual(404, self.request(f"/knowledge/{row_id}?revision=2", token="qa-b")[0])
        exact = self.request(f"/knowledge/{row_id}?revision=2")
        self.assertEqual(200, exact[0])
        self.assertNotIn("history", exact[1])

    def test_query_replay_is_identity_scoped_and_revocation_survives_kill(self):
        self.propose()
        first = self.query()
        self.assertEqual(200, first[0], first)
        again = self.query()
        self.assertEqual(first[1]["receipt"], again[1]["receipt"])
        self.assertTrue(again[1]["replayed"])
        query_id = first[1]["receipt"]["query_id"]
        self.assertEqual(404, self.request("/api/usage-reference/" + query_id, token="qa-b")[0])
        self.assertEqual(200, self.query("qa-b")[0])
        self.state["people"]["qa-a"]["sources"] = []
        self.save_state()
        self.assertEqual([], self.retrieve()[1]["results"])
        self.assertEqual(404, self.query()[0])
        self.assertEqual(404, self.request("/api/usage-reference/" + query_id)[0])
        before = self.store.path.read_bytes()
        self.stop()
        self.start()
        self.assertEqual([], self.retrieve()[1]["results"])
        self.assertEqual(404, self.request("/api/usage-reference/" + query_id)[0])
        self.assertEqual(before, self.store.path.read_bytes())
        self.state["people"]["qa-a"]["sources"] = ["SYNTH-900"]
        self.save_state()
        self.assertEqual(200, self.request("/api/usage-reference/" + query_id)[0])
        self.assertEqual(first[1]["receipt"], self.query()[1]["receipt"])

    def test_historical_reply_stays_exact_after_replacement_and_archive_refuses(self):
        old = self.propose()
        first = self.query()[1]
        new = self.propose(supersedes=old)
        current = self.retrieve()[1]
        self.assertEqual([new], [x["id"] for x in current["results"]])
        history = self.request("/api/usage-reference/" + first["receipt"]["query_id"])
        self.assertEqual((old, 2), (history[1]["results"][0]["id"], history[1]["results"][0]["revision"]))
        self.assertEqual(200, self.request(f"/knowledge/{new}?revision=2")[0])
        self.store.archive(id=new, expected_revision=2, actor="fixture-owner")
        self.assertEqual(404, self.request(f"/knowledge/{new}?revision=2")[0])

    def test_comment_visibility_is_independent_of_issue_visibility(self):
        self.propose(source="SYNTH-900#/comments/100/body")
        self.assertEqual([], self.retrieve()[1]["results"])
        self.state["people"]["qa-a"]["comments"] = ["100"]
        self.save_state()
        self.assertTrue(self.retrieve()[1]["results"])
        self.state["people"]["qa-a"]["comments"] = []
        self.save_state()
        self.assertEqual([], self.retrieve()[1]["results"])

    def test_authority_failure_is_service_unavailable_and_never_returns_content(self):
        self.propose()
        self.state["unavailable"] = True
        self.save_state()
        result = self.retrieve()
        self.assertEqual(503, result[0])
        self.assertNotIn("通知信在整點寄出", str(result))

    def test_source_authority_failure_is_503_after_successful_authentication(self):
        row_id = self.propose()
        self.state["source_unavailable"] = True
        self.save_state()
        self.assertEqual(503, self.retrieve()[0])
        self.assertEqual(503, self.request(f"/knowledge/{row_id}?revision=2")[0])

    def test_restricted_aspects_and_single_side_conflict_use_source_authority(self):
        aspect = {"id": "restricted", "title": "限權細節", "body": "不可洩漏面向內容",
                  "source_refs": [{"ref": "SYNTH-901#/fields/description", "digest": "b" * 64}]}
        old = self.propose(aspects=[aspect])
        owner = self.request(f"/knowledge/{old}?revision=2")
        self.assertEqual(["restricted"], [x["id"] for x in owner[1]["aspects"]])
        limited = self.request(f"/knowledge/{old}?revision=2", token="qa-b")
        self.assertEqual([], limited[1]["aspects"])
        self.assertNotIn("不可洩漏面向內容", str(limited))
        draft = self.propose("SYNTH-901", supersedes=old, approved=False)
        sides = {
            "A": {"title": "立即", "body": "舊流程立即生效", "conditions": "舊流程",
                  "source_refs": [{"ref": "SYNTH-900#/fields/description", "digest": "a" * 64}]},
            "B": {"title": "整點", "body": "另一方私有衝突內容", "conditions": "新流程",
                  "source_refs": [{"ref": "SYNTH-901#/fields/description", "digest": "b" * 64}]}}
        self.store.set_proposal_conflict(id=draft, scope="COMPANY", expected_revision=1,
            actor="fixture-owner", operation_id="conflict", sides=sides)
        full = self.retrieve()[1]
        conflict = full["results"][0]["conflicts"][0]
        self.assertEqual({"A", "B"}, set(conflict["sides"]))
        self.assertEqual("fixture-owner", conflict["responsible_owner"])
        partial = self.retrieve("qa-b")[1]
        single = partial["results"][0]["conflicts"][0]
        self.assertEqual({"A"}, set(single["sides"]))
        for private in (draft, "另一方私有衝突內容", "SYNTH-901", "fixture-owner", "不可洩漏面向內容"):
            self.assertNotIn(private, json.dumps(partial, ensure_ascii=False))
        current = next(row for row in self.store.proposal_workspace(scope="COMPANY") if row["id"] == draft)
        resolution = self.store.resolve_proposal_conflict(id=draft, scope="COMPANY",
            expected_revision=current["revision"], actor="fixture-owner", operation_id="resolve", choice="both", reason="兩版本各適用原流程")
        self.assertEqual([old], [x["id"] for x in self.retrieve()[1]["results"]])
        self.store.review(id=draft, scope="COMPANY", expected_revision=resolution["revision"],
                          reviewer="fixture-owner", decision="APPROVE")
        self.assertEqual([draft], [x["id"] for x in self.retrieve()[1]["results"]])
        self.stop()
        self.start()
        self.assertEqual([draft], [x["id"] for x in self.retrieve()[1]["results"]])
        self.assertEqual([], self.retrieve("qa-b")[1]["results"])

    def test_identity_revocation_and_unsupported_source_never_return_content(self):
        self.propose()
        self.assertTrue(self.retrieve()[1]["results"])
        self.state["people"]["qa-a"]["active"] = False
        self.save_state()
        self.assertEqual(403, self.retrieve()[0])
        self.state["people"]["qa-a"]["active"] = True
        self.save_state()
        authority = JiraAuthority(FixtureJira(self.state_path))
        principal = authority.authenticate("Bearer qa-a")
        for ref in ("SYNTH-900", "SYNTH-900#/fields/comment/comments/0/body", "https://other.example/private"):
            self.assertFalse(authority.readable_sources(principal, [{"ref": ref, "digest": "a" * 64}]))

    def test_tls_silent_and_plain_connections_expire_then_https_still_works(self):
        module = load_server()
        certificate, key = self.directory / "cert.pem", self.directory / "key.pem"
        subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", str(key), "-out", str(certificate), "-days", "1", "-subj", "/CN=localhost",
            "-addext", "subjectAltName=IP:127.0.0.1"], capture_output=True, check=True, timeout=10)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(certificate, key)
        with module.CompanyServer(("127.0.0.1", 0), module.CompanyHandler) as server:
            server.connection_timeout = 0.2
            server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            address = server.server_address
            try:
                with socket.create_connection(address, timeout=2) as silent:
                    silent.settimeout(2)
                    self.assertEqual(b"", silent.recv(1))
                with socket.create_connection(address, timeout=2) as plain:
                    plain.sendall(b"GET / HTTP/1.0\r\n\r\n")
                    try:
                        closed = plain.recv(1)
                    except ConnectionResetError:
                        closed = b""
                    self.assertEqual(b"", closed)
                with self.assertRaises(HTTPError) as caught:
                    urlopen("https://127.0.0.1:" + str(address[1]) + "/api/session",
                            context=ssl.create_default_context(cafile=str(certificate)), timeout=2)
                self.assertEqual(401, caught.exception.code)
                caught.exception.close()
            finally:
                server.shutdown()
                thread.join(timeout=3)

    def test_invalid_query_and_json_charset(self):
        for query in ("", " ", "中" * 513):
            self.assertEqual(400, self.retrieve(query=query)[0])
        for payload in ({"query": " "}, {"request_id": []}, {"task_ref": ""}):
            self.assertEqual(400, self.query(**payload)[0])
        data = json.dumps({"request_id": "charset", "task_ref": "qa", "query": "SYNTH-900"}).encode()
        request = Request(self.url + "/api/query", data=data,
            headers={"Authorization": "Bearer qa-a", "Content-Type": "application/json; charset=utf-8"})
        with urlopen(request, timeout=5) as response:
            self.assertEqual(200, response.status)

    def test_provider_reuses_transport_and_keeps_bearer_and_cookies_request_scoped(self):
        response = MagicMock()
        response.__enter__.return_value = response
        response.status_code = 200
        response.iter_content.return_value = [b'{"key":"SYNTH-900","id":"10001"}']
        headers = []
        def get(url, **kwargs):
            self.assertEqual([], list(company_host._HTTP.cookies))
            self.assertFalse(kwargs["allow_redirects"])
            self.assertEqual((3, 3), kwargs["timeout"])
            headers.append(kwargs["headers"]["Authorization"])
            company_host._HTTP.cookies.set("transient", "cookie")
            return response
        with patch.object(company_host._HTTP, "get", side_effect=get) as request:
            company_host._HTTP.cookies.set("previous-user", "cookie")
            self.assertEqual(200, company_host.jira_get(API + "/issue/SYNTH-900?fields=updated", "qa-a")[0])
            self.assertEqual(200, company_host.jira_get(API + "/issue/SYNTH-900?fields=updated", "qa-b")[0])
            self.assertEqual(2, request.call_count)
        self.assertEqual(["Bearer qa-a", "Bearer qa-b"], headers)
        self.assertEqual([], list(company_host._HTTP.cookies))
        self.assertFalse(company_host._HTTP.trust_env)

    def test_provider_rejects_redirect_oversize_and_unknown_endpoint(self):
        response = MagicMock()
        response.__enter__.return_value = response
        with patch.object(company_host._HTTP, "get", return_value=response) as request:
            for status in (301, 302, 500):
                response.status_code = status
                with self.assertRaises(HostRejected):
                    company_host.jira_get(RESOURCES, "qa-a")
            for status in (401, 403, 404):
                response.status_code = status
                self.assertEqual((status, None), company_host.jira_get(RESOURCES, "qa-a"))
            response.status_code = 200
            response.iter_content.return_value = [b"x" * (1024 * 1024 + 1)]
            with self.assertRaises(HostRejected):
                company_host.jira_get(RESOURCES, "qa-a")
            prior = request.call_count
            with self.assertRaises(HostRejected):
                company_host.jira_get("https://other.example/private", "qa-a")
            self.assertEqual(prior, request.call_count)

    def test_deadline_expiry_fails_closed_and_new_budget_retains_each_check(self):
        self.propose()
        from tokenizers import Tokenizer
        calls = []
        base = FixtureJira(self.state_path)
        def transport(url, token):
            calls.append(url)
            return base(url, token)
        authority = JiraAuthority(transport)
        principal = authority.authenticate("Bearer qa-a")
        host = CompanyHost(self.store, scope="COMPANY", tokenizer=Tokenizer.from_file(str(TOKENIZER)), authority=authority)
        reply = host.retrieve(principal, "SYNTH-900")
        self.assertTrue(reply["results"])
        self.assertGreater(sum("/issue/" in url for url in calls), 1)
        expired = replace(principal, deadline=0)
        with self.assertRaises(HostRejected) as caught:
            host.retrieve(expired, "SYNTH-900")
        self.assertEqual("AUTHORITY_TIMEOUT", caught.exception.code)

    def test_revocation_during_chunking_is_rechecked_without_request_permission_cache(self):
        self.propose()
        from tokenizers import Tokenizer
        import knowledge_retrieval
        authority = JiraAuthority(FixtureJira(self.state_path))
        principal = authority.authenticate("Bearer qa-a")
        host = CompanyHost(self.store, scope="COMPANY", tokenizer=Tokenizer.from_file(str(TOKENIZER)), authority=authority)
        original = knowledge_retrieval.chunk_text
        def chunk_and_revoke(content, tokenizer):
            result = original(content, tokenizer)
            self.state["people"]["qa-a"]["sources"] = []
            self.save_state()
            return result
        with patch("knowledge_retrieval.chunk_text", side_effect=chunk_and_revoke):
            reply = host.retrieve(principal, "SYNTH-900")
        self.assertEqual([], reply["results"])
        self.assertNotIn("通知信在整點寄出", json.dumps(reply, ensure_ascii=False))

    def test_network_cli_requires_tls_before_binding(self):
        result = subprocess.run([sys.executable, "-B", str(ROOT / "product/company-knowledge/bin/knowledge_server.py"),
            "--store", str(self.directory / "store"), "--scope", "COMPANY", "--tokenizer", str(TOKENIZER),
            "--listen", "0.0.0.0", "--port", "0"], capture_output=True, text=True, timeout=5)
        self.assertEqual(2, result.returncode)
        self.assertIn("TLS", result.stderr)
        self.assertNotIn('"status": "READY"', result.stdout)


if __name__ == "__main__" and len(sys.argv) > 1 and sys.argv[1] == "--serve-fixture":
    from tokenizers import Tokenizer
    module = load_server()
    store_path, fixture_path, tokenizer = sys.argv[2:]
    with module.CompanyServer(("127.0.0.1", 0), module.CompanyHandler) as server:
        server.host = CompanyHost(CompanyStore(Path(store_path)), scope="COMPANY",
            tokenizer=Tokenizer.from_file(tokenizer), authority=JiraAuthority(FixtureJira(fixture_path)))
        print(json.dumps({"url": "http://127.0.0.1:" + str(server.server_address[1])}), flush=True)
        server.serve_forever()
elif __name__ == "__main__":
    unittest.main()
