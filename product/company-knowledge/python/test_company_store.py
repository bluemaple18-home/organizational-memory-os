"""SSP-360：Python 正式入庫與舊資料相容驗證。"""

import hashlib
import copy
import json
import subprocess
import sys
import tempfile
import unittest
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

from company_store import CompanyStore, StoreRejected


def _proposal(body: str, key: str, *, supersedes: str | None = None) -> dict:
    return {"title": "查詢規則", "body": body, "scope": "SSP",
            "source_refs": [{"ref": "SSP-285#/fields/description",
                             "digest": hashlib.sha256(body.encode()).hexdigest()}],
            "proposer": "提交者", "idempotency_key": key, "supersedes": supersedes}


def _process_review(args: tuple[str, str]) -> dict:
    directory, row_id = args
    return CompanyStore(Path(directory)).review(
        id=row_id, scope="SSP", expected_revision=1, reviewer="知識負責人", decision="APPROVE")


class CompanyStoreTest(unittest.TestCase):
    def test_revise_proposal_preserves_original_request_history_and_exact_approval(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            old = store.propose(_proposal("已核准原件", "revise-original"))
            store.review(id=old["id"], scope="SSP", expected_revision=1,
                         reviewer="知識負責人", decision="APPROVE")
            proposal = _proposal("未核准舊稿特徵", "revise-replacement", supersedes=old["id"])
            created = store.propose(proposal)
            original = store.proposal_workspace(scope="SSP")[1]
            request = {"id": created["id"], "scope": "SSP", "expected_revision": 1,
                       "title": "新標題", "body": "改稿後主文", "editor": "知識負責人", "edit_id": "edit-1"}
            revised = store.revise_proposal(**request)
            self.assertEqual({"id": created["id"], "state": "PROPOSAL", "revision": 2}, revised)
            row = store.proposal_workspace(scope="SSP")[1]
            for key in ("source_refs", "proposer", "scope", "supersedes", "idempotency_key",
                        "proposal_request_digest", "proposal_receipt"):
                self.assertEqual(original[key], row[key])
            event = row["history"][-1]
            self.assertEqual("PROPOSAL_REVISED", event["action"])
            self.assertEqual({key: original[key] for key in ("revision", "title", "body", "source_refs", "supersedes_revision")},
                             event["previous"])
            self.assertEqual(revised, event["receipt"])
            self.assertEqual(hashlib.sha256(json.dumps(request, ensure_ascii=False, sort_keys=True,
                                                      separators=(",", ":")).encode()).hexdigest(),
                             event["request_digest"])
            self.assertEqual(created, store.propose(proposal))
            with self.assertRaises(StoreRejected):
                store.review(id=created["id"], scope="SSP", expected_revision=1,
                             reviewer="知識負責人", decision="APPROVE")
            second = {**request, "expected_revision": 2, "body": "最終改稿主文", "edit_id": "edit-2"}
            self.assertEqual(3, store.revise_proposal(**second)["revision"])
            approved = store.review(id=created["id"], scope="SSP", expected_revision=3,
                                    reviewer="知識負責人", decision="APPROVE")
            self.assertEqual(4, approved["revision"])
            exact = store.get(id=created["id"], scope="SSP", reviewed_revision=4)
            self.assertEqual(("新標題", "最終改稿主文", proposal["source_refs"]),
                             (exact["title"], exact["body"], exact["source_refs"]))
            private = store.get(id=created["id"], scope="SSP")
            self.assertEqual("未核准舊稿特徵", private["history"][1]["previous"]["body"])
            before = store.path.read_bytes()
            unavailable = CompanyStore(store.directory, fault=lambda _: (_ for _ in ()).throw(OSError()))
            self.assertEqual(revised, unavailable.revise_proposal(**dict(reversed(list(request.items())))))
            self.assertEqual(created, unavailable.propose(proposal))
            self.assertEqual(before, store.path.read_bytes())
            self.assertEqual(1, json.loads(before)["schema_version"])

    def test_revise_rejects_invalid_stale_reused_keys_and_non_plain_proposals_without_write(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            created = store.propose(_proposal("舊稿", "invalid-revise"))
            request = {"id": created["id"], "scope": "SSP", "expected_revision": 1,
                       "title": "新標題", "body": "新主文", "editor": "負責人", "edit_id": "edit-1"}
            invalid = []
            for key in ("id", "scope", "editor", "edit_id", "title", "body"):
                limit = 120 if key == "title" else 4096 if key == "body" else 256
                invalid.extend({**request, key: value} for value in (None, True, [], "", " ", "字" * (limit + 1)))
            invalid.extend({**request, "expected_revision": value} for value in (None, True, 0, -1, 1.0, "1"))
            invalid += [{**request, "scope": "別的範圍"}, {**request, "id": "不存在"},
                        {**request, "expected_revision": 2},
                        {**request, "title": "查詢規則", "body": "舊稿"}]
            before = store.path.read_bytes()
            for bad in invalid:
                with self.subTest(bad=bad), self.assertRaises(StoreRejected):
                    store.revise_proposal(**bad)
                self.assertEqual(before, store.path.read_bytes())
            store.revise_proposal(**request)
            before = store.path.read_bytes()
            for changed in ({"body": "同鍵異文"}, {"expected_revision": 2}, {"editor": "另一人"},
                            {"edit_id": "異鍵過期"}):
                with self.subTest(changed=changed), self.assertRaises(StoreRejected):
                    store.revise_proposal(**{**request, **changed})
                self.assertEqual(before, store.path.read_bytes())
            store.review(id=created["id"], scope="SSP", expected_revision=2,
                         reviewer="負責人", decision="APPROVE")
            before = store.path.read_bytes()
            with self.assertRaises(StoreRejected):
                store.revise_proposal(**{**request, "edit_id": "新鍵", "expected_revision": 3})
            self.assertEqual(before, store.path.read_bytes())
            plain = store.propose(_proposal("另一舊稿", "aspect-revise"))
            original = store.path.read_bytes()
            for key, value in (("aspects", []), ("aspects", None), ("aspect_reply_to", {})):
                data = json.loads(original)
                data["records"][-1][key] = value
                store.path.write_text(json.dumps(data), encoding="utf-8")
                before = store.path.read_bytes()
                with self.assertRaises(StoreRejected):
                    store.revise_proposal(**{**request, "id": plain["id"]})
                self.assertEqual(before, store.path.read_bytes())

    def test_revise_corrupt_history_receipt_rejects_without_write(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            created = store.propose(_proposal("舊稿", "corrupt-revise"))
            request = {"id": created["id"], "scope": "SSP", "expected_revision": 1,
                       "title": "新標題", "body": "新主文", "editor": "負責人", "edit_id": "edit-1"}
            store.revise_proposal(**request)
            original = json.loads(store.path.read_text())
            for field, value in (("receipt", {"id": created["id"], "revision": 99, "state": "PROPOSAL"}),
                                 ("request_digest", "0" * 64), ("previous", None)):
                data = copy.deepcopy(original)
                data["records"][0]["history"][-1][field] = value
                store.path.write_text(json.dumps(data), encoding="utf-8")
                before = store.path.read_bytes()
                with self.subTest(field=field), self.assertRaises(StoreRejected):
                    store.revise_proposal(**request)
                self.assertEqual(before, store.path.read_bytes())

    def test_revise_normal_cli_process_exit_recovery_and_private_input(self) -> None:
        cli = Path(__file__).resolve().parents[1] / "bin" / "knowledge"
        for phase in ("before_replace", "after_replace"):
            with self.subTest(phase=phase), tempfile.TemporaryDirectory() as root:
                directory = Path(root) / "private"
                path = Path(root) / "request.json"
                def write(value):
                    path.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
                    path.chmod(0o600)
                def call(command, *args, success=True):
                    completed = subprocess.run([str(cli), command, "--store", str(directory), *args],
                                               capture_output=True, text=True, check=False)
                    self.assertEqual(0 if success else 2, completed.returncode, completed.stderr)
                    if not success:
                        self.assertEqual("", completed.stdout)
                        self.assertNotIn("Traceback", completed.stderr)
                        return completed
                    return json.loads(completed.stdout)
                proposal = _proposal("原始私有舊稿", "cli-revise-" + phase)
                write(proposal)
                created = call("propose", "--input", str(path))
                request = {"id": created["id"], "scope": "SSP", "expected_revision": 1,
                           "title": "改稿標題", "body": "字" * 4096, "editor": "負責人", "edit_id": "edit-1"}
                write(request)
                args = ["revise-proposal", "--store", str(directory), "--input", str(path)]
                # 沿既有 fault 接點讓真正子程序退出，產品入口不增加故障開關。
                bootstrap = """import os, runpy, sys
from pathlib import Path
sys.path.insert(0, str(Path(sys.argv[1]).resolve().parents[1] / 'python'))
from company_store import CompanyStore
original = CompanyStore.__init__
phase = sys.argv[2]
def interrupted(self, directory):
    original(self, directory, fault=lambda current: os._exit(73) if current == phase else None)
CompanyStore.__init__ = interrupted
script = sys.argv[1]
sys.argv = [script, *sys.argv[3:]]
runpy.run_path(script, run_name='__main__')
"""
                crashed = subprocess.run([sys.executable, "-B", "-c", bootstrap,
                                          str(cli.with_suffix(".py")), phase, *args],
                                         capture_output=True, text=True, check=False)
                self.assertEqual(73, crashed.returncode, crashed.stderr)
                self.assertEqual("", crashed.stdout)
                data = json.loads((directory / "knowledge.json").read_text())
                self.assertEqual(1 if phase == "before_replace" else 2, data["records"][0]["revision"])
                revised = call("revise-proposal", "--input", str(path))
                self.assertEqual(2, revised["revision"])
                self.assertEqual(revised, call("revise-proposal", "--input", str(path)))
                call("review", "--id", created["id"], "--scope", "SSP", "--revision", "1",
                     "--reviewer", "負責人", "--decision", "APPROVE", success=False)
                approved = call("review", "--id", created["id"], "--scope", "SSP", "--revision", "2",
                                "--reviewer", "負責人", "--decision", "APPROVE")
                exact = call("get", "--id", created["id"], "--scope", "SSP", "--revision", "3")
                self.assertEqual(("改稿標題", request["body"], 3), (exact["title"], exact["body"], approved["revision"]))
                self.assertEqual(revised, call("revise-proposal", "--input", str(path)))
                write({**request, "edit_id": "異鍵過期"})
                call("revise-proposal", "--input", str(path), success=False)
                write(proposal)
                self.assertEqual(created, call("propose", "--input", str(path)))
                rows = json.loads((directory / "knowledge.json").read_text())["records"]
                self.assertEqual(1, len(rows))
                self.assertEqual(["PROPOSED", "PROPOSAL_REVISED", "APPROVED"],
                                 [event["action"] for event in rows[0]["history"]])
                before = (directory / "knowledge.json").read_bytes()
                write(request)
                path.chmod(0o644)
                call("revise-proposal", "--input", str(path), success=False)
                path.chmod(0o600)
                linked = Path(root) / "linked.json"
                linked.symlink_to(path)
                call("revise-proposal", "--input", str(linked), success=False)
                Path(root).chmod(0o755)
                call("revise-proposal", "--input", str(path), success=False)
                Path(root).chmod(0o700)
                for bad in ({**request, "source_refs": []}, {key: value for key, value in request.items() if key != "editor"},
                            {**request, "expected_revision": True}):
                    write(bad)
                    call("revise-proposal", "--input", str(path), success=False)
                for raw in (b" " * (32 * 1024 + 1), b'{"edit_id":"a","edit_id":"b"}', b"[]"):
                    path.write_bytes(raw)
                    call("revise-proposal", "--input", str(path), success=False)
                self.assertEqual(before, (directory / "knowledge.json").read_bytes())

    def test_get_cli_rejects_unknown_reviewed_revision(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            created = store.propose(_proposal("原核准版本", "exact-cli"))
            store.review(id=created["id"], scope="SSP", expected_revision=1,
                         reviewer="知識負責人", decision="APPROVE")
            cli = Path(__file__).resolve().parents[1] / "bin" / "knowledge"
            result = subprocess.run([str(cli), "get", "--store", str(store.directory),
                                     "--id", created["id"], "--scope", "SSP", "--revision", "999"],
                                    capture_output=True, text=True, check=False)
            self.assertEqual(2, result.returncode)
            self.assertEqual("", result.stdout)

    def test_exact_content_survives_aspect_update_supersession_and_archive(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            request = _proposal("原主文", "exact-content")
            request["aspects"] = [{"id": "main", "title": "處理方式", "body": "原面向",
                                   "source_refs": request["source_refs"]}]
            created = store.propose(request)
            store.review(id=created["id"], scope="SSP", expected_revision=1,
                         reviewer="原核准人", decision="APPROVE")
            original = store.get(id=created["id"], scope="SSP", reviewed_revision=2)
            reply = store.propose_aspect_reply(id=created["id"], scope="SSP", expected_revision=2,
                                               aspect_id="main", body="新版面向",
                                               source_refs=[{"ref": "SSP-344#/fields/description", "digest": "b" * 64}],
                                               proposer="修訂者")
            store.review(id=reply["id"], scope="SSP", expected_revision=1,
                         reviewer="新核准人", decision="APPROVE")
            restarted = CompanyStore(store.directory)
            before = restarted.path.read_bytes()
            old = restarted.get(id=created["id"], scope="SSP", reviewed_revision=2)
            new = restarted.get(id=created["id"], scope="SSP", reviewed_revision=3)
            for key in ("title", "body", "source_refs", "aspects", "reviewer", "revision"):
                self.assertEqual(original[key], old[key])
            self.assertEqual(("原面向", "新版面向", "新核准人"),
                             (old["aspects"][0]["body"], new["aspects"][0]["body"], new["reviewer"]))
            self.assertEqual(before, restarted.path.read_bytes())
            for bad in (1, 999, True, "2"):
                with self.subTest(bad=bad), self.assertRaises(StoreRejected):
                    restarted.get(id=created["id"], scope="SSP", reviewed_revision=bad)
            with self.assertRaises(StoreRejected):
                restarted.get(id=created["id"], scope="OTHER", reviewed_revision=2)
            replacement = restarted.propose(_proposal("新主文", "exact-replacement", supersedes=created["id"]))
            restarted.review(id=replacement["id"], scope="SSP", expected_revision=1,
                             reviewer="知識負責人", decision="APPROVE")
            self.assertEqual("SUPERSEDED", restarted.get(id=created["id"], scope="SSP",
                                                         reviewed_revision=2)["current_state"])
            restarted.archive(id=replacement["id"], expected_revision=2, actor="管理者")
            with self.assertRaises(StoreRejected):
                restarted.get(id=replacement["id"], scope="SSP", reviewed_revision=2)
            archived = restarted.get(id=replacement["id"], scope="SSP", reviewed_revision=2,
                                     include_archived=True)
            self.assertEqual(("新主文", "ARCHIVED"), (archived["body"], archived["current_state"]))

    def test_exact_read_rejects_incomplete_or_ambiguous_snapshot(self) -> None:
        for fault in ("body", "duplicate"):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory() as root:
                store = CompanyStore(Path(root) / "private")
                created = store.propose(_proposal("待核對主文", "incomplete-history"))
                store.review(id=created["id"], scope="SSP", expected_revision=1,
                             reviewer="知識負責人", decision="APPROVE")
                data = json.loads(store.path.read_text())
                row = data["records"][0]
                if fault == "body":
                    row["approved_snapshot"].pop("body")
                else:
                    row["reviewed_versions"] = [row["approved_snapshot"], row["approved_snapshot"]]
                store.path.write_text(json.dumps(data), encoding="utf-8")
                before = store.path.read_bytes()
                with self.assertRaises(StoreRejected):
                    store.get(id=created["id"], scope="SSP", reviewed_revision=2)
                self.assertEqual(before, store.path.read_bytes())

    def test_command_recovers_review_process_exit_and_reads_superseded_version(self) -> None:
        cli = Path(__file__).resolve().parents[1] / "bin" / "knowledge"
        for phase in ("before_replace", "after_replace"):
            with self.subTest(phase=phase), tempfile.TemporaryDirectory() as root:
                directory = Path(root) / "private"
                input_path = Path(root) / "proposal.json"

                def call(command: str, *args: str) -> dict:
                    completed = subprocess.run([str(cli), command, "--store", str(directory), *args],
                                               capture_output=True, text=True, check=True)
                    return json.loads(completed.stdout)

                def propose(body: str, key: str, supersedes: str | None = None) -> dict:
                    input_path.write_text(json.dumps(_proposal(body, key, supersedes=supersedes)), encoding="utf-8")
                    input_path.chmod(0o600)
                    return call("propose", "--input", str(input_path))

                created = propose("核准前原文", f"crash-{phase}")
                args = ["review", "--store", str(directory), "--scope", "SSP", "--id", created["id"],
                        "--revision", "1", "--reviewer", "知識負責人", "--decision", "APPROVE"]
                # 只在測試子程序注入退出點，不讓產品 CLI 暴露故障開關。
                bootstrap = """import os, runpy, sys
from pathlib import Path
sys.path.insert(0, str(Path(sys.argv[1]).resolve().parents[1] / 'python'))
from company_store import CompanyStore
original = CompanyStore.__init__
phase = sys.argv[2]
def interrupted(self, directory):
    original(self, directory, fault=lambda current: os._exit(73) if current == phase else None)
CompanyStore.__init__ = interrupted
script = sys.argv[1]
sys.argv = [script, *sys.argv[3:]]
runpy.run_path(script, run_name='__main__')
"""
                crashed = subprocess.run([sys.executable, "-B", "-c", bootstrap,
                                          str(cli.with_suffix(".py")), phase, *args],
                                         capture_output=True, text=True, check=False)
                self.assertEqual(73, crashed.returncode, crashed.stderr)
                self.assertEqual("", crashed.stdout)
                recorded = json.loads((directory / "knowledge.json").read_text())["records"][0]
                self.assertEqual("PROPOSAL" if phase == "before_replace" else "APPROVED", recorded["state"])
                approved = call("review", *args[3:])
                self.assertEqual(approved, call("review", *args[3:]))
                newer = propose("修訂後原文", f"replacement-{phase}", created["id"])
                call("review", "--scope", "SSP", "--id", newer["id"], "--revision", "1",
                     "--reviewer", "知識負責人", "--decision", "APPROVE")
                old = call("get", "--id", created["id"], "--scope", "SSP", "--revision", "2")
                self.assertEqual(("核准前原文", 2, "SUPERSEDED"),
                                 (old["body"], old["revision"], old["current_state"]))
                self.assertEqual("修訂後原文", call("get", "--id", newer["id"], "--scope", "SSP")["body"])
                rows = json.loads((directory / "knowledge.json").read_text())["records"]
                self.assertEqual(2, len(rows))
                self.assertEqual(1, sum(event["action"] == "APPROVED" for event in rows[0]["history"]))

    def test_python_cli_rejects_open_or_linked_proposal_before_write(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root) / "private"
            proposal = Path(root) / "proposal.json"
            proposal.write_text(json.dumps(_proposal("不可直接讀取", "unsafe-input")), encoding="utf-8")
            cli = Path(__file__).resolve().parents[1] / "bin" / "knowledge.py"

            def call(path: Path) -> subprocess.CompletedProcess[str]:
                return subprocess.run([sys.executable, "-B", str(cli), "propose", "--store",
                                       str(directory), "--input", str(path)],
                                      capture_output=True, text=True, check=False)

            self.assertEqual(2, call(proposal).returncode)
            proposal.chmod(0o600)
            linked = Path(root) / "linked.json"
            linked.symlink_to(proposal)
            self.assertEqual(2, call(linked).returncode)
            self.assertFalse((directory / "knowledge.json").exists())

    def test_python_cli_is_the_same_write_and_read_path(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root) / "private"
            input_path = Path(root) / "proposal.json"
            input_path.write_text(json.dumps(_proposal("入口驗證", "weekly-cli"), ensure_ascii=False),
                                  encoding="utf-8")
            input_path.chmod(0o600)
            cli = Path(__file__).resolve().parents[1] / "bin" / "knowledge.py"

            def call(command: str, *args: str) -> dict:
                completed = subprocess.run([sys.executable, "-B", str(cli), command,
                                            "--store", str(directory), *args],
                                           check=True, capture_output=True, text=True)
                return json.loads(completed.stdout)

            proposed = call("propose", "--input", str(input_path))
            self.assertEqual(proposed, call("propose", "--input", str(input_path)))
            approved = call("review", "--id", proposed["id"], "--scope", "SSP",
                            "--revision", "1", "--reviewer", "知識負責人", "--decision", "APPROVE")
            self.assertEqual(approved, call("review", "--id", proposed["id"], "--scope", "SSP",
                                            "--revision", "1", "--reviewer", "知識負責人",
                                            "--decision", "APPROVE"))
            self.assertEqual("入口驗證", call("get", "--id", proposed["id"], "--scope", "SSP")["body"])
            self.assertEqual(proposed["id"], call("search", "--query", "入口", "--scope", "SSP")[0]["id"])
            self.assertEqual("CITED_RESULTS", call("answer", "--query", "入口", "--scope", "SSP")["status"])
            self.assertEqual(proposed["id"], call("jira-graph", "--issue", "SSP-285", "--scope", "SSP")
                             ["knowledge"][0]["id"])
            archived = call("archive", "--id", proposed["id"], "--revision", "2", "--actor", "知識負責人")
            self.assertEqual("ARCHIVED", archived["state"])
            self.assertEqual("入口驗證", call("get", "--id", proposed["id"], "--scope", "SSP",
                                           "--include-archived")["body"])
            self.assertEqual([], call("search", "--query", "入口", "--scope", "SSP"))
            self.assertEqual(proposed["id"], call("legacy-sources", "--id", proposed["id"],
                                                    "--scope", "SSP")[0]["knowledge_id"])

    def test_python_round_trip_and_old_version(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            old_request = _proposal("第二版", "weekly-001")
            old = store.propose(old_request)
            with self.assertRaises(StoreRejected):
                store.get(id=old["id"], scope="SSP")
            decision = store.review(id=old["id"], scope="SSP", expected_revision=1,
                                    reviewer="知識負責人", decision="APPROVE")
            current = store.propose(_proposal("第三版", "weekly-002", supersedes=old["id"]))
            store.review(id=current["id"], scope="SSP", expected_revision=1,
                         reviewer="知識負責人", decision="APPROVE")
            store = CompanyStore(Path(root) / "private")
            older = store.get(id=old["id"], scope="SSP")
            newer = store.get(id=current["id"], scope="SSP")
            self.assertEqual(("SUPERSEDED", "第二版", 3), (older["state"], older["body"], older["revision"]))
            self.assertEqual(("APPROVED", old["id"], "第三版"),
                             (newer["state"], newer["supersedes"], newer["body"]))
            self.assertEqual(("第二版", 2, "知識負責人"),
                             (older["approved_snapshot"]["body"], older["approved_snapshot"]["revision"],
                              older["approved_snapshot"]["reviewer"]))
            self.assertEqual(old, store.propose(old_request))
            self.assertEqual(decision, store.review(id=old["id"], scope="SSP", expected_revision=1,
                                                    reviewer="知識負責人", decision="APPROVE"))
            with self.assertRaises(StoreRejected):
                store.propose({**old_request, "body": "偷換內容"})
            with self.assertRaises(StoreRejected):
                store.review(id=current["id"], scope="SSP", expected_revision=1,
                             reviewer="另一人", decision="APPROVE")
            self.assertEqual(2, len(json.loads(store.path.read_text())["records"]))

    def test_search_exact_source_key_uses_only_approved_private_rows(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            approved = store.propose(_proposal("只在來源引用的票", "source-key-approved"))
            pending = store.propose({**_proposal("尚未核准的票", "source-key-pending"),
                                     "source_refs": [{"ref": "SSP-286#/fields/description", "digest": "a" * 64}]})
            legacy = store.propose({**_proposal("另一種舊引用", "source-key-legacy"),
                                    "title": "SSP-2850 只可查完整票號",
                                    "source_refs": [{"ref": "SSP-287#description", "digest": "b" * 64}]})
            store.review(id=approved["id"], scope="SSP", expected_revision=1,
                         reviewer="知識負責人", decision="APPROVE")
            store.review(id=legacy["id"], scope="SSP", expected_revision=1,
                         reviewer="知識負責人", decision="APPROVE")
            self.assertEqual([approved["id"]], [row["id"] for row in store.search(query="SSP-285", scope="SSP")])
            self.assertEqual([], store.search(query="SSP-28", scope="SSP"))
            self.assertEqual([], store.search(query="SSP-286", scope="SSP"))
            self.assertEqual([legacy["id"]], [row["id"] for row in store.search(query="SSP-287", scope="SSP")])
            self.assertEqual([legacy["id"]], [row["id"] for row in store.search(query="SSP-2850", scope="SSP")])
            self.assertEqual([], store.search(query="SSP-285", scope="OTHER"))
            self.assertNotEqual(approved["id"], pending["id"])

    def test_failure_before_and_after_replace_can_retry(self) -> None:
        for phase in ("before_replace", "after_replace"):
            with self.subTest(phase=phase), tempfile.TemporaryDirectory() as root:
                directory = Path(root) / "private"

                def fail(current: str) -> None:
                    if current == phase:
                        raise OSError("模擬中斷")

                request = _proposal("待續接", f"weekly-{phase}")
                with self.assertRaises(StoreRejected) as raised:
                    CompanyStore(directory, fault=fail).propose(request)
                self.assertEqual(phase == "after_replace", raised.exception.outcome_unknown)
                restored = CompanyStore(directory)
                receipt = restored.propose(request)
                self.assertEqual("PROPOSAL", receipt["state"])
                self.assertEqual(1, len(json.loads(restored.path.read_text())["records"]))

    def test_processes_share_one_durable_review(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            proposal = store.propose(_proposal("並行", "weekly-concurrent"))
            with ProcessPoolExecutor(max_workers=2) as pool:
                decisions = list(pool.map(_process_review, [(str(store.directory), proposal["id"])] * 2))
            self.assertEqual(decisions[0], decisions[1])
            self.assertEqual(2, len(store.get(id=proposal["id"], scope="SSP")["history"]))

    def test_replay_does_not_save_again(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            request = _proposal("已核准", "weekly-replay")
            proposed = store.propose(request)
            approved = store.review(id=proposed["id"], scope="SSP", expected_revision=1,
                                    reviewer="知識負責人", decision="APPROVE")
            digest = hashlib.sha256(store.path.read_bytes()).hexdigest()
            unavailable = CompanyStore(store.directory, fault=lambda _: (_ for _ in ()).throw(OSError()))
            self.assertEqual(proposed, unavailable.propose(request))
            self.assertEqual(approved, unavailable.review(id=proposed["id"], scope="SSP", expected_revision=1,
                                                          reviewer="知識負責人", decision="APPROVE"))
            self.assertEqual(digest, hashlib.sha256(store.path.read_bytes()).hexdigest())

    def test_scope_aspect_and_corrupt_receipt_fail_closed(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            proposed = store.propose(_proposal("內容", "weekly-safe"))
            with self.assertRaises(StoreRejected):
                store.review(id=proposed["id"], scope="OTHER", expected_revision=1,
                             reviewer="知識負責人", decision="APPROVE")
            with self.assertRaises(StoreRejected):
                store.review(id=proposed["id"], scope="SSP", expected_revision=2,
                             reviewer="知識負責人", decision="APPROVE")
            store.review(id=proposed["id"], scope="SSP", expected_revision=1,
                         reviewer="知識負責人", decision="APPROVE")
            data = json.loads(store.path.read_text())
            data["records"][0]["review_receipt"]["result"]["revision"] = 99
            store.path.write_text(json.dumps(data), encoding="utf-8")
            with self.assertRaises(StoreRejected):
                store.review(id=proposed["id"], scope="SSP", expected_revision=1,
                             reviewer="知識負責人", decision="APPROVE")

    def test_existing_ruby_format_is_read_without_reidentification(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root) / "private"
            directory.mkdir(mode=0o700)
            row_id = "dafbdde4-f731-4c4f-87d1-8efe68fc456b"
            source = [{"ref": "SSP-285#/fields/description", "digest": "a" * 64}]
            row = {"id": row_id, "title": "舊內容", "body": "原文", "scope": "SSP",
                   "source_refs": source, "proposer": "提交者", "state": "APPROVED",
                   "revision": 2, "history": [{"action": "PROPOSED"}, {"action": "APPROVED"}]}
            path = directory / "knowledge.json"
            path.write_text(json.dumps({"schema_version": 1, "records": [row]}), encoding="utf-8")
            path.chmod(0o600)
            before = hashlib.sha256(path.read_bytes()).hexdigest()
            store = CompanyStore(directory)
            self.assertEqual(row, store.get(id=row_id, scope="SSP"))
            self.assertEqual((row_id, 2, source[0]["ref"], "LEGACY_HISTORY_DERIVED"),
                             tuple(store.legacy_sources(id=row_id, scope="SSP")[0][key]
                                   for key in ("knowledge_id", "revision", "ref", "version_basis")))
            self.assertEqual(before, hashlib.sha256(path.read_bytes()).hexdigest())

    def test_symlink_directory_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            target = Path(root) / "target"
            target.mkdir()
            link = Path(root) / "link"
            link.symlink_to(target, target_is_directory=True)
            with self.assertRaises(StoreRejected):
                CompanyStore(link).propose(_proposal("內容", "weekly-link"))
            self.assertEqual([], list(target.iterdir()))

    def test_duplicate_aspect_id_is_rejected_before_write(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            request = _proposal("內容", "weekly-aspect")
            aspect = {"id": "main", "title": "處理", "body": "細節",
                      "source_refs": request["source_refs"]}
            request["aspects"] = [aspect, aspect]
            with self.assertRaises(StoreRejected):
                store.propose(request)
            self.assertFalse(store.path.exists())

    def test_personal_evidence_package_cannot_become_company_knowledge_directly(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            fixture = Path(__file__).resolve().parents[3] / "規格" / "v0.1" / "fixtures" / \
                "minimal-evidence-package-positive-fixtures.json"
            package = json.loads(fixture.read_text(encoding="utf-8"))["cases"][0]["run"]["package"]
            store = CompanyStore(Path(root) / "private")
            with self.assertRaises(StoreRejected):
                store.propose(package)
            self.assertFalse(store.path.exists())

    def test_acl_snapshot_keeps_existing_format_and_refuses_overwrite(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            ref = "urn:omos:acl-snapshot:0198e6d2-0001-7aaa-8bbb-222222222222"
            row = {"key": "SSP-285", "issue_id": "123", "cloud_id": "cloud", "site": "site",
                   "source_version": "v1", "source_digest": "a" * 64, "identity": "b" * 64,
                   "nonce": "n", "decision": "ALLOW_READ", "checked_at": "2026-12-09T00:00:00Z",
                   "acl_snapshot_ref": ref, "permission": "BROWSE_PROJECTS",
                   "permission_context": "issueKey"}
            self.assertEqual(ref, store.write_snapshot(ref, row))
            self.assertEqual(row, CompanyStore(store.directory).read_snapshot(ref))
            self.assertEqual([ref], store.snapshot_refs())
            with self.assertRaises(StoreRejected):
                store.write_snapshot(ref, row)

    def test_aspect_question_reply_review_and_original_version(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            request = _proposal("主張", "weekly-aspect-flow")
            request["aspects"] = [{"id": "main", "title": "處理方式", "body": "原說明",
                                   "source_refs": request["source_refs"]}]
            proposal = store.propose(request)
            store.review(id=proposal["id"], scope="SSP", expected_revision=1,
                         reviewer="知識負責人", decision="APPROVE")
            question = store.open_aspect_question(
                id=proposal["id"], scope="SSP", aspect_id="main", body="補上條件？",
                source_refs=request["source_refs"], asker="提問人")
            revised = store.revise_open_aspect_question(
                id=proposal["id"], scope="SSP", question_id=question["id"],
                previous_body="補上條件？", body="補上例外條件？",
                source_refs=request["source_refs"], editor="提問人")
            self.assertEqual("補上例外條件？", revised["body"])
            reply = store.propose_aspect_reply(
                id=proposal["id"], scope="SSP", expected_revision=2, aspect_id="main",
                body="新說明", source_refs=request["source_refs"], proposer="修訂者",
                question_id=question["id"])
            self.assertEqual(reply["id"], store.aspect_workspace(id=proposal["id"], scope="SSP")
                             ["replies"][0]["id"])
            applied = store.review(id=reply["id"], scope="SSP", expected_revision=1,
                                   reviewer="知識負責人", decision="APPROVE")
            self.assertEqual("APPLIED", applied["state"])
            self.assertEqual(applied, store.review(id=reply["id"], scope="SSP", expected_revision=1,
                                                   reviewer="知識負責人", decision="APPROVE"))
            updated = store.get(id=proposal["id"], scope="SSP")
            self.assertEqual(("新說明", "原說明", "RESOLVED"),
                             (updated["aspects"][0]["body"],
                              updated["approved_snapshot"]["aspects"][0]["body"],
                              updated["aspect_questions"][0]["state"]))
            old_refs = store.legacy_sources(id=proposal["id"], scope="SSP", reviewed_revision=2)
            current_refs = store.legacy_sources(id=proposal["id"], scope="SSP", reviewed_revision=3)
            self.assertEqual(2, old_refs[0]["revision"])
            self.assertEqual(3, current_refs[0]["revision"])
            self.assertEqual("原說明", updated["reviewed_versions"][0]["aspects"][0]["body"])
            self.assertEqual("新說明", updated["reviewed_versions"][1]["aspects"][0]["body"])
            self.assertEqual(proposal, store.propose(request))
            self.assertEqual(1, len(store.proposal_workspace(scope="SSP")))

    def test_multiple_main_drafts_are_not_silently_selected(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            first = store.propose(_proposal("一", "weekly-draft-1"))
            self.assertEqual(first["id"], store.draft_in_scope(scope="SSP"))
            store.propose(_proposal("二", "weekly-draft-2"))
            with self.assertRaises(StoreRejected):
                store.draft_in_scope(scope="SSP")

    def test_old_approved_record_keeps_both_aspect_source_versions(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root) / "private"
            directory.mkdir(mode=0o700)
            original = _proposal("原說明", "old-format")
            revised = {"ref": "SSP-344#/fields/description", "digest": "b" * 64}
            row_id = "9e3fcf73-6b1e-4e5e-9da6-67344c9adab4"
            row = {"id": row_id, "title": "舊知識", "body": "舊內文", "scope": "SSP",
                   "source_refs": original["source_refs"], "proposer": "舊提交者",
                   "aspects": [{"id": "main", "title": "處理", "body": "原說明",
                                "source_refs": original["source_refs"]}],
                   "state": "APPROVED", "revision": 2,
                   "history": [{"action": "PROPOSED", "actor": "舊提交者"},
                               {"action": "APPROVED", "actor": "原知識負責人"}]}
            path = directory / "knowledge.json"
            path.write_text(json.dumps({"schema_version": 1, "records": [row]}), encoding="utf-8")
            path.chmod(0o600)
            store = CompanyStore(directory)
            reply = store.propose_aspect_reply(id=row_id, scope="SSP", expected_revision=2,
                                               aspect_id="main", body="新說明", source_refs=[revised],
                                               proposer="修訂者")
            store.review(id=reply["id"], scope="SSP", expected_revision=1,
                         reviewer="知識負責人", decision="APPROVE")
            old = store.legacy_sources(id=row_id, scope="SSP", reviewed_revision=2)
            new = store.legacy_sources(id=row_id, scope="SSP", reviewed_revision=3)
            self.assertEqual("LEGACY_HISTORY_DERIVED", old[0]["version_basis"])
            self.assertEqual("RECORDED", new[0]["version_basis"])
            self.assertNotIn(revised, [{"ref": item["ref"], "digest": item["digest"]} for item in old])
            self.assertIn(revised, [{"ref": item["ref"], "digest": item["digest"]} for item in new])
            self.assertEqual(3, store.legacy_sources(id=row_id, scope="SSP")[0]["revision"])
            previous = store.get(id=row_id, scope="SSP", reviewed_revision=2)
            current = store.get(id=row_id, scope="SSP", reviewed_revision=3)
            self.assertEqual(("舊內文", "原說明", "原知識負責人", "LEGACY_HISTORY_DERIVED"),
                             (previous["body"], previous["aspects"][0]["body"],
                              previous["reviewer"], previous["version_basis"]))
            self.assertEqual(("新說明", "知識負責人"),
                             (current["aspects"][0]["body"], current["reviewer"]))

    def test_reclaimed_analysis_rejects_old_or_missing_token(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            request = _proposal("待整理", "reclaimed-analysis")
            request["aspects"] = [{"id": "main", "title": "處理", "body": "待補",
                                   "source_refs": request["source_refs"]}]
            proposal = store.propose(request)
            question = store.open_aspect_question(id=proposal["id"], scope="SSP", aspect_id="main",
                                                  body="怎麼處理？", source_refs=request["source_refs"], asker="提問人")
            reply = store.propose_aspect_reply(id=proposal["id"], scope="SSP", expected_revision=1,
                                               aspect_id="main", body="初稿", source_refs=request["source_refs"],
                                               proposer="提交者", question_id=question["id"],
                                               draft_answer={"needs_evidence": False, "needs_confirmation": True})
            first = store.claim_aspect_analysis(id=reply["id"], scope="SSP", expected_revision=1, now=100)
            second = store.claim_aspect_analysis(id=reply["id"], scope="SSP", expected_revision=1, now=262)
            self.assertNotEqual(first, second)
            for token in (first, None):
                with self.subTest(token=token), self.assertRaises(StoreRejected):
                    store.record_aspect_analysis(id=reply["id"], scope="SSP", expected_revision=1,
                                                 analysis={"summary": "過期回件"}, source_refs=[],
                                                 actor="整理者", token=token)
            store.record_aspect_analysis(id=reply["id"], scope="SSP", expected_revision=1,
                                         analysis={"summary": "有效回件", "needs_confirmation": False},
                                         source_refs=[], actor="整理者", token=second)
            answer = store.aspect_workspace(id=proposal["id"], scope="SSP")["replies"][0]["draft_answer"]
            self.assertTrue(answer["needs_confirmation"])

    def test_draft_aspect_analysis_requires_token_and_owner_confirmation(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            request = _proposal("主張", "weekly-analysis")
            request["aspects"] = [{"id": "main", "title": "處理方式", "body": "待補",
                                   "source_refs": request["source_refs"]}]
            proposed = store.propose(request)
            question = store.open_aspect_question(
                id=proposed["id"], scope="SSP", aspect_id="main", body="如何處理？",
                source_refs=request["source_refs"], asker="提問人")
            reply = store.propose_aspect_reply(
                id=proposed["id"], scope="SSP", expected_revision=1, aspect_id="main",
                body="初稿", source_refs=request["source_refs"], proposer="提交者",
                question_id=question["id"],
                draft_answer={"needs_evidence": False, "needs_confirmation": True})
            token = store.claim_aspect_analysis(id=reply["id"], scope="SSP",
                                                expected_revision=1, now=100)
            self.assertIsInstance(token, str)
            self.assertIsNone(store.claim_aspect_analysis(id=reply["id"], scope="SSP",
                                                          expected_revision=1, now=101))
            with self.assertRaises(StoreRejected):
                store.record_aspect_analysis(id=reply["id"], scope="SSP", expected_revision=1,
                                             analysis={"summary": "核對後內容"}, source_refs=[],
                                             actor="整理者", token="舊 token")
            with self.assertRaises(StoreRejected):
                store.record_aspect_analysis(id=reply["id"], scope="SSP", expected_revision=1,
                                             analysis={"summary": "核對後內容"}, source_refs=[], actor="整理者")
            with self.assertRaises(StoreRejected):
                store.record_aspect_analysis(id=reply["id"], scope="SSP", expected_revision=1,
                                             analysis={"needs_confirmation": False}, source_refs=[],
                                             actor="整理者", token="舊 token")
            analyzed = store.record_aspect_analysis(
                id=reply["id"], scope="SSP", expected_revision=1,
                analysis={"summary": "核對後內容", "needs_confirmation": False},
                source_refs=request["source_refs"],
                actor="整理者", token=token)
            self.assertEqual(2, analyzed["revision"])
            self.assertTrue(store.aspect_workspace(id=proposed["id"], scope="SSP")
                            ["replies"][0]["draft_answer"]["needs_confirmation"])
            with self.assertRaises(StoreRejected):
                store.review(id=reply["id"], scope="SSP", expected_revision=2,
                             reviewer="知識負責人", decision="APPROVE")
            confirmed = store.confirm_aspect_analysis(
                id=reply["id"], scope="SSP", expected_revision=2, accepted=True,
                note="確認", actor="提交者", actor_role="owner")
            self.assertEqual(3, confirmed["revision"])
            applied = store.review(id=reply["id"], scope="SSP", expected_revision=3,
                                   reviewer="知識負責人", decision="APPROVE")
            self.assertEqual("APPLIED", applied["state"])
            self.assertEqual("核對後內容", store.aspect_workspace(id=proposed["id"], scope="SSP")
                             ["knowledge"]["aspects"][0]["body"])


if __name__ == "__main__":
    unittest.main()
