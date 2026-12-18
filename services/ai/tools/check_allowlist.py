#!/usr/bin/env python3
"""Enforce the AI tool allowlist (`docs/plan/ai-design.md` section 4.2).

The design states the containment structurally rather than as a prompt:

    the AI service's database client is generated from an allowlist file, and a CI test fails
    if the generated client exposes any function not on it.

There is no generated client yet - the FastAPI service needs Vertex AI and GCP billing - so this
checks the allowlist itself against the migrations, which is the half that can be true today and
the half that goes stale first, and the concierge Edge Function's code against the allowlist.
Four rules:

1. Every allowed function exists. An allowlist naming a function nobody wrote is a promise the
   service cannot keep, and the failure would arrive at runtime in front of a user.
2. Nothing is on both lists.
3. Every denied function exists too. This is the rule that earns its place: a denial naming a
   function that has been renamed has stopped protecting anything, and looks exactly like a
   denial that works.
4. The concierge calls only what `allow.concierge` names (security pass 2026-12-18, AI.11). Every
   file the deployed function reaches from its index.ts is read, and each `.rpc("...")` or
   `.meter("...")` must name an allowed function. A call whose name is not written out is a
   finding anywhere but the binding in index.ts, which forwards the name the handler chose: a
   name built at runtime is one this file cannot see.

Run: python services/ai/tools/check_allowlist.py [repo_root]
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

FUNCTION_RE = re.compile(r"CREATE (?:OR REPLACE )?FUNCTION public\.(\w+)\s*\(")
DROP_RE = re.compile(r"DROP FUNCTION public\.(\w+)\s*\(")

# What a deployed function bundles: its index.ts and every local file that reaches, as in
# supabase/tools/check_function_imports.py.
IMPORT_RE = re.compile(r"""(?:^|[\s;])(?:import|export)\b[^'"]*?\bfrom\s*['"]([^'"]+)['"]"""
                       r"""|(?:^|[\s;])import\s*['"]([^'"]+)['"]"""
                       r"""|\bimport\(\s*['"]([^'"]+)['"]\s*\)""", re.M)
CALL_RE = re.compile(r"\.(rpc|meter)\s*(?:<[^<>()]*>\s*)?\(\s*(?:([\"'`])(\w+)\2)?")
CONCIERGE = Path("supabase") / "functions" / "concierge"
BINDING = CONCIERGE / "index.ts"


def declared_functions(root: Path) -> set[str]:
    """Every `public.` function the migrations leave behind, in order."""
    live: set[str] = set()
    for path in sorted((root / "supabase" / "migrations").glob("*.sql")):
        src = path.read_text(encoding="utf-8")
        # A DROP followed by a CREATE in the same file is a signature change, not a removal, so
        # the CREATEs are applied after the DROPs of that file.
        for name in DROP_RE.findall(src):
            live.discard(name)
        for name in FUNCTION_RE.findall(src):
            live.add(name)
    return live


def strip_comments(src: str) -> str:
    """Comments can mention a call; a doc example is not one."""
    src = re.sub(r"/\*.*?\*/", "", src, flags=re.S)
    return re.sub(r"(?m)^\s*//.*$", "", src)


def deployed_files(root: Path, index: Path) -> list[Path]:
    seen: set[Path] = set()
    queue = [(root / index).resolve()]
    while queue:
        f = queue.pop()
        if f in seen or not f.exists():
            continue
        seen.add(f)
        for m in IMPORT_RE.finditer(strip_comments(f.read_text(encoding="utf-8"))):
            spec = next(g for g in m.groups() if g)
            if spec.startswith((".", "/")):
                queue.append((f.parent / spec).resolve())
    return sorted(seen)


def concierge_calls(root: Path, allowed: set[str]) -> tuple[int, list[str]]:
    """Rule 4: how many calls the concierge's code makes, and the ones it may not make."""
    binding = (root / BINDING).resolve()
    count, findings = 0, []
    for path in deployed_files(root, BINDING):
        rel = path.relative_to(root).as_posix()
        for m in CALL_RE.finditer(strip_comments(path.read_text(encoding="utf-8"))):
            count += 1
            name = m.group(3)
            if name is None:
                if path != binding:
                    findings.append(
                        f"{rel} calls .{m.group(1)}() with a name that is not written out - "
                        "the allowlist cannot see what it reaches"
                    )
            elif name not in allowed:
                findings.append(
                    f"{rel} calls {name}, which allow.concierge does not name - "
                    "allow it on purpose or call something that is allowed"
                )
    return count, findings


def main(argv: list[str]) -> int:
    root = Path(argv[1] if len(argv) > 1 else ".").resolve()
    spec = json.loads((root / "services" / "ai" / "tools" / "allowlist.json").read_text("utf-8"))

    allow: dict[str, str] = {}
    for surface, names in spec["allow"].items():
        for name in names:
            allow[name] = surface
    deny = set(spec["deny"])
    live = declared_functions(root)

    findings: list[str] = []

    for name, surface in sorted(allow.items()):
        if name not in live:
            findings.append(
                f"{name} is allowed for the {surface} but no migration creates it - "
                "the service would fail at runtime, in front of somebody"
            )

    for name in sorted(deny):
        if name not in live:
            findings.append(
                f"{name} is denied but no migration creates it - a denial that names nothing "
                "has stopped protecting anything, usually because the function was renamed"
            )

    both = sorted(set(allow) & deny)
    for name in both:
        findings.append(f"{name} is on both the allow and deny lists, so the file says nothing")

    calls, call_findings = concierge_calls(root, set(spec["allow"]["concierge"]))
    findings.extend(call_findings)
    # A scan that finds nothing is a scan looking in the wrong place, not a clean result.
    if calls == 0:
        findings.append(f"found no database calls under {CONCIERGE.as_posix()} - rule 4 checked nothing")

    for f in findings:
        print(f"::error file=services/ai/tools/allowlist.json::{f}")

    print(
        f"check_allowlist: {len(allow)} allowed, {len(deny)} denied, "
        f"{calls} concierge call(s), {len(findings)} finding(s)"
    )
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
