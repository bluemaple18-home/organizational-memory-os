"""將固定 Jira 批次投影為唯讀佇列，並接上歷史 ACL 快照。"""

from __future__ import annotations

import re
from datetime import datetime
from typing import Any


class QueueRejected(Exception):
    """來源或 ACL 證據不符合固定佇列契約。"""


FIXED_KEYS = (
    "SSP-93", "SSP-162", "SSP-250", "SSP-271", "SSP-277", "SSP-281",
    "SSP-285", "SSP-314", "SSP-337", "SSP-342", "SSP-343", "SSP-344",
)
CLOUD_ID = "32d4024d-597d-4cae-8c87-e30fd3eac5d2"
SITE = "https://multiforcedatateam.atlassian.net"
JQL = f"project = SSP AND key in ({', '.join(FIXED_KEYS)}) ORDER BY key ASC"
OUTCOMES = frozenset((
    "candidate", "review_relation", "hold_unverified", "hold_verification",
    "hold_conflict", "hold_supersession", "skip_in_first_tranche", "incomplete", "error",
))
_DIGEST = re.compile(r"[0-9a-f]{64}\Z")
_ISSUE_ID = re.compile(r"\d+\Z")


def _fixed_keys(rows: Any) -> bool:
    return (isinstance(rows, list) and all(isinstance(row, dict) for row in rows)
            and sorted(row.get("issue_key") for row in rows) == sorted(FIXED_KEYS))


def _digest(value: Any) -> bool:
    return isinstance(value, str) and _DIGEST.fullmatch(value) is not None


def _timestamp(value: Any) -> bool:
    if not isinstance(value, str) or not re.match(r"\d{4}-\d{2}-\d{2}T", value):
        return False
    try:
        datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return False
    return True


def build(report: dict[str, Any]) -> dict[str, Any]:
    """只接受經核對的固定 Jira 範圍與候選審查報表。"""
    try:
        batch = report["batch"]
        items = report["items"]
        review = report.get("review", {}).get("results")
        if not isinstance(batch, dict) or not _fixed_keys(items) or not _fixed_keys(review):
            raise QueueRejected("來源範圍或授權證據不符")
        if not (
            report.get("status") == "READY_FOR_HUMAN_REVIEW"
            and batch.get("project") == "SSP"
            and batch.get("cloud_id") == CLOUD_ID
            and batch.get("jql") == JQL
            and batch.get("authorization_cloud_id") == CLOUD_ID
            and batch.get("authorization_site") == SITE
            and type(batch.get("scope_count")) is int and batch["scope_count"] == len(FIXED_KEYS)
            and type(batch.get("ready_count")) is int and batch["ready_count"] == len(FIXED_KEYS)
            and batch.get("source_list_complete") is True
            and batch.get("authorization_evidence") == "OAUTH_ACCESSIBLE_RESOURCES_VERIFIED"
            and batch.get("authorization_scope") == "read:jira-work"
            and all(item.get("status") == "READY" and _digest(item.get("source_digest"))
                    for item in items)
        ):
            raise QueueRejected("來源範圍或授權證據不符")

        source_by_key = {item["issue_key"]: item for item in items}
        rows = []
        outcomes: dict[str, int] = {}
        for item in review:
            key = item["issue_key"]
            source = source_by_key[key]
            url = item.get("source_url")
            if not (
                _digest(item.get("source_digest"))
                and item.get("issue_updated_at") == source.get("source_updated_at")
                and item.get("candidate_status") == "PROPOSAL_ONLY"
                and isinstance(item.get("candidate_id"), str) and bool(item["candidate_id"])
                and isinstance(url, str) and url.startswith(f"{SITE}/browse/{key}")
                and item.get("outcome") in OUTCOMES
            ):
                raise QueueRejected("候選來源版本不符")
            outcome = item["outcome"]
            outcomes[outcome] = outcomes.get(outcome, 0) + 1
            rows.append({
                "issue_key": key,
                "outcome": outcome,
                "candidate_id": item["candidate_id"],
                "source_snapshot_digest": source["source_digest"],
                "candidate_source_digest": item["source_digest"],
                "source_updated_at": source["source_updated_at"],
                "source_url": url,
                "source_acl_snapshot_ref": item.get("source_acl_snapshot_ref"),
                "staging_eligible": False,
            })
        return {
            "status": "READ_ONLY_REVIEW_QUEUE",
            "run_id": report["run_id"],
            "source_count": len(rows),
            "outcomes": outcomes,
            "rows": sorted(rows, key=lambda row: row["issue_key"]),
            "published": False,
        }
    except (KeyError, TypeError, AttributeError, ValueError) as error:
        raise QueueRejected("來源格式不符") from error


def bind_acl(queue: dict[str, Any], snapshot_store: Any) -> dict[str, Any]:
    """讀取完整快照集合，逐票比對；歷史允讀不代表目前仍可讀。"""
    try:
        rows = queue["rows"]
        if queue.get("status") != "READ_ONLY_REVIEW_QUEUE" or not _fixed_keys(rows):
            raise QueueRejected("佇列格式不符")
        refs = snapshot_store.snapshot_refs()
        if not isinstance(refs, list) or len(refs) != len(FIXED_KEYS):
            raise QueueRejected("ACL 快照數量不符")
        proofs = [snapshot_store.read_snapshot(ref) for ref in refs]
        if not all(isinstance(proof, dict) for proof in proofs):
            raise QueueRejected("ACL 快照範圍不符")
        if not (
            sorted(proof.get("key") for proof in proofs) == sorted(FIXED_KEYS)
            and len({proof.get("identity") for proof in proofs}) == 1
            and len({proof.get("nonce") for proof in proofs}) == 1
            and sorted(proof.get("acl_snapshot_ref") for proof in proofs) == refs
        ):
            raise QueueRejected("ACL 快照範圍不符")
        by_key = {proof["key"]: proof for proof in proofs}
        bound = []
        for row in rows:
            proof = by_key[row["issue_key"]]
            if not (
                proof.get("source_digest") == row.get("source_snapshot_digest")
                and proof.get("source_version") == row.get("source_updated_at")
                and proof.get("cloud_id") == CLOUD_ID
                and proof.get("site") == SITE
                and proof.get("permission") == "BROWSE_PROJECTS"
                and proof.get("permission_context") == "issueKey"
                and proof.get("decision") == "ALLOW_READ"
                and isinstance(proof.get("issue_id"), (str, int))
                and _ISSUE_ID.fullmatch(str(proof["issue_id"])) is not None
                and _timestamp(proof.get("checked_at"))
            ):
                raise QueueRejected("ACL 與來源不符")
            bound.append({**row, "source_acl_snapshot_ref": proof["acl_snapshot_ref"],
                          "acl_checked_at": proof["checked_at"],
                          "acl_snapshot_matched": True, "staging_eligible": False})
        return {**queue, "status": "READ_ONLY_REVIEW_QUEUE_WITH_ACL_HISTORY", "rows": bound}
    except (KeyError, TypeError, AttributeError, ValueError) as error:
        raise QueueRejected("ACL 快照格式不符") from error
