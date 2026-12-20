import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import set_flutterwave_live_keys as live  # noqa: E402

PROD = "a" * 20
OTHER = "b" * 20
# Shaped like keys, made up here: neither belongs to any account.
LIVE = "FLWSECK-" + "0" * 32 + "-X"
TEST = "FLWSECK_TEST-" + "0" * 32 + "-X"
DEPLOYED = {"SUSKII_ENV", "SUPABASE_URL"}


class KeyKindTest(unittest.TestCase):
    def test_a_live_secret_key_is_live(self):
        self.assertEqual(live.key_kind(LIVE), "live")

    def test_a_test_key_is_never_taken_for_live(self):
        self.assertEqual(live.key_kind(TEST), "test")
        # The test encryption key has no dash after TEST; it is still a test value.
        self.assertEqual(live.key_kind("FLWSECK_TEST" + "0" * 12), "test")

    def test_public_empty_and_other(self):
        self.assertEqual(live.key_kind("FLWPUBK-" + "0" * 32 + "-X"), "public")
        self.assertEqual(live.key_kind(""), "empty")
        self.assertEqual(live.key_kind("some-other-vendor-" + "0" * 24), "other")
        self.assertEqual(live.key_kind(LIVE + " trailing"), "other")
        self.assertEqual(live.key_kind("FLWSECK-short"), "other")


class WrongProjectTest(unittest.TestCase):
    def test_the_production_project_passes(self):
        self.assertIsNone(live.wrong_project(PROD, PROD))

    def test_another_project_is_refused(self):
        self.assertIn("not the production project", live.wrong_project(OTHER, PROD))

    def test_an_unknown_production_ref_is_refused(self):
        self.assertIn("Could not read", live.wrong_project(PROD, ""))


class UnsafeSecretsTest(unittest.TestCase):
    def test_a_deployed_project_without_the_test_switch_passes(self):
        self.assertIsNone(live.unsafe_secrets(DEPLOYED))

    def test_the_test_switch_is_refused(self):
        self.assertIn(live.TEST_SWITCH, live.unsafe_secrets(DEPLOYED | {live.TEST_SWITCH}))

    def test_a_project_never_deployed_is_refused(self):
        self.assertIn("deploy-production", live.unsafe_secrets({"SUPABASE_URL"}))

    def test_an_unreadable_list_is_refused(self):
        self.assertIn("Could not list", live.unsafe_secrets(None))


class NamesFromTest(unittest.TestCase):
    def test_both_shapes_the_cli_prints(self):
        rows = [{"name": "SUSKII_ENV", "value": "digest"}, {"name": "FLW_SECRET_KEY", "value": "digest"}]
        self.assertEqual(live.names_from(rows), {"SUSKII_ENV", "FLW_SECRET_KEY"})
        self.assertEqual(live.names_from({"secrets": rows}), {"SUSKII_ENV", "FLW_SECRET_KEY"})

    def test_anything_else_is_unreadable(self):
        self.assertIsNone(live.names_from({"secrets": None}))
        self.assertIsNone(live.names_from("nope"))


class EnvFileTest(unittest.TestCase):
    def test_the_three_secrets_are_set_together(self):
        self.assertEqual(
            live.env_file_text(LIVE, "h" * 48),
            f"FLW_SECRET_KEY={LIVE}\nFLW_SECRET_HASH={'h' * 48}\nFLW_ALLOW_LIVE=true\n",
        )


