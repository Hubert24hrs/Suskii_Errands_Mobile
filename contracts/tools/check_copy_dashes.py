#!/usr/bin/env python3
"""Fail when user-facing copy uses a dash as punctuation (owner brief, 2026-12-01).

Suskii's copy is written with commas, full stops and colons. An em dash or an en dash anywhere
in a string file fails, and so does a hyphen with a space on each side inside a string. A hyphen
inside a word ("e-mail", "drop-off", "18+") is fine, and so is a list bullet at the start of a
line in a store changelog.

The files checked are the ones a person reads: the app's ARB files (English and Pidgin), the
three websites' dictionaries, and the Play and App Store metadata. Copy is also hard-coded in
widgets and pages (a range separator, an aria-label), so the app's Dart and the two public
websites' TSX are checked as well: an em or en dash fails in a string literal or in JSX text, and
a spaced hyphen fails in a string literal. Comments are not copy and are skipped, and so are the
few literals in CODE_ALLOWED, which are developer messages or patterns rather than words for a
person. Documentation is not checked.

Usage: check_copy_dashes.py <repo root>
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

DASHES = re.compile(r"[—–]")
SPACED_HYPHEN = re.compile(r"\S - \S")
STRING = re.compile(r"""'(?:[^'\\\n]|\\.)*'|"(?:[^"\\\n]|\\.)*"|`(?:[^`\\]|\\.)*`""")

ARB_GLOBS = ("packages/suskii_l10n/lib/l10n/*.arb",)
DICTIONARY_GLOBS = (
    "apps/web-customer/src/lib/i18n/*.ts",
    "apps/web-marketing/src/lib/i18n/*.ts",
    "apps/web-admin/src/lib/i18n.ts",
)
STORE_GLOBS = ("apps/mobile/fastlane/metadata/**/*.txt",)
# Long-form pages (the legal pages) whose comments cite documents by title: strings only.
CONTENT_GLOBS = ("apps/web-marketing/src/content/*.ts",)
# Dart in the app and TSX in the two public websites. web-admin is Kimi's internal console and
# still uses "—" as an empty-cell placeholder; that is listed for Kimi in PR 139's HANDOFF entry.
CODE_GLOBS = (
    "apps/mobile/lib/**/*.dart",
    "apps/web-customer/src/app/**/*.tsx",
    "apps/web-customer/src/components/**/*.tsx",
    "apps/web-marketing/src/app/**/*.tsx",
    "apps/web-marketing/src/components/**/*.tsx",
)
# (path suffix, a fragment of the literal): not words for a person, so a dash is not punctuation.
CODE_ALLOWED: tuple[tuple[str, str], ...] = ()
TRIPLE_QUOTES = ("'''", '"""')
BLOCK_COMMENT = re.compile(r"/\*.*?\*/", re.S)
LINE_COMMENT = re.compile(r"^[ \t]*//.*$", re.M)


def _line_of(text: str, needle: str) -> int:
    index = text.find(needle)
    return text.count("\n", 0, index) + 1 if index >= 0 else 0


def check_arb(path: Path, text: str) -> list[str]:
    problems = []
    data = json.loads(text)
    for key, value in data.items():
        if isinstance(value, dict):
            value = value.get("description", "")
        if not isinstance(value, str):
            continue
        if DASHES.search(value) or (not key.startswith("@") and SPACED_HYPHEN.search(value)):
            problems.append(f"{path}:{_line_of(text, json.dumps(key))}: {key}: {value}")
    return problems


def check_dictionary(path: Path, text: str) -> list[str]:
    problems = []
    for number, line in enumerate(text.split("\n"), start=1):
        if DASHES.search(line):
            problems.append(f"{path}:{number}: {line.strip()}")
            continue
        for match in STRING.finditer(line):
            if SPACED_HYPHEN.search(match.group(0)):
                problems.append(f"{path}:{number}: {line.strip()}")
                break
    return problems


def check_store(path: Path, text: str) -> list[str]:
    problems = []
    for number, line in enumerate(text.split("\n"), start=1):
        body = line.lstrip()
        if body.startswith(("- ", "* ", "• ")):
            body = body[2:]
        if DASHES.search(body) or SPACED_HYPHEN.search(body):
            problems.append(f"{path}:{number}: {line.strip()}")
    return problems


