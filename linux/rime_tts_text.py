#!/usr/bin/env python3
"""Text normalisation shared by the Linux reader, panel and tests.

The rules mirror the macOS watcher (RimeTtsWatcher.swift):
  * drop punctuation and whitespace around Chinese, but keep one word break
    between ASCII letters ("hello world")
  * optionally filter ASCII digits / ASCII letters with two independent switches
  * optionally name punctuation marks ("，" -> 逗号, "(" -> 半角左括号)
  * spell ASCII runs out ("abc123" -> "a b c 1 2 3") so the voice does not turn
    them into a word or a number
  * per-character mode uses a full-width comma, never SSML <break>

Punctuation names are wrapped in MARK_START/MARK_END while they travel through
`readable_chars`, so `build_body(char_by_char=True)` can keep a multi-character
name ("半角左括号") together instead of spelling it one character at a time.
"""

from __future__ import annotations

from typing import Dict, List

MARK_START = "\x02"
MARK_END = "\x03"

# Spoken names. Full-width/Chinese marks are unqualified; ASCII marks that also
# exist in a full-width form get a "半角" prefix, which is exactly what a
# proof-reader wants to hear.
PUNCTUATION_NAMES: Dict[str, str] = {
    # Chinese / full-width
    "，": "逗号",
    "。": "句号",
    "、": "顿号",
    "；": "分号",
    "：": "冒号",
    "？": "问号",
    "！": "叹号",
    "“": "左引号",
    "”": "右引号",
    "‘": "左单引号",
    "’": "右单引号",
    "（": "左括号",
    "）": "右括号",
    "《": "左书名号",
    "》": "右书名号",
    "【": "左方括号",
    "】": "右方括号",
    "〔": "左六角括号",
    "〕": "右六角括号",
    "「": "左直角引号",
    "」": "右直角引号",
    "『": "左双直角引号",
    "』": "右双直角引号",
    "〈": "左尖括号",
    "〉": "右尖括号",
    "…": "省略号",
    "—": "破折号",
    "～": "波浪号",
    "·": "间隔号",
    "％": "百分号",
    "＃": "井号",
    "＠": "at 符号",
    "＆": "和号",
    "＊": "星号",
    "＋": "加号",
    "－": "减号",
    "＝": "等号",
    "／": "斜杠",
    "＼": "反斜杠",
    "｜": "竖线",
    "＜": "小于号",
    "＞": "大于号",
    "＿": "下划线",
    "＾": "尖号",
    "￥": "人民币符号",
    "＄": "美元符号",
    "＂": "双引号",
    "＇": "单引号",
    # ASCII / half-width
    ",": "半角逗号",
    ".": "半角句号",
    ";": "半角分号",
    ":": "半角冒号",
    "?": "半角问号",
    "!": "半角叹号",
    '"': "半角双引号",
    "'": "半角单引号",
    "(": "半角左括号",
    ")": "半角右括号",
    "[": "半角左方括号",
    "]": "半角右方括号",
    "{": "半角左花括号",
    "}": "半角右花括号",
    "<": "半角小于号",
    ">": "半角大于号",
    "/": "半角斜杠",
    "\\": "半角反斜杠",
    "|": "半角竖线",
    "@": "半角 at 符号",
    "#": "半角井号",
    "$": "半角美元符号",
    "%": "半角百分号",
    "^": "半角尖号",
    "&": "半角和号",
    "*": "半角星号",
    "-": "半角减号",
    "_": "半角下划线",
    "=": "半角等号",
    "+": "半角加号",
    "~": "半角波浪号",
    "`": "反引号",
    "¥": "日元符号",
    "€": "欧元符号",
    "£": "英镑符号",
}


def is_ascii_alnum(ch: str) -> bool:
    return len(ch) == 1 and ch.isascii() and ch.isalnum()


def readable_chars(
    text: str,
    read_digits: bool = True,
    read_english: bool = True,
    read_punctuation: bool = False,
) -> str:
    out = ""
    last_name = ""
    for ch in text:
        if ch.isspace():
            # One word break between ASCII letters; no spaces around Chinese.
            if out and out[-1] != " " and out[-1].isascii() and out[-1].isalpha():
                out += " "
            last_name = ""
            continue
        if ch.isalnum():
            if ch.isascii():
                if ch.isalpha() and not read_english:
                    continue
                if ch.isdigit() and not read_digits:
                    continue
            out += ch
            last_name = ""
            continue
        if read_punctuation:
            name = PUNCTUATION_NAMES.get(ch)
            if name:
                # "……" / "——": say the name once, not twice.
                if name == last_name:
                    continue
                out += MARK_START + name + MARK_END
                last_name = name
    return out.strip()


def split_tokens(readable: str) -> List[str]:
    """Split into single characters, keeping marked punctuation names whole."""
    tokens: List[str] = []
    i = 0
    n = len(readable)
    while i < n:
        ch = readable[i]
        if ch == MARK_START:
            j = readable.find(MARK_END, i + 1)
            if j < 0:
                j = n
            tokens.append(readable[i + 1:j])
            i = j + 1
        else:
            tokens.append(ch)
            i += 1
    return tokens


def strip_marks(readable: str) -> str:
    return readable.replace(MARK_START, "").replace(MARK_END, "")


def build_body(readable: str, char_by_char: bool = False) -> str:
    if char_by_char:
        return "\uff0c".join(split_tokens(readable))
    readable = strip_marks(readable)
    out = []
    prev_ascii = False
    for ch in readable:
        ascii_alnum = is_ascii_alnum(ch)
        if ascii_alnum and prev_ascii:
            out.append(" ")
        out.append(ch)
        prev_ascii = ascii_alnum
    return "".join(out)


def ascii_only(text: str) -> bool:
    if not text:
        return False
    for ch in text:
        if not ch.isascii():
            return False
        if not (ch.isalnum() or ch == " "):
            return False
    return True
