"""固定 Jira 來源的確定性待審草稿；不核發來源或公司權限。"""

from __future__ import annotations

import hashlib
import json
import re
from datetime import datetime
from html import escape
from itertools import combinations
from typing import Any

from jira_queue import CLOUD_ID, FIXED_KEYS, JQL, SITE


class InvalidInput(ValueError):
    """來源封包不符合固定批次範圍。"""


RULE_VERSION = "cjira-first-batch-v1"
_KEY = re.compile(r"SSP-\d+\Z")
_HEADING = re.compile(r"(?=^\s*(?:#{1,6}\s+|h[1-6]\.\s+)[^\n]+)", re.M)
_TOPICS = (r"現象|問題|背景|現況", r"根因|原因",
           r"修法|改法|解法|修復範圍|建議修正|處理方式|目標|調整內容|待辦|需求與期望產出")


def _digest(value: Any) -> str:
    raw = json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()


def _time(value: Any) -> None:
    if not isinstance(value, str) or not re.search(r"(?:Z|[+-]\d{2}:?\d{2})\Z", value):
        raise InvalidInput("來源時間缺明確時區")
    try:
        if datetime.fromisoformat(value.replace("Z", "+00:00")).tzinfo is None:
            raise InvalidInput("來源時間缺明確時區")
    except ValueError as error:
        raise InvalidInput("來源時間格式無效") from error


def _validate(packet: Any) -> list[dict[str, Any]]:
    if not isinstance(packet, dict) or not (
        packet.get("source_system") == "jira-cloud" and packet.get("project") == "SSP"
        and packet.get("cloud_id") == CLOUD_ID and packet.get("site") == SITE
        and packet.get("jql") == JQL and packet.get("has_next_page") is False
    ):
        raise InvalidInput("只接受固定 12 票的公司 Jira 來源")
    _time(packet.get("captured_at"))
    issues = packet.get("issues")
    if not isinstance(issues, list) or len(issues) != len(FIXED_KEYS):
        raise InvalidInput("來源票數不符")
    keys = []
    for issue in issues:
        if not isinstance(issue, dict) or not isinstance(issue.get("key"), str) \
                or not _KEY.fullmatch(issue["key"]):
            raise InvalidInput("票號格式不符")
        keys.append(issue["key"])
        if (not isinstance(issue.get("summary"), str) or not issue["summary"].strip()
                or not isinstance(issue.get("description"), str)
                or not isinstance(issue.get("status"), str) or not issue["status"]
                or type(issue.get("comments_complete")) is not bool
                or not isinstance(issue.get("comments"), list)
                or any(not isinstance(comment, dict) or not isinstance(comment.get("id"), str)
                       or not isinstance(comment.get("body"), str) for comment in issue["comments"])):
            raise InvalidInput("來源欄位不完整")
        _time(issue.get("updated"))
    if len(set(keys)) != len(keys) or set(keys) != set(FIXED_KEYS):
        raise InvalidInput("來源票號重複或超出固定集合")
    return sorted(issues, key=lambda issue: int(issue["key"].split("-")[1]))


def _sections(description: str) -> list[str]:
    return [item for item in _HEADING.split(description) if item]


def _section(description: str, topic: str) -> str | None:
    for chunk in _sections(description):
        first, _, rest = chunk.partition("\n")
        if re.match(r"\s*(?:#{1,6}\s+|h[1-6]\.\s+)", first) and re.search(topic, first):
            return rest
    return None


def _excerpt(text: str | None) -> str | None:
    if text is None:
        return None
    text = re.sub(r"!\[[^]]*]\([^)]*\)", "[附件未驗證]", text)
    text = re.sub(r"https?://\S+", "[外部連結]", text)
    text = re.sub(r"[\w.+-]+@[\w.-]+\.[a-z]{2,}", "[email]", text, flags=re.I)
    text = re.sub(r"[`*#]", "", text)
    text = re.sub(r"\s+", " ", text).strip()
    return text[:280] or None


def _evidence_refs(issue: dict[str, Any]) -> list[str]:
    key, description = issue["key"], issue["description"]
    refs = [f"{key}#/fields/summary", f"{key}#/fields/description"]
    chunks = _sections(description)
    for topic in _TOPICS:
        for index, chunk in enumerate(chunks):
            first, _, rest = chunk.partition("\n")
            if re.match(r"\s*(?:#{1,6}\s+|h[1-6]\.\s+)", first) \
                    and re.search(topic, first) and _excerpt(rest):
                refs.append(f"{key}#/fields/description/sections/{index}")
                break
    return list(dict.fromkeys(refs))