class MainRefusesTest(unittest.TestCase):
    """Every refusal must come before anything is set, and most before a key is asked for."""

    def run_main(self, ref, production, names, typed=(), pasted=(), accepts=(True, "HTTP 200")):
        typed, pasted = iter(typed), iter(pasted)
        with mock.patch.object(sys, "argv", ["x", ref]), \
                mock.patch.object(live, "production_ref", return_value=production), \
                mock.patch.object(live, "secret_names", return_value=names) as listed, \
                mock.patch.object(live, "flutterwave_accepts", return_value=accepts), \
                mock.patch.object(live.subprocess, "run") as ran, \
                mock.patch("builtins.input", side_effect=lambda _: next(typed)), \
                mock.patch.object(live.getpass, "getpass", side_effect=lambda _: next(pasted)) as asked, \
                mock.patch("builtins.print"):
            with self.assertRaises(SystemExit) as stopped:
                live.main()
        return stopped.exception, listed, asked, ran

    def test_another_project_stops_before_its_secrets_are_listed(self):
        stopped, listed, asked, ran = self.run_main(OTHER, PROD, DEPLOYED)
        self.assertIn("not the production project", str(stopped))
        listed.assert_not_called()
        asked.assert_not_called()
        ran.assert_not_called()

    def test_the_test_switch_stops_before_a_key_is_asked_for(self):
        stopped, _, asked, ran = self.run_main(PROD, PROD, DEPLOYED | {live.TEST_SWITCH})
        self.assertIn(live.TEST_SWITCH, str(stopped))
        asked.assert_not_called()
        ran.assert_not_called()

    def test_a_mistyped_ref_or_phrase_stops(self):
        for typed in ([OTHER], [PROD, "go live"], [PROD, "yes"]):
            stopped, _, asked, ran = self.run_main(PROD, PROD, DEPLOYED, typed=typed)
            self.assertIn("Nothing was changed", str(stopped))
            asked.assert_not_called()
            ran.assert_not_called()

    def test_a_test_key_sets_nothing(self):
        stopped, _, _, ran = self.run_main(PROD, PROD, DEPLOYED, typed=[PROD, live.PHRASE], pasted=[TEST])
        self.assertIn("TEST key", str(stopped))
        ran.assert_not_called()

    def test_a_key_flutterwave_refuses_sets_nothing(self):
        stopped, _, _, ran = self.run_main(
            PROD, PROD, DEPLOYED, typed=[PROD, live.PHRASE], pasted=[LIVE], accepts=(False, "HTTP 401"))
        self.assertIn("refused the key", str(stopped))
        ran.assert_not_called()

    def test_an_unchecked_key_needs_a_second_yes(self):
        stopped, _, _, ran = self.run_main(
            PROD, PROD, DEPLOYED, typed=[PROD, live.PHRASE, ""], pasted=[LIVE], accepts=(None, "no answer"))
        self.assertIn("Nothing was changed", str(stopped))
        ran.assert_not_called()


class MainSetsTest(unittest.TestCase):
    def test_the_values_go_in_a_file_and_never_on_the_command_line_or_the_screen(self):
        seen = {}

        def fake_run(command, **_):
            seen["command"] = command
            path = command.split('--env-file "')[1].rstrip('"')
            seen["file"] = Path(path).read_text(encoding="utf-8")
            seen["path"] = path
            return mock.Mock(returncode=0, stderr="")

        printed = []
        typed, pasted = iter([PROD, live.PHRASE]), iter([LIVE, "h" * 48])
        with mock.patch.object(sys, "argv", ["x", PROD]), \
                mock.patch.object(live, "production_ref", return_value=PROD), \
                mock.patch.object(live, "secret_names", return_value=DEPLOYED), \
                mock.patch.object(live, "flutterwave_accepts", return_value=(True, "HTTP 200")), \
                mock.patch.object(live, "to_clipboard", return_value=True), \
                mock.patch.object(live.subprocess, "run", side_effect=fake_run), \
                mock.patch("builtins.input", side_effect=lambda _: next(typed)), \
                mock.patch.object(live.getpass, "getpass", side_effect=lambda _: next(pasted)), \
                mock.patch("builtins.print", side_effect=lambda *a, **_: printed.append(" ".join(map(str, a)))):
            live.main()

        self.assertEqual(seen["file"], live.env_file_text(LIVE, "h" * 48))
        self.assertNotIn(LIVE, seen["command"])
        self.assertNotIn("h" * 48, seen["command"])
        self.assertIn(f"--project-ref {PROD}", seen["command"])
        self.assertFalse(Path(seen["path"]).exists(), "the temporary file must be removed")
        out = "\n".join(printed)
        self.assertNotIn(LIVE, out)
        self.assertNotIn("h" * 48, out)
        self.assertIn("payments-webhook/flutterwave", out)


if __name__ == "__main__":
    unittest.main()
