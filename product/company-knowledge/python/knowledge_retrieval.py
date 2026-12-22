"""同 Store 的可重建 BM25 投影；可讀與可信匹配先於內容回傳。"""

from __future__ import annotations

import copy
import os
import re
import time
from collections import OrderedDict
from uuid import uuid4

from company_store import CompanyStore, StoreRejected
from context_budget import ContextSnippet, pack_readable_context
from tokenizer_chunks import chunk_text
from knowledge_read import read_conflicts, conflicts_current


class RetrievalRejected(ValueError):
    """可讀、匹配、版本或預算無法確認。"""


def _allowed(callback, *args) -> bool:
    try:
        result = callback(*args)
    except Exception:
        raise RetrievalRejected("可讀判定無法完成") from None
    if type(result) is not bool:
        raise RetrievalRejected("可讀判定須為明確布林值")
    return result


def retrieve_readable(store: CompanyStore, *, query: str, scope: str,
                      readable_knowledge, readable_aspect, tokenizer,
                      max_items: int = 5, max_budget: int = 16000, budget_unit: str = "utf8_bytes",
                      count_tokens=None, match_decider=None, narrow_ids: set[str] | None = None,
                      readable_conflict=None, conflict_owner=None) -> dict:
    """預設只把精確來源或逐字匹配當可用結果；語意排名待獨立判定。"""
    if (not isinstance(query, str) or not query.strip() or len(query.encode("utf-8")) > 512
            or not callable(readable_knowledge) or not callable(readable_aspect)
            or match_decider is not None and not callable(match_decider)
            or readable_conflict is not None and not callable(readable_conflict)
            or conflict_owner is not None and not callable(conflict_owner)
            or narrow_ids is not None and (not isinstance(narrow_ids, set)
                or any(not isinstance(value, str) for value in narrow_ids))):
        raise RetrievalRejected("檢索請求或可讀接點無效")
    started = time.perf_counter()
    query = query.strip()
    pack_readable_context([], can_read=lambda _item: True, count_tokens=count_tokens,
                          max_items=max_items, max_tokens=max_budget, budget_unit=budget_unit)
    def current(group):
        row_id = group["id"]
        if not _allowed(readable_knowledge, row_id):
            return False
        if any(piece["aspect_id"] is not None and not _allowed(readable_aspect, row_id, piece["aspect_id"])
               for piece in group["sections"]):
            return False
        try:
            row = store.get(id=row_id, scope=scope, reviewed_revision=group["revision"])
        except StoreRejected:
            return False
        valid = row["current_state"] == "APPROVED" and row["current_revision"] == group["revision"]
        if valid and "conflict_versions" in group:
            try:
                valid = conflicts_current(store, scope=scope, supersedes=row_id,
                    identities=group["conflict_versions"], conflicts=group["conflicts"],
                    readable_conflict=readable_conflict)
            except StoreRejected:
                raise RetrievalRejected("衝突版本或可讀判定無法核對") from None
        return valid
    # 原生元件不啟用遙測或內容追蹤；索引僅限當次已授權內容。
    os.environ["HAYSTACK_TELEMETRY_ENABLED"] = "false"
    os.environ["HAYSTACK_CONTENT_TRACING_ENABLED"] = "false"
    from haystack import Document
    from haystack.document_stores.in_memory import InMemoryDocumentStore
    from haystack.components.retrievers.in_memory import InMemoryBM25Retriever

    documents, snapshots, literal_sections = [], {}, set()
    for identity in store.approved_revisions(scope=scope):
        row_id, revision = identity["id"], identity["revision"]
        if (narrow_ids is not None and row_id not in narrow_ids) or not _allowed(readable_knowledge, row_id):
            continue
        try:
            row = store.get(id=row_id, scope=scope, reviewed_revision=revision)
        except StoreRejected:
            continue
        if row["current_state"] != "APPROVED" or row["current_revision"] != revision:
            continue
        snapshots[row_id] = row
        sections = [(None, row), *((aspect["id"], aspect) for aspect in row.get("aspects", []))]
        for aspect_id, section in sections:
            if aspect_id is not None and not _allowed(readable_aspect, row_id, aspect_id):
                continue
            if not current({"id": row_id, "revision": revision, "sections": [{"aspect_id": aspect_id}]}):
                continue
            refs = section["source_refs"]
            if not refs or not section.get("body", "").strip():
                continue
            if query.casefold() in (section["title"] + "\n" + section["body"]).casefold():
                literal_sections.add((row_id, aspect_id))
            for chunk in chunk_text(section["body"], tokenizer):
                metadata = {"id": row_id, "revision": revision, "aspect_id": aspect_id,
                            "title": section["title"], "content": chunk.content,
                            "start": chunk.start, "end": chunk.end,
                            "embedding_token_count": chunk.token_count, "source_refs": copy.deepcopy(refs)}
                documents.append(Document(content=section["title"] + "\n" + chunk.content + "\n" +
                    "\n".join(ref["ref"] for ref in refs), meta=metadata))

    # 切塊期間可能撤權或封存；不得把失效原文交給排名元件。
    documents = [document for document in documents if current({"id": document.meta["id"],
        "revision": document.meta["revision"], "sections": [document.meta]})]
    ranked = []
    if documents:
        projection = InMemoryDocumentStore(shared=False)
        try:
            projection.write_documents(documents)
            ranked = InMemoryBM25Retriever(projection, top_k=len(documents)).run(query=query)["documents"]
        finally:
            projection.delete_all_documents()
    source_key = query.upper() if re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*-\d+", query) else None
    groups = OrderedDict()
    for document in ranked:
        piece = document.meta
        row_id = piece["id"]
        group = groups.setdefault(row_id, {"id": row_id, "revision": piece["revision"],
                                           "title": snapshots[row_id]["title"], "sections": [], "match_basis": []})
        group["sections"].append(copy.deepcopy(piece))
        if source_key:
            if any(ref["ref"].partition("#")[0].upper() == source_key for ref in piece["source_refs"]):
                group["match_basis"] = ["SOURCE_KEY"]
        elif (piece["id"], piece["aspect_id"]) in literal_sections:
            group["match_basis"] = ["LITERAL_MATCH"]
    # 同一知識依目前可讀文件補齊面向，不能讓各題的非零排名片段冒充不同版本。
    # 文件均已在進索引前過可讀判定；不合併別次請求的片段或授權範圍。
    for row_id, group in groups.items():
        group["sections"] = [copy.deepcopy(document.meta) for document in documents if document.meta["id"] == row_id]
    # 匹配可能呼叫外部模型，排名完成後必須再核同一可讀版本。
    groups = OrderedDict((row_id, group) for row_id, group in groups.items() if current(group))
    if match_decider is not None and groups:
        try:
            decisions = match_decider(query, copy.deepcopy(list(groups.values())))
        except Exception:
            raise RetrievalRejected("可信匹配判定無法完成") from None
        if (not isinstance(decisions, set) or any(not isinstance(value, str) for value in decisions)
                or decisions - groups.keys()):
            raise RetrievalRejected("可信匹配判定超出可讀候選")
        if source_key and any("SOURCE_KEY" not in groups[row_id]["match_basis"] for row_id in decisions):
            raise RetrievalRejected("匹配判定偏離明示來源編號")
        for row_id, group in groups.items():
            group["match_basis"] = ["EXPLICIT_MATCH_DECISION"] if row_id in decisions else []

    eligible = [group for group in groups.values() if group["match_basis"] and current(group)]
    snippets, positions, conflict_positions = [], {}, {}
    for group in eligible:
        group["conflicts"] = []
        if readable_conflict is not None:
            try:
                identities, conflicts = read_conflicts(store, scope=scope, supersedes=group["id"],
                    readable_conflict=readable_conflict, conflict_owner=conflict_owner)
            except StoreRejected:
                raise RetrievalRejected("衝突版本或可讀判定無法核對") from None
            group.update(conflict_versions=identities, conflicts=conflicts)
        # 同一知識版本先合併，避免把分塊偽裝成不同知識 ID。
        pieces = sorted(group["sections"], key=lambda piece: (piece["aspect_id"] or "", piece["start"]))
        content, located = group["title"] + "\n", []
        for index, piece in enumerate(pieces):
            if index:
                content += "\n\n"
            content += f"面向 {piece['aspect_id'] or '主文'}／字元 {piece['start']}:{piece['end']}\n"
            start = len(content)
            content += piece["content"]
            located.append((piece, start, len(content)))
        positions[group["id"]] = located
        conflict_positions[group["id"]] = []
        for conflict in group["conflicts"]:
            located_sides = {}
            public_id = f"{conflict['proposal_id']} v{conflict['revision']}" if "B" in conflict["sides"] else "可讀側"
            content += f"\n\n待裁決佐證（未核准） {public_id}\n"
            content += f"狀態 {conflict['status']}／主責 {conflict['responsible_owner'] or '未提供可信指派'}\n"
            for side, evidence in conflict["sides"].items():
                content += f"{side} · {evidence['title']}／適用條件：{evidence['conditions']}\n"
                start = len(content)
                content += evidence["body"]
                located_sides[side] = (start, len(content))
                content += "\n來源：" + "、".join(ref["ref"] for ref in evidence["source_refs"]) + "\n"
            conflict_positions[group["id"]].append(located_sides)
        refs = tuple(dict.fromkeys([ref["ref"] for piece in pieces for ref in piece["source_refs"]]
                     + [ref["ref"] for conflict in group["conflicts"] for side in conflict["sides"].values()
                        for ref in side["source_refs"]]))
        snippets.append(ContextSnippet(group["id"], group["revision"], content, refs))
    by_id = {group["id"]: group for group in eligible}
    pack = pack_readable_context(snippets, can_read=lambda snippet: current(by_id[snippet.knowledge_id]),
        count_tokens=count_tokens, max_items=max_items, max_tokens=max_budget, budget_unit=budget_unit)
    selected = [by_id[row_id] for row_id, _revision in pack.included]
    if any(not current(group) for group in selected):
        raise RetrievalRejected("組包後可讀範圍或核准版本已變更")
    used = pack.byte_count if budget_unit == "utf8_bytes" else pack.token_count
    exported = []
    spans = {row_id: (start, end) for row_id, _revision, start, end in pack.content_spans}
    for group in selected:
        sections = []
        base, end = spans[group["id"]]
        for piece, relative_start, relative_end in positions[group["id"]]:
            start, stop = base + relative_start, base + relative_end
            if stop > end or pack.content[start:stop] != piece["content"]:
                raise RetrievalRejected("組包原文定位不一致")
            sections.append({key: copy.deepcopy(value) for key, value in piece.items() if key != "content"})
            sections[-1].update(context_start=start, context_end=stop)
        conflicts = copy.deepcopy(group["conflicts"])
        for conflict, locations in zip(conflicts, conflict_positions[group["id"]]):
            if set(conflict["sides"]) != {"A", "B"}:
                for key in ("proposal_id", "revision", "recorded_by"):
                    conflict.pop(key, None)
            for side, evidence in conflict["sides"].items():
                start, stop = locations[side]
                if pack.content[base + start:base + stop] != evidence.pop("body"):
                    raise RetrievalRejected("衝突正文定位不一致")
                evidence.update(context_start=base + start, context_end=base + stop)
        exported.append({**{key: value for key, value in group.items()
                            if key not in ("sections", "conflict_versions", "conflicts")}, "sections": sections,
                         "conflicts": conflicts, "conflict_visibility":
                         "HOST_FILTERED" if readable_conflict is not None else "NOT_PROVIDED"})
    response = {"query_id": str(uuid4()), "reply_id": str(uuid4()), "query": query,
            "status": "CITED_RESULTS" if selected else "NO_TRUSTED_ANSWER",
            "reason": "MATCHED" if selected else "BUDGET_EXCEEDED" if eligible else
                      "MATCH_DECIDER_REQUIRED" if groups else "NO_READABLE_KNOWLEDGE",
            "results": exported, "context": pack.content,
            "candidates": [{"id": group["id"], "revision": group["revision"], "state": "CANDIDATES_ONLY"}
                           for group in groups.values() if current(group)],
            "omitted": [{"id": row_id, "revision": revision} for row_id, revision in pack.omitted
                        if current(by_id[row_id])],
            "budget": {"scope": "context_text", "unit": budget_unit, "used": used, "limit": max_budget, "max_items": max_items,
                       "answer_model_tokens": pack.token_count},
            "retrieval_config": "haystack-bm25-3.5.0-bge-chunks-v1", "trace_persisted": False,
            "timing_ms": round((time.perf_counter() - started) * 1000, 3)}
    if any(not current(group) for group in selected):
        raise RetrievalRejected("回傳前可讀範圍或核准版本已變更")
    return response
