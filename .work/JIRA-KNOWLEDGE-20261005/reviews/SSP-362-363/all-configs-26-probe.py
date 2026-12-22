"""以既有 Store 匯出的合成知識核對開源檢索元件，非正式產品服務。"""

import os

os.environ.update(HAYSTACK_TELEMETRY_ENABLED="false", HF_HUB_OFFLINE="1", HF_HUB_DISABLE_IMPLICIT_TOKEN="1", TOKENIZERS_PARALLELISM="false")

import copy
import hashlib
import importlib.metadata
import json
import platform
import resource
import socket
import statistics
import time
from pathlib import Path

import onnxruntime
from haystack import Document
from haystack.components.joiners import DocumentJoiner
from haystack.components.preprocessors import DocumentSplitter
from haystack.components.retrievers.in_memory import InMemoryBM25Retriever, InMemoryEmbeddingRetriever
from haystack.document_stores.in_memory import InMemoryDocumentStore
from haystack_integrations.components.embedders.fastembed import FastembedDocumentEmbedder, FastembedTextEmbedder
from haystack_integrations.components.rankers.fastembed import FastembedRanker
from tokenizers import Tokenizer

onnxruntime.disable_telemetry_events()
network_attempts = []


def deny_network(self, address):
    network_attempts.append(str(address))
    raise RuntimeError("隔離檢索不得連網")


socket.socket.connect = deny_network
root = Path('/Users/matt/Documents/ChatGPT/知識庫/.tools/company-rag-research-20261208/probe')
fixture_path = root / "fixture.json"
fixture = json.loads(fixture_path.read_text())
assert hashlib.sha256(fixture_path.read_bytes()).hexdigest() == "9228e68043acd68fb21b0c2a31df17bbb633850dd845fd2df398010a9a5ae0ba"
holdout_path = Path('/Users/matt/Documents/ChatGPT/知識庫/.work/JIRA-KNOWLEDGE-20261005/reviews/SSP-362-HOLDOUT-20261215.json')
holdout_raw = holdout_path.read_bytes()
assert hashlib.sha256(holdout_raw).hexdigest() == "c453acf81f1090c3174d14e21e97763d5233dc8fa95b6fb050df556f833b6864"
fixture["queries"] += json.loads(holdout_raw)
reverse_ids = {value: key for key, value in fixture["ids"].items()}
encoded = json.dumps(fixture["rows"], ensure_ascii=False)
assert "隱藏面向密碼" not in encoded
assert all(row["state"] == "APPROVED" and row["scope"] == "SSP" for row in fixture["rows"])
for excluded in ["private", "draft", "old", "other_scope"]:
    assert fixture["ids"][excluded] not in {row["id"] for row in fixture["rows"]}

model_path = root / "models/bge-small-zh"
ranker_path = root / "models/bge-reranker-base"
model_files = [
    (model_path / "model_optimized.onnx", "1294ea4b6331115a353d81f96b85e8c8d7fdcc284453d5b2fab5b016230aad38"),
]
skip_rerank = os.environ.get("RAG_PROBE_SKIP_RERANK") == "1"
if not skip_rerank:
    model_files.append((ranker_path / "onnx/model.onnx", "15b9a8c3da82eddf263df571281166e00e9308fe19d077084b642ebfcaf06d2b"))
checksums = []
for path, expected in model_files:
    digest = hashlib.file_digest(path.open("rb"), "sha256").hexdigest()
    assert digest == expected, str(path)
    checksums.append({"path": str(path.relative_to(root)), "bytes": path.stat().st_size, "sha256": digest})

documents = []
for row in fixture["rows"]:
    for aspect in row["aspects"]:
        refs = aspect["source_refs"]
        content = row["title"] + "\n" + aspect["body"] + "\n" + "\n".join(ref["ref"] for ref in refs)
        documents.append(Document(id=row["id"] + ":" + aspect["id"], content=content,
                                  meta={"knowledge_id": row["id"], "alias": reverse_ids[row["id"]], "revision": row["revision"],
                                        "aspect_id": aspect["id"], "source_refs": refs}))

