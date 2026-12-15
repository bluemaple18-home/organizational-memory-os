"""公司知識批次角色預覽；僅投影已核准的本機知識與連線。"""

from __future__ import annotations

import hashlib
import json
import os
import re
import stat
from pathlib import Path
from typing import Any


class BatchRejected(ValueError):
    """批次版本、權限或投影資料無法安全接受。"""


_PRIORITY = {
    "engineering": ("deployment-qa", "template-qa", "qa-and-backfill", "case-details", "billing-restore"),
    "operations": ("template-qa", "qa-and-backfill"),
    "finance": ("settlement", "field-rules"),
    "payout-decision": ("settlement",),
}
_FOCUS = {
    "product": {
        "case-details": "先釐清競價與報表的差異是否影響本次對帳，再確認適用的是哪個版位。",
        "qa-and-backfill": "先確認受影響站台及缺少的選項，並追蹤回補與正式驗證的進度。",
        "billing-restore": "先核對恢復計費的時段，確認這次對帳要涵蓋哪些日期。",
        "field-rules": "先確認使用者適用的供應商身分，再說明欄位和驗算方式。",
    },
    "engineering": {
        "case-details": "逐一對照版位底價、競價 CPM 及報表計算，確認目前設定與案例的適用條件。",
        "qa-and-backfill": "分別重現選單缺項、重開後選值消失與匯入缺值，依票載測試核對各入口。",
        "billing-restore": "對照計費設定變更、資料同步及首筆重新入帳的時段。",
        "deployment-qa": "先核對前後端是否同次部署，再對照票載測試已覆蓋的分頁及供應商身分。",
        "template-qa": "先檢查寄信樣板路徑和收件設定，並核對測試機的寄信驗收。",
    },
    "operations": {
        "qa-and-backfill": "先核對清單回補與部署狀態，再查是否有競價恢復的證據。",
        "template-qa": "先分別確認申請有沒有建立、通知有沒有送達，再查部署及漏寄紀錄。",
    },
    "finance": {
        "settlement": "先用月結產物核對各期金額，確認哪些期間已有佐證、哪些仍待驗。",
        "field-rules": "先按供應商身分核對未稅金額和營業稅，再檢查代扣情境的尾數。",
    },
    "payout-decision": {
        "settlement": "先核對可能需重算的期間和現有月結證據，再判斷是否需要補發。",
    },
}
_SECTIONS = ("目前理解", "關鍵細節", "關聯概念", "關聯工具", "開放問題", "來源", "時間線")
_JIRA = "https://multiforcedatateam.atlassian.net/browse"


def _json(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def _private_json(directory: Path, name: str, max_bytes: int = 1024 * 1024) -> Any:
    path = directory / name
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if not (stat.S_ISREG(info.st_mode) and info.st_uid == os.geteuid()
            and info.st_mode & 0o077 == 0 and info.st_size <= max_bytes):
        raise BatchRejected(f"{name} 須為私有檔案，且不能超過 {max_bytes // (1024 * 1024)} MiB")
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, ValueError) as error:
        raise BatchRejected(f"{name} 無法解析") from error


def _allowed(audiences: dict[str, Any], preview_id: str, role: str, aspect: str | None = None) -> bool:
    policy = audiences.get(preview_id, {})
    readers = policy.get("readers", []) if aspect is None else policy.get("aspects", {}).get(aspect, [])
    if not isinstance(readers, list):
        raise BatchRejected("角色可見範圍格式不符")
    return bool(set(readers) & {"company", role})


def _revision_record(row: dict[str, Any]) -> dict[str, Any]:
    history = row["history"]
    created = next((event for event in history if event["action"] == "PROPOSED"), None)
    approved = next((event for event in history if event["action"] == "APPROVED"), None)
    edits = [event for event in history if event["action"].startswith("ASPECT_UPDATED_")]
    modified = edits[-1] if edits else None
    meta = {"knowledge_id": row["id"], "revision": row["revision"], "status": row["state"],
            "created_by": created["actor"] if created else None,
            "created_by_kind": created.get("actor_kind") if created else None,
            "created_as": created.get("role") if created else None,
            "created_at": created["at"] if created else None,
            "updated_by": modified["actor"] if modified else None,
            "updated_at": modified["at"] if modified else None}
    timeline = []
    if created:
        timeline.append(f"{created['at']} · {created['actor']} 建立")
    if approved:
        timeline.append(f"{approved['at']} · {approved['actor']} 初次核准")
    timeline.extend(f"{event['at']} · {event['actor']} 核准修改" for event in edits)
    return {"meta": meta, "timeline": timeline}


