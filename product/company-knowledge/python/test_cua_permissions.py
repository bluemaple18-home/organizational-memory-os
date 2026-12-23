"""以假 CUA 權限組驗真 HTTP 查詢，正式接線由公司工程師提供。"""

import json
import os
from pathlib import Path
import re
import selectors
import subprocess
import sys
import tempfile
import unittest
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from unittest.mock import patch

from company_host import CompanyHost, HostRejected, Principal
from company_store import CompanyStore
from test_company_host import load_server, TOKENIZER


class FakeCuaAuthority:
    """只在測試程序載入的可變假 CUA，組別與來源 ACL 都由測試端提供。"""

    identity_basis = "CUA_FIXTURE"

    def __init__(self, path):
        self.path = Path(path)

    def _data(self):
        data = json.loads(self.path.read_text())
        if data.get("unavailable"):
            raise HostRejected(503, "CUA_UNAVAILABLE")
        return data

    def authenticate(self, authorization):
        match = re.fullmatch(r"Bearer (cua-[a-z-]+)", authorization or "")
        person = self._data()["identities"].get(match[1]) if match else None
        if person is None or person.get("active") is not True:
            raise HostRejected(401, "UNAUTHENTICATED")
        return Principal(person["employee_id"], match[1])

    def current(self, principal):
        if self.authenticate("Bearer " + principal.token).account_id != principal.account_id:
            raise HostRejected(401, "IDENTITY_CHANGED")

    def readable_sources(self, principal, sources):
        self.current(principal)
        data = self._data()
        groups = set(data["identities"][principal.token]["groups"])
        return bool(sources) and all(groups.intersection(data["sources"].get(row["ref"], [])) for row in sources)


class CuaGroupHTTPTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="cua-group-acceptance-")
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.store = CompanyStore(self.directory / "store")
        self.authority_path = self.directory / "cua-fixture.json"
        self.state = {"identities": {
            "cua-staff": {"employee_id": "employee-staff", "active": True, "groups": ["staff"]},
            "cua-rd": {"employee_id": "employee-rd", "active": True, "groups": ["staff", "rd"]},
            "cua-finance": {"employee_id": "employee-finance", "active": True, "groups": ["staff", "finance"]},
            "cua-both": {"employee_id": "employee-both", "active": True, "groups": ["staff", "rd", "finance"]},
            "cua-empty": {"employee_id": "employee-empty", "active": True, "groups": []}},
            "sources": {"CUA-common": ["staff"], "CUA-rd": ["rd"], "CUA-finance": ["finance"]}}
        self.save_state()
        self.ids = {name: self.propose(name, "CUA-" + name) for name in ("common", "rd", "finance")}
        self.process = None
        self.addCleanup(self.stop)
        self.start()

    def save_state(self):
        staged = self.authority_path.with_suffix(".tmp")
        staged.write_text(json.dumps(self.state))
        staged.replace(self.authority_path)

    def propose(self, name, source, *, aspects=None, supersedes=None, approve=True):
        payload = {"title": "權限驗收 " + name, "body": "權限驗收正文 " + name, "scope": "COMPANY",
                   "source_refs": [{"ref": source, "digest": "a" * 64}], "proposer": "fixture-author",
                   "idempotency_key": name, "submission_context": {"group": "staff", "primary_owner": "fixture-owner"}}
        if aspects:
            payload["aspects"] = aspects
        if supersedes:
            payload["supersedes"] = supersedes
        row = self.store.propose(payload)
        if approve:
            self.store.review(id=row["id"], scope="COMPANY", expected_revision=1, reviewer="fixture-owner", decision="APPROVE")
        return row["id"]

    def start(self):
        self.process = subprocess.Popen([sys.executable, "-B", str(Path(__file__).resolve()), "--serve-cua-fixture",
            str(self.directory / "store"), str(self.authority_path), str(TOKENIZER)],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        with selectors.DefaultSelector() as selector:
            selector.register(self.process.stdout, selectors.EVENT_READ)
            if not selector.select(timeout=10):
                self.stop()
                self.fail("假 CUA 正常服務入口未在限時內就緒")
            line = self.process.stdout.readline()
        self.assertTrue(line, "假 CUA 子程序未啟動")
        ready = json.loads(line)
        self.assertEqual("CUA_FIXTURE", ready["identity_provider"])
        self.url = "http://127.0.0.1:" + str(ready["address"][1])

    def stop(self):
        if self.process is not None:
            self.process.kill()
            self.process.communicate(timeout=5)
            self.process = None

    def request(self, path, token="cua-rd", payload=None):
        headers = {"Authorization": "Bearer " + token}
        data = None
        if payload is not None:
            headers["Content-Type"] = "application/json"
            data = json.dumps(payload).encode()
        try:
            with urlopen(Request(self.url + path, data=data, headers=headers), timeout=10) as response:
                return response.status, json.load(response)
        except HTTPError as error:
            return error.code, json.load(error)

    def query(self, token="cua-rd", **extra):
        return self.request("/api/query", token, {"request_id": "same-request", "task_ref": "group-test",
                                                 "query": "權限驗收", **extra})

    def retrieve(self, token="cua-rd"):
        status, reply = self.request("/retrieve?" + urlencode({"q": "權限驗收"}), token)
        self.assertEqual(200, status)
        return reply

    def test_same_query_returns_exact_group_specific_results_for_five_identities(self):
        expected = {"cua-staff": ["common"], "cua-rd": ["common", "rd"],
                    "cua-finance": ["common", "finance"], "cua-both": ["common", "rd", "finance"], "cua-empty": []}
        for token, names in expected.items():
            with self.subTest(token=token):
                session = self.request("/api/session", token)
                self.assertEqual("CUA_FIXTURE", session[1]["identity_basis"])
                reply = self.retrieve(token)
                self.assertEqual({self.ids[name] for name in names}, {row["id"] for row in reply["results"]})
                for name in set(self.ids) - set(names):
                    self.assertNotIn(self.ids[name], json.dumps(reply))
                    self.assertNotIn("權限驗收正文 " + name, json.dumps(reply, ensure_ascii=False))
                    self.assertEqual(404, self.request(f"/knowledge/{self.ids[name]}?revision=2", token)[0])

    def test_client_cannot_grant_itself_groups_or_read_another_identity_receipt(self):
        for extra in ({"groups": ["finance"]}, {"identity": "employee-both"}, {"permissions": ["all"]}):
            self.assertEqual(400, self.query("cua-rd", **extra)[0])
        first = self.query()
        self.assertEqual(200, first[0])
        query_id = first[1]["receipt"]["query_id"]
        self.assertEqual(404, self.request("/api/usage-reference/" + query_id, "cua-finance")[0])
        second = self.query("cua-finance")
        self.assertEqual(200, second[0])
        self.assertNotEqual(query_id, second[1]["receipt"]["query_id"])

    def test_group_and_source_revocation_take_effect_on_old_receipts_and_restart(self):
        first = self.query()[1]
        query_id = first["receipt"]["query_id"]
        self.state["identities"]["cua-rd"]["groups"] = ["staff"]
        self.save_state()
        self.assertEqual({self.ids["common"]}, {row["id"] for row in self.retrieve()["results"]})
        self.assertEqual(404, self.request("/api/usage-reference/" + query_id)[0])
        self.state["sources"]["CUA-common"] = ["finance"]
        self.save_state()
        before = self.store.path.read_bytes()
        self.stop()
        self.start()
        self.assertEqual([], self.retrieve()["results"])
        self.assertEqual(404, self.request("/api/usage-reference/" + query_id)[0])
        self.assertEqual(before, self.store.path.read_bytes())
        self.state["identities"]["cua-rd"]["groups"] = ["staff", "rd"]
        self.state["sources"]["CUA-common"] = ["staff"]
        self.save_state()
        self.assertEqual(first["receipt"], self.query()[1]["receipt"])

    def test_aspects_and_conflict_sides_follow_cua_groups(self):
        aspects = [{"id": "finance", "title": "財務面向", "body": "財務面向私有內容",
                    "source_refs": [{"ref": "CUA-finance", "digest": "b" * 64}]}]
        row_id = self.propose("mixed", "CUA-common", aspects=aspects)
        rd = self.request(f"/knowledge/{row_id}?revision=2")[1]
        self.assertEqual([], rd["aspects"])
        finance = self.request(f"/knowledge/{row_id}?revision=2", "cua-finance")[1]
        self.assertEqual(["finance"], [row["id"] for row in finance["aspects"]])
        draft = self.propose("conflict", "CUA-finance", supersedes=row_id, approve=False)
        self.store.set_proposal_conflict(id=draft, scope="COMPANY", expected_revision=1, actor="fixture-owner",
            operation_id="conflict", sides={
                "A": {"title": "研發側", "body": "研發衝突內容", "conditions": "研發流程",
                      "source_refs": [{"ref": "CUA-rd", "digest": "a" * 64}]},
                "B": {"title": "財務側", "body": "財務衝突內容", "conditions": "財務流程",
                      "source_refs": [{"ref": "CUA-finance", "digest": "b" * 64}]}})
        for token, sides in (("cua-rd", {"A"}), ("cua-finance", {"B"}), ("cua-both", {"A", "B"})):
            reply = self.retrieve(token)
            conflict = next(row for row in reply["results"] if row["id"] == row_id)["conflicts"][0]
            self.assertEqual(sides, set(conflict["sides"]))
            if len(sides) == 1:
                self.assertNotIn(draft, json.dumps(reply))
                self.assertNotIn("fixture-owner", json.dumps(reply))

    def test_disabled_identity_and_cua_outage_fail_closed(self):
        self.state["identities"]["cua-rd"]["active"] = False
        self.save_state()
        self.assertEqual(401, self.request("/retrieve?q=test")[0])
        self.state["unavailable"] = True
        self.save_state()
        self.assertEqual((503, {"status": "CUA_UNAVAILABLE"}), self.request("/retrieve?q=test"))

    def test_group_revocation_during_chunking_is_checked_before_return(self):
        from tokenizers import Tokenizer
        import knowledge_retrieval
        authority = FakeCuaAuthority(self.authority_path)
        principal = authority.authenticate("Bearer cua-rd")
        host = CompanyHost(self.store, scope="COMPANY", tokenizer=Tokenizer.from_file(str(TOKENIZER)), authority=authority)
        original = knowledge_retrieval.chunk_text
        def chunk_and_revoke(content, tokenizer):
            result = original(content, tokenizer)
            self.state["identities"]["cua-rd"]["groups"] = []
            self.save_state()
            return result
        with patch("knowledge_retrieval.chunk_text", side_effect=chunk_and_revoke):
            reply = host.retrieve(principal, "權限驗收")
        self.assertEqual([], reply["results"])
        self.assertEqual("", reply["context"])

    def test_without_cua_adapter_startup_refuses_before_binding_or_creating_store(self):
        module = load_server()
        target = self.directory / "no-adapter"
        with patch.object(module, "CompanyServer") as server:
            code = module.main(["--store", str(target), "--scope", "COMPANY", "--tokenizer", str(TOKENIZER), "--port", "0"])
        self.assertEqual(2, code)
        server.assert_not_called()
        self.assertFalse(target.exists())
        with self.assertRaisesRegex(ValueError, "CUA"):
            CompanyHost(self.store, scope="COMPANY", tokenizer=None)


if __name__ == "__main__" and len(sys.argv) > 1 and sys.argv[1] == "--serve-cua-fixture":
    module = load_server()
    store, authority, tokenizer = sys.argv[2:]
    raise SystemExit(module.main(["--store", store, "--scope", "COMPANY", "--tokenizer", tokenizer, "--port", "0"],
                                 authority=FakeCuaAuthority(authority)))
elif __name__ == "__main__":
    unittest.main()
