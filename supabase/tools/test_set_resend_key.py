import io
import json
import sys
import unittest
import urllib.error
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import set_resend_key as resend  # noqa: E402

# Words, not keys: none of them belongs to any account.
SENDS = "re_made_up_sending"
EVERYTHING = "re_made_up_everything"


def answering(status, body):
    """Stands for urlopen: Resend answers this, whatever it is asked."""
    class Answer:
        def __init__(self):
            self.status = status

        def __enter__(self):
            return self

        def __exit__(self, *_):
            return False

    def opener(request, timeout):
        if 200 <= status < 300:
            return Answer()
        raise urllib.error.HTTPError(request.full_url, status, "", {}, io.BytesIO(json.dumps(body).encode()))

    return opener


class VerdictTest(unittest.TestCase):
    def test_what_resend_says_about_a_key(self):
        cases = [
            (401, "restricted_api_key", "sends"),
            (200, "", "everything"),
            (400, "validation_error", "unknown key"),
            (401, "validation_error", "unknown key"),
            (403, "restricted_api_key", "unknown key"),
            (500, "", "unclear"),
            (429, "rate_limit_exceeded", "unclear"),
            (None, "URLError", "unreachable"),
        ]
        for status, name, expected in cases:
            with self.subTest(status=status, name=name):
                self.assertEqual(resend.verdict(status, name), expected)

    def test_the_call_reads_the_name_of_the_refusal(self):
        refused = answering(401, {"name": "restricted_api_key"})
        self.assertEqual(resend.call(SENDS, "/domains", opener=refused), (401, "restricted_api_key"))
        self.assertEqual(resend.call(SENDS, "/domains", opener=answering(200, {})), (200, ""))

    def test_an_answer_that_is_not_json_is_no_verdict(self):
        status, name = resend.call(SENDS, "/domains", opener=answering(502, None))
        self.assertEqual(resend.verdict(status, name), "unclear")


class AskTest(unittest.TestCase):
    def test_only_a_key_that_may_do_nothing_but_send_is_taken(self):
        typed = iter(["sk_wrong", EVERYTHING, SENDS])
        says = {EVERYTHING: (200, ""), SENDS: (401, "restricted_api_key")}
        self.assertEqual(resend.ask_for_key(lambda _: next(typed), lambda key, _: says[key]), SENDS)

    def test_three_wrong_ones_change_nothing(self):
        with self.assertRaises(SystemExit) as end:
            resend.ask_for_key(lambda _: EVERYTHING, lambda *_: (200, ""))
        self.assertEqual(str(end.exception), "Nothing was changed.")


class TestEmailTest(unittest.TestCase):
    def test_it_goes_to_the_address_and_holds_no_key(self):
        sent = {}

        def send(_, path, body):
            sent.update(path=path, body=body)
            return 200, ""

        self.assertEqual(resend.test_email(SENDS, "somebody@example.com", send), (True, "200"))
        self.assertEqual(sent["path"], "/emails")
        self.assertEqual(sent["body"]["to"], ["somebody@example.com"])
        self.assertNotIn("re_made_up", json.dumps(sent["body"]))

    def test_a_refusal_is_told_by_its_name(self):
        refused = resend.test_email(SENDS, "somebody@example.com", lambda *_: (403, "validation_error"))
        self.assertEqual(refused, (False, "validation_error"))


if __name__ == "__main__":
    unittest.main()
