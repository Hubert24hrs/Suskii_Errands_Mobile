import contextlib
import io
import tempfile
import unittest
from pathlib import Path

import check_copy_dashes


def write(root: Path, relative: str, content: str) -> None:
    path = root / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


class CheckCopyDashesTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def problems(self):
        return check_copy_dashes.find_problems(self.root)

    def test_clean_copy_passes(self):
        write(self.root, "packages/suskii_l10n/lib/l10n/app_en.arb",
              '{"@@locale": "en", "a": "Send the e-mail, then the drop-off point.", "b": "18+ only"}')
        write(self.root, "apps/web-customer/src/lib/i18n/en.ts", "export const en = { a: 'Places (2 to 500)', n: x - 1 };\n")
        write(self.root, "apps/mobile/fastlane/metadata/android/en-US/changelogs/9.txt", "What's new\n- Ask Suskii: plain words\n")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(check_copy_dashes.main(["x", str(self.root)]), 0)

    def test_em_and_en_dashes_fail_in_arb_values_and_descriptions(self):
        write(self.root, "packages/suskii_l10n/lib/l10n/app_pcm.arb",
              '{"a": "No job yet — come online", "b": "Space (2–500)", "@c": {"description": "x — y"}, "c": "ok"}')
        self.assertEqual(len(self.problems()), 3)

    def test_spaced_hyphen_fails_in_a_value_but_not_a_word_hyphen(self):
        write(self.root, "packages/suskii_l10n/lib/l10n/app_en.arb", '{"a": "Sure - tap the card", "b": "co-op"}')
        problems = self.problems()
        self.assertEqual(len(problems), 1)
        self.assertIn("Sure - tap", problems[0])

    def test_dictionaries_check_strings_and_whole_lines(self):
        write(self.root, "apps/web-marketing/src/lib/i18n/en.ts", "const a = 'Help — here';\nconst b = 'Hi - there';\n")
        write(self.root, "apps/web-admin/src/lib/i18n.ts", "// a comment – still copy territory\n")
        self.assertEqual(len(self.problems()), 3)

    def test_store_bullets_pass_but_mid_line_dashes_fail(self):
        write(self.root, "apps/mobile/fastlane/metadata/ios/en-US/description.txt", "- a bullet\nGets things done — fast\nfoo - bar\n")
        self.assertEqual(len(self.problems()), 2)

    def test_content_pages_check_strings_not_comments(self):
        write(self.root, "apps/web-marketing/src/content/terms.ts",
              '/* the "Suskii — Terms" doc */\n// a – b\nexport const T = `Para one.\nPara — two.`;\n')
        problems = self.problems()
        self.assertEqual(len(problems), 1)
        self.assertIn("terms.ts:3", problems[0])


if __name__ == "__main__":
    unittest.main()