def _source_link(ref: str) -> dict[str, str]:
    key, _, path = ref.partition("#/")
    comment = re.fullmatch(r"comments/(\d+)", path)
    section = re.fullmatch(r"fields/description/sections/(\d+)", path)
    label = f"{key} 留言 {comment[1]}" if comment else f"{key} 描述段落 {section[1]}" if section else key
    suffix = f"?focusedCommentId={comment[1]}" if comment else ""
    return {"ref": ref, "label": label, "url": f"{_JIRA}/{key}{suffix}"}


def _project_note(row: dict[str, Any], role: str) -> dict[str, Any]:
    def safe_refs(value: Any) -> list[dict[str, str]]:
        if (not isinstance(value, list) or any(
                not isinstance(ref, dict) or set(ref) != {"ref", "digest"}
                or not isinstance(ref["ref"], str) or not isinstance(ref["digest"], str)
                for ref in value)):
            raise BatchRejected("來源引用欄位不符")
        return [{"ref": ref["ref"], "digest": ref["digest"]} for ref in value]

    priorities = _PRIORITY.get(role, ())
    aspects = []
    for item in row["aspects"]:
        if (not isinstance(item, dict) or set(item) != {"id", "title", "body", "source_refs"}
                or any(not isinstance(item[key], str) for key in ("id", "title", "body"))):
            raise BatchRejected("面向欄位不符")
        aspects.append({"id": item["id"], "title": item["title"],
                        "body": item["body"], "source_refs": safe_refs(item["source_refs"])})
    aspects = sorted(aspects, key=lambda item: priorities.index(item["id"])
                     if item["id"] in priorities else len(priorities))
    focus = next((text for item in aspects if (text := _FOCUS.get(role, {}).get(item["id"]))), None)
    return {"id": row["id"], "title": row["title"], "body": row["body"],
            "source_refs": safe_refs(row["source_refs"]),
            **_revision_record(row), "aspects": aspects, "focus": focus}


def _concept_note(note: dict[str, Any], related: list[dict[str, str]]) -> dict[str, Any]:
    aspects = note["aspects"]
    refs = note["source_refs"] + [ref for item in aspects for ref in item["source_refs"]]
    sources = list(dict.fromkeys(ref["ref"] for ref in refs))
    return {
        "title": note["title"], "meta": note["meta"], "label": "本機角色預覽・未發布",
        "summary": "\n\n".join(part for part in (note["focus"], note["body"]) if part is not None),
        "detail": "\n\n".join(f"### {item['title']}\n\n{item['body']}" for item in aspects)
        if aspects else "共通說明已列於目前理解。",
        "related": related, "related_empty": "此視角目前未提供關聯知識。", "tools": [],
        "questions": [] if aspects else ["目前未提供待釐清項目。"],
        "sources": [_source_link(ref) for ref in sources], "sources_empty": "此視角目前未提供 Jira 佐證。",
        "timeline": note["timeline"],
    }


def _bullets(items: list[str], empty: str) -> str:
    return "\n".join(f"- {item}" for item in items) if items else empty


def _markdown(note: dict[str, Any]) -> str:
    """保留 Ruby 概念頁欄位；JSON 字串是有效的 YAML scalar。"""
    meta = {key: None for key in ("revision", "status", "created_by", "created_by_kind", "created_as",
                                   "created_at", "updated_by", "updated_at")}
    meta.update(note["meta"])
    front = "---\n" + "".join(f"{key}: {_json(value)}\n" for key, value in meta.items()) + "---\n\n"
    sections = (
        note["summary"], note["detail"],
        _bullets([f"[[{item['title']}]]" for item in note["related"]], note["related_empty"]),
        _bullets(note["tools"], "—"),
        _bullets(note["questions"], "目前無已登記的待釐清問題。"),
        _bullets([f"[{item['label']}]({item['url']})" + (f" · {item['quote']}" if item.get("quote") else "")
                  for item in note["sources"]], note["sources_empty"]),
        _bullets(note["timeline"], ""),
    )
    header = f"{front}# {note['title']}\n\n> {note['label']}"
    return "\n\n".join([header] + [f"## {heading}\n\n{body}"
                                     for heading, body in zip(_SECTIONS, sections)]) + "\n"