def _relations(issues: list[dict[str, Any]]) -> tuple[dict[str, list[str]], dict[str, list[str]],
                                                      dict[str, list[str]]]:
    directions = []
    references: dict[str, list[str]] = {}
    replacements: dict[str, list[str]] = {}
    by_key = {issue["key"]: issue for issue in issues}
    for issue in issues:
        key, description = issue["key"], issue["description"]
        summary = re.sub(r"\s+", "", issue["summary"])
        change = re.search(r"從(正式訂單|墊檔訂單)改成(正式訂單|墊檔訂單)", summary)
        if change:
            directions.append((key, change[1], change[2], "criteo" in summary.lower()))
        for ref in dict.fromkeys(re.findall(r"SSP-\d+", description)):
            if ref != key:
                references.setdefault(ref, []).append(key)
            if ref not in by_key or ref == key:
                continue
            explicit = re.search(re.escape(ref) + r".{0,180}(?:已關閉改走本票|改由本票|由本票取代)",
                                 description, re.S)
            proposed = re.search(r"改為|改成", issue["summary"]) and re.search(r"修法|新規格", description)
            if explicit or proposed:
                replacements.setdefault(ref, []).append(key)
    reverse: dict[str, list[str]] = {}
    for left, right in combinations(directions, 2):
        if left[1:3] == right[2:0:-1] and left[3] and right[3]:
            reverse.setdefault(left[0], []).append(right[0])
            reverse.setdefault(right[0], []).append(left[0])
    return reverse, references, replacements


def _classify(issue: dict[str, Any], reverse: dict[str, list[str]],
              replacements: dict[str, list[str]]) -> tuple[str, str]:
    key, summary, description = issue["key"], issue["summary"], issue["description"]
    if re.search(r"\A(?:\[(?:公司 Jira|個人 Jira)\]|(?:REPO|AIWR|CJIRA|PJIRA)-)", summary, re.I) \
            or re.search(r"\[MVP\].*知識收錄", summary):
        return "skip_in_first_tranche", "本批先排除知識系統開發／治理票"
    if not description.strip():
        return "incomplete", "缺描述來源"
    if reverse.get(key) and "正式訂單" in summary and re.search(r"從\s*正式訂單\s*改成\s*墊檔訂單", summary):
        return "hold_supersession", "存在反向設定票；實施時序和現行設定須人工核對"
    if replacements.get(key):
        return "hold_supersession", "其他工單有疑似取代線索；尚未證明現行版本"
    if issue["status"].lower() == "blocked":
        return "hold_unverified", "來源票狀態為 Blocked"
    if reverse.get(key) or re.search(r"QA|測試中|審核中", issue["status"], re.I):
        return "hold_verification", "來源尚未 QA 完成；需確認生效與驗收"
    replaced = {old for old, newer in replacements.items() if key in newer}
    other = set(re.findall(r"SSP-\d+", description)) - {key} - replaced
    if other:
        return "review_relation", "內容引用其他工單，待確認關係"
    return "candidate", "有描述文字；僅形成待審草稿"


def _draft(issue: dict[str, Any], outcome: str) -> dict[str, Any] | None:
    if outcome in {"skip_in_first_tranche", "incomplete"}:
        return None
    summary, description = issue["summary"], issue["description"]
    kind = ("research" if re.search(r"研究|調查|可行性", summary) else
            "bug_fix" if re.search(r"bug|失敗|修復|清空|缺少|漏|錯誤|問題", summary, re.I)
            else "decision_or_procedure")
    return {"kind": kind,
            "problem": _excerpt(_section(description, _TOPICS[0])) or _excerpt(summary),
            "cause": _excerpt(_section(description, _TOPICS[1])),
            "resolution": _excerpt(_section(description, _TOPICS[2])),
            "resolution_status": "PROPOSED_OR_UNVERIFIED", "verification_evidence": None,
            "verification_state": "NOT_VERIFIED", "applicable_conditions": None,
            "review_decision": "UNREVIEWED"}


