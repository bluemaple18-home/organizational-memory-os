"""固定合成研究題／盲保留題的正常檢索與匹配比較；不讀真公司來源。"""

import argparse
import copy
import hashlib
import json
import shutil
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "product/company-knowledge/python"))
sys.path.insert(0, str(ROOT / "product/company-knowledge/bin"))
from tokenizers import Tokenizer
from company_store import CompanyStore
from codex_client import CodexClient
from jira_batch import _write
from knowledge_matching import match_batch, prepare_match_batch
from knowledge_retrieval import retrieve_readable

FIXTURE = ROOT / ".tools/company-rag-research-20261208/probe/fixture.json"
HOLDOUT = Path(__file__).with_name("SSP-362-HOLDOUT-20261215.json")
FIXTURE_SHA = "9228e68043acd68fb21b0c2a31df17bbb633850dd845fd2df398010a9a5ae0ba"
HOLDOUT_SHA = "c453acf81f1090c3174d14e21e97763d5233dc8fa95b6fb050df556f833b6864"
EVALUATION = ROOT / ".work/artifacts/company-knowledge/usage-evaluation-20261215-real-A01"
EVALUATION_SHA = "3ca9fa10001d1c6c92b3dd1522da2fedbf3514462257154ce00e94307ac53201"
EVALUATION_STORE_SHA = "64e08ca941e7908a7a848b25fc0b3e0a8f4dcf4994dd966e6677b457e8802b74"


def fixed_documents():
    fixture_raw, holdout_raw = FIXTURE.read_bytes(), HOLDOUT.read_bytes()
    if (hashlib.sha256(fixture_raw).hexdigest() != FIXTURE_SHA
            or hashlib.sha256(holdout_raw).hexdigest() != HOLDOUT_SHA):
        raise ValueError("固定合成輸入已變更")
    fixture = json.loads(fixture_raw)
    if fixture.get("synthetic") is not True:
        raise ValueError("只允許固定合成語料")
    return fixture, json.loads(holdout_raw)


def fixed_improvement_case():
    """只接已凍結的合成評估及原Store bytes，不從模型ID猜另一份來源。"""
    raw, store_raw = (EVALUATION / "result.json").read_bytes(), (EVALUATION / "store/knowledge.json").read_bytes()
    if hashlib.sha256(raw).hexdigest() != EVALUATION_SHA or hashlib.sha256(store_raw).hexdigest() != EVALUATION_STORE_SHA:
        raise ValueError("固定評估或Store已變更")
    evaluated, data = json.loads(raw), json.loads(store_raw)
    event = next(event for event in evaluated["evaluation"]["attempts"] if event["result"]["reported_outcome"] == "UNSOLVED")
    finding = next(finding for finding in event["result"]["findings"] if finding["kind"] == "NO_TRUSTED_MATCH")
    evidence = next(proof for proof in finding["evidence"] if proof["ref"].startswith("candidate/"))
    source_id = evidence["ref"].split("/")[1]
    source = next(row for row in data["records"] if row["id"] == source_id)
    case = next(row for row in data["usage_cases"] if row["query_id"] == event["query_id"])
    if (evaluated["status"] != "EVALUATED_SYNTHETIC" or evaluated["authority_attested"] is not False
            or source["scope"] != "DEMO" or source["state"] != "APPROVED" or source["revision"] != 2
            or source["title"] != "通知信排查" or case["reply"]["status"] != "NO_TRUSTED_ANSWER"
            or evidence["quote"] not in source["body"]):
        raise ValueError("固定改善依據不符")
    snapshot = source["approved_snapshot"]
    return {"query": case["request"]["query"], "knowledge": copy.deepcopy(snapshot),
            "origin": {"evaluation_sha256": EVALUATION_SHA, "store_sha256": EVALUATION_STORE_SHA,
                       "query_id": case["query_id"], "reply_id": case["reply_id"], "source_id": source_id, "source_revision": 2}}


