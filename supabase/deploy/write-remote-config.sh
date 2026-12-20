#!/usr/bin/env bash
# Appends a [remotes.deploy] block to supabase/config.toml for the project being deployed, so
# `supabase config push` sends that project's own values instead of the local-stack defaults
# (hook URL on host.docker.internal, 127.0.0.1 site URL, CAPTCHA off, phone sign-in on).
#
# The block is generated in CI rather than committed because the CLI rejects a remote whose
# project_id is not a real 20-letter project ref, which would break every local `supabase start`.
#
# Required env: SUPABASE_PROJECT_REF, SITE_URL
# Optional env: ADDITIONAL_REDIRECT_URLS (comma-separated; each https, http on localhost or
#   127.0.0.1 only, or the app's suskii:// scheme, and never a wildcard host),
#   SUPABASE_AUTH_CAPTCHA_ENABLED (true turns CAPTCHA on, and then needs
#   SUPABASE_AUTH_CAPTCHA_SECRET; off otherwise, because CAPTCHA on refuses every sign-in from an
#   app that does not send a token yet), SUPABASE_AUTH_CAPTCHA_SECRET,
#   GOOGLE_CLIENT_IDS (comma-separated, web client first), GOOGLE_SKIP_NONCE_CHECK (true when an
#   iOS client ID is listed), SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET (web OAuth only),
#   APPLE_CLIENT_IDS (comma-separated bundle IDs, plus the Services ID for web),
#   SUPABASE_AUTH_EXTERNAL_APPLE_SECRET (web OAuth only)
# Native sign-in (signInWithIdToken) needs only the client IDs; secrets are for the web OAuth
# flow (supabase.com/docs/guides/auth/social-login/auth-google and auth-apple, checked 2026-09-17).
# Secrets referenced (resolved by the CLI from the environment at push time):
#   SEND_SMS_HOOK_SECRETS, SUPABASE_AUTH_CAPTCHA_SECRET, SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET,
#   SUPABASE_AUTH_EXTERNAL_APPLE_SECRET
#
# One-time codes: the email code lives ten minutes and verification attempts are limited per IP
# ([auth.email] otp_expiry and [auth.rate_limit] token_verifications, both CLI 2.117 keys).
#
# Phone sign-in is off on every deployed project (owner, 2026-12-20): sign-in is email and
# password, or Google (Apple on iOS). [auth.sms] enable_signup = false does it, because in CLI
# 2.117 that key is Auth's whole phone provider switch and not only sign-up (pkg/config/auth.go:
# ExternalPhoneEnabled = EnableSignup), so it turns off both sign-up and sign-in by phone number.
# The base config.toml still declares phone on, but the local stack never had it: `supabase start`
# turns phone login off whenever no built-in SMS provider is enabled ([auth.sms.twilio] and the
# others are all off; it warns "no SMS provider is enabled. Disabling phone login"), so local
# development and CI already run without it. `config push` sends the declared value as it is, so
# this override is what turns phone off on a hosted project.
set -euo pipefail

CONFIG="${1:-supabase/config.toml}"
: "${SUPABASE_PROJECT_REF:?SUPABASE_PROJECT_REF is required}"
: "${SITE_URL:?SITE_URL is required}"

if ! [[ "$SUPABASE_PROJECT_REF" =~ ^[a-z]{20}$ ]]; then
  echo "SUPABASE_PROJECT_REF must be a 20-letter project ref" >&2
  exit 1
