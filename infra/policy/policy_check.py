#!/usr/bin/env python3
"""Project policy checks that generic scanners do not know about.

Each rule comes from a decision already recorded in the repository:

  P1  ADR-0010      rejected client packages never enter a manifest or lockfile
  P2  ADR-0002      user-facing copy never calls held funds "escrow"
  P3  CLAUDE.md     no server secret or service-role credential in client code, and no
                    workflow that writes a credential down or feeds a server secret into a
                    client build
  P4  PRD SH-02/25  no READ_CONTACTS / READ_SMS / RECEIVE_SMS Android permissions
                    (Contact Picker and SMS Retriever make them unnecessary; Play policy)
  P5  CLAUDE.md     no key material anywhere in the repository: workflows, scripts, config,
                    tests and docs included (a committed key is leaked wherever it sits)

Runs on the whole repository, including Kimi Code's apps and packages: it reports, it never
edits. Prints GitHub annotations and exits 1 on any finding. Standard library only.

Usage: python infra/policy/policy_check.py [repo_root]
"""

from __future__ import annotations

import base64
import json
import os
import re
import sys
from dataclasses import dataclass
from pathlib import Path

SKIP_DIRS = {
    ".git", ".dart_tool", "build", "node_modules", ".terraform", ".next", "Pods",
    ".gradle", "ephemeral", ".symlinks", "spikes", ".venv", "__pycache__", ".open-next", ".wrangler",
}

BANNED_PACKAGES = {
    "flutterwave_standard": "ADR-0010: use a server-created hosted checkout link",
    "app_device_integrity": "ADR-0010: use a thin platform channel verified by the device-integrity function",
    "background_locator_2": "ADR-0010: use flutter_foreground_task + geolocator (spike S-04)",
    "prembly_identity_kyc": "ADR-0010: Smile ID per ADR-0005",
    "flutter_background_geolocation": "ADR-0010: paid licence; only after spike S-04 and client approval",
}
MANIFEST_NAMES = {"pubspec.yaml", "pubspec.lock", "package.json", "package-lock.json", "pnpm-lock.yaml", "yarn.lock"}

COPY_SUFFIXES = {".arb"}
COPY_JSON_DIR_HINTS = ("locales", "messages", "i18n", "l10n")
ESCROW = re.compile(r"\bescrow", re.IGNORECASE)

CLIENT_ROOTS = ("apps", "packages")
WORKFLOW_DIR = (".github", "workflows")
# What ships inside an app or a website: secret names matter here and only here.
CLIENT_SUFFIXES = {
    ".dart", ".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs", ".html", ".json", ".yaml", ".yml", ".env",
    ".xml", ".plist", ".xcconfig", ".swift", ".kt", ".properties", ".gradle", ".kts",
}
# Text a person or a build reads: code, config, scripts, markup and docs. Key material is looked
# for in all of it.
SCANNED_SUFFIXES = {
    ".dart", ".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs", ".json", ".yaml", ".yml", ".env", ".xml",
    ".plist", ".xcconfig", ".swift", ".kt", ".properties", ".gradle", ".kts", ".sh", ".bash", ".toml",
    ".html", ".py", ".sql", ".tf", ".tfvars", ".md", ".txt", ".ini", ".cfg", ".conf", ".example",
}


