"""由已保存的 Jira 批次資料建立待審知識總覽。"""

from __future__ import annotations

import json
import os
import hashlib
import html
import re
import stat
from itertools import combinations, product
from pathlib import Path
from typing import Any

from jira_first_batch import _excerpt


# 分組只決定版面位置；連線仍須由票間關係或複核引用建立。
GROUPS = (
    ("廣告競價與第三方", "#288868", {
        277: "Teads 選項排查", 281: "Teads 選項排查", 311: "新站 channel 回填", 312: "Teads 選單改讀 DB",
        318: "Teads 對照整併", 319: "Teads 對照整併", 320: "Teads 後備競價", 306: "UCfunnel 營收歸零",
        321: "開關保留設定", 322: "Excel 匯入格式", 162: "Prebid 出價", 279: "回報成交價底價",
        275: "墊檔底價", 267: "第三方設定監測", 242: "Criteo CGrid", 232: "Criteo 設定回退", 199: "Criteo 版位補值",
    }),
    ("版位與流量", "#6c57a8", {
        282: "RTB 前端", 273: "DOOH 批次上傳", 268: "批量改底價", 269: "定期更新群組", 251: "直播流量開量",
        165: "廣告形式分類", 237: "版位底價清單", 225: "PlayArt 停用排程", 226: "PlayArt 來源盤點",
    }),
    ("帳務與供應商", "#ad562d", {
        344: "網站通知信", 343: "請款報表稅額", 280: "退回通知收件", 278: "扣款介入", 257: "逾期請款權限", 168: "請款明細 PDF",
    }),
    ("報表與資料", "#2b70a8", {
        244: "跨分頁資料", 223: "Databricks 維度表", 210: "報表 API", 233: "查詢分塊遺失", 169: "排程資料遷移", 209: "固定新報表",
    }),
    ("監控與維運", "#a76b14", {
        247: "MD 告警入聊天室", 218: "群組成效監測", 215: "毛利率監測", 217: "流量異動監測", 249: "監測通知流程",
        264: "毛利率誤報", 262: "CPM 排除墊檔", 259: "Sentry 監控", 256: "超預算公式", 227: "主機排程關閉", 158: "E2E 測試",
    }),
    ("Jira 與 AI 工作流程", "#b34d70", {
        345: "產品自取來源", 332: "精簡輸出", 331: "單票版本差異", 313: "文件轉接契約", 314: "Jira 轉接契約",
        302: "缺口補登", 305: "主管進度視圖", 304: "Hermes 轉接", 303: "編排流程", 301: "Hook 擷取", 300: "工作紀錄 Skill",
        299: "任務卡紀錄格式", 298: "工作與記憶邊界", 288: "個人範圍與隱私", 289: "記憶候選契約",
    }),
)


def _private_json(directory: str | Path, name: str, max_bytes: int = 1024 * 1024) -> Any | None:
    path = Path(directory) / name
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if not (stat.S_ISREG(info.st_mode) and info.st_uid == os.geteuid()
            and info.st_mode & 0o077 == 0 and info.st_size <= max_bytes):
        raise ValueError(f"{name} 須為私有檔案，且不能超過 {max_bytes // (1024 * 1024)} MiB")
    return json.loads(path.read_text(encoding="utf-8"))


def read_reviewed(directory: str | Path) -> Any | None:
    """只讀取擁有者可存取且大小受限的複核檔。"""
    return _private_json(directory, "reviewed-relations.json")