fi
if ! [[ "$SITE_URL" =~ ^https:// ]]; then
  echo "SITE_URL must be https" >&2
  exit 1
fi
if grep -q '^\[remotes\.deploy\]' "$CONFIG"; then
  echo "[remotes.deploy] already present in $CONFIG" >&2
  exit 1
fi

if [ -n "${GOOGLE_CLIENT_IDS:-}" ] &&
   ! [[ "$GOOGLE_CLIENT_IDS" =~ ^[A-Za-z0-9-]+\.apps\.googleusercontent\.com(,[A-Za-z0-9-]+\.apps\.googleusercontent\.com)*$ ]]; then
  echo "GOOGLE_CLIENT_IDS must be comma-separated *.apps.googleusercontent.com client IDs, web first" >&2
  exit 1
fi
if [ -n "${GOOGLE_SKIP_NONCE_CHECK:-}" ] && ! [[ "$GOOGLE_SKIP_NONCE_CHECK" =~ ^(true|false)$ ]]; then
  echo "GOOGLE_SKIP_NONCE_CHECK must be true or false" >&2
  exit 1
fi
if [ -n "${APPLE_CLIENT_IDS:-}" ] && ! [[ "$APPLE_CLIENT_IDS" =~ ^[A-Za-z0-9.-]+(,[A-Za-z0-9.-]+)*$ ]]; then
  echo "APPLE_CLIENT_IDS must be comma-separated bundle or Services IDs" >&2
  exit 1
fi
if [ -n "${GOOGLE_CLIENT_IDS:-}" ] && [ -z "${APPLE_CLIENT_IDS:-}" ]; then
  # Spec platform rule: Sign in with Apple wherever Google sign-in is offered.
  echo "::warning::Google sign-in is enabled without Sign in with Apple (spec platform rule for iOS)"
fi

captcha_enabled="${SUPABASE_AUTH_CAPTCHA_ENABLED:-false}"
if ! [[ "$captcha_enabled" =~ ^(true|false)$ ]]; then
  echo "SUPABASE_AUTH_CAPTCHA_ENABLED must be true or false" >&2
  exit 1
fi
if [ "$captcha_enabled" = true ] && [ -z "${SUPABASE_AUTH_CAPTCHA_SECRET:-}" ]; then
  echo "SUPABASE_AUTH_CAPTCHA_ENABLED is true but SUPABASE_AUTH_CAPTCHA_SECRET is not set" >&2
  exit 1
fi
if [ "$captcha_enabled" = false ] && [ -n "${SUPABASE_AUTH_CAPTCHA_SECRET:-}" ]; then
  echo "CAPTCHA secret present but SUPABASE_AUTH_CAPTCHA_ENABLED is not true: CAPTCHA stays off"
fi

no_toml_breakers='^[^"\\[:space:]]+$'
if [ -n "${ADDITIONAL_REDIRECT_URLS:-}" ] && ! [[ "$ADDITIONAL_REDIRECT_URLS" =~ $no_toml_breakers ]]; then
  echo "ADDITIONAL_REDIRECT_URLS must be comma-separated URLs without quotes or spaces" >&2
  exit 1
fi
# Where Auth may send a user with a code or a session in the URL. A wildcard host would match a
# stranger's site on the same platform, so a host is always written out.
redirect_allowed() {
  [[ "$1" =~ ^https://[^/*?#]+(/.*)?$ ]] ||
    [[ "$1" =~ ^http://(localhost|127\.0\.0\.1)(:[0-9]+)?(/.*)?$ ]] ||
    [[ "$1" =~ ^suskii://.*$ ]]
}
if [ -n "${ADDITIONAL_REDIRECT_URLS:-}" ]; then
  # The extra comma keeps an empty entry ("a,,b" or a trailing comma) in the list, so it is refused.
  IFS=',' read -r -a redirect_list <<< "$ADDITIONAL_REDIRECT_URLS,"
  for url in "${redirect_list[@]}"; do
    if ! redirect_allowed "$url"; then
      echo "ADDITIONAL_REDIRECT_URLS: '$url' is not https, http on localhost, or suskii://" >&2
      exit 1
    fi
  done
fi

redirects="[]"
if [ -n "${ADDITIONAL_REDIRECT_URLS:-}" ]; then
  redirects="[$(printf '%s' "$ADDITIONAL_REDIRECT_URLS" | awk -F',' '{for (i = 1; i <= NF; i++) printf "%s\"%s\"", (i > 1 ? ", " : ""), $i}')]"
fi

{
  echo ""
  echo "# ---- generated by supabase/deploy/write-remote-config.sh; never committed ----"
  echo "[remotes.deploy]"
  echo "project_id = \"$SUPABASE_PROJECT_REF\""
  echo ""
  echo "[remotes.deploy.auth]"
  echo "site_url = \"$SITE_URL\""
  echo "additional_redirect_urls = $redirects"
  echo ""
  # The base 1s exists for local tests; a deployed project keeps the hosted default between emails.
  echo "[remotes.deploy.auth.email]"
  echo "max_frequency = \"1m0s\""
  echo "otp_expiry = 600"
  echo ""
  echo "[remotes.deploy.auth.rate_limit]"
  echo "token_verifications = 15"
  echo ""
  # No sign-in with a phone number on any deployed project (see the header).
  echo "[remotes.deploy.auth.sms]"
  echo "enable_signup = false"
  echo ""
  echo "[remotes.deploy.auth.hook.send_sms]"
  echo "enabled = true"
  echo "uri = \"https://$SUPABASE_PROJECT_REF.supabase.co/functions/v1/auth-send-sms\""
  echo "secrets = \"env(SEND_SMS_HOOK_SECRETS)\""
  if [ "$captcha_enabled" = true ]; then
    echo ""
    echo "[remotes.deploy.auth.captcha]"
    echo "enabled = true"
    echo "provider = \"turnstile\""
    echo "secret = \"env(SUPABASE_AUTH_CAPTCHA_SECRET)\""
  fi
  if [ -n "${GOOGLE_CLIENT_IDS:-}" ]; then
    echo ""
    echo "[remotes.deploy.auth.external.google]"
    echo "enabled = true"
    echo "client_id = \"$GOOGLE_CLIENT_IDS\""
    echo "skip_nonce_check = ${GOOGLE_SKIP_NONCE_CHECK:-false}"
    if [ -n "${SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET:-}" ]; then
      echo "secret = \"env(SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET)\""
    fi
  fi
  if [ -n "${APPLE_CLIENT_IDS:-}" ]; then
    echo ""
    echo "[remotes.deploy.auth.external.apple]"
    echo "enabled = true"
    echo "client_id = \"$APPLE_CLIENT_IDS\""
    if [ -n "${SUPABASE_AUTH_EXTERNAL_APPLE_SECRET:-}" ]; then
      echo "secret = \"env(SUPABASE_AUTH_EXTERNAL_APPLE_SECRET)\""
    fi
  fi
} >> "$CONFIG"

echo "Wrote [remotes.deploy] for project $SUPABASE_PROJECT_REF"
