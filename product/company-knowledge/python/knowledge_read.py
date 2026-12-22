"""沿同 Store 及注入可讀接點回讀核准版本、待裁決佐證。"""

from company_store import StoreRejected


def allowed(callback, *args):
    """授權結果必須明確；故障不解讀為允許。"""
    try:
        result = callback(*args)
    except Exception:
        raise StoreRejected("可讀判定無法完成") from None
    if type(result) is not bool:
        raise StoreRejected("可讀判定須為明確布林值")
    return result


def read_reviewed(store, *, id, scope, revision, readable_knowledge, readable_aspect):
    """精確核准引用保留當時版本；歷史內容仍依目前可見範圍。"""
    if not allowed(readable_knowledge, id):
        raise StoreRejected("知識不可讀")
    row = store.get(id=id, scope=scope, reviewed_revision=revision)
    row["aspects"] = [item for item in row["aspects"] if allowed(readable_aspect, id, item["id"])]
    if (not allowed(readable_knowledge, id)
            or any(not allowed(readable_aspect, id, item["id"]) for item in row["aspects"])):
        raise StoreRejected("可見範圍已變更")
    latest = store.get(id=id, scope=scope, reviewed_revision=revision)
    if (latest["current_revision"], latest["current_state"]) != (row["current_revision"], row["current_state"]):
        raise StoreRejected("回讀期間正式狀態已變更")
    return row


def read_usage_references(store, *, case, readable_knowledge, readable_aspect):
    """依原 query／reply 的精確引用重建；不回送收件時的快取正文。"""
    results, snapshots = [], []
    for version in case["reply_metadata"]["result_versions"]:
        row = read_reviewed(store, id=version["id"], scope=case["scope"], revision=version["revision"],
                            readable_knowledge=readable_knowledge, readable_aspect=readable_aspect)
        sections = []
        for piece in version["sections"]:
            aspect_id = piece["aspect_id"]
            section = row if aspect_id is None else next((item for item in row["aspects"] if item["id"] == aspect_id), None)
            if section is None:
                raise StoreRejected("原引用面向已不可讀")
            start, end = piece["start"], piece["end"]
            if type(start) is not int or type(end) is not int or not 0 <= start < end <= len(section["body"]):
                raise StoreRejected("原引用位置無效")
            sections.append({"aspect_id": aspect_id, "title": section["title"], "start": start, "end": end,
                             "content": section["body"][start:end], "source_refs": section["source_refs"]})
        results.append({"id": version["id"], "revision": version["revision"], "sections": sections})
        snapshots.append(row)
    for row in snapshots:
        current = read_reviewed(store, id=row["id"], scope=case["scope"], revision=row["revision"],
                                readable_knowledge=readable_knowledge, readable_aspect=readable_aspect)
        if (current["current_revision"], current["current_state"], current["aspects"]) != (
                row["current_revision"], row["current_state"], row["aspects"]):
            raise StoreRejected("原引用回讀期間權限或版本已變更")
    return {"query_id": case["query_id"], "reply_id": case["reply_id"], "results": results,
            "reconstruction_basis": "EXACT_REVIEWED_REFERENCES_CURRENT_PERMISSIONS"}


def read_conflicts(store, *, scope, supersedes, readable_conflict, conflict_owner=None):
    """分開保留內部重核資料與可回傳的衝突投影。"""
    identities = store.pending_conflict_revisions(scope=scope, supersedes=supersedes)
    visible_sides = {}
    result = []
    for identity in identities:
        sides = [side for side in ("A", "B") if allowed(readable_conflict, identity["id"], side)]
        if not sides:
            continue
        row = store.proposal_conflict(scope=scope, id=identity["id"], expected_revision=identity["revision"])
        conflict = row["conflict"]
        both_visible = set(sides) == {"A", "B"}
        try:
            owner = conflict_owner(row["id"]) if both_visible and conflict_owner is not None else None
        except Exception:
            raise StoreRejected("主責指派無法核對") from None
        if owner is not None and (not isinstance(owner, str) or not owner.strip()):
            raise StoreRejected("主責指派無法核對")
        projection = {
            "status": ("AWAITING_APPROVAL" if "resolution" in conflict else "AWAITING_DECISION")
                      if both_visible else "PARTIAL_VISIBILITY",
            "approval_state": "UNREVIEWED_CONFLICT_EVIDENCE",
            "responsible_owner": owner,
            "basis": "RECORDED_PROPOSAL_EVIDENCE",
            "sides": {side: conflict["sides"][side] for side in sides},
        }
        if both_visible:
            projection.update(proposal_id=row["id"], revision=row["revision"], recorded_by=row["recorded_by"])
        visible_sides[row["id"]] = tuple(sides)
        result.append(projection)
    return (identities, visible_sides), result


def conflicts_current(store, *, scope, supersedes, read_state, readable_conflict):
    """連未入選對立證據也重核版本，避免讀中裁決或新增造成過期提示。"""
    identities, visible_sides = read_state
    return (store.pending_conflict_revisions(scope=scope, supersedes=supersedes) == identities
            and all(allowed(readable_conflict, row_id, side)
                    for row_id, sides in visible_sides.items() for side in sides))