def _service_role_claims() -> str:
    """`"role":"service_role"` as it appears base64-encoded inside a JWT, at each of the three byte
    alignments the claim can have in a payload; a real Supabase key has it at one a single literal
    misses. Built here rather than written out, so this file does not match itself."""
    claim = b'"role":"service_role"'
    variants = []
    for skip in range(3):
        encoded = base64.b64encode(b"\x00" * skip + claim).decode()
        # Only the characters the claim alone decides: past the bits of the bytes before it, and
        # short of the last partial character, which the byte after it also shapes.
        first = -(-skip * 8 // 6)
        last = (skip + len(claim)) * 8 // 6
        variants.append(encoded[first:last])
    # JWTs are base64url, where `+` and `/` are written `-` and `_`.
    return "|".join(re.escape(v).replace("\\+", "[+-]").replace("/", "[/_]") for v in variants)


# Key material: a value that is itself a credential. Looked for in every scanned file in the
# repository, because a key in a workflow, a script or a test fixture is as leaked as one in an
# app. gitleaks scans the history; this runs on every pull request in seconds.
KEY_MATERIAL = [
    (re.compile(r"sb_secret_[A-Za-z0-9_-]{10,}"), "Supabase secret API key"),
    (re.compile(r"FLWSECK(_TEST)?-[A-Za-z0-9]{8,}"), "Flutterwave secret key"),
    (re.compile(r"\bsk_(live|test)_[A-Za-z0-9]{16,}"), "Paystack or Stripe secret key"),
    (re.compile(r"\bsk_[A-Za-z0-9]{20,}"), "RevenueCat secret API key"),
]
WEBHOOK_SECRET = re.compile(r"whsec_([A-Za-z0-9+/]{20,}={0,2})")
# A JWT's header and payload are base64url JSON objects, so both begin `eyJ`. The payload is
# decoded and its role read: client code and workflows may carry the anon key and nothing else.
JWT = re.compile(r"\beyJ[A-Za-z0-9_-]{5,}\.(eyJ[A-Za-z0-9_-]{5,})\.[A-Za-z0-9_-]*")
# The same claim found without decoding, for a payload not written as one dotted token (split
# across strings or lines).
SERVICE_ROLE_CLAIM = re.compile(_service_role_claims())
# A PEM private key is several lines; one counts when its body follows the header, not when a
# test assembles one from a key it generated.
PRIVATE_KEY = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----(?:\\n|\s)+[A-Za-z0-9+/]{40,}")

# Names that are right on a server and wrong in an app (client roots, shipping files only; a
# build script there may name the service role in order to refuse it).
CLIENT_SECRET_NAMES = [
    (re.compile(r"service_role", re.IGNORECASE), "Supabase service role reference"),
    (re.compile(r"SUPABASE_SECRET_KEYS?"), "Supabase secret key variable"),
]
# In a workflow: a value that ends up in a client build, taken from a secret whose name says it
# is a server one. The anon key from a secret named for it is fine.
CLIENT_BOUND_FROM_SERVER_SECRET = re.compile(
    r"(NEXT_PUBLIC_[A-Z0-9_]*|SUPABASE_ANON_KEY|--dart-define[= ][A-Za-z0-9_]+=)\s*:?\s*"
    r"[\"']?\$\{\{\s*secrets\.([A-Z0-9_]*(?:SERVICE|SECRET)[A-Z0-9_]*)"
)


def jwt_role(payload: str) -> str | None:
    """The `role` claim of a JWT payload segment, or None when it has none or does not decode."""
    try:
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
    except ValueError:
        return None
    role = claims.get("role") if isinstance(claims, dict) else None
    return role if isinstance(role, str) else None


def is_placeholder_signing_secret(encoded: str) -> bool:
    """A Standard Webhooks secret is random bytes. A documented stand-in decodes to readable text
    that calls itself a placeholder (`ci-only-placeholder-…`), or to one repeated byte (an older
    example's all-zero key). Anything else counts as a real secret."""
    try:
        raw = base64.b64decode(encoded + "=" * (-len(encoded) % 4), validate=True)
    except ValueError:
        return False
    if len(set(raw)) <= 1:
        return True
    return all(32 <= b < 127 for b in raw) and "placeholder" in raw.decode("ascii").lower()


def key_material(line: str, *, any_jwt_role: bool) -> list[str]:
    """Credentials on one line. With any_jwt_role, a JWT with any role but anon counts (client code
    and workflows); without it only service_role does, since tests elsewhere mint user tokens."""
    labels = [label for pattern, label in KEY_MATERIAL if pattern.search(line)]
    labels += ["webhook signing secret" for match in WEBHOOK_SECRET.finditer(line)
               if not is_placeholder_signing_secret(match.group(1))]
    decoded_service_role = False
    for match in JWT.finditer(line):
        role = jwt_role(match.group(1))
        decoded_service_role = decoded_service_role or role == "service_role"
        if role is not None and (role == "service_role" or (any_jwt_role and role != "anon")):
            labels.append(f"JWT carrying the {role} role")
    if not decoded_service_role and SERVICE_ROLE_CLAIM.search(line):
        labels.append("service_role claim of a JWT")
    return labels


FORBIDDEN_ANDROID_PERMISSIONS = {
    "android.permission.READ_CONTACTS": "PRD SH-25: use the Android Contact Picker",
    "android.permission.READ_SMS": "PRD SH-02: use the SMS Retriever API",
    "android.permission.RECEIVE_SMS": "PRD SH-02: use the SMS Retriever API",
}


@dataclass(frozen=True)
class Finding:
    rule: str
    path: str
    line: int
    message: str

    def annotation(self) -> str:
        return f"::error file={self.path},line={self.line},title={self.rule}::{self.message}"


def iter_files(root: Path):
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
        for name in filenames:
            yield Path(dirpath) / name


def read_lines(path: Path) -> list[str]:
    try:
        return path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return []


def check_banned_packages(root: Path, path: Path) -> list[Finding]:
    if path.name not in MANIFEST_NAMES:
        return []
    findings = []
    for number, line in enumerate(read_lines(path), start=1):
        for package, reason in BANNED_PACKAGES.items():
            if re.search(rf"(^|[\s\"'/]){re.escape(package)}([\"':\s]|$)", line):
                findings.append(Finding("P1-banned-package", rel(root, path), number, f"{package} is not allowed ({reason})"))
    return findings


def is_copy_file(root: Path, path: Path) -> bool:
    relative = path.relative_to(root)
    if not relative.parts or relative.parts[0] not in CLIENT_ROOTS:
        return False
    if path.suffix in COPY_SUFFIXES:
        return True
    return path.suffix == ".json" and any(hint in relative.parts for hint in COPY_JSON_DIR_HINTS)


def check_escrow(root: Path, path: Path) -> list[Finding]:
    if not is_copy_file(root, path):
        return []
    return [
        Finding("P2-escrow-copy", rel(root, path), number,
                'User-facing copy must say funds are "held by Suskii", never "escrow" (ADR-0002)')
        for number, line in enumerate(read_lines(path), start=1)
        if ESCROW.search(line)
    ]


def is_scanned(path: Path) -> bool:
    return path.suffix in SCANNED_SUFFIXES or path.name.startswith(".env") or path.name == "Dockerfile"


def is_client_code(root: Path, path: Path) -> bool:
    parts = path.relative_to(root).parts
    return bool(parts) and parts[0] in CLIENT_ROOTS


def is_workflow(root: Path, path: Path) -> bool:
    return path.relative_to(root).parts[:2] == WORKFLOW_DIR and path.suffix in {".yaml", ".yml"}


def private_key_lines(path: Path) -> list[int]:
    text = "\n".join(read_lines(path))
    return [text.count("\n", 0, match.start()) + 1 for match in PRIVATE_KEY.finditer(text)]


def check_client_secrets(root: Path, path: Path) -> list[Finding]:
    if not is_client_code(root, path) or not is_scanned(path):
        return []
    ships = path.suffix in CLIENT_SUFFIXES or path.name.startswith(".env")
    findings = []
    for number, line in enumerate(read_lines(path), start=1):
        labels = [label for pattern, label in CLIENT_SECRET_NAMES if ships and pattern.search(line)]
        for label in labels + key_material(line, any_jwt_role=True):
            findings.append(Finding("P3-client-secret", rel(root, path), number,
                                    f"{label} in client code: clients use only the publishable key"))
    for number in private_key_lines(path):
        findings.append(Finding("P3-client-secret", rel(root, path), number,
                                "private key in client code: clients use only the publishable key"))
    return findings


def check_workflow_secrets(root: Path, path: Path) -> list[Finding]:
    if not is_workflow(root, path):
        return []
    findings = []
    for number, line in enumerate(read_lines(path), start=1):
        for label in key_material(line, any_jwt_role=True):
            findings.append(Finding("P3-workflow-secret", rel(root, path), number,
                                    f"{label} written into a workflow: reference a secret instead"))
        for match in CLIENT_BOUND_FROM_SERVER_SECRET.finditer(line):
            findings.append(Finding("P3-workflow-secret", rel(root, path), number,
                                    f"{match.group(1).rstrip('=: ')} takes secrets.{match.group(2)}: a client "
                                    "build may only receive public values"))
    for number in private_key_lines(path):
        findings.append(Finding("P3-workflow-secret", rel(root, path), number,
                                "private key written into a workflow: reference a secret instead"))
    return findings


def check_key_material(root: Path, path: Path) -> list[Finding]:
    # Client code and workflows are P3's, which hold them to the stricter rule.
    if is_client_code(root, path) or is_workflow(root, path) or not is_scanned(path):
        return []
    findings = []
    for number, line in enumerate(read_lines(path), start=1):
        for label in key_material(line, any_jwt_role=False):
            findings.append(Finding("P5-key-material", rel(root, path), number,
                                    f"{label} committed: keys live in the platform's secret store"))
    for number in private_key_lines(path):
        findings.append(Finding("P5-key-material", rel(root, path), number,
                                "private key committed: keys live in the platform's secret store"))
    return findings


def check_android_permissions(root: Path, path: Path) -> list[Finding]:
    if path.name != "AndroidManifest.xml":
        return []
    findings = []
    for number, line in enumerate(read_lines(path), start=1):
        for permission, reason in FORBIDDEN_ANDROID_PERMISSIONS.items():
            if permission in line:
                findings.append(Finding("P4-android-permission", rel(root, path), number, f"{permission} is not allowed ({reason})"))
    return findings


def rel(root: Path, path: Path) -> str:
    return path.relative_to(root).as_posix()


CHECKS = (check_banned_packages, check_escrow, check_client_secrets, check_workflow_secrets, check_key_material,
          check_android_permissions)


def run(root: Path) -> list[Finding]:
    findings: list[Finding] = []
    for path in iter_files(root):
        for check in CHECKS:
            findings.extend(check(root, path))
    return sorted(findings, key=lambda f: (f.path, f.line, f.rule))


def main(argv: list[str]) -> int:
    root = Path(argv[1] if len(argv) > 1 else ".").resolve()
    findings = run(root)
    for finding in findings:
        print(finding.annotation())
    print(f"policy_check: {len(findings)} finding(s)")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
