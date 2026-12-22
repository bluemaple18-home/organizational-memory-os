"""匹配只讀可見候選；錯引文與錯版不能混成部分成功。"""

import copy
import json
import unittest
import importlib.util
from pathlib import Path
from unittest.mock import patch

from knowledge_matching import MatchRejected, match_batch, prepare_match_batch


class Client:
    def __init__(self, payload):
        self.payload, self.calls = payload, 0

    def complete(self, **_kwargs):
        self.calls += 1
        return {"text": json.dumps(self.payload), "usage": {"input_tokens": 50, "cached_input_tokens": 0, "output_tokens": 10}}


class KnowledgeMatchingTest(unittest.TestCase):
    def setUp(self):
        self.requests = [{"query_id": "q1", "query": "元資料", "candidates": [{
            "id": "k1", "revision": 2, "title": "中繼資料", "sections": [{"aspect_id": "rule",
            "content": "中繼資料保留來源版本與適用條件。", "start": 10, "end": 28,
            "source_refs": [{"ref": "DEMO-1", "digest": "a" * 64}]}]}]}]
        self.payload = {"queries": [{"query_id": "q1", "matches": [{"knowledge_id": "k1", "revision": 2,
                         "aspect_id": "rule", "quote": "中繼資料保留來源版本"}]}]}

    def test_usage_and_grounded_quote_are_returned_without_changing_input(self):
        before = copy.deepcopy(self.requests)
        client = Client(self.payload)
        result = match_batch(client, requests=self.requests, model="test-model", authorize=lambda _packet: True)
        self.assertEqual({"q1": ["k1"]}, result["decisions"])
        self.assertEqual(10, result["proofs"]["q1"][0]["start"])
        self.assertEqual(50, result["response_metadata"]["usage"]["input_tokens"])
        self.assertEqual(before, self.requests)
        self.assertEqual(1, client.calls)

    def test_missing_source_use_authorization_never_calls_model(self):
        for authorization in (None, lambda _packet: False, lambda _packet: "true"):
            client = Client(self.payload)
            with self.assertRaises(MatchRejected):
                match_batch(client, requests=self.requests, model="test-model", authorize=authorization)
            self.assertEqual(0, client.calls)

    def test_bad_quote_wrong_revision_unknown_topic_or_id_rejects_whole_batch_and_preserves_usage(self):
        changes = [{"quote": "資料完全沒有這段逐字引文"}, {"revision": 3}, {"revision": True},
                   {"knowledge_id": "unknown"}, {"aspect_id": "hidden"}]
        for change in changes:
            payload = copy.deepcopy(self.payload)
            payload["queries"][0]["matches"][0].update(change)
            with self.subTest(change=change), self.assertRaises(MatchRejected) as error:
                match_batch(Client(payload), requests=self.requests, model="test-model", authorize=lambda _packet: True)
            self.assertEqual(50, error.exception.evidence["usage"]["input_tokens"])
        for rows in ([], self.payload["queries"] * 2, [{"query_id": "unknown", "matches": []}]):
            with self.assertRaises(MatchRejected):
                match_batch(Client({"queries": rows}), requests=self.requests, model="test-model", authorize=lambda _packet: True)

    def test_no_match_is_valid_and_source_packet_is_deduplicated(self):
        requests = self.requests + [{**self.requests[0], "query_id": "q2", "query": "不存在的規則"}]
        packet = json.loads(prepare_match_batch(requests, model="test-model")["input"])
        self.assertEqual((1, 2), (len(packet["catalog"]), len(packet["queries"])))
        payload = {"queries": [self.payload["queries"][0], {"query_id": "q2", "matches": []}]}
        result = match_batch(Client(payload), requests=requests, model="test-model", authorize=lambda _packet: True)
        self.assertEqual([], result["decisions"]["q2"])
        for bad in (None, [], [{"query_id": "q", "query": "字", "candidates": [{}]}]):
            with self.assertRaises(MatchRejected):
                prepare_match_batch(bad, model="test-model")

    def test_mutable_caller_input_and_authorizer_cannot_replace_the_sent_snapshot(self):
        requests = self.requests
        payload = copy.deepcopy(self.payload)
        payload["queries"][0]["matches"][0].update(revision=3, quote="新的內容不得偷偷換入送出的舊版")
        class MutatingClient(Client):
            def complete(self, **kwargs):
                self.sent = json.loads(kwargs["input"])
                requests[0]["candidates"][0]["revision"] = 3
                requests[0]["candidates"][0]["sections"][0]["content"] = "新的內容不得偷偷換入送出的舊版"
                return super().complete(**kwargs)
        client = MutatingClient(payload)
        with self.assertRaises(MatchRejected):
            match_batch(client, requests=requests, model="test-model", authorize=lambda _packet: True)
        self.assertEqual(2, client.sent["catalog"][0]["revision"])

    def test_fixed_benchmark_hash_and_parse_use_the_same_bytes_once(self):
        path = Path(__file__).resolve().parents[3] / ".work/JIRA-KNOWLEDGE-20261005/reviews/python-retrieval-benchmark-20261215.py"
        spec = importlib.util.spec_from_file_location("retrieval_benchmark_source_test", path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        original = Path.read_bytes
        counts = {module.FIXTURE: 0, module.HOLDOUT: 0}
        def moving_file(path):
            raw = original(path)
            if path in counts:
                counts[path] += 1
                if counts[path] > 1:
                    return b'{"synthetic":true,"unauthorized_marker":"not-a-fixed-source"}'
            return raw
        with patch.object(Path, "read_bytes", moving_file):
            fixture, holdout = module.fixed_documents()
        self.assertEqual((12, 8), (len(fixture["rows"]), len(holdout)))
        self.assertEqual({module.FIXTURE: 1, module.HOLDOUT: 1}, counts)


if __name__ == "__main__":
    unittest.main()
