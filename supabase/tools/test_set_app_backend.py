import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import set_app_backend as app  # noqa: E402

PROD = "a" * 20
OTHER = "b" * 20
# Shaped like keys, made up here: none belongs to any project.
PUBLISHABLE = "sb_publishable_" + "0" * 31
SECRET = "sb_secret_" + "0" * 40
JWT = "eyJ" + "0" * 60
KEYS = [
    {"name": "anon", "type": "legacy", "api_key": JWT},
    {"name": "service_role", "type": "legacy", "api_key": JWT + "x"},
    {"name": "default", "type": "publishable", "api_key": PUBLISHABLE},
    {"name": "default", "type": "secret", "api_key": SECRET},
]


class FindPublishableTest(unittest.TestCase):
    def test_the_publishable_key_is_found_in_a_list_or_a_wrapper(self):
        self.assertEqual(app.find_publishable(KEYS), PUBLISHABLE)
        self.assertEqual(app.find_publishable({"keys": KEYS}), PUBLISHABLE)

    def test_a_secret_or_a_legacy_key_is_never_returned(self):
        self.assertEqual(app.find_publishable([k for k in KEYS if k["type"] != "publishable"]), "")
        # A secret key filed under the wrong type is still refused by its shape.
        self.assertEqual(app.find_publishable([{"name": "default", "type": "publishable", "api_key": SECRET}]), "")
        self.assertEqual(app.find_publishable([{"name": "default", "type": "publishable", "api_key": JWT}]), "")

    def test_default_is_preferred_among_several(self):
        other = "sb_publishable_" + "1" * 31
        keys = [{"name": "web", "type": "publishable", "api_key": other}] + KEYS
        self.assertEqual(app.find_publishable(keys), PUBLISHABLE)

    def test_nothing_usable_gives_nothing(self):
        for data in ([], {}, None, "text", [None, "x"], {"error": "no"}):
            self.assertEqual(app.find_publishable(data), "")


class WrongBackendTest(unittest.TestCase):
    def test_the_matching_project_passes(self):
        for target in app.TARGETS:
            self.assertIsNone(app.wrong_backend(PROD, target, PROD))

    def test_another_project_is_refused(self):
        self.assertIn("'production' deploys to", app.wrong_backend(OTHER, "prod", PROD))
        self.assertIn("'staging' deploys to", app.wrong_backend(OTHER, "staging", PROD))

    def test_an_unreadable_deploy_ref_is_refused(self):
        self.assertIn("Could not read", app.wrong_backend(PROD, "web-production", ""))

    def test_the_app_and_the_website_follow_production(self):
        self.assertEqual(app.TARGETS["prod"], "production")
        self.assertEqual(app.TARGETS["web-production"], "production")


class SettingsForTest(unittest.TestCase):
    def test_a_mobile_build_gets_two_secrets(self):
        self.assertEqual(app.settings_for(PROD, "prod", PUBLISHABLE), [
            ("secret", "SUPABASE_URL", f"https://{PROD}.supabase.co"),
            ("secret", "SUPABASE_ANON_KEY", PUBLISHABLE),
        ])

    def test_the_websites_get_two_addresses_and_the_key(self):
        self.assertEqual(app.settings_for(PROD, "web-production", PUBLISHABLE), [
            ("variable", "NEXT_PUBLIC_SUPABASE_URL", f"https://{PROD}.supabase.co"),
            ("variable", "NEXT_PUBLIC_SUPABASE_FUNCTIONS_URL", f"https://{PROD}.supabase.co/functions/v1"),
            ("secret", "NEXT_PUBLIC_SUPABASE_ANON_KEY", PUBLISHABLE),
        ])


