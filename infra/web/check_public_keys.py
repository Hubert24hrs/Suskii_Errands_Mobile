#!/usr/bin/env python3
"""Keeps secret Supabase keys out of the public web builds (web-deploy.yaml).

    check_public_keys.py key NAME    the environment variable NAME holds a key a browser may
                                     have: a publishable key (sb_publishable_...) or a JWT
                                     whose role is anon
    check_public_keys.py scan DIR    no file under DIR holds a secret key (sb_secret_...) or a
                                     JWT whose role is service_role

Everything NEXT_PUBLIC_ is inlined into JavaScript that every visitor downloads, so a secret key
put in the wrong GitHub secret would be published by the next deploy. Neither command prints a
key or any part of one: a failure names the variable or the file, never the value.
"""

from __future__ import annotations

import base64
import binascii
import json
import os
import re
import sys
from pathlib import Path

# The literal prefix also appears in supabase-js itself (it tells the two key formats apart), so
# only the prefix followed by a key's worth of characters counts.
SECRET_KEY = re.compile(rb"sb_secret_[A-Za-z0-9_-]{20,}")
# A JWT's header and payload are base64url JSON objects, so each begins "eyJ" ('{"').
JSON_SEGMENT = re.compile(rb"eyJ[A-Za-z0-9_-]{16,}")


def segment_role(segment: bytes) -> str | None:
    """The `role` claim of one base64url JSON segment, or None when it is not one."""
    try:
        decoded = base64.urlsafe_b64decode(segment + b"=" * (-len(segment) % 4))
        payload = json.loads(decoded)
    except (binascii.Error, ValueError):
        return None
    role = payload.get("role") if isinstance(payload, dict) else None
    return role if isinstance(role, str) else None


def check_key(name: str) -> int:
    value = os.environ.get(name, "").strip()
    if not value:
        print(f"::error::{name} is empty")
        return 1
    if value.startswith("sb_secret_"):
        print(f"::error::{name} holds a secret API key; the web apps take the publishable key")
        return 1
    if value.startswith("sb_publishable_"):
        return 0
    parts = value.split(".")
    role = segment_role(parts[1].encode()) if len(parts) == 3 else None
    if role == "anon":
        return 0
    if role == "service_role":
        print(f"::error::{name} holds the service_role key; the web apps take the anon key")
    else:
        print(f"::error::{name} is neither a publishable key nor a JWT whose role is anon")
    return 1


def scan(root: Path) -> int:
    if not root.is_dir():
        print(f"::error::{root} is not a directory")
        return 1
    found = 0
    for path in sorted(p for p in root.rglob("*") if p.is_file()):
        data = path.read_bytes()
        if SECRET_KEY.search(data):
            print(f"::error::{path} contains a secret API key (sb_secret_)")
            found += 1
        if any(segment_role(m.group(0)) == "service_role" for m in JSON_SEGMENT.finditer(data)):
            print(f"::error::{path} contains a JWT whose role is service_role")
            found += 1
    if found == 0:
        print(f"{root}: no secret keys")
    return 1 if found else 0


def main(argv: list[str]) -> int:
    if len(argv) == 3 and argv[1] == "key":
        return check_key(argv[2])
    if len(argv) == 3 and argv[1] == "scan":
        return scan(Path(argv[2]))
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
