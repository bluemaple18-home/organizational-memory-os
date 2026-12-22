"""真 tokenizer／BM25 的本機檢索接線；身份與匹配回件不冒充正式 Host。"""

import hashlib
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from tokenizers import Tokenizer

from company_store import CompanyStore
from context_budget import BudgetRejected
from knowledge_read import read_conflicts
from knowledge_retrieval import RetrievalRejected, retrieve_readable
from tokenizer_chunks import chunk_text


ROOT = Path(__file__).resolve().parents[3]
MODEL = ROOT / ".tools/company-rag-research-20261208/probe/models/bge-small-zh/tokenizer.json"


def refs(key, body):
    return [{"ref": key + "#/fields/description", "digest": hashlib.sha256(body.encode()).hexdigest()}]


class KnowledgeRetrievalTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tokenizer = Tokenizer.from_file(str(MODEL))

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.store = CompanyStore(Path(self.temp.name) / "private")
        self.counter = 0

    def tearDown(self):
        self.temp.cleanup()

    def propose(self, title, body, key="SYNTH-101", *, approved=True, scope="DEMO", aspects=None):
        self.counter += 1
        payload = {"title": title, "body": body, "scope": scope, "source_refs": refs(key, body),
                   "proposer": "同仁", "idempotency_key": "retrieval-" + str(self.counter)}
        if aspects:
            payload["aspects"] = aspects
        result = self.store.propose(payload)
        if approved:
            self.store.review(id=result["id"], scope=scope, expected_revision=1, reviewer="Owner", decision="APPROVE")
        return result["id"]

    def retrieve(self, query, **kwargs):
        arguments = {"query": query, "scope": "DEMO", "readable_knowledge": lambda _id: True,
                     "readable_aspect": lambda _id, _aspect: True, "tokenizer": self.tokenizer}
        return retrieve_readable(self.store, **{**arguments, **kwargs})

    def conflict(self):
        old = self.propose("預算規則", "立即生效", "SYNTH-900")
        draft = self.store.propose({"title": "預算規則", "body": "下個整點載入", "scope": "DEMO",
            "source_refs": refs("SYNTH-901", "下個整點載入"), "proposer": "同仁", "supersedes": old,
            "idempotency_key": "pending-conflict"})["id"]
        sides = {"A": {"title": "立即", "body": "立即生效", "conditions": "舊流程",
                        "source_refs": refs("SYNTH-900", "立即生效")},
                 "B": {"title": "整點", "body": "下個整點載入", "conditions": "新流程",
                        "source_refs": refs("SYNTH-901", "下個整點載入")}}
        self.store.set_proposal_conflict(id=draft, scope="DEMO", expected_revision=1, actor="開單者",
                                         operation_id="conflict", sides=sides)
        return old, draft

    def test_conflict_overlay_bypasses_ranking_but_never_enters_matcher(self):
        old, draft = self.conflict()
        seen = []
        def decide(query, candidates):
            seen.extend(candidates)
            return {old}
        result = self.retrieve("SYNTH-900", match_decider=decide, readable_conflict=lambda *_: True,
                               conflict_owner=lambda _: "實際主責")
        self.assertNotIn("下個整點載入", json.dumps(seen, ensure_ascii=False))
        conflict = result["results"][0]["conflicts"][0]
        self.assertEqual((draft, "AWAITING_DECISION", "實際主責", "開單者"),
            (conflict["proposal_id"], conflict["status"], conflict["responsible_owner"], conflict["recorded_by"]))
        self.assertEqual({"A", "B"}, set(conflict["sides"]))
        side = conflict["sides"]["B"]
        self.assertEqual("下個整點載入", result["context"][side["context_start"]:side["context_end"]])
        self.assertEqual(len(result["context"].encode()), result["budget"]["used"])
        self.assertLessEqual(result["budget"]["used"], result["budget"]["limit"])
        small = self.retrieve("SYNTH-900", readable_conflict=lambda *_: True, max_budget=100)
        self.assertEqual([], small["results"])
        self.assertEqual("BUDGET_EXCEEDED", small["reason"])

    def test_hidden_opposition_and_unrelated_drafts_never_leak(self):
        old, draft = self.conflict()
        self.propose("預算規則", "同標題無關秘密", "SYNTH-902", approved=False)
        result = self.retrieve("SYNTH-900", readable_conflict=lambda _id, side: side == "A",
                               conflict_owner=lambda _id: "不可見主責")
        serialized = json.dumps(result, ensure_ascii=False)
        for hidden in (draft, "下個整點載入", "新流程", "SYNTH-901", "同標題無關秘密", "開單者", "不可見主責", "AWAITING_APPROVAL"):
            self.assertNotIn(hidden, serialized)
        self.assertIsNone(result["results"][0]["conflicts"][0]["responsible_owner"])
        no_hook = self.retrieve("SYNTH-900")
        self.assertEqual("NOT_PROVIDED", no_hook["results"][0]["conflict_visibility"])
        self.assertNotIn("下個整點載入", json.dumps(no_hook, ensure_ascii=False))

    def test_single_side_hides_owner_progress_and_callback_errors_fail_closed(self):
        old, draft = self.conflict()
        self.store.resolve_proposal_conflict(id=draft, scope="DEMO", expected_revision=2,
            actor="Owner", operation_id="private-resolve", choice="both", reason="不應洩漏進度")
        for side in ("A", "B"):
            def can_read(_id, value):
                return value == side
            def hidden_owner(_id):
                self.fail("單側不可查主責")
            _, projected = read_conflicts(self.store, scope="DEMO", supersedes=old,
                                          readable_conflict=can_read, conflict_owner=hidden_owner)
            self.assertNotIn(draft, json.dumps(projected))
            result = self.retrieve("SYNTH-900", readable_conflict=can_read, conflict_owner=hidden_owner)
            conflict = result["results"][0]["conflicts"][0]
            self.assertEqual("PARTIAL_VISIBILITY", conflict["status"])
            self.assertIsNone(conflict["responsible_owner"])
            for key in ("proposal_id", "revision", "recorded_by"):
                self.assertNotIn(key, conflict)
            self.assertNotIn("AWAITING_APPROVAL", json.dumps(result))
            self.assertNotIn(draft, result["context"])
            self.assertNotIn(" v3", result["context"])
            self.assertNotIn(draft, json.dumps(result))
            self.assertEqual({side}, set(conflict["sides"]))
        both = self.retrieve("SYNTH-900", readable_conflict=lambda *_: True)
        self.assertIn(f"{draft} v3", both["context"])
        def broken(_id):
            raise RuntimeError("Host內部錯誤不外洩")
        with self.assertRaises(RetrievalRejected):
            self.retrieve("SYNTH-900", readable_conflict=lambda *_: True, conflict_owner=broken)
        with self.assertRaises(RetrievalRejected):
            self.retrieve("SYNTH-900", readable_conflict=lambda *_: "非布林值")

    def test_conflict_resolution_only_changes_current_after_approval_and_restart(self):
        old, draft = self.conflict()
        self.store.resolve_proposal_conflict(id=draft, scope="DEMO", expected_revision=2, actor="Owner",
            operation_id="resolve", choice="both", reason="按流程分開")
        result = self.retrieve("SYNTH-900", readable_conflict=lambda *_: True)
        self.assertEqual("AWAITING_APPROVAL", result["results"][0]["conflicts"][0]["status"])
        self.store.review(id=draft, scope="DEMO", expected_revision=3, reviewer="Owner", decision="APPROVE")
        self.store = CompanyStore(self.store.directory)
        result = self.retrieve("SYNTH-900", readable_conflict=lambda *_: True)
        self.assertEqual([draft], [row["id"] for row in result["results"]])
        self.assertEqual([], result["results"][0]["conflicts"])
        historical = self.store.get(id=old, scope="DEMO", reviewed_revision=2)
        self.assertEqual(("立即生效", "SUPERSEDED"), (historical["body"], historical["current_state"]))

    def test_revocation_during_conflict_pack_refuses_all_content(self):
        from company_store import StoreRejected
        self.conflict()
        permitted = True
        def counter(content):
            nonlocal permitted
            if "待裁決佐證" in content:
                permitted = False
            return len(content)
        with self.assertRaises(RetrievalRejected):
            self.retrieve("SYNTH-900", readable_conflict=lambda *_: permitted,
                          budget_unit="tokens", count_tokens=counter)

    def test_conflict_change_during_pack_refuses_stale_projection(self):
        old, draft = self.conflict()
        changed = False
        def counter(content):
            nonlocal changed
            if "待裁決佐證" in content and not changed:
                changed = True
                self.store.resolve_proposal_conflict(id=draft, scope="DEMO", expected_revision=2,
                    actor="Owner", operation_id="during-pack", choice="both", reason="新裁決")
            return len(content)
        with self.assertRaises(RetrievalRejected):
            self.retrieve("SYNTH-900", readable_conflict=lambda *_: True,
                          budget_unit="tokens", count_tokens=counter)

    def test_new_conflict_during_pack_and_unicode_positions(self):
        old = self.propose("字元定位🙂", "前言e\u0301🙂中文內容", "SYNTH-990")
        changed = False
        def counter(content):
            nonlocal changed
            if not changed:
                changed = True
                pending = self.store.propose({"title": "新提案", "body": "待裁決🙂", "scope": "DEMO",
                    "source_refs": refs("SYNTH-991", "待裁決🙂"), "proposer": "同仁", "supersedes": old,
                    "idempotency_key": "during-index"})["id"]
                self.store.set_proposal_conflict(id=pending, scope="DEMO", expected_revision=1, actor="Owner",
                    operation_id="new-conflict", sides={
                    "A": {"title": "原文🙂", "body": "前言e\u0301🙂中文內容", "conditions": "舊",
                          "source_refs": refs("SYNTH-990", "前言e\u0301🙂中文內容")},
                    "B": {"title": "新文", "body": "待裁決🙂", "conditions": "新",
                          "source_refs": refs("SYNTH-991", "待裁決🙂")}})
            return len(content)
        with self.assertRaises(RetrievalRejected):
            self.retrieve("SYNTH-990", readable_conflict=lambda *_: True,
                          budget_unit="tokens", count_tokens=counter)
        result = self.retrieve("SYNTH-990", readable_conflict=lambda *_: True)
        for side, body in (("A", "前言e\u0301🙂中文內容"), ("B", "待裁決🙂")):
            location = result["results"][0]["conflicts"][0]["sides"][side]
            self.assertEqual(body, result["context"][location["context_start"]:location["context_end"]])

    def test_same_readable_knowledge_has_stable_sections_across_query_rankings(self):
        from knowledge_matching import MatchRejected, prepare_match_batch
        row_id = self.propose("合成雙面向", "alpha information", aspects=[
            {"id": "beta", "title": "第二面向", "body": "beta information", "source_refs": refs("SYNTH-993", "beta information")}])
        requests = []
        for index, query in enumerate(("alpha", "beta")):
            captured = []
            def capture(_query, candidates):
                captured.extend(candidates)
                return set()
            self.retrieve(query, match_decider=capture)
            self.assertEqual({None, "beta"}, {piece["aspect_id"] for piece in captured[0]["sections"]})
            requests.append({"query_id": str(index), "query": query, "candidates": captured})
        prepared = prepare_match_batch(requests, model="synthetic-matching")
        self.assertEqual(1, len(json.loads(prepared["input"])["catalog"]))
        narrowed = []
        self.retrieve("alpha", readable_aspect=lambda *_: False,
            match_decider=lambda _query, candidates: narrowed.extend(candidates) or set())
        self.assertEqual({None}, {piece["aspect_id"] for piece in narrowed[0]["sections"]})
        with self.assertRaises(MatchRejected):
            prepare_match_batch([requests[0], {"query_id": "narrow", "query": "alpha", "candidates": narrowed}], model="synthetic-matching")

    def test_budget_omission_rechecks_permission_after_counter_revokes_access(self):
        row_id = self.propose("中繼資料", "保留來源與版本。")
        visible = True
        def counter(_content):
            nonlocal visible
            visible = False
            return 1000
        result = self.retrieve("中繼資料", readable_knowledge=lambda _id: visible,
                               budget_unit="tokens", count_tokens=counter, max_budget=1)
        self.assertEqual(([], [], []), (result["results"], result["candidates"], result["omitted"]))
        self.assertNotIn(row_id, json.dumps(result, ensure_ascii=False))

    def test_permission_precedes_chunking_and_output_has_no_unapproved_history(self):
        visible = self.propose("通知信", "一般排查", aspects=[
            {"id": "public", "title": "通知信", "body": "公開寄送檢查", "source_refs": refs("SYNTH-102", "公開")},
            {"id": "secret", "title": "私有收件信箱", "body": "不可見面向特徵", "source_refs": refs("SYNTH-103", "私有")},
        ])
        hidden = self.propose("秘密報價", "不可見主文特徵", "SYNTH-104")
        self.propose("通知信未審", "未核准主文特徵", approved=False)
        self.propose("通知信外域", "其他範圍特徵", scope="OTHER")
        observed = []
        def guarded(text, tokenizer):
            observed.append(text)
            return chunk_text(text, tokenizer)
        with patch("knowledge_retrieval.chunk_text", side_effect=guarded):
            result = self.retrieve("通知信", readable_knowledge=lambda value: value != hidden,
                                   readable_aspect=lambda _id, aspect: aspect != "secret")
        text = json.dumps(result, ensure_ascii=False)
        self.assertEqual("CITED_RESULTS", result["status"])
        self.assertEqual([visible], [row["id"] for row in result["results"]])
        self.assertTrue(all(secret not in text + str(observed) for secret in
                            (hidden, "不可見面向特徵", "不可見主文特徵", "未核准主文特徵", "其他範圍特徵", "history", "review_context")))
        self.assertEqual("utf8_bytes", result["budget"]["unit"])
        self.assertIsNone(result["budget"]["answer_model_tokens"])
        self.assertFalse(result["trace_persisted"])

    def test_source_key_is_exact_and_semantic_ranking_alone_does_not_authorize_an_answer(self):
        row_id = self.propose("中繼資料規範", "中繼資料保留來源版本。", key="SSP-285")
        result = self.retrieve("SSP-285")
        self.assertEqual(row_id, result["results"][0]["id"])
        self.assertEqual(["SOURCE_KEY"], result["results"][0]["match_basis"])
        for query in ("SSP-28", "元資料", "火星殖民地中繼站氧氣規則"):
            result = self.retrieve(query)
            self.assertEqual(("NO_TRUSTED_ANSWER", [], ""), (result["status"], result["results"], result["context"]))
            self.assertTrue(result["candidates"])
            self.assertTrue(all(row["state"] == "CANDIDATES_ONLY" for row in result["candidates"]))

    def test_long_chinese_positions_reconstruct_and_budget_does_not_silently_truncate(self):
        body = "中繼資料必須保留來源版本與適用條件。" * 80
        row_id = self.propose("中繼資料", body)
        result = self.retrieve("SYNTH-101", max_budget=25000)
        sections = result["results"][0]["sections"]
        sections.sort(key=lambda piece: piece["start"])
        self.assertEqual(body, "".join(result["context"][piece["context_start"]:piece["context_end"]] for piece in sections))
        self.assertEqual([384, 384, 384, 296], [piece["embedding_token_count"] for piece in sections])
        self.assertTrue(all(result["context"][piece["context_start"]:piece["context_end"]] == body[piece["start"]:piece["end"]] for piece in sections))
        self.assertTrue(all("content" not in piece for piece in sections))
        limited = self.retrieve("SYNTH-101", max_budget=20)
        self.assertEqual(([], "", "BUDGET_EXCEEDED"), (limited["results"], limited["context"], limited["reason"]))
        self.assertEqual([{"id": row_id, "revision": 2}], limited["omitted"])

    def test_match_decision_cannot_expand_scope_and_permissions_are_rechecked(self):
        row_id = self.propose("中繼資料", "保留來源與版本。")
        result = self.retrieve("元資料", match_decider=lambda query, candidates: {candidates[0]["id"]})
        self.assertEqual([row_id], [row["id"] for row in result["results"]])
        self.assertEqual([], self.retrieve("中繼資料", match_decider=lambda _query, _candidates: set())["results"])
        with self.assertRaises(RetrievalRejected):
            self.retrieve("元資料", match_decider=lambda _query, _candidates: {"unknown"})
        other = self.propose("其他來源", "其他知識內容", key="SYNTH-102")
        with self.assertRaises(RetrievalRejected):
            self.retrieve("SYNTH-101", match_decider=lambda _query, _candidates: {other})
        allowed = True
        def revoke(_query, _candidates):
            nonlocal allowed
            allowed = False
            return {row_id}
        result = self.retrieve("元資料", readable_knowledge=lambda _id: allowed, match_decider=revoke)
        self.assertEqual(([], [], ""), (result["results"], result["candidates"], result["context"]))
        with self.assertRaises(RetrievalRejected):
            self.retrieve("中繼資料", readable_knowledge=lambda _id: "true")
        no_override = self.retrieve("中繼資料", readable_knowledge=lambda _id: False, narrow_ids={row_id})
        self.assertEqual([], no_override["results"])

    def test_archive_during_matching_and_revoke_during_pack_return_no_stale_content(self):
        row_id = self.propose("版本", "核准版本內容")
        def archive(_query, _candidates):
            self.store.archive(id=row_id, expected_revision=2, actor="管理者")
            return {row_id}
        self.assertEqual([], self.retrieve("版本", match_decider=archive)["results"])
        row_id = self.propose("預算", "可讀的預算條件", key="SYNTH-102")
        allowed = True
        def count_fixture(_text):
            nonlocal allowed
            allowed = False
            return 7
        with self.assertRaises(RetrievalRejected):
            self.retrieve("預算", readable_knowledge=lambda _id: allowed,
                          budget_unit="tokens", count_tokens=count_fixture)

    def test_cli_local_mode_explicit_company_refuses_and_no_history_leaks(self):
        row_id = self.propose("本機來源", "核准內容")
        cli = ROOT / "product/company-knowledge/bin/knowledge"
        args = [str(cli), "retrieve", "--store", str(self.store.directory), "--scope", "DEMO", "--query", "SYNTH-101"]
        denied = subprocess.run(args, capture_output=True, text=True)
        self.assertEqual((2, ""), (denied.returncode, denied.stdout))
        passed = subprocess.run([*args, "--access-mode", "local"], capture_output=True, text=True)
        self.assertEqual(0, passed.returncode, passed.stderr)
        result = json.loads(passed.stdout)
        self.assertEqual("LOCAL_OPERATOR_ONLY", result["access_mode"])
        self.assertEqual(row_id, result["results"][0]["id"])
        self.assertNotIn("history", result["results"][0])
        self.assertFalse(result["authority_attested"])

    def test_byte_budget_is_explicit_and_invalid_budget_precedes_data_read(self):
        with patch.object(self.store, "approved_revisions", side_effect=AssertionError("預算無效不得讀資料")):
            for kwargs in ({"max_items": True}, {"max_budget": 0}, {"budget_unit": "tokens"},
                           {"count_tokens": lambda _text: 10}):
                with self.subTest(kwargs=kwargs), self.assertRaises(BudgetRejected):
                    self.retrieve("來源", **kwargs)

    def test_revoke_or_archive_after_chunking_never_passes_lost_content_to_rank_or_match(self):
        for mode in ("knowledge", "aspect", "archive"):
            with self.subTest(mode=mode):
                text = "切塊期間失效的獨特秘密內容" + mode
                row_id = self.propose("局部撤權", "一般主文", key="SYNTH-201", aspects=[
                    {"id": "private", "title": "局部", "body": text, "source_refs": refs("SYNTH-202", text)}])
                knowledge_allowed, aspect_allowed = True, True
                captured = []
                def chunk_and_revoke(content, tokenizer):
                    nonlocal knowledge_allowed, aspect_allowed
                    result = chunk_text(content, tokenizer)
                    if content == text:
                        if mode == "archive":
                            self.store.archive(id=row_id, expected_revision=2, actor="管理者")
                        elif mode == "knowledge":
                            knowledge_allowed = False
                        else:
                            aspect_allowed = False
                    return result
                def matcher(_query, candidates):
                    captured.extend(candidates)
                    return set()
                with patch("knowledge_retrieval.chunk_text", side_effect=chunk_and_revoke):
                    result = self.retrieve("局部", narrow_ids={row_id},
                        readable_knowledge=lambda _id: knowledge_allowed,
                        readable_aspect=lambda _id, _aspect: aspect_allowed, match_decider=matcher)
                self.assertNotIn(text, json.dumps(captured, ensure_ascii=False))
                self.assertNotIn(text, result["context"])

    def test_literal_spanning_chunk_boundary_and_body_offset_does_not_point_to_label(self):
        body = "甲" * 380 + "甲獨特邊界乙丙" + "乙" * 500
        self.propose("邊界", body)
        result = self.retrieve("甲獨特邊界乙丙", max_budget=20000)
        self.assertEqual("CITED_RESULTS", result["status"])
        short_id = self.propose("正文位置", "主文", key="SYNTH-303")
        result = self.retrieve("SYNTH-303")
        piece = next(row for row in result["results"] if row["id"] == short_id)["sections"][0]
        self.assertEqual("主文", result["context"][piece["context_start"]:piece["context_end"]])
        self.assertEqual("\n", result["context"][piece["context_start"] - 1])
        self.assertGreater(piece["context_start"], result["context"].index("面向 主文／字元"))


if __name__ == "__main__":
    unittest.main()