class MainTest(unittest.TestCase):
    def run_main(self, argv, deploy=PROD, key=PUBLISHABLE, accepts=(True, "HTTP 200")):
        calls, printed = [], []

        def fake_run(command, **kwargs):
            calls.append((command, kwargs.get("input")))
            return mock.Mock(returncode=0, stderr=b"")

        with mock.patch.object(sys, "argv", ["x"] + argv), \
                mock.patch.object(app, "deploy_ref", return_value=deploy), \
                mock.patch.object(app, "publishable_key", return_value=key) as listed, \
                mock.patch.object(app, "auth_accepts", return_value=accepts) as proved, \
                mock.patch.object(app.subprocess, "run", side_effect=fake_run), \
                mock.patch("builtins.print", side_effect=lambda *a, **_: printed.append(" ".join(map(str, a)))):
            try:
                app.main()
                stopped = None
            except SystemExit as e:
                stopped = e
        return stopped, calls, "\n".join(printed), listed, proved

    def test_an_unknown_environment_stops_first(self):
        stopped, calls, _, listed, _ = self.run_main([PROD, "production"])
        self.assertIn("unknown environment 'production'", str(stopped))
        listed.assert_not_called()
        self.assertEqual(calls, [])

    def test_a_bad_ref_stops_first(self):
        stopped, calls, _, listed, _ = self.run_main(["not-a-ref", "prod"])
        self.assertIn("20 lowercase letters", str(stopped))
        listed.assert_not_called()
        self.assertEqual(calls, [])

    def test_another_project_stops_before_any_key_is_read(self):
        stopped, calls, _, listed, proved = self.run_main([OTHER, "prod"])
        self.assertIn("Nothing was changed", str(stopped))
        listed.assert_not_called()
        proved.assert_not_called()
        self.assertEqual(calls, [])

    def test_one_wrong_target_among_several_sets_none(self):
        with mock.patch.object(app, "wrong_backend", side_effect=[None, "refused. Nothing was changed."]):
            stopped, calls, _, listed, _ = self.run_main([PROD, "prod", "web-production"])
        self.assertIn("refused", str(stopped))
        listed.assert_not_called()
        self.assertEqual(calls, [])

    def test_no_publishable_key_sets_nothing(self):
        stopped, calls, _, _, proved = self.run_main([PROD, "prod"], key="")
        self.assertIn("no publishable key", str(stopped))
        proved.assert_not_called()
        self.assertEqual(calls, [])

    def test_a_key_the_project_refuses_sets_nothing(self):
        stopped, calls, _, _, _ = self.run_main([PROD, "prod"], accepts=(False, "HTTP 401"))
        self.assertIn("did not accept the key (HTTP 401)", str(stopped))
        self.assertEqual(calls, [])

    def test_the_key_goes_on_stdin_and_never_on_a_command_line_or_the_screen(self):
        stopped, calls, out, _, _ = self.run_main([PROD, "prod", "web-production"])
        self.assertIsNone(stopped)
        commands = [c for c, _ in calls]
        self.assertEqual(len(commands), 5)
        for command in commands:
            self.assertNotIn(PUBLISHABLE, command)
        self.assertNotIn(PUBLISHABLE, out)
        inputs = {c.split()[3]: i for c, i in calls if c.startswith("gh secret set")}
        self.assertEqual(inputs["SUPABASE_ANON_KEY"], PUBLISHABLE.encode())
        self.assertEqual(inputs["NEXT_PUBLIC_SUPABASE_ANON_KEY"], PUBLISHABLE.encode())
        self.assertEqual(inputs["SUPABASE_URL"], f"https://{PROD}.supabase.co".encode())
        self.assertIn("--env prod ", [c for c in commands if "SUPABASE_ANON_KEY --env prod" in c][0])
        self.assertTrue(any("gh variable set NEXT_PUBLIC_SUPABASE_FUNCTIONS_URL --env web-production" in c
                            and f"https://{PROD}.supabase.co/functions/v1" in c for c in commands))

    def test_a_failed_set_stops_and_says_which(self):
        def failing(command, **_):
            return mock.Mock(returncode=1, stderr=b"HTTP 403")

        with mock.patch.object(sys, "argv", ["x", PROD, "prod"]), \
                mock.patch.object(app, "deploy_ref", return_value=PROD), \
                mock.patch.object(app, "publishable_key", return_value=PUBLISHABLE), \
                mock.patch.object(app, "auth_accepts", return_value=(True, "HTTP 200")), \
                mock.patch.object(app.subprocess, "run", side_effect=failing), \
                mock.patch("builtins.print"):
            with self.assertRaises(SystemExit) as stopped:
                app.main()
        self.assertIn("setting SUPABASE_URL in 'prod' failed", str(stopped.exception))
        self.assertNotIn(PUBLISHABLE, str(stopped.exception))
        # Nothing had been written yet, so nothing is half-switched.
        self.assertNotIn("HALF-SWITCHED", str(stopped.exception))

    def test_a_failure_after_the_first_write_says_the_environment_is_half_switched(self):
        answers = iter([0, 1])

        def second_fails(command, **_):
            return mock.Mock(returncode=next(answers), stderr=b"HTTP 502")

        with mock.patch.object(sys, "argv", ["x", PROD, "prod"]), \
                mock.patch.object(app, "deploy_ref", return_value=PROD), \
                mock.patch.object(app, "publishable_key", return_value=PUBLISHABLE), \
                mock.patch.object(app, "auth_accepts", return_value=(True, "HTTP 200")), \
                mock.patch.object(app.subprocess, "run", side_effect=second_fails), \
                mock.patch("builtins.print"):
            with self.assertRaises(SystemExit) as stopped:
                app.main()
        message = str(stopped.exception)
        self.assertIn("setting SUPABASE_ANON_KEY in 'prod' failed", message)
        self.assertIn("'prod' is HALF-SWITCHED: SUPABASE_URL now point", message)
        self.assertIn("SUPABASE_ANON_KEY does not", message)
        self.assertIn("Run this same command again", message)
        self.assertNotIn(PUBLISHABLE, message)


if __name__ == "__main__":
    unittest.main()
