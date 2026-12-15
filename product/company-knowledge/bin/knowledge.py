#!/usr/bin/env python3
"""公司知識的 Python 本地正式入口。"""

from __future__ import annotations

import argparse
import json
import os
import stat
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))

from company_store import CompanyStore, StoreRejected
from jira_queue import QueueRejected, bind_acl, build
from minimal_evidence_package import PackageRejected, validate_package_lookup


def _private_json(path: Path, *, max_bytes: int) -> dict:
    """只從擁有者專用的目錄與一般檔讀取公司 JSON 輸入。"""
    def pairs(items: list) -> dict:
        value = {}
        for key, item in items:
            if key in value:
                raise StoreRejected("私有輸入欄位重複")
            value[key] = item
        return value

    try:
        info = path.parent.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
            raise StoreRejected("輸入目錄須為擁有者專用")
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as handle:
            info = os.fstat(handle.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                    or info.st_mode & 0o077 or info.st_size > max_bytes):
                raise StoreRejected("輸入須為大小受限的私有檔")
            raw = handle.read(max_bytes + 1)
            if len(raw) > max_bytes:
                raise StoreRejected("輸入超過大小上限")
            value = json.loads(raw.decode("utf-8"), object_pairs_hook=pairs)
        if not isinstance(value, dict):
            raise StoreRejected("輸入須為 JSON 物件")
        return value
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise StoreRejected("私有輸入無法安全回讀") from error


def _private_package(path: Path) -> dict:
    packet = _private_json(path, max_bytes=64 * 1024)
    if set(packet) != {"request", "package"}:
        raise StoreRejected("證據包輸入須只含 request 與 package")
    return packet


