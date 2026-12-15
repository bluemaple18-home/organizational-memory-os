"""正常查詢沿既有 matcher；模型與資料用途只由可信 caller 注入。"""

from knowledge_matching import match_batch, MatchRejected
from knowledge_read import read_reviewed


def readable_match_decider(store, *, scope, client, model, authorize, readable_knowledge, readable_aspect):
    """不建立 client 或預設授權；每次外送前重核目前版本與可讀範圍。"""
    if (not callable(authorize) or not callable(readable_knowledge) or not callable(readable_aspect)
            or not isinstance(scope, str) or not scope.strip() or not isinstance(model, str) or not model.strip()
            or not callable(getattr(client, "complete", None))):
        raise MatchRejected("缺可信 Host 匹配接點")

    def decide(query, candidates):
        def permitted(prepared):
            if authorize(prepared) is not True:
                return False
            for candidate in candidates:
                row = read_reviewed(store, id=candidate["id"], scope=scope, revision=candidate["revision"],
                    readable_knowledge=readable_knowledge, readable_aspect=readable_aspect)
                if row["current_state"] != "APPROVED" or row["current_revision"] != candidate["revision"]:
                    return False
                visible = {item["id"] for item in row["aspects"]}
                if any(piece["aspect_id"] is not None and piece["aspect_id"] not in visible for piece in candidate["sections"]):
                    return False
            return True
        if not candidates:
            return set()
        response = match_batch(client, requests=[{"query_id": "current", "query": query, "candidates": candidates}],
                               model=model, authorize=permitted)
        return set(response["decisions"]["current"])

    return decide
