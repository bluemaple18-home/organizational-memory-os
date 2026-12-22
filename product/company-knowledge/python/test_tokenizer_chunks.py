"""以已下載的研究模型 tokenizer 驗長中文、混合空白與表格定位。"""

import hashlib
import json
import unittest
from pathlib import Path

from tokenizers import Tokenizer

from tokenizer_chunks import ChunkRejected, chunk_text


MODEL = Path(__file__).resolve().parents[3] / ".tools" / "company-rag-research-20261208" / "probe" / "models" / "bge-small-zh" / "tokenizer.json"
CONFIG = MODEL.parent / "config.json"
MODEL_SHA256 = "48cea5d44424912a6fd1ea647bf4fe50b55ab8b1e5879c3275f80e339e8fae26"


class TokenizerChunksTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if (not MODEL.is_file() or hashlib.sha256(MODEL.read_bytes()).hexdigest() != MODEL_SHA256
                or json.loads(CONFIG.read_text(encoding="utf-8"))["max_position_embeddings"] != 512):
            raise AssertionError("研究 tokenizer 不符合固定版本")
        cls.tokenizer = Tokenizer.from_file(str(MODEL))

    def test_long_chinese_and_mixed_table_round_trip(self) -> None:
        for text in ("中繼資料必須保留來源版本與適用條件。" * 80,
                     "  前言\n\n| 欄位 | 金額 |\n| --- | --- |\n| 未稅 | 1,000 |\n"
                     + "來源票號與例外條件請逐字保留。" * 90 + "\n\t尾註  "):
            with self.subTest(kind=text[:8]):
                chunks = chunk_text(text, self.tokenizer)
                self.assertGreater(len(chunks), 1)
                self.assertEqual(text, "".join(chunk.content for chunk in chunks))
                self.assertTrue(all(chunk.content == text[chunk.start:chunk.end]
                                    and chunk.token_count <= 384 for chunk in chunks))
                self.assertEqual(0, chunks[0].start)
                self.assertEqual(len(text), chunks[-1].end)
                if text.startswith("中繼資料"):
                    self.assertEqual(1442, len(self.tokenizer.encode(text).ids))
                    self.assertEqual([384, 384, 384, 296], [chunk.token_count for chunk in chunks])
        self.assertEqual("   ", chunk_text("   ", self.tokenizer)[0].content)

    def test_invalid_limit_rejected_without_mutating_tokenizer(self) -> None:
        before = self.tokenizer.to_str()
        with self.assertRaises(ChunkRejected):
            chunk_text("內容", self.tokenizer, max_tokens=513)
        with self.assertRaises(ChunkRejected):
            chunk_text("中繼資料必須保留來源版本與適用條件。" * 80,
                       self.tokenizer, max_tokens=600)
        different = Tokenizer.from_str(before)
        different.enable_truncation(max_length=128)
        with self.assertRaisesRegex(ChunkRejected, "選定模型不符"):
            chunk_text("內容", different)
        self.assertEqual(before, self.tokenizer.to_str())
