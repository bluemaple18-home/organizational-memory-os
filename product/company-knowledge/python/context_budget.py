"""將已授權的知識片段按回答模型的實際 token 計數組包。"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Callable, Sequence


class BudgetRejected(ValueError):
    """片段身分、來源或模型預算無法安全組包。"""


@dataclass(frozen=True)
class ContextSnippet:
    knowledge_id: str
    revision: int
    content: str
    source_refs: tuple[str, ...]


@dataclass(frozen=True)
class ContextPack:
    content: str
    included: tuple[tuple[str, int], ...]
    omitted: tuple[tuple[str, int], ...]
    token_count: int | None
    status: str
    byte_count: int = 0
    budget_unit: str = "tokens"
    content_spans: tuple[tuple[str, int, int, int], ...] = ()


def pack_readable_context(snippets: Sequence[ContextSnippet], *,
                          can_read: Callable[[ContextSnippet], bool],
                          count_tokens: Callable[[str], int] | None = None, max_items: int,
                          max_tokens: int, budget_unit: str = "tokens") -> ContextPack:
    """先檢查可讀，再完整組包；超限片段回報為 omitted。"""

    if (type(max_items) is not int or max_items < 1 or type(max_tokens) is not int
            or max_tokens < 1 or not callable(can_read) or budget_unit not in ("tokens", "utf8_bytes")
            or budget_unit == "tokens" and not callable(count_tokens)
            or budget_unit == "utf8_bytes" and count_tokens is not None):
        raise BudgetRejected("回傳預算無效")
    counter = count_tokens if budget_unit == "tokens" else lambda value: len(value.encode("utf-8"))
    blocks: list[str] = []
    included: list[tuple[str, int]] = []
    omitted: list[tuple[str, int]] = []
    seen: set[tuple[str, int]] = set()
    used = 0
    spans = []
    for snippet in snippets:
        if not isinstance(snippet, ContextSnippet):
            raise BudgetRejected("知識片段格式不符")
        readable = can_read(snippet)
        if type(readable) is not bool:
            raise BudgetRejected("知識片段可讀決定無效")
        if not readable:
            continue
        if (not isinstance(snippet.knowledge_id, str)
                or not snippet.knowledge_id or type(snippet.revision) is not int or snippet.revision < 1
                or not isinstance(snippet.content, str) or not snippet.content.strip()
                or not isinstance(snippet.source_refs, tuple) or not snippet.source_refs
                or any(not isinstance(ref, str) or not ref.strip() for ref in snippet.source_refs)):
            raise BudgetRejected("知識片段缺身分、版本、內容或來源")
        identity = (snippet.knowledge_id, snippet.revision)
        if identity in seen:
            raise BudgetRejected("知識片段版本重複")
        seen.add(identity)
        block = (f"[{snippet.knowledge_id}@{snippet.revision}]\n{snippet.content}\n"
                 + "\n".join(f"來源：{ref}" for ref in snippet.source_refs))
        if len(included) >= max_items:
            omitted.append(identity)
            continue
        candidate = "\n\n".join([*blocks, block])
        tokens = counter(candidate)
        if type(tokens) is not int or tokens <= 0:
            raise BudgetRejected("回答模型 token 計數無效")
        if tokens > max_tokens:
            omitted.append(identity)
            continue
        start = len("\n\n".join(blocks)) + (2 if blocks else 0) + len(f"[{snippet.knowledge_id}@{snippet.revision}]\n")
        spans.append((snippet.knowledge_id, snippet.revision, start, start + len(snippet.content)))
        blocks.append(block)
        included.append(identity)
        used = tokens
    status = "NO_FIT" if not included else "PARTIAL" if omitted else "COMPLETE"
    content = "\n\n".join(blocks)
    return ContextPack(content, tuple(included), tuple(omitted), used if budget_unit == "tokens" else None,
                       status, len(content.encode("utf-8")), budget_unit, tuple(spans))
