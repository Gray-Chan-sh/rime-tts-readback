from __future__ import annotations

import unittest

import rime_tts_text as text


class ReadableCharsTest(unittest.TestCase):
    def test_drops_punctuation_around_chinese(self):
        self.assertEqual(text.readable_chars("你好，世界。"), "你好世界")

    def test_keeps_one_space_between_ascii_words(self):
        self.assertEqual(text.readable_chars("hello   world"), "hello world")
        self.assertEqual(text.readable_chars("hello world"), "hello world")

    def test_no_space_between_chinese_and_ascii(self):
        self.assertEqual(text.readable_chars("你好 hello"), "你好hello")
        self.assertEqual(text.readable_chars("hello 世界"), "hello 世界")

    def test_ascii_switches_are_independent(self):
        self.assertEqual(text.readable_chars("abc123", read_digits=True, read_english=True), "abc123")
        self.assertEqual(text.readable_chars("abc123", read_digits=False, read_english=True), "abc")
        self.assertEqual(text.readable_chars("abc123", read_digits=True, read_english=False), "123")
        self.assertEqual(text.readable_chars("abc123", read_digits=False, read_english=False), "")

    def test_ascii_switch_does_not_drop_chinese(self):
        self.assertEqual(
            text.readable_chars("中文abc123", read_digits=False, read_english=False),
            "中文",
        )

    def test_whitespace_only(self):
        self.assertEqual(text.readable_chars("   \t\n"), "")


class BuildBodyTest(unittest.TestCase):
    def test_spells_out_ascii_runs(self):
        self.assertEqual(text.build_body("abc123"), "a b c 1 2 3")

    def test_keeps_chinese_continuous(self):
        self.assertEqual(text.build_body("你好世界"), "你好世界")

    def test_mixed_text(self):
        self.assertEqual(text.build_body("中文abc"), "中文a b c")

    def test_char_by_char_uses_fullwidth_comma(self):
        self.assertEqual(text.build_body("中文", char_by_char=True), "中，文")
        self.assertEqual(text.build_body("a1", char_by_char=True), "a，1")
        self.assertNotIn("<break", text.build_body("中文", char_by_char=True))

    def test_empty(self):
        self.assertEqual(text.build_body(""), "")


class PunctuationTest(unittest.TestCase):
    def marked(self, name: str) -> str:
        return text.MARK_START + name + text.MARK_END

    def test_off_by_default(self):
        self.assertEqual(text.readable_chars("你好，世界。"), "你好世界")

    def test_full_and_half_width_names(self):
        self.assertEqual(
            text.readable_chars("你好，世界。", read_punctuation=True),
            "你好" + self.marked("逗号") + "世界" + self.marked("句号"),
        )
        self.assertEqual(text.readable_chars("(", read_punctuation=True), self.marked("半角左括号"))
        self.assertEqual(text.readable_chars("（", read_punctuation=True), self.marked("左括号"))

    def test_continuous_body_strips_marks(self):
        readable = text.readable_chars("中文，括号", read_punctuation=True)
        self.assertEqual(text.build_body(readable), "中文逗号括号")

    def test_char_by_char_keeps_names_whole(self):
        readable = text.readable_chars("(a)", read_punctuation=True)
        self.assertEqual(
            text.build_body(readable, char_by_char=True),
            "半角左括号，a，半角右括号",
        )

    def test_double_ellipsis_and_dash_are_named_once(self):
        self.assertEqual(
            text.readable_chars("……——", read_punctuation=True),
            self.marked("省略号") + self.marked("破折号"),
        )

    def test_unknown_symbols_are_still_dropped(self):
        self.assertEqual(text.readable_chars("a→b", read_punctuation=True), "ab")


class AsciiOnlyTest(unittest.TestCase):
    def test_true_for_plain_ascii(self):
        self.assertTrue(text.ascii_only("abc 123"))

    def test_false_for_cjk_or_punctuation(self):
        self.assertFalse(text.ascii_only("abc，123"))
        self.assertFalse(text.ascii_only("中文"))
        self.assertFalse(text.ascii_only(""))
        self.assertFalse(text.ascii_only("abc\n"))


if __name__ == "__main__":
    unittest.main()
