#!/usr/bin/env python3
"""Ask Google, before a deploy changes anything, whether the website's Google sign-in is set up.

On 2026-12-22 "Continue with Google" on the production website ended on Google's own error page
for everybody: the entry in Google Cloud knew only the old backend's return address. No deploy
could notice, because that setting lives in Google Cloud and the app's Google sign-in does not
use it.

Two questions. Neither signs anybody in, and the secret is never printed:

1. Does the web client accept this project's return address? Google answers the start of a
   sign-in with a redirect to its form, or to its error page (`redirect_uri_mismatch`).
2. Is the secret this client's? A made-up code is refused with `invalid_grant` when client and
   secret are right, and with `invalid_client` when they are not.

Environment: GOOGLE_CLIENT_IDS (comma-separated, web client first), SUPABASE_PROJECT_REF,
SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET, ADDITIONAL_REDIRECT_URLS. Without the secret the website
has no Google sign-in, and there is nothing to check.

Exits 1 only when Google says the setup is wrong. No answer, or one this script does not know,
is a warning: Google being slow must not stop a deploy.
"""

from __future__ import annotations

import base64
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable, Mapping

AUTHORIZE = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN = "https://oauth2.googleapis.com/token"
TIMEOUT_SECONDS = 20

Answer = tuple[int, str, str]  # status, Location header, body
Fetch = Callable[[str, "bytes | None"], Answer]


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args: object, **kwargs: object) -> None:
        return None


def fetch(url: str, data: bytes | None) -> Answer:
    opener = urllib.request.build_opener(_NoRedirect)
    try:
        with opener.open(urllib.request.Request(url, data=data), timeout=TIMEOUT_SECONDS) as r:
            return r.status, r.headers.get("Location", ""), r.read(20_000).decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.headers.get("Location", ""), e.read(20_000).decode("utf-8", "replace")


def _error_page_reason(location: str) -> str:
    """The code inside Google's `authError` value, or a general word when it cannot be read."""
    packed = urllib.parse.parse_qs(urllib.parse.urlparse(location).query).get("authError", [""])[0]
    try:
        raw = base64.urlsafe_b64decode(packed + "=" * (-len(packed) % 4))
    except ValueError:
        return "error page"
    found = re.search(rb"[a-z]+(?:_[a-z]+)+", raw)
    return found.group().decode("ascii") if found else "error page"


def check(env: Mapping[str, str], ask: Fetch = fetch) -> tuple[list[str], list[str]]:
    """Returns (errors, warnings), in words that say what to do."""
    secret = env.get("SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET", "").strip()
    if not secret:
        return [], []
    client = env.get("GOOGLE_CLIENT_IDS", "").split(",")[0].strip()
    ref = env.get("SUPABASE_PROJECT_REF", "").strip()
    if not client:
        return ["a Google secret is set but GOOGLE_CLIENT_IDS is empty"], []
    if not re.fullmatch(r"[a-z]{20}", ref):
        return ["SUPABASE_PROJECT_REF is missing or malformed"], []

    callback = f"https://{ref}.supabase.co/auth/v1/callback"
    errors: list[str] = []
    warnings: list[str] = []

    if not env.get("ADDITIONAL_REDIRECT_URLS", "").strip():
        warnings.append(
            "ADDITIONAL_REDIRECT_URLS is empty, so after Google people land on SITE_URL and not "
            "on the website they signed in from"
        )

    query = urllib.parse.urlencode(
        {"client_id": client, "redirect_uri": callback, "response_type": "code", "scope": "openid email"}
    )
    try:
        status, location, _ = ask(f"{AUTHORIZE}?{query}", None)
        path = urllib.parse.urlparse(location).path
        if path.startswith("/signin/oauth/error"):
            errors.append(
                f"Google refuses this sign-in ({_error_page_reason(location)}). In Google Cloud, the "
                f"first client in GOOGLE_CLIENT_IDS needs the authorised redirect URI {callback}"
            )
        elif "/signin" not in path:
            warnings.append(f"Google gave an unknown answer about the return address (HTTP {status})")
    except OSError as e:
        warnings.append(f"Google did not answer about the return address ({type(e).__name__})")

    form = urllib.parse.urlencode(
        {
            "client_id": client,
            "client_secret": secret,
            "code": "deploy-check-not-a-real-code",
            "grant_type": "authorization_code",
            "redirect_uri": callback,
        }
    ).encode("ascii")
    try:
        status, _, body = ask(TOKEN, form)
        try:
            code = str(json.loads(body).get("error", ""))
        except (ValueError, AttributeError):
            code = ""
        if code in ("invalid_client", "unauthorized_client"):
            errors.append(
                f"Google refuses the secret ({code}). SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET must be a "
                "live secret of the first client in GOOGLE_CLIENT_IDS"
            )
        elif code == "redirect_uri_mismatch":
            if not errors:
                errors.append(f"Google does not know the return address {callback} for this client")
        elif code != "invalid_grant":
            warnings.append(f"Google gave an unknown answer about the secret (HTTP {status}, {code or 'no code'})")
    except OSError as e:
        warnings.append(f"Google did not answer about the secret ({type(e).__name__})")
    return errors, warnings


def main() -> int:
    if not os.environ.get("SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET", "").strip():
        print("::notice::no Google secret in this environment: the website has no Google sign-in here")
        return 0
    errors, warnings = check(os.environ)
    for w in warnings:
        print(f"::warning::{w}")
    for e in errors:
        print(f"::error::{e}")
    if not errors and not warnings:
        print("Google accepts the return address and the secret")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
