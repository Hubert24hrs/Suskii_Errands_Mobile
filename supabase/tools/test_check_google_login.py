"""Tests for check_google_login.py, with the answers Google gave on 2026-12-22."""

import base64
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import check_google_login as g

SECRET = "GOCSPX-made-up-for-this-test"
ENV = {
    "GOOGLE_CLIENT_IDS": "111-web.apps.googleusercontent.com,222-app.apps.googleusercontent.com",
    "SUPABASE_PROJECT_REF": "abcdefghijklmnopqrst",
    "SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET": SECRET,
    "ADDITIONAL_REDIRECT_URLS": "https://app.example.com/**",
}
FORM = "https://accounts.google.com/v3/signin/identifier?client_id=111-web"
MISMATCH = "https://accounts.google.com/signin/oauth/error?authError=" + base64.urlsafe_b64encode(
    b"\n\x15redirect_uri_mismatch\x12\xb0\x01\nYou can't sign in to this app"
).decode().rstrip("=")


def google(location=FORM, error="invalid_grant", status=400, body=None):
    asked = []

    def ask(url, data):
        asked.append((url, data))
        if url.startswith(g.AUTHORIZE):
            return 302, location, ""
        return status, "", json.dumps({"error": error}) if body is None else body

    ask.asked = asked
    return ask


class CheckGoogleLogin(unittest.TestCase):
    def test_right_address_and_secret_pass(self):
        ask = google()
        self.assertEqual(g.check(ENV, ask), ([], []))
        self.assertIn("client_id=111-web.apps.googleusercontent.com", ask.asked[0][0])
        self.assertIn("abcdefghijklmnopqrst.supabase.co%2Fauth%2Fv1%2Fcallback", ask.asked[0][0])

    def test_the_secret_goes_only_to_the_token_endpoint_in_the_body(self):
        ask = google()
        g.check(ENV, ask)
        self.assertNotIn(SECRET, ask.asked[0][0])
        self.assertIsNone(ask.asked[0][1])
        self.assertEqual(ask.asked[1][0], g.TOKEN)
        self.assertIn(SECRET.encode(), ask.asked[1][1])

    def test_unknown_return_address_stops_the_deploy(self):
        errors, _ = g.check(ENV, google(location=MISMATCH))
        self.assertEqual(len(errors), 1)
        self.assertIn("redirect_uri_mismatch", errors[0])
        self.assertIn("https://abcdefghijklmnopqrst.supabase.co/auth/v1/callback", errors[0])

    def test_wrong_secret_stops_the_deploy_and_is_not_repeated(self):
        errors, _ = g.check(ENV, google(error="invalid_client", status=401))
        self.assertEqual(len(errors), 1)
        self.assertIn("invalid_client", errors[0])
        self.assertNotIn(SECRET, errors[0])

    def test_both_wrong_says_both(self):
        errors, _ = g.check(ENV, google(location=MISMATCH, error="invalid_client", status=401))
        self.assertEqual(len(errors), 2)

    def test_an_unknown_answer_warns_and_does_not_stop(self):
        errors, warnings = g.check(ENV, google(status=503, body="<html>try later</html>"))
        self.assertEqual(errors, [])
        self.assertEqual(len(warnings), 1)

    def test_no_answer_warns_and_does_not_stop(self):
        def down(url, data):
            raise TimeoutError

        errors, warnings = g.check(ENV, down)
        self.assertEqual(errors, [])
        self.assertEqual(len(warnings), 2)

    def test_no_secret_means_nothing_to_check(self):
        def never(url, data):
            raise AssertionError("asked Google without a secret")

        self.assertEqual(g.check({**ENV, "SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET": ""}, never), ([], []))

    def test_a_secret_without_a_client_stops(self):
        errors, _ = g.check({**ENV, "GOOGLE_CLIENT_IDS": ""}, google())
        self.assertEqual(len(errors), 1)

    def test_no_website_address_is_a_warning(self):
        errors, warnings = g.check({**ENV, "ADDITIONAL_REDIRECT_URLS": ""}, google())
        self.assertEqual(errors, [])
        self.assertIn("ADDITIONAL_REDIRECT_URLS", warnings[0])

    def test_an_error_page_without_a_readable_reason_still_stops(self):
        errors, _ = g.check(ENV, google(location="https://accounts.google.com/signin/oauth/error?x=1"))
        self.assertEqual(len(errors), 1)


if __name__ == "__main__":
    unittest.main()