def source_review(directory: str | Path, source_sha256: str, source_only: list[str],
                  source_rows: list[dict[str, Any]]) -> dict[str, dict[str, Any]] | None:
    """核對來源複核清單與同批快照，回傳不含原文的摘要。"""
    review = _private_json(directory, "source-review.json")
    if review is None:
        return None
    tickets = review["tickets"]
    if (review["published"] is not False or review["source_sha256"] != source_sha256
            or sorted(tickets) != sorted(source_only)):
        raise ValueError("來源複核清單與本批快照不符")
    sources = {row["key"]: row for row in source_rows}
    result = {}
    for key, row in tickets.items():
        source = sources[key]
        description = str(source["description"] or "")
        description_text = html.unescape(re.sub(r"<[^>]+>", " ", description)).replace("\u00a0", " ").strip()
        status = "none" if not description.strip() else "text" if description_text else "embedded"
        comments = [comment for comment in source["comments"]
                    if comment.get("jsdPublic") is True and comment.get("visibility") is None
                    and _excerpt(comment["body"])]
        valid_refs = [f"{key}#/fields/summary"]
        if status == "text":
            valid_refs.append(f"{key}#/fields/description")
        valid_refs.extend(f"{key}#/comments/{comment['id']}" for comment in comments)
        if (row["category"] not in ("extractable", "follow_link", "missing")
                or any(not row[field].strip() for field in ("summary", "next"))
                or not row["refs"] or any(ref not in valid_refs for ref in row["refs"])):
            raise ValueError(f"來源複核依據無法核對 {key}")
        result[key] = {field: row[field] for field in ("category", "summary", "next", "refs")}
        result[key].update(description_status=status, comments_checked=len(comments), access_pending=True)
    return result


