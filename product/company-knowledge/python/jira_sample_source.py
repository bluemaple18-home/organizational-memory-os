"""以已供給的離線資料核對 SSP-344 來源與 CompanyStore ACL 快照。"""

from __future__ import annotations

import copy
from typing import Any

from jira_measurement import MeasurementRejected, prepare as prepare_measurement
from jira_queue import CLOUD_ID, SITE, QueueRejected, bind_acl, build
from jira_source_slice import InvalidInput, _time


def _same_version(value: Any, expected: str) -> bool:
    try:
        return _time(value) == _time(expected)
    except InvalidInput:
        return False


def _check(metadata: Any, key: str, issue_id: str, version: str) -> None:
    if not (isinstance(metadata, dict) and metadata.get("issue_key") == key
            and str(metadata.get("issue_id")) == issue_id
            and _same_version(metadata.get("updated"), version)):
        raise MeasurementRejected("Jira 票件 ID 或版本已變更")


def read_bound_source(*, row: dict[str, Any], snapshot_store: Any,
                      source: dict[str, Any], before: dict[str, Any],
                      after: dict[str, Any]) -> tuple[dict[str, Any], str]:
    """比對已供給的前後 metadata；此入口不執行任何 Jira 讀取。"""
    try:
        key = row["issue_key"]
        ref = row["source_acl_snapshot_ref"]
        proof = snapshot_store.read_snapshot(ref)
        if not (key == "SSP-344" and row.get("acl_snapshot_matched") is True
                and isinstance(proof, dict) and proof.get("acl_snapshot_ref") == ref
                and proof.get("key") == key and proof.get("cloud_id") == CLOUD_ID
                and proof.get("site") == SITE and proof.get("decision") == "ALLOW_READ"
                and proof.get("permission") == "BROWSE_PROJECTS"
                and proof.get("permission_context") == "issueKey"
                and proof.get("source_digest") == row.get("source_snapshot_digest")
                and _same_version(proof.get("source_version"), row["source_updated_at"])):
            raise MeasurementRejected("ACL 快照與來源不符")
        issue_id = str(proof["issue_id"])
        if not issue_id.isdecimal():
            raise MeasurementRejected("ACL 快照票件 ID 不符")
        _check(before, key, issue_id, row["source_updated_at"])
        if not isinstance(source, dict) or source.get("source_issue_id") != issue_id:
            raise MeasurementRejected("Jira 原文回覆的票件 ID 不符")
        _check(after, key, issue_id, row["source_updated_at"])
        bound = copy.deepcopy(source)
        bound["postcheck_updated"] = after["updated"]
        return bound, issue_id
    except (KeyError, TypeError, AttributeError, InvalidInput) as error:
        raise MeasurementRejected("Jira 樣本讀取資料格式不符") from error


def prepare(*, report: dict[str, Any], snapshot_store: Any, key: str,
            model: str, source: dict[str, Any], before: dict[str, Any],
            after: dict[str, Any]) -> dict[str, Any]:
    """固定批次 ACL 與離線來源一致時，只輸出來源準備結果。"""
    if key != "SSP-344":
        raise MeasurementRejected("只接受固定 SSP-344 單樣本")
    try:
        queue = bind_acl(build(report), snapshot_store)
        row = next(item for item in queue["rows"] if item["issue_key"] == key)
        if row["outcome"] != "candidate":
            raise MeasurementRejected("樣本必須是固定批次中的候選票")
        bound, issue_id = read_bound_source(
            row=row, snapshot_store=snapshot_store, source=source, before=before, after=after)
        prepared = prepare_measurement(report=report, source=bound, model=model)
        prepared["issue_id"] = issue_id
        prepared["acl_snapshot_ref"] = row["source_acl_snapshot_ref"]
        return prepared
    except (QueueRejected, StopIteration) as error:
        raise MeasurementRejected("固定批次 ACL 與來源不符") from error
