#!/usr/bin/env python3
"""Give a Supabase project Flutterwave's TEST-mode keys (ADR-0034), without showing them anywhere.

Asks for the test secret key with hidden input, makes a webhook secret hash (or takes the one you
already set on the dashboard), checks the key with Flutterwave over HTTPS, and sets FLW_SECRET_KEY
and FLW_SECRET_HASH as the project's Edge Function secrets. The values travel in a private temporary
file, never on a command line or the screen. A live key is refused: going live is a separate,
deliberate decision (FLW_ALLOW_LIVE, RB-02), not something a pasted key should do.

Afterwards, on the Flutterwave dashboard in TEST mode, Settings -> Webhooks:
  URL          https://<ref>.supabase.co/functions/v1/payments-webhook/flutterwave
  Secret hash  paste it: this script leaves a newly made one on the clipboard
and save.

Usage: python supabase/tools/set_flutterwave_keys.py <supabase-project-ref>
"""

import getpass
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

REPO = str(Path(__file__).resolve().parents[2])
# The CLI validates all of config.toml; this is the public placeholder CI uses, not a real secret.
PLACEHOLDER_HOOK = "v1,whsec_Y2ktb25seS1wbGFjZWhvbGRlci1ub3QtYS1zZWNyZXQ="
TEST_KEY = re.compile(r"FLWSECK_TEST-[A-Za-z0-9_\-]{8,200}")
HASH = re.compile(r"[A-Za-z0-9_\-]{16,128}")


def to_clipboard(text):
    for command in (["clip"], ["pbcopy"], ["xclip", "-selection", "clipboard"]):
        if shutil.which(command[0]):
            return subprocess.run(command, input=text.encode("ascii"), check=False).returncode == 0
    return False


def flutterwave_accepts(key):
    request = urllib.request.Request(
        "https://api.flutterwave.com/v3/banks/NG",
        headers={"Authorization": f"Bearer {key}", "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            body = json.loads(response.read().decode("utf-8") or "{}")
            return response.status == 200 and body.get("status") == "success", f"HTTP {response.status}"
    except urllib.error.HTTPError as e:
        # Only Flutterwave's own JSON answer is a refusal; an HTML page is its CDN's bot check,
        # which says nothing about the key.
        if "json" in (e.headers.get("content-type") or ""):
            return False, f"HTTP {e.code}"
        return None, f"HTTP {e.code} from the CDN, not the API"
    except (urllib.error.URLError, TimeoutError) as e:
        return None, f"no answer ({e.__class__.__name__})"


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    ref = sys.argv[1]
    if not re.fullmatch(r"[a-z]{20}", ref):
        sys.exit("project ref must be 20 lowercase letters")

    key = ""
    for attempt in range(3):
        key = getpass.getpass("Flutterwave TEST secret key (FLWSECK_TEST-..., hidden): ").strip()
        if key.startswith("FLWSECK-"):
            sys.exit("That is a LIVE key. This script only sets test keys; nothing was changed.")
        if TEST_KEY.fullmatch(key):
            break
        if key.startswith("FLWPUBK"):
            print("That is the PUBLIC key. On the same page, copy the SECRET key (it starts with FLWSECK_TEST-).")
        elif key.startswith("FLWSECK_TEST"):
            print("That looks like the ENCRYPTION key. Copy the SECRET key (FLWSECK_TEST- with a dash).")
        elif not key:
            print("Nothing was pasted. Right-click in this window (or Ctrl+V) to paste, then press Enter.")
        else:
            print("That does not look like a Flutterwave test secret key (FLWSECK_TEST-...).")
        if attempt < 2:
            print("Try again.")
    else:
        sys.exit("Nothing was changed.")

    accepted, detail = flutterwave_accepts(key)
    if accepted is False:
        sys.exit(f"Flutterwave refused the key ({detail}). Copy it again from Settings -> API keys in test mode.")
    print("Flutterwave accepted the key." if accepted else f"Could not reach Flutterwave to check the key ({detail}); continuing.")

    typed = getpass.getpass("Webhook secret hash: press Enter to make a new one, or paste the one already on your dashboard (hidden): ").strip()
    made = not typed
    secret_hash = typed or secrets.token_hex(24)
    if not HASH.fullmatch(secret_hash):
        sys.exit("The secret hash may use letters, digits, '-' and '_' only (16 to 128 characters). Nothing was changed.")

    fd, env_file = tempfile.mkstemp(suffix=".env")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(f"FLW_SECRET_KEY={key}\nFLW_SECRET_HASH={secret_hash}\n")
        r = subprocess.run(
            f'npx -y supabase@2.117.0 secrets set --project-ref {ref} --env-file "{env_file}"',
            shell=True, capture_output=True, text=True, encoding="utf-8", errors="replace", cwd=REPO,
            env=dict(os.environ, SEND_SMS_HOOK_SECRETS=PLACEHOLDER_HOOK),
        )
    finally:
        os.remove(env_file)
    if r.returncode != 0:
        sys.exit(f"Setting the secrets failed (exit {r.returncode}):\n{r.stderr.strip()[-600:]}")
    print(f"FLW_SECRET_KEY and FLW_SECRET_HASH set on {ref}.")

    print("\nNow on the Flutterwave dashboard, in TEST mode: Settings -> Webhooks")
    print(f"  URL:          https://{ref}.supabase.co/functions/v1/payments-webhook/flutterwave")
    if made and to_clipboard(secret_hash):
        print("  Secret hash:  paste it from the clipboard (Ctrl+V); it was just made and copied there")
    elif made:
        print("  Secret hash:  the clipboard was not available. Run this again and paste a hash you choose")
        print("                into both places instead.")
    else:
        print("  Secret hash:  the one you pasted, which should already be there")
    print("Then save. Nothing secret was printed.")


if __name__ == "__main__":
    main()