def process(packet: dict[str, Any]) -> dict[str, Any]:
    """只分類已完整提供的固定來源；輸出永遠待審且未發布。"""
    issues = _validate(packet)
    reverse, references, replacements = _relations(issues)
    results = []
    for issue in issues:
        key, description = issue["key"], issue["description"]
        content = {field: issue[field] for field in ("summary", "description", "status", "comments_complete", "comments")}
        source_digest = _digest(content)
        candidate_id = "draft-" + hashlib.sha256(":".join(
            (packet["cloud_id"], key, issue["updated"], source_digest, RULE_VERSION)).encode()).hexdigest()[:20]
        results.append({"issue_key": key, "source_url": f"{SITE}/browse/{key}",
                        "issue_updated_at": issue["updated"], "source_digest": source_digest,
                        "candidate_id": candidate_id, "extraction_version": RULE_VERSION,
                        "source_evidence_refs": _evidence_refs(issue),
                        "source_completeness": "description_and_comments_text_only" if issue["comments_complete"]
                        else "description_only", "outcome": None, "reason": None,
                        "related_issues": [], "suspected_superseded_by": [],
                        "suspected_supersedes": [], "unknowns": [], "draft": None,
                        "candidate_status": "PROPOSAL_ONLY", "reviewer": None, "review_score": None,
                        "source_acl_snapshot_ref": None,
                        "model_usage": {"model": None, "input_tokens": 0, "output_tokens": 0, "cost_usd": 0}})
        row = results[-1]
        row["related_issues"] = sorted((set(re.findall(r"\bSSP-\d+\b", description))
                                         | set(reverse.get(key, [])) | set(references.get(key, []))) - {key})
        row["suspected_superseded_by"] = sorted(replacements.get(key, []))
        row["suspected_supersedes"] = sorted(old for old, newer in replacements.items() if key in newer)
        row["unknowns"] = ([] if issue["comments_complete"] else ["留言未完整取得或分頁無法證明完整"])
        row["unknowns"] += ["附件及圖片未逐一驗證"]
        if not description.strip():
            row["unknowns"].append("缺來源原文")
        row["unknowns"] += ["尚未核對公司來源 ACL 與審核權限", "逐批讀取後未再次核對版本是否變動",
                            "尚未完成人工驗證，不能認定現行有效"]
        row["outcome"], row["reason"] = _classify(issue, reverse, replacements)
        row["draft"] = _draft(issue, row["outcome"])
    counts: dict[str, int] = {}
    for row in results:
        counts[row["outcome"]] = counts.get(row["outcome"], 0) + 1
    return {"schema_version": RULE_VERSION,
            "batch": {"source_system": "jira-cloud", "project": "SSP", "cloud_id": CLOUD_ID,
                      "jql": JQL, "captured_at": packet["captured_at"], "source_list_complete": True,
                      "issue_text_complete": all(issue["comments_complete"] for issue in issues),
                      "source_count": len(issues), "max_issues": len(FIXED_KEYS),
                      "extraction_mode": "deterministic_draft_no_model", "publishing": "DISABLED"},
            "counts": counts, "results": results}


def markdown(report: dict[str, Any]) -> str:
    """保留舊批次的人審表格格式。"""
    rows = report["results"]
    lines = ["# 公司 Jira｜首批人工審核清單", "",
             f"來源：SSP；固定樣本 {report['batch']['source_count']} 張；僅供人工審核。",
             f"資料擷取時間：{report['batch']['captured_at']}",
             "狀態：尚未通過公司審核，未發布知識；模型呼叫 0 次；來源留言未必完整。",
             "處理結果：" + "、".join(f"{key} {count}" for key, count in report["counts"].items()),
             "下表文字由固定規則從 Jira 描述摘錄。空白表示來源尚無可確定的內容，未驗證的待辦不可視為已修復。", "",
             "| Jira | 處理 | 問題（草稿） | 原因（草稿） | 修法／待辦（未驗證） | 來源缺口 |",
             "| --- | --- | --- | --- | --- | --- |"]
    for row in rows:
        draft = row["draft"] or {}
        gap = "留言待核；ACL 待核" if row["source_completeness"] == "description_only" else "ACL 待核"
        cells = (f"[{row['issue_key']}]({row['source_url']})", row["outcome"], draft.get("problem") or "—",
                 draft.get("cause") or "—", draft.get("resolution") or "—", gap)
        lines.append("| " + " | ".join(re.sub(r"\s+", " ", escape(str(cell), quote=False)).replace("|", r"\|")
                                         for cell in cells) + " |")
    lines += ["", "## 審核規則", "", "每筆保留 Jira 來源與版本；核對全文、留言、附件、權限與衝突後才能評分。",
              "所有 candidate 都是 PROPOSAL_ONLY；正式知識須 SSP-285 的人工審核及 single writer。", "",
              "細節見同名 JSON。", ""]
    return "\n".join(lines)