tokenizer = Tokenizer.from_file(str(model_path / "tokenizer.json"))
tokenizer.no_truncation()
long_text = "中繼資料必須保留來源版本與適用條件。" * 80
long_doc = Document(content=long_text)
word_splits = DocumentSplitter(split_by="word", split_length=200, split_overlap=0).run(documents=[long_doc])["documents"]
passage_splits = DocumentSplitter(split_by="passage", split_length=1, split_overlap=0).run(documents=[long_doc])["documents"]
chunk_probe = {
    "source_tokens": len(tokenizer.encode(long_text).ids),
    "word_chunk_tokens": [len(tokenizer.encode(doc.content).ids) for doc in word_splits],
    "passage_chunk_tokens": [len(tokenizer.encode(doc.content).ids) for doc in passage_splits],
    "fixture_max_tokens": max(len(tokenizer.encode(doc.content).ids) for doc in documents),
    "embedding_registry_max_input_tokens": 512,
}
tokenizer.enable_truncation(max_length=384, stride=0)
first_window = tokenizer.encode(long_text)
windows = [first_window] + first_window.overflowing
spans = []
for window in windows:
    offsets = [(a, b) for a, b in window.offsets if b > a]
    start_offset, end_offset = offsets[0][0], offsets[-1][1]
    spans.append((start_offset, end_offset))
    assert len(window.ids) <= 384
assert "".join(long_text[a:b] for a, b in spans) == long_text
chunk_probe["tokenizer_window_tokens"] = [len(window.ids) for window in windows]
chunk_probe["tokenizer_window_source_spans"] = spans
chunk_probe["tokenizer_windows_preserve_source"] = True
tokenizer.no_truncation()

start = time.perf_counter()
kwargs = {"specific_model_path": str(model_path), "providers": ["CPUExecutionProvider"]}
embedder = FastembedDocumentEmbedder(model="BAAI/bge-small-zh-v1.5", threads=2, batch_size=8,
                                    progress_bar=False, local_files_only=True, model_kwargs=kwargs)
query_embedder = FastembedTextEmbedder(model="BAAI/bge-small-zh-v1.5", threads=2,
                                     local_files_only=True, model_kwargs=kwargs)
embedder.warm_up()
query_embedder.warm_up()
documents = embedder.run(documents=documents)["documents"]
store = InMemoryDocumentStore(embedding_similarity_function="cosine", shared=False)
store.write_documents(documents)
bm25 = InMemoryBM25Retriever(store, top_k=6)
dense = InMemoryEmbeddingRetriever(store, top_k=6)
joiner = DocumentJoiner(join_mode="reciprocal_rank_fusion", top_k=8)
index_ms = (time.perf_counter() - start) * 1000
start = time.perf_counter()
ranker = None
if not skip_rerank:
    ranker = FastembedRanker(model_name="BAAI/bge-reranker-base", top_k=3, threads=2, batch_size=4,
                            local_files_only=True, model_kwargs={"specific_model_path": str(ranker_path), "providers": ["CPUExecutionProvider"]})
    ranker.warm_up()
ranker_load_ms = (time.perf_counter() - start) * 1000


def aliases(docs):
    return list(dict.fromkeys(doc.meta["alias"] for doc in docs))


