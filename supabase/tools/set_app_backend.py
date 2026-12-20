#!/usr/bin/env python3
"""Point an app build at a Supabase project without copying a key by hand.

Reads the project's publishable key with the Supabase CLI, proves it against that project's Auth
API, and only then sets the backend address and the key in the GitHub environments named on the
command line. Prints status lines only: the key is public by design, but a key copied from the
wrong project builds an app that signs nobody in, and this is the check against that.

Usage: python supabase/tools/set_app_backend.py <supabase-project-ref> <github-env> [<github-env> ...]

  prod, staging, dev   the mobile builds (mobile-release): secrets SUPABASE_URL and
                       SUPABASE_ANON_KEY
  web-production       the websites (web-deploy): variables NEXT_PUBLIC_SUPABASE_URL and
                       NEXT_PUBLIC_SUPABASE_FUNCTIONS_URL, secret NEXT_PUBLIC_SUPABASE_ANON_KEY

Each target is refused unless the project is the one the deploy pipeline sends that environment's
backend to: SUPABASE_PROJECT_REF of `production` for prod and web-production, of `staging` and
`dev` for theirs. Nothing is read from the project before that check passes.
"""

import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path

# supabase/tools/<this file>: the CLI must run where supabase/config.toml is.
REPO = str(Path(__file__).resolve().parents[2])
GH_REPO = "Hubert24hrs/Suskii_Errands_Mobile"
# The CLI validates all of config.toml; this is the public placeholder CI uses, not a real secret.
PLACEHOLDER_HOOK = "v1,whsec_Y2ktb25seS1wbGFjZWhvbGRlci1ub3QtYS1zZWNyZXQ="
PUBLISHABLE = re.compile(r"sb_publishable_[A-Za-z0-9_\-]{10,200}")
# App environment -> the deploy environment whose backend it must talk to.
TARGETS = {"prod": "production", "staging": "staging", "dev": "dev", "web-production": "production"}


def find_publishable(data):
    """The project's publishable key, or '' when the list holds none. Never a secret or a JWT."""
    if isinstance(data, dict):
        data = next((v for v in data.values() if isinstance(v, list)), [])
    items = data if isinstance(data, list) else []
    found = [i for i in items if isinstance(i, dict)
             and i.get("type") == "publishable" and PUBLISHABLE.fullmatch(str(i.get("api_key") or ""))]
    # A project may hold several; `default` is the one every new project is created with.
    found.sort(key=lambda i: i.get("name") != "default")
    return found[0]["api_key"] if found else ""


def wrong_backend(ref, target, deploy_ref):
    """None when `target` may be pointed at `ref`, otherwise why not."""
    deploy_env = TARGETS[target]
    if not deploy_ref:
        return (f"Could not read SUPABASE_PROJECT_REF of the GitHub environment '{deploy_env}'. "
                "Nothing was changed.")
    if ref != deploy_ref:
        return (f"'{target}' must talk to the project that '{deploy_env}' deploys to, and that is not "
                f"{ref}. Nothing was changed.")
    return None


def settings_for(ref, target, key):
    """(kind, name, value) for each value `target` needs. Only the key is set as a secret's input."""
    url = f"https://{ref}.supabase.co"
    if target == "web-production":
        return [("variable", "NEXT_PUBLIC_SUPABASE_URL", url),
                ("variable", "NEXT_PUBLIC_SUPABASE_FUNCTIONS_URL", f"{url}/functions/v1"),
                ("secret", "NEXT_PUBLIC_SUPABASE_ANON_KEY", key)]
    return [("secret", "SUPABASE_URL", url), ("secret", "SUPABASE_ANON_KEY", key)]


def deploy_ref(deploy_env):
    r = subprocess.run(
        f"gh api repos/{GH_REPO}/environments/{deploy_env}/variables/SUPABASE_PROJECT_REF --jq .value",
        shell=True, capture_output=True, text=True,
    )
    return r.stdout.strip() if r.returncode == 0 else ""


