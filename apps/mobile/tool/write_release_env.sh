#!/usr/bin/env bash
# Writes build/env/<env>.json for a release: config/env/<env>.json with the environment's
# public client values (SUPABASE_URL, SUPABASE_ANON_KEY, SENTRY_DSN, GOOGLE_MAPS_API_KEY, the four
# FIREBASE_* push identifiers, the Google sign-in client IDs and the RevenueCat public SDK keys)
# from the workflow's secrets. The Fastfile prefers this file over the committed one.
#
# A staging or prod build without a backend would be the mock app (AppConfig.usesMockBackend)
# shipped to a store, so this refuses to write one. Nothing here is a secret in the security
# sense: these values end up in the app binary, as every public client key does. That is why
# SUPABASE_ANON_KEY must be the publishable key (sb_publishable_..., or a JWT whose role is
# anon): anything else is refused, and the key is never printed. A staging or prod build
# without SENTRY_DSN is allowed but warned about, because its crashes would go unseen.
#
# A prod build is also refused when either RevenueCat key is a Test Store key (test_...). The
# Test Store is for debug builds (RB-20); a store build carrying one would not sell through
# Google Play or the App Store. As with the Supabase key, the value is never printed.
#
#   SUPABASE_URL=... SUPABASE_ANON_KEY=... tool/write_release_env.sh prod
set -euo pipefail

env="${1:?usage: write_release_env.sh dev|staging|prod}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
src="$here/config/env/$env.json"
out="$here/build/env/$env.json"
test -f "$src" || { echo "no define file for '$env'"; exit 1; }

if [ "$env" != dev ]; then
  for v in SUPABASE_URL SUPABASE_ANON_KEY; do
    test -n "${!v:-}" || { echo "$v is empty: a $env build would run on the mock backend"; exit 1; }
  done
  case "$SUPABASE_URL" in https://*) ;; *) echo "SUPABASE_URL must be https for $env"; exit 1 ;; esac
  test -n "${SENTRY_DSN:-}" ||
    echo "::warning::SENTRY_DSN is empty: this $env build will not report crashes"
fi

mkdir -p "$(dirname "$out")"
python3 - "$src" "$out" "$env" <<'PY'
import base64, json, os, sys
src, out, env = sys.argv[1], sys.argv[2], sys.argv[3]


def jwt_role(key):
    parts = key.split(".")
    if len(parts) != 3:
        return None
    try:
        payload = base64.urlsafe_b64decode(parts[1] + "=" * (-len(parts[1]) % 4))
        claims = json.loads(payload)
    except Exception:
        return None
    return claims.get("role") if isinstance(claims, dict) else None


anon_key = os.environ.get("SUPABASE_ANON_KEY", "").strip()
if anon_key and not (anon_key.startswith("sb_publishable_") or jwt_role(anon_key) == "anon"):
    sys.exit("SUPABASE_ANON_KEY is not the publishable (anon) key; an app must never carry "
             "a secret or service_role key. Refusing to write the define file.")

# The address and the key are two GitHub settings written one after the other
# (supabase/tools/set_app_backend.py), so a switch that stops halfway pairs one project's address
# with another's key: an app that signs nobody in. A project's Auth API answers 200 only to a key
# of its own. The key travels in a header, never on a command line or in the log.
url = os.environ.get("SUPABASE_URL", "").strip().rstrip("/")
if env != "dev" and url and anon_key:
    import urllib.error
    import urllib.request

    req = urllib.request.Request(f"{url}/auth/v1/settings", headers={"apikey": anon_key})
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            status = resp.status
    except urllib.error.HTTPError as e:
        status = e.code
    except (urllib.error.URLError, TimeoutError) as e:
        sys.exit(f"SUPABASE_URL did not answer ({getattr(e, 'reason', e)}); a {env} build must reach "
                 "its backend. Refusing to write the define file.")
    if status != 200:
        sys.exit(f"SUPABASE_URL's Auth API refused SUPABASE_ANON_KEY (HTTP {status}): the address and "
                 "the key belong to different projects, which a half-finished set_app_backend.py run "
                 "leaves behind. Run it again. Refusing to write the define file.")

defines = json.load(open(src))
for key in ("SUPABASE_URL", "SUPABASE_ANON_KEY", "SENTRY_DSN", "GOOGLE_MAPS_API_KEY",
            "FIREBASE_ANDROID_API_KEY", "FIREBASE_ANDROID_APP_ID", "FIREBASE_MESSAGING_SENDER_ID",
            "FIREBASE_PROJECT_ID", "GOOGLE_WEB_CLIENT_ID", "GOOGLE_IOS_CLIENT_ID",
            "REVENUECAT_ANDROID_KEY", "REVENUECAT_IOS_KEY"):
    value = os.environ.get(key, "")
    if value:
        defines[key] = value

# Checked after the merge, so a key committed to config/env/prod.json is caught as well.
if env == "prod":
    for key in ("REVENUECAT_ANDROID_KEY", "REVENUECAT_IOS_KEY"):
        if str(defines.get(key) or "").strip().startswith("test_"):
            sys.exit(f"{key} is a RevenueCat Test Store key (test_...); a prod build must carry "
                     "the store's public SDK key. Refusing to write the define file.")
json.dump(defines, open(out, "w"), indent=2)
PY
echo "wrote $out"
