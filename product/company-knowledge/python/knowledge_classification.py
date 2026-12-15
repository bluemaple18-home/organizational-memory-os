"""分類是可追溯的顯示資訊，不決定內容核准或讀取權限。"""

import copy


def validate_suggestion(value):
    if value is None:
        return None
    if (not isinstance(value, dict) or set(value) != {"category", "path", "source_ref"}
            or any(not isinstance(text, str) or not text.strip() or len(text) > 1000
                   for text in value.values())):
        raise ValueError("分類建議欄位無效")
    return copy.deepcopy(value)


def validate_feedback(value):
    if (not isinstance(value, dict) or set(value) != {"disposition", "note"}
            or not isinstance(value["disposition"], str) or value["disposition"] not in {"suggested", "unmatched"}
            or not isinstance(value["note"], str) or len(value["note"]) > 1000):
        raise ValueError("分類回饋欄位無效")
    return copy.deepcopy(value)


def record_feedback(row, value, actor, at, revision):
    row.setdefault("classification", {})["feedback"] = {
        **copy.deepcopy(value), "actor": actor, "at": at, "reviewed_revision": revision}


def locate(row, old=None):
    """更新沿既有位置；未知舊位置不以新建議冒充已搬移。"""
    classification = row.setdefault("classification", {})
    suggestion = row.get("classification_suggestion")
    feedback = classification.get("feedback", {})
    pending = not suggestion or feedback.get("disposition") == "unmatched"
    if old is not None:
        path = old.get("classification", {}).get("storage_path")
        classification.update(storage_path=path, location_basis="INHERITED" if path else "UNKNOWN_ORIGINAL",
                              pending_organization=True)
    else:
        classification.update(storage_path="公司 KM / 待 LLM 整理" if pending else suggestion["path"],
                              location_basis="PENDING_ORGANIZATION" if pending else "SUGGESTED_LOGICAL_LOCATION",
                              pending_organization=pending)