def verify_improvement_loop(store, tokenizer, queries, requests, measurements, matched, aliases, output):
    from knowledge_improvement import compare_retrieval_change
    """在同一合成Store比較、套用、拒退步與回退；不改正式設定。"""
    by_query = {row["query_id"]: row for row in requests}
    def model_decider(query_id):
        request = by_query[query_id]
        def decide(_query, candidates):
            if sorted(candidates, key=lambda row: row["id"]) != sorted(request["candidates"], key=lambda row: row["id"]):
                raise ValueError("已驗模型判斷的語料或可讀範圍已變更")
            return set(matched["decisions"][query_id])
        return decide
    def retrieve(query, decider=None, **overrides):
        arguments = dict(query=query, scope="SSP", readable_knowledge=lambda _: True,
            readable_aspect=lambda *_: True, tokenizer=tokenizer, max_items=16, max_budget=100000, match_decider=decider)
        return retrieve_readable(store, **{**arguments, **overrides})
    proofs_valid = True
    for query_id, proofs in matched["proofs"].items():
        groups = {row["id"]: row for row in by_query[query_id]["candidates"]}
        for proof in proofs:
            group = groups.get(proof["knowledge_id"])
            proofs_valid = proofs_valid and group is not None and group["revision"] == proof["revision"] and any(
                section["aspect_id"] == proof["aspect_id"] and section["start"] <= proof["start"] < proof["end"] <= section["end"]
                and section["content"][proof["start"] - section["start"]:proof["end"] - section["start"]] == proof["quote"]
                and section["source_refs"] == proof["source_refs"] for section in group["sections"])
    versions_valid = all(store.get(id=row_id, scope="SSP", reviewed_revision=2)["current_revision"] == 2 for row_id in aliases)
    hidden_id = next(iter(aliases))
    hidden = store.get(id=hidden_id, scope="SSP", reviewed_revision=2)
    denied = retrieve(hidden["title"], narrow_ids={hidden_id}, readable_knowledge=lambda _: False)
    permission_valid = not denied["results"] and not denied["context"] and hidden_id not in json.dumps(denied)
    probe = store.propose({"title": "不可見草稿驗收", "body": "ONLY_PENDING_UNAPPROVED_MARKER", "scope": "SSP",
        "source_refs": [{"ref": "SYNTH-UNAPPROVED", "digest": "d" * 64}], "proposer": "合成同仁", "idempotency_key": "improvement-unapproved"})
    unapproved = retrieve("不可見草稿驗收")
    checks = {"quotes": proofs_valid, "current_versions": versions_valid, "permissions": permission_valid,
              "unapproved_excluded": not unapproved["results"] and "ONLY_PENDING_UNAPPROVED_MARKER" not in unapproved["context"]
                  and probe["id"] not in json.dumps(unapproved)}
    trigger_id = "improvement-regression-1"
    comparison = compare_retrieval_change(measurements, candidate_mode="model_matched", checks=checks, trigger_query_id=trigger_id)
    result = {"comparison": comparison, "scope": "LOCAL_SYNTHETIC_ONLY", "formal_release": False, "applied": False}
    if comparison["decision"] != "ACCEPT_FOR_LOCAL_VALIDATION":
        return result
    trigger = next(query for query in queries if query["id"] == trigger_id)
    before = retrieve(trigger["query"])
    applied = retrieve(trigger["query"], model_decider(trigger_id))
    if set(aliases[row["id"]] for row in applied["results"]) != set(trigger["relevant"]):
        raise ValueError("套用後原問題未通過")
    bad_errors = []
    for query, measure in zip(queries, measurements):
        def bad_decider(_query, candidates):
            keyed = [row["id"] for row in candidates if "SOURCE_KEY" in row["match_basis"]]
            return set(keyed or [row["id"] for row in candidates])
        try:
            bad = retrieve(query["query"], bad_decider)
            measure["bad_candidate"] = [aliases[row["id"]] for row in bad["results"]]
        except ValueError as error:
            measure["bad_candidate"] = []
            bad_errors.append({"query_id": query["id"], "reason": type(error).__name__})
    rejection = compare_retrieval_change(measurements, candidate_mode="bad_candidate", checks=checks, trigger_query_id=trigger_id)
    if rejection["decision"] != "REJECT":
        raise ValueError("退步候選未被拒用")
    retained = retrieve(trigger["query"], model_decider(trigger_id))
    rollback = retrieve(trigger["query"])
    restored = retrieve(trigger["query"], model_decider(trigger_id))
    if ([row["id"] for row in retained["results"]] != [row["id"] for row in applied["results"]]
            or [row["id"] for row in rollback["results"]] != [row["id"] for row in before["results"]]
            or [row["id"] for row in restored["results"]] != [row["id"] for row in applied["results"]]):
        raise ValueError("拒用或回退未保留已驗證結果")
    def receipt(response):
        return {"query_id": response["query_id"], "reply_id": response["reply_id"], "status": response["status"],
                "versions": [{"id": row["id"], "revision": row["revision"]} for row in response["results"]]}
    result.update(applied=True, synthetic_owner="合成驗收 Owner", request_sha256=matched["request_sha256"],
        before=receipt(before), after=receipt(applied), bad_candidate_rejected=rejection,
        bad_candidate_errors=bad_errors, retained=receipt(retained), rollback=receipt(rollback), restored=receipt(restored))
    # 模型判斷仍綁原生ID／版本；先保留同一Store快照，再驗內容核准及回退。
    shutil.copytree(store.directory, output / "store-before-content")
    target = next(row_id for row_id, alias in aliases.items() if alias == "evaluation_notifications")
    original = store.get(id=target, scope="SSP", reviewed_revision=2)
    revised_body = original["body"] + "\n本機合成補充：操作時另核對通知信樣板名稱。"
    revised = {key: copy.deepcopy(original[key]) for key in ("title", "source_refs", "aspects")}
    revised.update(body=revised_body, scope="SSP", proposer="合成改善提交人", supersedes=target,
        idempotency_key="improvement-content-revision")
    revised["source_refs"].append({"ref": "SYNTH-992#/fields/description", "digest": hashlib.sha256(revised_body.encode()).hexdigest()})
    proposal = store.propose(revised)
    approved = store.review(id=proposal["id"], scope="SSP", expected_revision=1,
                            reviewer="合成驗收 Owner", decision="APPROVE", review_note="本機合成內容補充；非公司正式發布。")
    updated = retrieve("SYNTH-992")
    if proposal["id"] not in {row["id"] for row in updated["results"]}:
        raise ValueError("內容核准後未進現行檢索")
    invalidated = False
    try:
        retrieve(trigger["query"], model_decider(trigger_id))
    except ValueError:
        invalidated = True
    if not invalidated:
        raise ValueError("內容改版後仍沿用舊模型快照")
    restoration = {key: copy.deepcopy(original[key]) for key in ("title", "body", "source_refs", "aspects")}
    restoration.update(scope="SSP", proposer="合成回退提交人", supersedes=proposal["id"], idempotency_key="improvement-content-restore")
    restore_proposal = store.propose(restoration)
    restored_content = store.review(id=restore_proposal["id"], scope="SSP", expected_revision=1,
        reviewer="合成驗收 Owner", decision="APPROVE", review_note=f"本機回退至{target}@v2；保留前後原件。")
    current = retrieve(original["source_refs"][0]["ref"].split("#")[0])
    old_version = store.get(id=target, scope="SSP", reviewed_revision=2)
    changed_version = store.get(id=proposal["id"], scope="SSP", reviewed_revision=2)
    restored_version = store.get(id=restore_proposal["id"], scope="SSP", reviewed_revision=2)
    if (old_version["body"] != original["body"] or changed_version["body"] != revised_body
            or restored_version["body"] != original["body"] or restored_version["source_refs"] != original["source_refs"]
            or restore_proposal["id"] not in {row["id"] for row in current["results"]}):
        raise ValueError("內容回退未保留版本、來源或現行回件")
    result["content_review_and_restore"] = {"original": {"id": target, "revision": 2}, "approved": approved,
        "updated_query": receipt(updated), "cache_invalidated": invalidated, "restored": restored_content,
        "restored_query": receipt(current), "old_sources_retained": True, "historical_update_retained": True,
        "semantic_decision_after_content_change": "REVALIDATION_REQUIRED"}
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--endpoint", default="/usr/local/bin/codex")
    parser.add_argument("--allow-synthetic-call", action="store_true")
    parser.add_argument("--verify-improvement-loop", action="store_true")
    args = parser.parse_args()
    fixture, holdout = fixed_documents()
    if args.output.exists() or args.output.is_symlink():
        raise ValueError("輸出須為尚未建立的新目錄")
    args.output.mkdir(mode=0o700)
    result = {"mode": "FIXED_SYNTHETIC_RETRIEVAL_EVALUATION", "model_calls": 0,
              "fixture_sha256": FIXTURE_SHA, "holdout_sha256": HOLDOUT_SHA,
              "authority_attested": False, "formal_owner_acceptance": False, "published": False}
    with tempfile.TemporaryDirectory(prefix="company-retrieval-evaluation-") as directory:
        store = CompanyStore(Path(directory))
        old_alias = {value: key for key, value in fixture["ids"].items()}
        aliases = {}
        for original in fixture["rows"]:
            proposal = {key: original[key] for key in ("title", "body", "source_refs", "aspects", "scope")}
            proposal.update(proposer="合成資料產生器", idempotency_key="benchmark-" + original["id"])
            receipt = store.propose(proposal)
            store.review(id=receipt["id"], scope=original["scope"], expected_revision=1,
                         reviewer="合成驗收 Owner", decision="APPROVE")
            aliases[receipt["id"]] = old_alias[original["id"]]
        improvement_case = fixed_improvement_case() if args.verify_improvement_loop else None
        if improvement_case is not None:
            original = improvement_case["knowledge"]
            proposal = {key: copy.deepcopy(original[key]) for key in ("title", "body", "source_refs", "aspects")}
            proposal.update(scope="SSP", proposer="合成資料產生器", idempotency_key="evaluation-notification-regression")
            receipt = store.propose(proposal)
            store.review(id=receipt["id"], scope="SSP", expected_revision=1, reviewer="合成驗收 Owner", decision="APPROVE")
            aliases[receipt["id"]] = "evaluation_notifications"
            result["source_case"] = improvement_case["origin"]
        queries = [{**row, "id": "baseline-" + str(index + 1), "split": "baseline"}
                   for index, row in enumerate(fixture["queries"])]
        queries += [{**row, "split": "holdout"} for row in holdout]
        if improvement_case is not None:
            queries.append({"id": "improvement-regression-1", "split": "baseline", "kind": "evaluation_regression",
                            "query": improvement_case["query"], "relevant": ["evaluation_notifications"]})
        tokenizer = Tokenizer.from_file(str(FIXTURE.parent / "models/bge-small-zh/tokenizer.json"))
        requests, measurements = [], []
        for query in queries:
            captured = []
            def capture(_query, candidates):
                captured.extend(copy.deepcopy(candidates))
                return set()
            response = retrieve_readable(store, query=query["query"], scope="SSP",
                readable_knowledge=lambda _id: True, readable_aspect=lambda _id, _aspect: True,
                tokenizer=tokenizer, max_items=12, max_budget=100000, match_decider=capture)
            requests.append({"query_id": query["id"], "query": query["query"], "candidates": captured})
            measurements.append({"query_id": query["id"], "split": query["split"], "kind": query["kind"],
                "relevant": query["relevant"],
                "ranking_top3": [aliases[item["id"]] for item in response["candidates"][:3]],
                "literal_or_source": [aliases[item["id"]] for item in captured if item["match_basis"]],
                "retrieval_ms": response["timing_ms"]})
        prepared = prepare_match_batch(requests, model=args.model)
        _write(args.output / "request.json", json.dumps(prepared, ensure_ascii=False, indent=2))
        if args.allow_synthetic_call:
            try:
                result["model_call_attempted"] = True
                matched = match_batch(CodexClient(endpoint=args.endpoint, reasoning_effort="medium", timeout_seconds=180),
                    requests=requests, model=args.model,
                    authorize=lambda packet: fixed_documents() is not None and
                        (not args.verify_improvement_loop or fixed_improvement_case() is not None) and packet == prepared)
                result["matching"] = matched
                result["model_calls"] = matched["response_metadata"].get("model_calls", 0)
                for query, request, measure in zip(queries, requests, measurements):
                    wanted = set(matched["decisions"][query["id"]])
                    def apply_decision(_query, candidates):
                        if sorted(candidates, key=lambda item: item["id"]) != sorted(request["candidates"], key=lambda item: item["id"]):
                            raise ValueError("模型判斷後語料已變版")
                        return wanted
                    response = retrieve_readable(store, query=query["query"], scope="SSP",
                        readable_knowledge=lambda _id: True, readable_aspect=lambda _id, _aspect: True,
                        tokenizer=tokenizer, max_items=12, max_budget=100000, match_decider=apply_decision)
                    measure.update(model_matched=[aliases[row["id"]] for row in response["results"]],
                                   status=response["status"], query_id_native=response["query_id"], reply_id=response["reply_id"])
                result["status"] = "EVALUATED_SYNTHETIC_ONLY"
                if args.verify_improvement_loop:
                    result["improvement"] = verify_improvement_loop(store, tokenizer, queries, requests, measurements, matched, aliases, args.output)
                    shutil.copytree(store.directory, args.output / "store-snapshot")
                    result["store_snapshot_sha256"] = hashlib.sha256((args.output / "store-snapshot/knowledge.json").read_bytes()).hexdigest()
                    if not result["improvement"]["applied"]:
                        result["status"] = "IMPROVEMENT_REJECTED"
            except Exception as error:
                result.update(status="MATCHING_FAILED", error_type=type(error).__name__,
                              response_metadata=getattr(error, "evidence", {}))
                result["model_calls"] = result["response_metadata"].get("model_calls", result["model_calls"])
                _write(args.output / "result.json", json.dumps(result, ensure_ascii=False, indent=2))
                print(json.dumps({"status": result["status"], "model_calls": result["model_calls"]}))
                return 3
        else:
            result["status"] = "PREPARED_ONLY"
        result["measurements"] = measurements
        result["summary"] = {}
        for split in ("baseline", "holdout"):
            rows = [row for row in measurements if row["split"] == split]
            result["summary"][split] = {"queries": len(rows), "modes": {}}
            for mode in ("ranking_top3", "literal_or_source", *( ["model_matched"] if args.allow_synthetic_call else [])):
                positives, negatives = [row for row in rows if row["relevant"]], [row for row in rows if not row["relevant"]]
                result["summary"][split]["modes"][mode] = {
                    "positive_recall": sum(len(set(row[mode]) & set(row["relevant"])) / len(row["relevant"]) for row in positives) / len(positives),
                    "negative_empty": sum(not row[mode] for row in negatives), "negative_total": len(negatives)}
        _write(args.output / "result.json", json.dumps(result, ensure_ascii=False, indent=2))
        print(json.dumps({"status": result["status"], "model_calls": result["model_calls"], "summary": result["summary"]}))
        return 3 if result["status"] == "IMPROVEMENT_REJECTED" else 0


if __name__ == "__main__":
    raise SystemExit(main())