def check_content(path: Path, text: str) -> list[str]:
    problems = []
    code = LINE_COMMENT.sub("", BLOCK_COMMENT.sub(lambda m: "\n" * m.group(0).count("\n"), text))
    for match in STRING.finditer(code):
        literal = match.group(0)
        if DASHES.search(literal) or SPACED_HYPHEN.search(literal):
            number = code.count("\n", 0, match.start()) + 1
            problems.append(f"{path}:{number}: {literal[:120]}")
    return problems


def _skip_braces(text: str, i: int) -> int:
    """Index just past the "}" that closes the "{" at i (an interpolation's code)."""
    depth = 0
    for j in range(i, len(text)):
        if text[j] == "{":
            depth += 1
        elif text[j] == "}":
            depth -= 1
            if depth == 0:
                return j + 1
    return len(text)


def _without_interpolation(literal: str) -> str:
    out, i = [], 0
    while i < len(literal):
        if literal.startswith("${", i):
            i = _skip_braces(literal, i + 1)
            out.append("x")
            continue
        out.append(literal[i])
        i += 1
    return "".join(out)


def _code_tokens(text: str):
    """Yield (kind, start, token) for each string literal ("string") and each stretch of code or
    JSX text outside strings and comments ("code"), in Dart or TSX.

    A deliberately small lexer. Triple-quoted Dart strings and template literals may span lines;
    other strings end at the line, so an apostrophe in JSX text cannot swallow the rest of the
    file. "//" right after a colon is a URL in JSX text, not a comment."""
    i, n, code_start = 0, len(text), 0
    while i < n:
        if text.startswith("//", i) and not (i > 0 and text[i - 1] == ":"):
            if code_start < i:
                yield "code", code_start, text[code_start:i]
            j = text.find("\n", i)
            i = code_start = n if j < 0 else j
            continue
        if text.startswith("/*", i):
            if code_start < i:
                yield "code", code_start, text[code_start:i]
            j = text.find("*/", i + 2)
            i = code_start = n if j < 0 else j + 2
            continue
        quote = text[i]
        if quote in "'\"`":
            if code_start < i:
                yield "code", code_start, text[code_start:i]
            close = text[i : i + 3] if text[i : i + 3] in TRIPLE_QUOTES else quote
            multiline = len(close) == 3 or quote == "`"
            j = i + len(close)
            while j < n:
                if text[j] == "\\":
                    j += 2
                    continue
                if text.startswith("${", j):
                    j = _skip_braces(text, j + 1)
                    continue
                if text.startswith(close, j):
                    j += len(close)
                    break
                if text[j] == "\n" and not multiline:
                    break
                j += 1
            yield "string", i, text[i:j]
            i = code_start = j
            continue
        i += 1
    if code_start < n:
        yield "code", code_start, text[code_start:]


def check_code(path: Path, text: str) -> list[str]:
    problems = []
    posix = path.as_posix()
    lines = text.split("\n")
    for kind, start, token in _code_tokens(text):
        # A spaced hyphen inside an interpolation is arithmetic ("${n - 1}"), not punctuation.
        dash = DASHES.search(token)
        if not dash and not (
            kind == "string" and SPACED_HYPHEN.search(_without_interpolation(token))
        ):
            continue
        if any(posix.endswith(suffix) and fragment in token for suffix, fragment in CODE_ALLOWED):
            continue
        number = text.count("\n", 0, start + (dash.start() if dash else 0)) + 1
        problems.append(f"{path}:{number}: {lines[number - 1].strip()[:120]}")
    return problems


def find_problems(root: Path) -> list[str]:
    problems: list[str] = []
    for globs, check in (
        (ARB_GLOBS, check_arb),
        (DICTIONARY_GLOBS, check_dictionary),
        (STORE_GLOBS, check_store),
        (CONTENT_GLOBS, check_content),
        (CODE_GLOBS, check_code),
    ):
        for pattern in globs:
            for path in sorted(root.glob(pattern)):
                text = path.read_text(encoding="utf-8")
                problems.extend(check(path.relative_to(root), text))
    return problems


def main(argv: list[str]) -> int:
    root = Path(argv[1] if len(argv) > 1 else ".")
    problems = find_problems(root)
    for problem in problems:
        print(problem)
    if problems:
        print(
            f"\n{len(problems)} line(s) use a dash as punctuation. Rewrite each with a comma, a full stop, "
            "a colon or two sentences (and 'to' for a range); do not just delete the dash."
        )
        return 1
    print("copy: no dashes used as punctuation")
    return 0


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.exit(main(sys.argv))