def source_version(row: dict[str, Any]) -> str:
    """計算與 Ruby JSON.generate 相同緊湊格式的來源雜湊。"""
    raw = json.dumps(row, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()


def _checked_citation(sources: dict[str, dict[str, Any]], citation: dict[str, Any]) -> dict[str, Any]:
    ref, quote = citation["ref"], citation["quote"]
    key, _, path = ref.partition("#/")
    issue = sources[key]
    text = None
    if path == "fields/description":
        text = issue.get("description")
    else:
        match = re.fullmatch(r"comments/(\d+)", path)
        if match:
            comment = next((row for row in issue["comments"] if row["id"] == match[1]), None)
            if comment and comment.get("jsdPublic") is True and comment.get("visibility") is None:
                text = comment["body"]
    if not (isinstance(text, str) and isinstance(quote, str) and quote.strip() and quote in text):
        raise ValueError(f"複核連線找不到可引用的 Jira 原文 {ref}")
    proof = {"ref": ref, "quote": quote}
    if "source_version" in citation:
        version = source_version(issue)
        if citation["source_version"] != version:
            raise ValueError(f"Jira 引文快照版本不符 {ref}")
        proof["source_version"] = version
    return proof


def _reviewed_pairs(report: dict[str, Any], source_rows: list[dict[str, Any]],
                    by_ticket: dict[str, list[str]], aliases: dict[str, str],
                    reviewed: dict[str, Any]) -> list[tuple[str, str, dict[str, Any]]]:
    if reviewed["source_sha256"] != report["receipt"]["source_sha256"]:
        raise ValueError("複核連線與這批 Jira 來源版本不一致")
    sources = {row["key"]: row for row in source_rows}
    seen = set()
    result = []
    for relation in reviewed["relations"]:
        left, right, reason = relation["from"], relation["to"], relation["reason"]
        ids = []
        for key in (left, right):
            drafts = list(dict.fromkeys(aliases.get(node, node) for node in by_ticket.get(key, [])))
            if len(drafts) != 1:
                raise ValueError(f"複核連線找不到唯一的知識節點 {key}")
            ids.append(drafts[0])
        pair = tuple(sorted(ids))
        if (ids[0] == ids[1] or pair in seen or not isinstance(reason, str) or not reason.strip()):
            raise ValueError(f"複核連線重複或缺關聯理由 {left}／{right}")
        seen.add(pair)
        citations = [_checked_citation(sources, citation) for citation in relation["citations"]]
        cited_tickets = {citation["ref"].split("#/", 1)[0] for citation in citations}
        if not {left, right} <= cited_tickets:
            raise ValueError(f"複核連線缺少兩端 Jira 佐證 {left}／{right}")
        result.append((ids[0], ids[1], {"kind": "跨票原文核對", "reason": reason, "citations": citations}))
    return result


def build(report: dict[str, Any], source_rows: list[dict[str, Any]], *,
          reviewed: dict[str, Any] | None = None) -> dict[str, Any]:
    """投影節點與有來源的邊；複核清單提供時只保留已複核邊。"""
    drafts = report["knowledge"]
    by_ticket: dict[str, list[str]] = {}
    source_keys = {}
    for draft in drafts:
        node_id = draft["id"]
        keys = list(dict.fromkeys(item["ref"].split("#/", 1)[0] for item in draft["evidence"]))
        for key in keys:
            by_ticket.setdefault(key, []).append(node_id)
        source_keys[node_id] = keys

    merger = next((comment for row in source_rows if row["key"] == "SSP-319"
                   for comment in row["comments"] if comment["id"] == "36644"
                   and comment.get("jsdPublic") is True and comment.get("visibility") is None
                   and "後續進度請追 SSP-318，這張票視為重複票關閉。" in comment["body"]), None)
    aliases = {}
    if merger and len(by_ticket.get("SSP-319", [])) == len(by_ticket.get("SSP-318", [])) == 1:
        old, new = by_ticket["SSP-319"][0], by_ticket["SSP-318"][0]
        if old != new:
            aliases[old] = new

    nodes = {}
    for draft in drafts:
        node_id = draft["id"]
        if node_id in aliases:
            continue
        merged = [old for old, new in aliases.items() if new == node_id]
        refs = list(dict.fromkeys(source_keys[node_id] + [key for old in merged for key in source_keys[old]]))
        node = {"id": node_id, "label": draft["title"], "title": draft["title"], "source_tickets": refs}
        if merged:
            node["merge"] = {"from": "SSP-319", "to": "SSP-318", "ref": "SSP-319#/comments/36644",
                             "question_id": merged[0]}
        nodes[node_id] = node
    unplaced = nodes.copy()
    groups = []
    for title, color, labels in GROUPS:
        group_nodes = []
        for number, label in labels.items():
            key = f"SSP-{number}"
            for node_id in by_ticket.get(key, []):
                if source_keys[node_id] and source_keys[node_id][0] == key:
                    node = unplaced.pop(node_id, None)
                    if node:
                        group_nodes.append({**node, "label": label})
        if group_nodes:
            groups.append({"title": title, "color": color, "nodes": group_nodes})
    if unplaced:
        groups.append({"title": "其他主題", "color": "#516d62", "nodes": list(unplaced.values())})

    pairs: dict[tuple[str, str], list[dict[str, Any]]] = {}

    def add_relation(left: str, right: str, proof: dict[str, Any]) -> None:
        left, right = aliases.get(left, left), aliases.get(right, right)
        if left != right:
            pairs.setdefault(tuple(sorted((left, right))), []).append(proof)

    for ticket, ids in by_ticket.items():
        for left, right in combinations(ids, 2):
            add_relation(left, right, {"kind": "共同佐證", "ticket": ticket})
    for link in report["connections"]:
        if link["in_sample"]:
            for left, right in product(by_ticket.get(link["from"], []), by_ticket.get(link["to"], [])):
                proof = {field: link[field] for field in ("id", "from", "to", "relation") if field in link}
                add_relation(left, right, {**proof, "kind": "Jira 票間關係"})
    if reviewed is not None:
        approved = _reviewed_pairs(report, source_rows, by_ticket, aliases, reviewed)
        accepted = {tuple(sorted((left, right))) for left, right, _ in approved}
        pairs = {pair: proofs for pair, proofs in pairs.items() if pair in accepted}
        for left, right, proof in approved:
            add_relation(left, right, proof)
    edges = []
    for (left, right), proofs in pairs.items():
        unique = []
        for proof in proofs:
            if proof not in unique:
                unique.append(proof)
        edges.append({"from": left, "to": right, "evidence": unique})
    connected = len({node for edge in edges for node in (edge["from"], edge["to"])})
    excluded = set(by_ticket) | set(report["receipt"]["excluded_test_tickets"])
    return {"groups": groups, "edges": edges, "source_count": len(by_ticket),
            "knowledge_count": len(nodes), "connected": connected,
            "source_only": [row["key"] for row in report["tickets"] if row["key"] not in excluded]}