results = []
for query in fixture["queries"]:
    times = {}
    start = time.perf_counter()
    query_vector = query_embedder.run(text=query["query"])["embedding"]
    times["query_embedding_ms"] = (time.perf_counter() - start) * 1000
    start = time.perf_counter()
    bm25_docs = bm25.run(query=query["query"])["documents"]
    times["bm25_ms"] = (time.perf_counter() - start) * 1000
    start = time.perf_counter()
    dense_docs = dense.run(query_embedding=query_vector)["documents"]
    times["dense_ms"] = (time.perf_counter() - start) * 1000
    start = time.perf_counter()
    fused = joiner.run(documents=[copy.deepcopy(bm25_docs), copy.deepcopy(dense_docs)])["documents"]
    times["fusion_ms"] = (time.perf_counter() - start) * 1000
    start = time.perf_counter()
    reranked = ranker.run(query=query["query"], documents=copy.deepcopy(fused))["documents"] if ranker else []
    times["rerank_ms"] = (time.perf_counter() - start) * 1000
    enriched = [doc for doc in documents if query["query"].lower() in doc.content.lower()]
    outputs = {"enriched_substring": aliases(enriched),
               "bm25": aliases(bm25_docs)[:3], "dense": aliases(dense_docs)[:3],
               "hybrid": aliases(fused)[:3]}
    if ranker:
        outputs["hybrid_rerank"] = aliases(reranked)
    for docs in [bm25_docs, dense_docs, fused, reranked]:
        for doc in docs:
            assert doc.meta["alias"] not in {"private", "draft", "old", "other_scope"}
            assert doc.meta["knowledge_id"] in fixture["ids"].values()
            assert doc.meta["revision"] == 2
            assert doc.meta["source_refs"]
    results.append({**query, "outputs": outputs, "timings_ms": times,
                    "rerank_scores": [{"alias": doc.meta["alias"], "score": doc.score} for doc in reranked]})

positive = [item for item in results if item["relevant"]]
negative = [item for item in results if not item["relevant"]]
summary = {}
for mode in results[0]["outputs"]:
    recalls, reciprocals = [], []
    for item in positive:
        got = item["outputs"][mode][:3]
        relevant = set(item["relevant"])
        recalls.append(len(relevant.intersection(got)) / len(relevant))
        reciprocals.append(next((1 / (i + 1) for i, value in enumerate(got) if value in relevant), 0))
    summary[mode] = {"mean_recall_at_3": statistics.mean(recalls), "mrr_at_3": statistics.mean(reciprocals),
                     "empty_on_negative": sum(not item["outputs"][mode] for item in negative), "negative_count": len(negative)}

assert not network_attempts
receipt = {
    "synthetic_only": True, "status": "COMPONENT_PROBE_ONLY", "python": platform.python_version(), "machine": platform.machine(),
    "versions": {name: importlib.metadata.version(name) for name in ["haystack-ai", "fastembed-haystack", "fastembed", "onnxruntime"]},
    "fixture_sha256": hashlib.sha256(fixture_path.read_bytes()).hexdigest(), "models": checksums,
    "probe_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
    "uv_lock_sha256": hashlib.sha256((root / "uv.lock").read_bytes()).hexdigest(),
    "fixture_rows": len(fixture["rows"]), "projection_documents": len(documents), "positive_queries": len(positive),
    "negative_queries": len(negative), "index_build_ms": index_ms, "ranker_load_ms": ranker_load_ms, "rerank_executed": ranker is not None,
    "max_rss_bytes_macos": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss, "network_attempts_after_guard": network_attempts,
    "chunk_probe": chunk_probe, "summary": summary, "queries": results,
    "limits": ["小型人工合成題組，無真實公司準確率結論", "未建立服務或正式索引", "未實作權限撤銷／索引更新與來源變動回讀",
               "未建立拒答門檻與結構化衝突補全", "未接查用回報與背景 AI", "未驗完整 SourceAnchor 契約", "套件匯入發生於 Python socket guard 前"]
}
Path('/Users/matt/Documents/ChatGPT/知識庫/.work/JIRA-KNOWLEDGE-20261005/reviews/SSP-362-363/all-configs-26-result.json').write_text(json.dumps(receipt, ensure_ascii=False, indent=2) + "\n")
print(json.dumps({"status": receipt["status"], "summary": summary, "chunk_probe": chunk_probe,
                  "index_build_ms": index_ms, "ranker_load_ms": ranker_load_ms, "max_rss_bytes_macos": receipt["max_rss_bytes_macos"]}, ensure_ascii=False))