def main() -> int:
    parser = argparse.ArgumentParser(description="公司知識本地入庫與私有回讀")
    parser.add_argument("command", choices=("propose", "revise-proposal", "request-supplement", "respond-supplement",
                                            "set-conflict", "resolve-conflict", "classification-feedback", "retrieve", "review", "archive", "get", "search", "answer",
                                            "jira-graph", "legacy-sources", "map-jira-sources", "jira-queue",
                                            "verify-package"))
    parser.add_argument("--store", type=Path)
    parser.add_argument("--acl-store", type=Path)
    parser.add_argument("--input", type=Path)
    parser.add_argument("--id")
    parser.add_argument("--scope")
    parser.add_argument("--revision", type=int)
    parser.add_argument("--reviewer")
    parser.add_argument("--note")
    parser.add_argument("--decision", choices=("APPROVE", "REJECT"))
    parser.add_argument("--actor")
    parser.add_argument("--query")
    parser.add_argument("--issue")
    parser.add_argument("--include-archived", action="store_true")
    parser.add_argument("--access-mode", choices=("local", "company"), default="company")
    parser.add_argument("--tokenizer", type=Path)
    parser.add_argument("--max-results", type=int, default=5)
    parser.add_argument("--max-bytes", type=int, default=16000)
    options = parser.parse_args()
    try:
        if options.command == "verify-package":
            if options.input is None:
                raise StoreRejected("證據包缺 --input")
            packet = _private_package(options.input)
            validate_package_lookup(packet["request"], packet["package"])
            print(json.dumps({"status": "LOCAL_SHAPE_ONLY", "downstream_eligible": False,
                              "company_release": "NO_GO"}, ensure_ascii=False))
            return 0
        if options.command == "jira-queue":
            if options.input is None:
                raise StoreRejected("佇列缺 --input")
            report = _private_json(options.input, max_bytes=8 * 1024 * 1024)
            result = build(report)
            if options.acl_store is not None:
                result = bind_acl(result, CompanyStore(options.acl_store))
            print(json.dumps(result, ensure_ascii=False, indent=2))
            return 0
        directory = options.store
        if directory is None and options.command in {"get", "search", "answer", "jira-graph", "legacy-sources"}:
            directory = Path(__file__).resolve().parents[3] / ".work" / "artifacts" / "company-knowledge"
            options.scope = options.scope or "SSP"
            if not (directory / "knowledge.json").is_file() or (directory / "knowledge.json").is_symlink():
                raise StoreRejected("預設公司知識資料庫未建立")
        if directory is None:
            raise StoreRejected("寫入或審核須明示 --store")
        if options.command == "retrieve" and options.access_mode != "local":
            raise StoreRejected("公司檢索缺可信 KM 可讀判定；local 僅限私有資料操作者")
        store = CompanyStore(directory)
        if options.command == "propose":
            if options.input is None:
                raise StoreRejected("提案缺 --input")
            proposal = _private_json(options.input, max_bytes=8 * 1024 * 1024)
            result = store.propose(proposal)
        elif options.command == "revise-proposal":
            if options.input is None:
                raise StoreRejected("改稿缺 --input")
            request = _private_json(options.input, max_bytes=32 * 1024)
            required = {"id", "scope", "expected_revision", "title", "body", "editor", "edit_id"}
            if not required <= request.keys() or request.keys() - required - {"expected_supersedes_revision"}:
                raise StoreRejected("改稿欄位不符")
            result = store.revise_proposal(**request)
        elif options.command in {"request-supplement", "respond-supplement", "set-conflict", "resolve-conflict", "classification-feedback"}:
            if options.input is None:
                raise StoreRejected("審核操作缺 --input")
            request = _private_json(options.input, max_bytes=64 * 1024)
            common = {"id", "scope", "expected_revision", "actor", "operation_id"}
            fields, method = {
                "request-supplement": ({"reason"}, store.request_supplement),
                "respond-supplement": ({"body", "source_refs", "note"}, store.respond_supplement),
                "set-conflict": ({"sides"}, store.set_proposal_conflict),
                "resolve-conflict": ({"choice", "reason"}, store.resolve_proposal_conflict),
                "classification-feedback": ({"feedback"}, store.feedback_classification),
            }[options.command]
            if set(request) != common | fields:
                raise StoreRejected("審核操作欄位不符")
            result = method(**request)
        elif options.command == "review":
            extra = _private_json(options.input, max_bytes=32 * 1024) if options.input else {}
            if extra.keys() - {"classification_feedback"}:
                raise StoreRejected("核准附加欄位不符")
            result = store.review(id=options.id, scope=options.scope, expected_revision=options.revision,
                                  reviewer=options.reviewer, decision=options.decision, review_note=options.note, **extra)
        elif options.command == "archive":
            result = store.archive(id=options.id, expected_revision=options.revision, actor=options.actor)
        elif options.command == "get":
            result = store.get(id=options.id, scope=options.scope,
                               include_archived=options.include_archived,
                               reviewed_revision=options.revision)
        elif options.command == "retrieve":
            from tokenizers import Tokenizer
            from knowledge_retrieval import retrieve_readable
            tokenizer_path = options.tokenizer or (Path(__file__).resolve().parents[3] /
                ".tools/company-rag-research-20261208/probe/models/bge-small-zh/tokenizer.json")
            result = retrieve_readable(store, query=options.query, scope=options.scope,
                readable_knowledge=lambda _id: True, readable_aspect=lambda _id, _aspect: True,
                tokenizer=Tokenizer.from_file(str(tokenizer_path)), max_items=options.max_results,
                max_budget=options.max_bytes, budget_unit="utf8_bytes")
            result.update(access_mode="LOCAL_OPERATOR_ONLY", authority_attested=False, downstream_eligible=False)
        elif options.command == "search":
            result = store.search(query=options.query, scope=options.scope)
        elif options.command == "answer":
            result = store.answer(query=options.query, scope=options.scope)
        elif options.command == "jira-graph":
            result = store.jira_graph(issue=options.issue, scope=options.scope)
        elif options.command == "map-jira-sources":
            if options.input is None:
                raise StoreRejected("正式來源映射缺 --input")
            evidence = _private_json(options.input, max_bytes=8 * 1024 * 1024)
            if (not isinstance(evidence, dict) or not isinstance(evidence.get("anchors"), list)
                    or evidence.keys() - {"anchors", "envelopes", "representations"}
                    or not isinstance(evidence.get("envelopes"), list)
                    or "representations" in evidence and not isinstance(evidence["representations"], dict)):
                raise StoreRejected("正式來源須包含 anchors 與 envelopes 陣列")
            result = store.map_jira_sources(id=options.id, scope=options.scope,
                                            reviewed_revision=options.revision,
                                            anchors=evidence["anchors"], envelopes=evidence["envelopes"],
                                            representations=evidence.get("representations"))
        else:
            result = store.legacy_sources(id=options.id, scope=options.scope,
                                          reviewed_revision=options.revision)
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0
    except (StoreRejected, QueueRejected, PackageRejected, OSError, ValueError, TypeError, KeyError, IndexError) as error:
        print(f"KNOWLEDGE_REJECTED: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
