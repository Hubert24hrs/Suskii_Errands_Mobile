#!/usr/bin/env python3
"""Put the production project's payments in Flutterwave LIVE mode, without showing a key anywhere.

After this runs, customers are charged real money and providers are paid real money. Run it only
when Flutterwave has approved the business for live payments and the owner has decided to switch
(docs/HANDOVER.md section 8, row 4).

It sets three Edge Function secrets together: FLW_SECRET_KEY (the live secret key), FLW_SECRET_HASH
(the webhook secret hash) and FLW_ALLOW_LIVE=true, the switch without which the functions refuse a
live key (ADR-0034 decision 7). The values travel in a private temporary file, never on a command
line or the screen.

Nothing is changed unless all of these hold:
  - the project is the one GitHub's `production` environment deploys to;
  - production has been deployed there (the project has SUSKII_ENV);
  - the project has no FLW_ALLOW_TEST_IN_PRODUCTION secret;
  - you type the project ref again, and then GO LIVE;
  - the key is a live secret key (FLWSECK-...) and Flutterwave accepts it.

Test keys go through set_flutterwave_keys.py, which refuses a live key for the same reason this
script refuses a test key.

Afterwards, on the Flutterwave dashboard in LIVE mode, Settings -> Webhooks:
  URL          https://<ref>.supabase.co/functions/v1/payments-webhook/flutterwave
  Secret hash  paste it: this script leaves a newly made one on the clipboard
and save.

Usage: python supabase/tools/set_flutterwave_live_keys.py <supabase-project-ref>
"""

import getpass
import json
import os
import re
import secrets
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from set_flutterwave_keys import HASH, PLACEHOLDER_HOOK, REPO, flutterwave_accepts, to_clipboard  # noqa: E402

GH_REPO = "Hubert24hrs/Suskii_Errands_Mobile"
LIVE_KEY = re.compile(r"FLWSECK-[A-Za-z0-9_\-]{8,200}")
TEST_SWITCH = "FLW_ALLOW_TEST_IN_PRODUCTION"
PHRASE = "GO LIVE"


def key_kind(key):
    """What was pasted: 'live', 'test', 'public', 'empty' or 'other'."""
    if not key:
        return "empty"
    # Before the live pattern on purpose: a test key must never be taken for a live one.
    if key.startswith("FLWSECK_TEST"):
        return "test"
    if key.startswith("FLWPUBK"):
        return "public"
    return "live" if LIVE_KEY.fullmatch(key) else "other"


def wrong_project(ref, production_ref):
    """Why this ref may not get live keys, or None when it is the production project."""
    if not production_ref:
        return ("Could not read which project GitHub's production environment deploys to "
                "(is `gh` signed in?). Nothing was changed.")
    if ref != production_ref:
        return ("This is not the production project: GitHub's production environment deploys to a "
                "different one, and live keys go on production only. Nothing was changed.")
    return None


def unsafe_secrets(names):
    """Why the project's function secrets rule out live mode, or None. `names` is a set, or None."""
    if names is None:
        return "Could not list the project's function secrets. Nothing was changed."
    if "SUSKII_ENV" not in names:
        return ("Production has not been deployed to this project yet (it has no SUSKII_ENV). "
                "Run deploy-production first (RB-14). Nothing was changed.")
    if TEST_SWITCH in names:
        return (f"{TEST_SWITCH} is set on this project. It lets a test key answer for real "
                "payments, so remove it first. Nothing was changed.")
    return None


def names_from(data):
    """The secret names in the CLI's JSON, which is a bare list or {"secrets": [...]}."""
    items = data.get("secrets") if isinstance(data, dict) else data
    if not isinstance(items, list):
        return None
    return {item.get("name") for item in items if isinstance(item, dict)}


def env_file_text(key, secret_hash):
    return f"FLW_SECRET_KEY={key}\nFLW_SECRET_HASH={secret_hash}\nFLW_ALLOW_LIVE=true\n"


def production_ref():
    r = subprocess.run(
        f"gh api repos/{GH_REPO}/environments/production/variables/SUPABASE_PROJECT_REF --jq .value",
        shell=True, capture_output=True, text=True, cwd=REPO,
    )
    value = r.stdout.strip()
    return value if r.returncode == 0 and re.fullmatch(r"[a-z]{20}", value) else ""


