"""用選定模型的 tokenizer overflow 切長中文，保留原文 code point 範圍。"""

from __future__ import annotations

import hashlib
from dataclasses import dataclass

from tokenizers import Tokenizer


class ChunkRejected(ValueError):
    """模型上限或來源 offset 無法安全驗證。"""


BGE_SMALL_ZH_MODEL_LIMIT = 512
BGE_SMALL_ZH_TOKENIZER_SHA256 = "550e43118ce3b4f6d6b041c053f064e08a308848c6d98438ccbb7e33f3657873"


@dataclass(frozen=True)
class SourceChunk:
    start: int
    end: int
    content: str
    token_count: int


def chunk_text(text: str, tokenizer: Tokenizer, *, max_tokens: int = 384) -> list[SourceChunk]:
    """在來源字元邊界切塊；原 tokenizer 物件不被修改。"""

    if (not isinstance(text, str) or not text or not isinstance(tokenizer, Tokenizer)
            or type(max_tokens) is not int or max_tokens < 4
            or max_tokens > BGE_SMALL_ZH_MODEL_LIMIT):
        raise ChunkRejected("切塊輸入或模型上限無效")
    serialized = tokenizer.to_str()
    if hashlib.sha256(serialized.encode("utf-8")).hexdigest() != BGE_SMALL_ZH_TOKENIZER_SHA256:
        raise ChunkRejected("切塊 tokenizer 與選定模型不符")
    working = Tokenizer.from_str(serialized)
    working.enable_truncation(max_length=max_tokens, stride=0)
    encoded = working.encode(text)
    windows = [encoded, *encoded.overflowing]
    working.no_truncation()
    result = []
    previous_end = 0
    for index, window in enumerate(windows):
        offsets = [(start, end) for start, end in window.offsets if end > start]
        if not offsets:
            if len(windows) != 1:
                raise ChunkRejected("來源 offset 無法定位")
            end = len(text)
        else:
            end = len(text) if index == len(windows) - 1 else offsets[-1][1]
        if not previous_end < end <= len(text):
            raise ChunkRejected("來源 offset 不連續")
        content = text[previous_end:end]
        tokens = len(working.encode(content).ids)
        if tokens > max_tokens:
            raise ChunkRejected("切塊重新編碼超過模型上限")
        result.append(SourceChunk(previous_end, end, content, tokens))
        previous_end = end
    if previous_end != len(text) or "".join(chunk.content for chunk in result) != text:
        raise ChunkRejected("切塊無法重組原文")
    return result
