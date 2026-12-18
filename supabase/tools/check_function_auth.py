#!/usr/bin/env python3
"""Every Edge Function states who may call it.

config.toml sets `verify_jwt = false` for every function, because each one checks its caller
itself through `withSupabase({ auth: ... })`: `"user"` for a signed-in session, `"secret:<name>"`
for a worker or a monitor holding a key. A function written without that wrapper would answer
anybody, and nothing else would notice. So each `index.ts` must call `withSupabase` with a literal
`auth` mode, and a function that is open to the internet (`auth: "none"`) must say why in the
same file with the marker below: it is reached by a vendor, and it verifies that vendor's
signature or shared secret before it reads or stores anything.

Usage: python supabase/tools/check_function_auth.py [supabase/functions]
"""

import re
import sys
from pathlib import Path

MARKER = "// auth: public (signature-verified)"
CALL = re.compile(r"\bwithSupabase\s*\(")
AUTH = re.compile(r"""\bauth\s*:\s*(?:"([^"]*)"|'([^']*)')""")
MODE = re.compile(r"^(?:user|none|secret:[a-z0-9_-]+)$")


def options(text: str, start: int) -> str | None:
    """The `{ ... }` literal that opens the call at `start`, or None when it is not a literal."""
    i = start
    while i < len(text) and text[i].isspace():
        i += 1
    if i >= len(text) or text[i] != "{":
        return None
    depth = 0
    for j in range(i, len(text)):
        if text[j] == "{":
            depth += 1
        elif text[j] == "}":
            depth -= 1
            if depth == 0:
                return text[i : j + 1]
    return None


def check_function(index: Path) -> list[str]:
    name = index.parent.name
    text = index.read_text(encoding="utf-8")
    # Comments may quote the wrapper; only code counts as calling it. The marker is a comment, so
    # it is looked for in the original text.
    code = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    # A line comment starts a line or follows a space or punctuation; `https://` inside a string
    # is preceded by a colon and survives.
    code = re.sub(r"(?m)(^|[\s;,(){}])//.*$", r"\1", code)
    calls = list(CALL.finditer(code))
    if not calls:
        return [f"{name}: index.ts never calls withSupabase({{ auth: ... }}), so it checks no caller"]
    problems = []
    public = False
    for call in calls:
        literal = options(code, call.end())
        found = AUTH.search(literal) if literal else None
        if not found:
            problems.append(f"{name}: withSupabase is called without a literal auth mode")
            continue
        mode = found.group(1) if found.group(1) is not None else found.group(2)
        if not MODE.match(mode):
            problems.append(f"{name}: unknown auth mode {mode!r}")
        elif mode == "none":
            public = True
    if public and MARKER not in text:
        problems.append(
            f"{name}: auth \"none\" answers anybody; verify the caller's signature in the handler "
            f"and say so with '{MARKER}'"
        )
    return problems


def check(functions_dir: Path) -> list[str]:
    problems = []
    for fn in sorted(p for p in functions_dir.iterdir() if p.is_dir() and not p.name.startswith((".", "_"))):
        index = fn / "index.ts"
        if index.exists():
            problems.extend(check_function(index))
    return problems


def main(argv: list[str]) -> int:
    functions_dir = Path(argv[1] if len(argv) > 1 else "supabase/functions")
    if not functions_dir.is_dir():
        print(f"no such directory: {functions_dir}", file=sys.stderr)
        return 2
    problems = check(functions_dir)
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        return 1
    count = sum(1 for p in functions_dir.iterdir() if (p / "index.ts").exists() and not p.name.startswith("_"))
    print(f"{count} functions, each states who may call it")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
