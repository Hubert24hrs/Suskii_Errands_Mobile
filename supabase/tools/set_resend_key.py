#!/usr/bin/env python3
"""Give the production project the key for the platform's own emails (ADR-0079), without showing it.

Only the owner runs this. It sets one Edge Function secret, RESEND_API_KEY. From then on a person whose
ID was approved or refused gets one short email. Without the key no such email goes out.

Nothing is changed unless all of these hold:
  - the project is the one GitHub's `production` environment deploys to, and it has been deployed;
  - Resend knows the key, and the key can ONLY send. A key that can do everything is refused.

The key travels in a private temporary file, never on a command line or the screen. Afterwards it can send
one test email to an address you type.

The way back: npx -y supabase@2.117.0 secrets unset RESEND_API_KEY --project-ref <ref>

Usage: python supabase/tools/set_resend_key.py
"""

import getpass
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from set_flutterwave_live_keys import PLACEHOLDER_HOOK, REPO, production_ref, secret_names  # noqa: E402

KEY = re.compile(r"re_[A-Za-z0-9_\-]{10,200}")
ADDRESS = re.compile(r"[^@\s]+@[^@\s]+\.[^@\s]+")
FROM = "Suskii <no-reply@suskiierrand.com>"
SUPPORT = "support@suskiierrand.com"
SITE = "https://app.suskiierrand.com/en"


def call(key, path, body=None, opener=urllib.request.urlopen):
    """(HTTP status, Resend's error name or '') or (None, why) when Resend cannot be reached."""
    request = urllib.request.Request(
        "https://api.resend.com" + path,
        data=None if body is None else json.dumps(body).encode("utf-8"),
        headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json",
                 "User-Agent": "suskii-key-check/1.0"},
        method="GET" if body is None else "POST",
    )
    try:
        with opener(request, timeout=30) as response:
            return response.status, ""
    except urllib.error.HTTPError as error:
        try:
            name = json.loads(error.read().decode("utf-8", "replace")).get("name")
        except (ValueError, AttributeError):
            name = None
        return error.code, name if isinstance(name, str) else ""
    except (urllib.error.URLError, OSError) as error:
        return None, type(error).__name__


def verdict(status, name):
    """'sends' (may only send), 'everything', 'unknown key', 'unreachable' or 'unclear'."""
    if status is None:
        return "unreachable"
    if status == 401 and name == "restricted_api_key":
        return "sends"
    if 200 <= status < 300:
        return "everything"
    if name in ("validation_error", "missing_api_key", "invalid_api_key") or status == 403:
        return "unknown key"
    return "unclear"


def ask_for_key(ask=getpass.getpass, check=call):
    for _ in range(3):
        key = ask("Paste the Resend key (starts with re_, it stays hidden), then press Enter: ").strip()
        if not KEY.fullmatch(key):
            print("That does not look like a Resend key. It starts with re_ . Please copy it again.")
            continue
        answer = verdict(*check(key, "/domains"))
        if answer == "sends":
            print("Good: Resend knows the key, and it can only send.")
            return key
        if answer == "everything":
            print("This key can do everything in your Resend account. Please delete it there and create one\n"
                  "that may only send (permission: Sending access), for the domain suskiierrand.com.")
        elif answer == "unknown key":
            print("Resend does not know this key. Please copy it again.")
        elif answer == "unreachable":
            print("Resend cannot be reached at the moment. Please check the internet and paste it again.")
        else:
            print("Resend gave an answer I do not know. Please paste the key again.")
    sys.exit("Nothing was changed.")


def test_email(key, address, send=call):
    status, name = send(key, "/emails", {
        "from": FROM, "to": [address], "reply_to": SUPPORT, "subject": "Your ID is approved",
        "text": "This is a test of Suskii's own emails. People whose ID was approved get this text:\n\n"
                "We checked your ID and approved it.\n\n"
                f"Open Suskii to go on: {SITE}/provider\n\n"
                f"Questions: {SUPPORT}",
    })
    return status is not None and 200 <= status < 300, name or str(status)


def main():
    ref = production_ref()
    if not ref:
        sys.exit("I could not read which project is the live one (is `gh` signed in?). Nothing was changed.")
    names = secret_names(ref)
    if names is None:
        sys.exit("I could not read the live project's settings. Nothing was changed.")
    if "SUSKII_ENV" not in names:
        sys.exit("This project has not been deployed yet. Nothing was changed.")
    print("This switches on the short email that tells a person their ID was approved or refused.")
    if "RESEND_API_KEY" in names:
        print("There is a key already. The new one takes its place.")
    key = ask_for_key()
    fd, env_file = tempfile.mkstemp(suffix=".env")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(f"RESEND_API_KEY={key}\n")
        r = subprocess.run(
            f'npx -y supabase@2.117.0 secrets set --project-ref {ref} --env-file "{env_file}"',
            shell=True, capture_output=True, text=True, encoding="utf-8", errors="replace", cwd=REPO,
            env=dict(os.environ, SEND_SMS_HOOK_SECRETS=PLACEHOLDER_HOOK),
        )
    finally:
        os.remove(env_file)
    if r.returncode != 0:
        sys.exit("Setting the key did not work. Nothing was changed.")
    print("Done: the live system has the key.")
    address = input("Your own email address for one test email (or press Enter to skip): ").strip()
    if ADDRESS.fullmatch(address):
        sent, why = test_email(key, address)
        print("The test email is on its way. Please look in your inbox, also under spam." if sent
              else f"The test email was not accepted ({why}). Please tell Claude this word.")
    print("Please copy any other text now, so that the key is no longer in the clipboard. You can close this window.")


if __name__ == "__main__":
    main()
