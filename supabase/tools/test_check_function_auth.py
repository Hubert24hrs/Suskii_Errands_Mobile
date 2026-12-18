import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from check_function_auth import MARKER, check  # noqa: E402


class CheckFunctionAuthTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def fn(self, name: str, index: str) -> None:
        (self.root / name).mkdir()
        (self.root / name / "index.ts").write_text(index, encoding="utf-8")

    def test_user_and_secret_modes_pass(self):
        self.fn("a", 'export default { fetch: withSupabase({ auth: "user" }, (req) => h(req)) };')
        self.fn("b", "fetch: instrument('b', withSupabase({ auth: 'secret:worker', cors: false }, f))")
        self.assertEqual(check(self.root), [])

    def test_a_function_that_never_checks_its_caller_fails(self):
        self.fn("open", "export default { fetch: (req: Request) => new Response('hi') };")
        problems = check(self.root)
        self.assertEqual(len(problems), 1)
        self.assertIn("never calls withSupabase", problems[0])

    def test_a_wrapper_named_only_in_a_comment_does_not_count(self):
        self.fn("open", '// withSupabase({ auth: "user" })\nexport default { fetch: () => new Response() };')
        self.assertIn("never calls withSupabase", check(self.root)[0])

    def test_a_url_in_the_code_is_not_mistaken_for_a_comment(self):
        self.fn("u", 'const u = "https://x.invalid"; export default { fetch: withSupabase({ auth: "user" }, f) };')
        self.assertEqual(check(self.root), [])

    def test_public_needs_the_marker(self):
        self.fn("hook", 'withSupabase({ auth: "none", cors: "disabled" }, (req) => handler(req))')
        self.assertIn("answers anybody", check(self.root)[0])

    def test_public_with_the_marker_passes(self):
        self.fn("hook", f'{MARKER} — checked in the handler.\nwithSupabase({{ auth: "none" }}, f)')
        self.assertEqual(check(self.root), [])

    def test_an_options_object_that_is_not_a_literal_fails(self):
        self.fn("dyn", "const opts = { auth: 'user' };\nwithSupabase(opts, f)")
        self.assertIn("without a literal auth mode", check(self.root)[0])

    def test_an_unknown_mode_fails(self):
        self.fn("odd", 'withSupabase({ auth: "anyone" }, f)')
        self.assertIn("unknown auth mode", check(self.root)[0])

    def test_shared_code_and_folders_without_an_index_are_skipped(self):
        (self.root / "_shared").mkdir()
        (self.root / "_shared" / "index.ts").write_text("export const x = 1;", encoding="utf-8")
        (self.root / "notes").mkdir()
        self.assertEqual(check(self.root), [])

    def test_the_repository_passes(self):
        functions = Path(__file__).resolve().parent.parent / "functions"
        self.assertEqual(check(functions), [])


if __name__ == "__main__":
    unittest.main()