def secret_names(ref):
    # Names only: the CLI returns a digest beside each name, and nothing here reads it.
    r = subprocess.run(
        f"npx -y supabase@2.117.0 secrets list --project-ref {ref} -o json",
        shell=True, capture_output=True, text=True, encoding="utf-8", errors="replace", cwd=REPO,
        env=dict(os.environ, SEND_SMS_HOOK_SECRETS=PLACEHOLDER_HOOK),
    )
    start = min([i for i in (r.stdout.find("["), r.stdout.find("{")) if i >= 0], default=-1)
    if r.returncode != 0 or start < 0:
        return None
    try:
        return names_from(json.JSONDecoder().raw_decode(r.stdout[start:])[0])
    except ValueError:
        return None


def ask_for_live_key():
    for attempt in range(3):
        key = getpass.getpass("Flutterwave LIVE secret key (FLWSECK-..., hidden): ").strip()
        kind = key_kind(key)
        if kind == "live":
            return key
        if kind == "test":
            sys.exit("That is a TEST key. This script only sets live keys; nothing was changed.")
        if kind == "public":
            print("That is the PUBLIC key. On the same page, copy the SECRET key (it starts with FLWSECK-).")
        elif kind == "empty":
            print("Nothing was pasted. Right-click in this window (or Ctrl+V) to paste, then press Enter.")
        else:
            print("That does not look like a Flutterwave live secret key (FLWSECK-...).")
        if attempt < 2:
            print("Try again.")
    sys.exit("Nothing was changed.")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    ref = sys.argv[1]
    if not re.fullmatch(r"[a-z]{20}", ref):
        sys.exit("project ref must be 20 lowercase letters")

    why = wrong_project(ref, production_ref()) or unsafe_secrets(secret_names(ref))
    if why:
        sys.exit(why)

    print(f"This switches {ref} to Flutterwave LIVE mode: real charges and real payouts.")
    if input("Type the project ref again to continue: ").strip() != ref:
        sys.exit("That does not match. Nothing was changed.")
    if input(f"Type {PHRASE} to confirm: ").strip() != PHRASE:
        sys.exit("Nothing was changed.")

    key = ask_for_live_key()
    accepted, detail = flutterwave_accepts(key)
    if accepted is False:
        sys.exit(f"Flutterwave refused the key ({detail}). Copy it again from Settings -> API keys "
                 "in live mode. Nothing was changed.")
    if accepted is None:
        # A wrong key in production fails every payment, so an unchecked one needs a second yes.
        print(f"Could not reach Flutterwave to check the key ({detail}).")
        if input("Type CONTINUE to set it unchecked, or press Enter to stop: ").strip() != "CONTINUE":
            sys.exit("Nothing was changed.")
    else:
        print("Flutterwave accepted the key.")

    typed = getpass.getpass("Webhook secret hash: press Enter to make a new one, or paste the one "
                            "already on your live dashboard (hidden): ").strip()
    made = not typed
    secret_hash = typed or secrets.token_hex(24)
    if not HASH.fullmatch(secret_hash):
        sys.exit("The secret hash may use letters, digits, '-' and '_' only (16 to 128 characters). "
                 "Nothing was changed.")

    fd, env_file = tempfile.mkstemp(suffix=".env")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(env_file_text(key, secret_hash))
        r = subprocess.run(
            f'npx -y supabase@2.117.0 secrets set --project-ref {ref} --env-file "{env_file}"',
            shell=True, capture_output=True, text=True, encoding="utf-8", errors="replace", cwd=REPO,
            env=dict(os.environ, SEND_SMS_HOOK_SECRETS=PLACEHOLDER_HOOK),
        )
    finally:
        os.remove(env_file)
    if r.returncode != 0:
        sys.exit(f"Setting the secrets failed (exit {r.returncode}):\n{r.stderr.strip()[-600:]}")
    print(f"FLW_SECRET_KEY, FLW_SECRET_HASH and FLW_ALLOW_LIVE set on {ref}. Its payments are live.")

    print("\nNow on the Flutterwave dashboard, in LIVE mode: Settings -> Webhooks")
    print(f"  URL:          https://{ref}.supabase.co/functions/v1/payments-webhook/flutterwave")
    if made and to_clipboard(secret_hash):
        print("  Secret hash:  paste it from the clipboard (Ctrl+V); it was just made and copied there")
    elif made:
        print("  Secret hash:  the clipboard was not available. Run this again and paste a hash you choose")
        print("                into both places instead.")
    else:
        print("  Secret hash:  the one you pasted, which should already be there")
    print("\nBefore anybody is told the app takes payments (docs/HANDOVER.md section 8):")
    print("  - whitelist the production relay's IP for transfers on the live dashboard (RB-04);")
    print("  - route each country's pack to Flutterwave (RB-08);")
    print("  - make one small real payment and payout in each country.")


if __name__ == "__main__":
    main()
