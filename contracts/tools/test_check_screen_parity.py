import contextlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import check_screen_parity

APP_ONLY = {"meetChat": "18+ chat is Android-app-only (OD-39)"}


def write(root: Path, relative: str, content: str) -> None:
    path = root / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


class CheckScreenParityTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.app("Future<void> f(WidgetRef ref) => ref.read(supportRepositoryProvider).openTicket(t);\n")
        self.website("export const F = () => supportRepository.openTicket(t);\n")

    def tearDown(self):
        self._tmp.cleanup()

    def app(self, body, name="a"):
        write(self.root, f"apps/mobile/lib/features/{name}.dart", body)

    def website(self, body, name="A"):
        write(self.root, f"apps/web-customer/src/app/{name}.tsx", body)

    def run_cli(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = check_screen_parity.main(["check_screen_parity.py", str(self.root)])
        return code, out.getvalue().splitlines()

    def test_the_same_feature_on_both_sides_passes(self):
        code, lines = self.run_cli()
        self.assertEqual(code, 0)
        self.assertEqual(lines, ["check_screen_parity: app screens call 1 repository methods, "
                                 "website screens 1; 0 gap(s)"])

    def test_a_method_on_one_side_only_is_a_gap(self):
        self.app("f(ref) => ref.read(supportRepositoryProvider).closeTicket(t);\n", "b")
        code, lines = self.run_cli()
        self.assertEqual(code, 1)
        self.assertEqual(lines[0], "::error::app only: support.closeTicket — a feature one app has and the other lacks")
        self.assertTrue(lines[-1].endswith("; 1 gap(s)"))

    def test_a_repository_handed_on_as_a_named_argument_is_followed(self):
        self.app("f(ref) => _Submitter(floats: ref.read(itemFloatRepositoryProvider));\n"
                 "class _Submitter { g() => floats.submitReceipt(jobId: j); }\n", "b")
        self.website("export const G = () => itemFloatRepository.submitReceipt(j);\n", "B")
        code, lines = self.run_cli()
        self.assertEqual(code, 0, lines)

    def test_a_repository_handed_to_a_helper_as_a_typed_parameter_is_followed(self):
        self.app("class Draft { Future<void> save(RequestRepository requests, Input input) =>\n"
                 "    requests.createRequest(input); }\n", "b")
        self.website("export const G = () => requestRepository.createRequest(i);\n", "B")
        code, lines = self.run_cli()
        self.assertEqual(code, 0, lines)

    def test_a_repository_kept_in_a_field_is_followed(self):
        self.app("class Sent {\n"
                 "  Sent({required RequestRepository requests}) : _requests = requests;\n"
                 "  final RequestRepository _requests;\n"
                 "  Future<void> go(Input input) => _requests.createRequest(input);\n"
                 "}\n", "b")
        self.website("export const G = () => requestRepository.createRequest(i);\n", "B")
        code, lines = self.run_cli()
        self.assertEqual(code, 0, lines)

    def test_a_website_class_is_followed_when_a_page_hands_it_the_repository(self):
        self.app("f(ref) => ref.read(requestRepositoryProvider).createRequest(i);\n", "b")
        write(self.root, "apps/web-customer/src/lib/draft.ts",
              "type Requests = Pick<typeof requestRepository, 'createRequest'>;\n"
              "export class Draft {\n"
              "  constructor(private readonly requests: Requests) {}\n"
              "  save(input) { return this.requests.createRequest(input); }\n"
              "}\n")
        code, lines = self.run_cli()
        self.assertEqual(code, 1, "no page uses it yet")
        self.assertEqual(lines[0],
                         "::error::app only: request.createRequest — a feature one app has and the other lacks")
        self.website("const [draft] = useState(() => new Draft(requestRepository));\n", "B")
        code, lines = self.run_cli()
        self.assertEqual(code, 0, lines)

    def test_a_listed_method_level_difference_is_not_a_gap(self):
        self.app("f(ref) => ref.read(userRepositoryProvider).watchProfile();\n", "b")
        code, lines = self.run_cli()
        self.assertEqual(code, 0)
        self.assertIn("  app only: user.watchProfile (the app streams the profile; the website reads it "
                      "(getProfile))", lines)

    def test_every_app_call_on_an_app_only_repository_is_exempt(self):
        self.app("f(ref) {\n"
                 "  final chat = ref.read(meetChatRepositoryProvider);\n"
                 "  chat.sendMessage(m);\n"
                 "  ref.read(meetChatRepositoryProvider).markRead(c);\n"
                 "}\n", "b")
        with mock.patch.dict(check_screen_parity.PLATFORM_REPOSITORIES, APP_ONLY):
            code, lines = self.run_cli()
        self.assertEqual(code, 0)
        self.assertEqual(lines[:2], [
            "  app only: meetChat.markRead (18+ chat is Android-app-only (OD-39))",
            "  app only: meetChat.sendMessage (18+ chat is Android-app-only (OD-39))",
        ])

    def test_without_the_entry_the_same_calls_are_gaps(self):
        self.app("f(ref) => ref.read(meetChatRepositoryProvider).sendMessage(m);\n", "b")
        with mock.patch.dict(check_screen_parity.PLATFORM_REPOSITORIES, clear=True):
            code, lines = self.run_cli()
        self.assertEqual(code, 1)
        self.assertIn("::error::app only: meetChat.sendMessage — a feature one app has and the other lacks", lines)

    def test_a_website_call_on_an_app_only_repository_is_a_gap_once(self):
        self.website("export const G = () => meetChatRepository.sendMessage(m);\n", "B")
        with mock.patch.dict(check_screen_parity.PLATFORM_REPOSITORIES, APP_ONLY):
            code, lines = self.run_cli()
        self.assertEqual(code, 1)
        errors = [line for line in lines if line.startswith("::error::")]
        self.assertEqual(errors, ["::error::website: meetChat.sendMessage — meetChat is app-only and the website "
                                  "must not call it (18+ chat is Android-app-only (OD-39))"])

    def test_matching_the_app_does_not_excuse_a_website_call_on_an_app_only_repository(self):
        # Parity would be satisfied; the owner's decision is that the website has no such feature.
        self.app("f(ref) => ref.read(meetChatRepositoryProvider).sendMessage(m);\n", "b")
        self.website("export const G = () => meetChatRepository.sendMessage(m);\n", "B")
        with mock.patch.dict(check_screen_parity.PLATFORM_REPOSITORIES, APP_ONLY):
            code, lines = self.run_cli()
        self.assertEqual(code, 1)
        self.assertIn("::error::website: meetChat.sendMessage — meetChat is app-only and the website must not "
                      "call it (18+ chat is Android-app-only (OD-39))", lines)

    def test_an_app_only_repository_does_not_exempt_its_neighbours(self):
        self.app("f(ref) => ref.read(meetChatRepositoryProvider).sendMessage(m);\n", "b")
        self.app("f(ref) => ref.read(meetEventsRepositoryProvider).join(e);\n", "c")
        with mock.patch.dict(check_screen_parity.PLATFORM_REPOSITORIES, APP_ONLY):
            _, gaps = check_screen_parity.report(check_screen_parity.app_calls(self.root),
                                                 check_screen_parity.website_calls(self.root))
        self.assertEqual(gaps, 1)

    def test_every_listed_repository_is_named_as_the_checker_sees_it_and_has_a_reason(self):
        for repository, reason in check_screen_parity.PLATFORM_REPOSITORIES.items():
            with self.subTest(repository=repository):
                self.assertEqual(repository, check_screen_parity._norm(repository))
                self.assertTrue(reason.strip())


    def test_meet_v5_lists_the_m1_app_only_repositories_and_account_methods(self):
        self.assertEqual(set(check_screen_parity.PLATFORM_REPOSITORIES),
                         {"meetDiscovery", "meetMatch", "meetChat", "meetStatus", "meetGame",
                          "meetExplore"})
        self.assertIn(("meetAccess", "acceptGuidelines"), check_screen_parity.PLATFORM)
        # Tiers are bought in the app, through the stores (ADR-0035, ADR-0036).
        self.assertIn(("meetSubscription", "syncFromStore"), check_screen_parity.PLATFORM)
        # The account controls the website keeps (design §7.1) are not exempt, nor is the date of birth
        # that hosting and joining a meet-up need.
        for key in (("meetAccess", "getState"), ("meetAccess", "checkIn"), ("meetProfile", "setPrivacy"),
                    ("meetSafety", "unblock")):
            self.assertNotIn(key, check_screen_parity.PLATFORM)


if __name__ == "__main__":
    unittest.main()