def publishable_key(ref):
    r = subprocess.run(
        f"npx -y supabase@2.117.0 projects api-keys --project-ref {ref} -o json",
        shell=True, capture_output=True, text=True, cwd=REPO,
        env=dict(os.environ, SEND_SMS_HOOK_SECRETS=PLACEHOLDER_HOOK),
    )
    start = min([i for i in (r.stdout.find("["), r.stdout.find("{")) if i >= 0], default=-1)
    if r.returncode != 0 or start < 0:
        # stderr only: stdout is the key list.
        sys.exit(f"listing API keys failed (exit {r.returncode}):\n{r.stderr.strip()[-800:]}")
    return find_publishable(json.loads(r.stdout[start:]))


def auth_accepts(ref, key):
    """(True, detail) when the project's Auth API takes the key, (False, detail) otherwise."""
    req = urllib.request.Request(f"https://{ref}.supabase.co/auth/v1/settings", headers={"apikey": key})
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return resp.status == 200, f"HTTP {resp.status}"
    except urllib.error.HTTPError as e:
        return False, f"HTTP {e.code}"
    except (urllib.error.URLError, TimeoutError) as e:
        return False, f"no answer ({e})"


def set_value(target, kind, name, value):
    """None once set, otherwise why not. The reason never carries the value."""
    if kind == "variable":
        # An address, not a key: it is the one value that may appear on a command line.
        s = subprocess.run(
            f'gh variable set {name} --env {target} --repo {GH_REPO} --body "{value}"',
            shell=True, capture_output=True,
        )
    else:
        s = subprocess.run(
            f"gh secret set {name} --env {target} --repo {GH_REPO}",
            shell=True, input=value.encode(), capture_output=True,
        )
    if s.returncode != 0:
        return f"setting {name} in '{target}' failed:\n{s.stderr.decode(errors='replace').strip()}"
    return None


def half_switched(target, ref, done, failed):
    """What a failure after the first write leaves behind, and the way out of it.

    GitHub sets one value per call, so the address and the key cannot change together. A build
    started now would pair one project's address with another's key; write_release_env.sh and
    web-deploy refuse that pairing, and running this again finishes the switch.
    """
    return (f"'{target}' is HALF-SWITCHED: {', '.join(done)} now point at {ref}, {failed} does not. "
            "Do not start a build for it. Run this same command again until it prints Done; every "
            "step is safe to repeat.")


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    ref, targets = sys.argv[1], sys.argv[2:]
    if not re.fullmatch(r"[a-z]{20}", ref):
        sys.exit("project ref must be 20 lowercase letters")
    unknown = [t for t in targets if t not in TARGETS]
    if unknown:
        sys.exit(f"unknown environment {unknown[0]!r}: use one of {', '.join(TARGETS)}")
    for target in targets:
        problem = wrong_backend(ref, target, deploy_ref(TARGETS[target]))
        if problem:
            sys.exit(problem)

    key = publishable_key(ref)
    if not key:
        sys.exit(f"no publishable key in {ref}; create one under Settings → API Keys. Nothing was changed.")
    print(f"Found the publishable key for {ref} ({len(key)} characters).")

    accepted, detail = auth_accepts(ref, key)
    if not accepted:
        sys.exit(f"the project's Auth API did not accept the key ({detail}). Nothing was changed.")
    print(f"The project's Auth API accepted the key ({detail}).")

    for target in targets:
        done = []
        for kind, name, value in settings_for(ref, target, key):
            problem = set_value(target, kind, name, value)
            if problem:
                sys.exit(f"{problem}\n\n{half_switched(target, ref, done, name)}" if done else problem)
            done.append(name)
            print(f"{name} set in '{target}'.")
    print("Done. A build made from here on talks to this project; builds already made do not change.")


if __name__ == "__main__":
    main()
