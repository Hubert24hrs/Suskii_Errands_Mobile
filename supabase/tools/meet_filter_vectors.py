#!/usr/bin/env python3
"""Keep pgTAP 75 in step with the Meet contact-filter vectors.

`contracts/v1/fixtures/meet/contact_filter_cases.json` is the one list of vectors that the
database filter (`private.meet_screen_text`), the Dart mock and the TypeScript mock all run. pgTAP
cannot read a file at test time (`pg_read_file` needs a superuser and a path on the server, and CI
has neither), so this script writes the vectors into
`supabase/tests/database/75_meet_contact_filter_test.sql` between two marker lines, and
`--check` (run in backend-db.yaml, and by `test_meet_filter_vectors.py`) fails when the two have
drifted apart.

The SQL it writes is pure ASCII: every other character is a `U&'...'` escape, because a migration
or test holding the characters themselves fails to load under a non-UTF-8 client encoding (the
zero-width joiner's tail byte has no WIN1252 mapping; review of PR #121).

    python supabase/tools/meet_filter_vectors.py [ROOT] [--write | --check]
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

FIXTURE = Path("contracts/v1/fixtures/meet/contact_filter_cases.json")
TEST_FILE = Path("supabase/tests/database/75_meet_contact_filter_test.sql")
BEGIN = "-- BEGIN GENERATED VECTORS (python supabase/tools/meet_filter_vectors.py --write)"
END = "-- END GENERATED VECTORS"


def sql_text(value: str | None) -> str:
    """A string literal that is ASCII on the page and exactly `value` in the database."""
    if value is None:
        return "NULL"
    plain = all(32 <= ord(ch) < 127 for ch in value)
    if plain:
        return "'" + value.replace("'", "''") + "'"
    out = []
    for ch in value:
        code = ord(ch)
        if ch == "'":
            out.append("''")
        elif ch == "\\":
            out.append("\\\\")
        elif 32 <= code < 127:
            out.append(ch)
        elif code <= 0xFFFF:
            out.append("\\%04X" % code)
        else:
            out.append("\\+%06X" % code)
    return "U&'" + "".join(out) + "'"


def generate(data: dict) -> str:
    lines = [BEGIN]
    lines.append(f"-- {len(data['cases'])} vectors and {len(data['sequences'])} sequences from "
                 f"{FIXTURE.as_posix()} (version {data['version']}).")
    lines.append("INSERT INTO vectors (id, surface, body, action, category) VALUES")
    rows = []
    for case in data["cases"]:
        expect = case["expect"]
        rows.append("  ({}, {}, {}, {}, {})".format(
            sql_text(case["id"]), sql_text(case["surface"]), sql_text(case["text"]),
            sql_text(expect["action"]), sql_text(expect["category"])))
    lines.append(",\n".join(rows) + ";")
    lines.append("INSERT INTO sequence_steps (id, step, surface, sender, after_minutes, body, action, "
                 "category) VALUES")
    rows = []
    for seq in data["sequences"]:
        for n, step in enumerate(seq["steps"], start=1):
            expect = step["expect"]
            rows.append("  ({}, {}, {}, {}, {}, {}, {}, {})".format(
                sql_text(seq["id"]), n, sql_text(seq["surface"]), sql_text(step["sender"]),
                int(step["after_minutes"]), sql_text(step["text"]), sql_text(expect["action"]),
                sql_text(expect["category"])))
    lines.append(",\n".join(rows) + ";")
    lines.append(END)
    return "\n".join(lines) + "\n"


def splice(test_sql: str, block: str) -> str:
    start = test_sql.index(BEGIN)
    end = test_sql.index(END, start) + len(END)
    if test_sql[end:end + 1] == "\n":
        end += 1
    return test_sql[:start] + block + test_sql[end:]


def current_block(test_sql: str) -> str:
    start = test_sql.index(BEGIN)
    end = test_sql.index(END, start) + len(END)
    return test_sql[start:end] + "\n"


def main(argv: list[str]) -> int:
    args = [a for a in argv if not a.startswith("--")]
    root = Path(args[0]) if args else Path(".")
    write = "--write" in argv
    data = json.loads((root / FIXTURE).read_text(encoding="utf-8"))
    test_path = root / TEST_FILE
    test_sql = test_path.read_text(encoding="utf-8")
    block = generate(data)
    if write:
        updated = splice(test_sql, block)
        if updated != test_sql:
            test_path.write_text(updated, encoding="utf-8", newline="\n")
            print(f"meet_filter_vectors: wrote {TEST_FILE.as_posix()}")
        else:
            print("meet_filter_vectors: already in step")
        return 0
    if current_block(test_sql) != block:
        print(f"meet_filter_vectors: {TEST_FILE.as_posix()} is out of step with "
              f"{FIXTURE.as_posix()}; run python supabase/tools/meet_filter_vectors.py --write")
        return 1
    print(f"meet_filter_vectors: {len(data['cases'])} vectors and "
          f"{len(data['sequences'])} sequences in step")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
