"""組包時保留原文與來源；筆數／內容超限明示省略。"""

import unittest

from context_budget import ContextSnippet, BudgetRejected, pack_readable_context


class ContextBudgetTest(unittest.TestCase):
    def test_explicit_byte_budget_never_claims_answer_model_tokens(self):
        item = ContextSnippet("k1", 2, "繁體中文", ("SSP-285#description",))
        result = pack_readable_context([item], can_read=lambda _item: True,
                                      max_items=1, max_tokens=1000, budget_unit="utf8_bytes")
        self.assertEqual("utf8_bytes", result.budget_unit)
        self.assertIsNone(result.token_count)
        self.assertEqual(len(result.content.encode("utf-8")), result.byte_count)
        with self.assertRaises(BudgetRejected):
            pack_readable_context([item], can_read=lambda _item: True, count_tokens=lambda _text: 1,
                                  max_items=1, max_tokens=1000, budget_unit="utf8_bytes")

    def test_two_independent_limits_and_no_silent_truncation(self) -> None:
        snippets = [
            ContextSnippet("k1", 2, "條件甲完整內容", ("SSP-285#/fields/description",)),
            ContextSnippet("k2", 3, "條件乙完整內容", ("SSP-286#/fields/description",)),
            ContextSnippet("k3", 1, "條件丙完整內容", ("SSP-287#/fields/description",)),
        ]
        count = lambda value: len(value.encode("utf-8"))
        allowed = lambda _: True
        one = pack_readable_context(snippets, can_read=allowed, count_tokens=count,
                                    max_items=1, max_tokens=1000)
        self.assertEqual("PARTIAL", one.status)
        self.assertEqual((("k1", 2),), one.included)
        self.assertEqual((("k2", 3), ("k3", 1)), one.omitted)
        self.assertIn("條件甲完整內容", one.content)
        self.assertNotIn("條件乙", one.content)

        first_bytes = count(one.content)
        limited = pack_readable_context(snippets, can_read=allowed, count_tokens=count,
                                        max_items=3, max_tokens=first_bytes)
        self.assertEqual((("k1", 2),), limited.included)
        self.assertEqual((("k2", 3), ("k3", 1)), limited.omitted)
        self.assertEqual(first_bytes, limited.token_count)
        self.assertEqual(one.content, limited.content)
        self.assertEqual("NO_FIT", pack_readable_context(
            snippets, can_read=allowed, count_tokens=count, max_items=3, max_tokens=1).status)

        secret = ContextSnippet("secret", 1, "不可讀原文", ("SSP-999#/fields/description",))
        observed = []
        def count_visible(value: str) -> int:
            observed.append(value)
            return len(value.encode("utf-8"))
        hidden = pack_readable_context([secret, snippets[0]],
                                       can_read=lambda item: item.knowledge_id != "secret",
                                       count_tokens=count_visible, max_items=2, max_tokens=1000)
        self.assertEqual((("k1", 2),), hidden.included)
        self.assertNotIn("secret", str(hidden))
        self.assertTrue(all("不可讀原文" not in item for item in observed))

    def test_invalid_count_and_duplicate_version_rejected(self) -> None:
        item = ContextSnippet("k1", 2, "完整內容", ("SSP-285#/fields/description",))
        with self.assertRaises(BudgetRejected):
            pack_readable_context([item], can_read=lambda _: True,
                                  count_tokens=lambda _: -1, max_items=1, max_tokens=10)
        with self.assertRaises(BudgetRejected):
            pack_readable_context([item], can_read=lambda _: True,
                                  count_tokens=lambda _: 0, max_items=1, max_tokens=10)
        with self.assertRaises(BudgetRejected):
            pack_readable_context([item, item], can_read=lambda _: True,
                                  count_tokens=lambda _: 1, max_items=2, max_tokens=10)


if __name__ == "__main__":
    unittest.main()
