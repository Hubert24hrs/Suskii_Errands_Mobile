#!/usr/bin/env python3
"""Fail when user-facing copy uses a dash as punctuation (owner brief, 2026-12-01).

Suskii's copy is written with commas, full stops and colons. An em dash or an en dash anywhere
in a string file fails, and so does a hyphen with a space on each side inside a string. A hyphen
inside a word ("e-mail", "drop-off", "18+") is fine, and so is a list bullet at the start of a
line in a store changelog.

The files checked are the ones a person reads: the app's ARB files (English and Pidgin), the
three websites' dictionaries, and the Play and App Store metadata. Code, comments in code and
documentation are not copy and are not checked.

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


def find_problems(root: Path) -> list[str]:
    problems: list[str] = []
    for globs, check in (
        (ARB_GLOBS, check_arb),
        (DICTIONARY_GLOBS, check_dictionary),
        (STORE_GLOBS, check_store),
        (CONTENT_GLOBS, check_content),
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