class KnowledgePreviewNote:
    """沿用 Ruby 預覽註記的四個公開投影入口。"""

    @staticmethod
    def access(audiences: dict[str, Any], role: str) -> dict[str, Any]:
        return {"scope": "SSP",
                "readable_knowledge": lambda preview_id: _allowed(audiences, preview_id, role),
                "readable_aspect": lambda preview_id, aspect: _allowed(audiences, preview_id, role, aspect)}

    @staticmethod
    def project(row: dict[str, Any], role: str) -> dict[str, Any]:
        return _project_note(row, role)

    @staticmethod
    def concept_note(note: dict[str, Any], related: list[dict[str, str]] | None = None) -> dict[str, Any]:
        return _concept_note(note, related or [])

    @staticmethod
    def markdown(note: dict[str, Any]) -> str:
        return _markdown(_concept_note(note, []))


class KnowledgeBatchReader:
    """接收已重建的 overview 與版本對應，逐角色產生原批次視圖。"""

    @staticmethod
    def mapping(directory: str | Path, source_sha256: str, receipt: dict[str, Any]) -> dict[str, Any] | None:
        mapping = _private_json(Path(directory), "reader-mapping.json")
        if mapping is None:
            return None
        try:
            if [mapping[key] for key in ("source_sha256", "preview_sha256", "audiences_sha256")] != [
                source_sha256, receipt["preview_sha256"], receipt["audiences_sha256"]
            ]:
                raise BatchRejected("百票角色對應與已核對的資料版本不符")
        except (KeyError, TypeError) as error:
            raise BatchRejected("百票角色對應與已核對的資料版本不符") from error
        return mapping

    @classmethod
    def load(cls, directory: str | Path, receipt: dict[str, Any], *, store: Any,
             audiences: dict[str, Any]) -> KnowledgeBatchReader | None:
        directory = Path(directory)
        if not (directory / "reader-mapping.json").exists():
            return None
        source = directory / "source.jsonl"
        try:
            info = source.lstat()
        except OSError as error:
            raise BatchRejected("百票來源須為私有檔案") from error
        if not (stat.S_ISREG(info.st_mode) and info.st_uid == os.geteuid()
                and info.st_mode & 0o077 == 0 and info.st_size <= 10 * 1024 * 1024):
            raise BatchRejected("百票來源須為私有檔案")
        sha = hashlib.sha256(source.read_bytes()).hexdigest()
        report = _private_json(directory, "graph.json")
        try:
            if [report["receipt"]["source_sha256"], report["receipt"]["published"]] != [sha, False]:
                raise BatchRejected("百票收據與來源不符")
            mapping = cls.mapping(directory, sha, receipt)
            with source.open(encoding="utf-8") as handle:
                rows = [json.loads(line) for line in handle]
            from jira_knowledge_overview import build, read_reviewed
            overview = build(report, rows, reviewed=read_reviewed(directory))
            return cls(overview, mapping, store=store, audiences=audiences)
        except (KeyError, TypeError, ValueError, UnicodeError, OSError) as error:
            if isinstance(error, BatchRejected):
                raise
            raise BatchRejected("百票來源、收據或複核格式不符") from error

    def __init__(self, overview: dict[str, Any], mapping: dict[str, Any], *, store: Any,
                 audiences: dict[str, Any]) -> None:
        try:
            self.overview = overview
            self.matches = mapping["nodes"]
            self.audiences = audiences
            self.store = store
            nodes = {node["id"]: node for group in overview["groups"] for node in group["nodes"]}
            preview_ids = [entry["preview_id"] for entry in self.matches.values()]
            if len(set(preview_ids)) != len(preview_ids):
                raise BatchRejected("百票知識對應重複")
            for node_id, entry in self.matches.items():
                if (sorted(nodes[node_id]["source_tickets"]) != sorted(entry["tickets"])
                        or entry["preview_id"] not in audiences):
                    raise BatchRejected("百票知識與已核對的來源不符")
            self.edge_access = {tuple(sorted((item["from"], item["to"]))): item
                                for item in mapping["edges"]}
        except (KeyError, TypeError, AttributeError) as error:
            raise BatchRejected("百票知識與已核對的來源不符") from error

    def project(self, role: str) -> dict[str, Any]:
        try:
            visible = {}
            for node_id, entry in self.matches.items():
                preview_id = entry["preview_id"]
                if not _allowed(self.audiences, preview_id, role):
                    continue
                row = self.store.get(id=preview_id, scope="SSP")
                if (row.get("id") != preview_id or row.get("state") != "APPROVED"
                        or row.get("scope") != "SSP" or not isinstance(row.get("aspects"), list)
                        or not row["aspects"]):
                    raise BatchRejected("找不到資料")
                source_refs = [*row["source_refs"],
                               *(ref for aspect in row["aspects"] for ref in aspect["source_refs"])]
                if (not source_refs or any(
                    not isinstance(ref, dict) or not isinstance(ref.get("ref"), str)
                    or not re.fullmatch(r"SSP-\d+#/.+", ref["ref"])
                    for ref in source_refs
                )):
                    raise BatchRejected("百票知識來源引用格式不符")
                tickets = sorted({ref["ref"].split("#/", 1)[0] for ref in source_refs})
                if tickets != sorted(entry["tickets"]):
                    raise BatchRejected("百票來源與已核對的知識引用不符")
                row = {**row, "id": node_id,
                       "aspects": [item for item in row["aspects"]
                                   if _allowed(self.audiences, preview_id, role, item["id"])]}
                visible[node_id] = KnowledgePreviewNote.project(row, role)
            refs = {node_id: list(dict.fromkeys(
                ref["ref"] for ref in note["source_refs"]
                + [ref for aspect in note["aspects"] for ref in aspect["source_refs"]]))
                for node_id, note in visible.items()}
            edges = []
            for edge in self.overview["edges"]:
                pair = (edge["from"], edge["to"])
                if not all(node_id in refs for node_id in pair):
                    continue
                approval = self.edge_access.get(tuple(sorted(pair)))
                if not approval or not set(approval["readers"]) & {"company", role}:
                    continue
                visible_refs = set(refs[pair[0]] + refs[pair[1]])
                proofs = []
                for proof in edge["evidence"]:
                    citations = [item["ref"] for item in proof.get("citations", [])]
                    if (proof.get("reason") and citations and set(citations) <= visible_refs
                            and hashlib.sha256(_json(proof).encode("utf-8")).hexdigest()
                            in approval["proof_sha256"]):
                        proofs.append(proof)
                if proofs:
                    edges.append({"from": pair[0], "to": pair[1], "evidence": proofs})
            groups = []
            for group in self.overview["groups"]:
                projected = []
                for node in group["nodes"]:
                    node_id = node["id"]
                    if node_id not in visible:
                        continue
                    tickets = list(dict.fromkeys(ref.split("#/", 1)[0] for ref in refs[node_id]))
                    projected.append({"id": node_id, "title": visible[node_id]["title"],
                                      "label": self.matches[node_id]["label"],
                                      "source_refs": refs[node_id], "source_tickets": tickets})
                if projected:
                    groups.append({"title": group["title"], "color": group["color"], "nodes": projected})
            notes = {}
            for node_id, note in visible.items():
                related = []
                for edge in edges:
                    pair = (edge["from"], edge["to"])
                    if node_id in pair:
                        neighbor = pair[1] if pair[0] == node_id else pair[0]
                        related.append({"id": neighbor, "title": visible[neighbor]["title"]})
                concept = KnowledgePreviewNote.concept_note(note, related)
                notes[node_id] = {**concept, "aspects": note["aspects"], "markdown": _markdown(concept)}
            source_count = len({ticket for group in groups for node in group["nodes"]
                                for ticket in node["source_tickets"]})
            connected = len({node_id for edge in edges for node_id in (edge["from"], edge["to"])})
            return {"reader_view": True, "concept_notes": notes,
                    "knowledge": [{"id": note["id"], "title": note["title"], "evidence": [], "questions": []}
                                  for note in visible.values()],
                    "tickets": [], "receipt": {"published": False},
                    "overview": {"groups": groups, "edges": edges, "source_count": source_count,
                                 "knowledge_count": len(notes), "connected": connected, "source_only": []}}
        except (KeyError, TypeError, AttributeError, ValueError) as error:
            if isinstance(error, BatchRejected):
                raise
            raise BatchRejected("百票預覽資料格式或權限不符") from error
