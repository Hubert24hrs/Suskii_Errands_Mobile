import base64
import json
import tempfile
import unittest
from pathlib import Path

import policy_check


def write(root: Path, relative: str, content: str) -> None:
    path = root / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def fake_jwt(claims: dict) -> str:
    """Built at runtime so secret scanners do not flag this file."""
    compact = {"separators": (",", ":")}
    header = b64url(json.dumps({"alg": "HS256", "typ": "JWT"}, **compact).encode())
    return f"{header}.{b64url(json.dumps(claims, **compact).encode())}.c2lnbmF0dXJl"


class PolicyCheckTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def rules(self):
        return sorted({f.rule for f in policy_check.run(self.root)})

    def test_clean_repository_has_no_findings(self):
        write(self.root, "apps/mobile/pubspec.yaml", "dependencies:\n  geolocator: ^14.0.3\n")
        write(self.root, "packages/suskii_l10n/lib/l10n/app_en.arb", '{"held": "Held by Suskii until the job is done"}')
        write(self.root, "apps/mobile/lib/config.dart", "const publishableKey = 'sb_publishable_abc';\n")
        write(self.root, "apps/mobile/android/app/src/main/AndroidManifest.xml",
              '<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>\n')
        self.assertEqual(policy_check.run(self.root), [])

    def test_banned_package_in_pubspec_and_lock(self):
        write(self.root, "apps/mobile/pubspec.yaml", "dependencies:\n  flutterwave_standard: ^1.1.0\n")
        write(self.root, "apps/mobile/pubspec.lock", '  background_locator_2:\n    dependency: "direct main"\n')
        findings = policy_check.run(self.root)
        self.assertEqual([f.rule for f in findings], ["P1-banned-package", "P1-banned-package"])
        by_path = {f.path: f.line for f in findings}
        self.assertEqual(by_path, {"apps/mobile/pubspec.lock": 1, "apps/mobile/pubspec.yaml": 2})

    def test_package_name_prefix_is_not_a_false_positive(self):
        write(self.root, "apps/mobile/pubspec.yaml", "dependencies:\n  flutterwave_standard_extra_docs: ^1.0.0\n")
        self.assertEqual(policy_check.run(self.root), [])

    def test_escrow_in_arb_copy(self):
        write(self.root, "packages/suskii_l10n/lib/l10n/app_pcm.arb", '{"pay": "We go keep am for Escrow"}')
        self.assertEqual(self.rules(), ["P2-escrow-copy"])

    def test_escrow_in_docs_or_code_comments_is_not_copy(self):
        write(self.root, "docs/adr/0002.md", "Never call it escrow.\n")
        write(self.root, "apps/mobile/lib/money.dart", "// never say escrow in copy\n")
        self.assertEqual(policy_check.run(self.root), [])

    def test_service_role_and_vendor_secrets_in_client_code(self):
        write(self.root, "apps/web-admin/src/supabase.ts", "createClient(url, process.env.SUPABASE_SERVICE_ROLE_KEY)\n")
        # Fake credentials are assembled at runtime so secret scanners do not flag this file.
        write(self.root, "apps/mobile/.env", "FLW=" + "FLWSECK" + "_TEST-abcdef1234567890\n")
        write(self.root, "packages/suskii_data/lib/keys.dart", "const k = '" + "sk_" + "live_abcdefghijklmnop1234';\n")
        rules = [f.rule for f in policy_check.run(self.root)]
        self.assertEqual(rules.count("P3-client-secret"), 3)

    def test_secrets_outside_client_roots_are_left_to_gitleaks(self):
        write(self.root, "supabase/functions/x.ts", "Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')\n")
        self.assertEqual(policy_check.run(self.root), [])

    def test_forbidden_android_permissions(self):
        write(self.root, "apps/mobile/android/app/src/main/AndroidManifest.xml",
              '<uses-permission android:name="android.permission.READ_CONTACTS"/>\n'
              '<uses-permission android:name="android.permission.RECEIVE_SMS"/>\n')
        self.assertEqual([f.rule for f in policy_check.run(self.root)], ["P4-android-permission"] * 2)

    def test_build_and_dependency_directories_are_skipped(self):
        write(self.root, "apps/mobile/build/pubspec.lock", "flutterwave_standard:\n")
        write(self.root, "apps/web/node_modules/x/package.json", '{"name": "flutterwave_standard"}')
        self.assertEqual(policy_check.run(self.root), [])

    def test_jwt_role_is_decoded_at_every_byte_offset(self):
        # The claim lands at a different base64 alignment depending on what precedes it; a
        # fixed base64 fragment only matched one alignment in three.
        for padding in ("", "x", "xy"):
            with self.subTest(padding=padding):
                write(self.root, "apps/web-customer/src/env.ts",
                      f"const key = '{fake_jwt({'iss': 'supabase' + padding, 'role': 'service' + '_role'})}';\n")
                findings = policy_check.run(self.root)
                self.assertEqual([f.rule for f in findings], ["P3-client-secret"])
                self.assertIn("JWT carrying the service", findings[0].message)

    def test_anon_jwt_is_allowed_and_other_roles_are_not(self):
        write(self.root, "apps/mobile/lib/anon.dart", f"const k = '{fake_jwt({'role': 'anon'})}';\n")
        self.assertEqual(policy_check.run(self.root), [])
        write(self.root, "apps/mobile/lib/user.dart", f"const t = '{fake_jwt({'role': 'authenticated'})}';\n")
        findings = policy_check.run(self.root)
        self.assertEqual([(f.path, f.rule) for f in findings], [("apps/mobile/lib/user.dart", "P3-client-secret")])
        self.assertIn("authenticated role", findings[0].message)

    def test_revenuecat_secret_key_in_client_code(self):
        write(self.root, "apps/mobile/lib/rc.dart", "const k = '" + "sk_" + "AbCdEfGhIjKlMnOpQrStUvWx';\n")
        self.assertEqual(self.rules(), ["P3-client-secret"])

    def test_native_and_web_file_types_are_scanned(self):
        secret = "sb_" + "secret_abcdefghijklmnop"
        for name in ("ios/Runner/Config.xcconfig", "ios/Runner/Keys.swift", "android/app/src/Keys.kt",
                     "web/env.mjs", "web/index.html"):
            write(self.root, f"apps/mobile/{name}", f"KEY = {secret}\n")
        self.assertEqual(len(policy_check.run(self.root)), 5)

    def test_workflow_literal_credentials_are_findings(self):
        write(self.root, ".github/workflows/deploy.yaml",
              "env:\n  KEY: " + "FLWSECK" + "_TEST-abcdef1234567890\n"
              f"  TOKEN: {fake_jwt({'role': 'service' + '_role'})}\n")
        findings = policy_check.run(self.root)
        self.assertEqual([(f.rule, f.line) for f in findings], [("P3-workflow-secret", 2), ("P3-workflow-secret", 3)])

    def test_workflow_references_names_and_placeholders_are_fine(self):
        placeholder = "v1," + "whsec_" + base64.b64encode(b"ci-only-placeholder-not-a-secret").decode()
        write(self.root, ".github/workflows/backend.yaml",
              "env:\n"
              "  SUPABASE_ANON_KEY: ${{ secrets.SUPABASE_ANON_KEY }}\n"
              "  NEXT_PUBLIC_SUPABASE_ANON_KEY: ${{ secrets.NEXT_PUBLIC_SUPABASE_ANON_KEY }}\n"
              "  DB: ${{ secrets.SUPABASE_DB_PASSWORD }}\n"
              f"  SEND_SMS_HOOK_SECRETS: {placeholder}\n"
              "# the service_role key never leaves the server\n")
        self.assertEqual(policy_check.run(self.root), [])

    def test_real_looking_webhook_secret_in_a_workflow_is_a_finding(self):
        value = "v1," + "whsec_" + base64.b64encode(bytes(range(32))).decode()
        write(self.root, ".github/workflows/backend.yaml", f"env:\n  SEND_SMS_HOOK_SECRETS: {value}\n")
        self.assertEqual(self.rules(), ["P3-workflow-secret"])

    def test_client_build_fed_from_a_server_secret(self):
        write(self.root, ".github/workflows/web.yaml",
              "env:\n"
              "  NEXT_PUBLIC_SUPABASE_ANON_KEY: ${{ secrets.SUPABASE_SERVICE_ROLE_KEY }}\n"
              "  SUPABASE_ANON_KEY: ${{ secrets.SUPABASE_SECRET_KEY }}\n"
              "run: flutter build apk --dart-define=SUPABASE_ANON_KEY=${{ secrets.SUPABASE_SECRET_KEY }}\n")
        findings = policy_check.run(self.root)
        self.assertEqual([f.line for f in findings], [2, 3, 4])
        self.assertTrue(all(f.rule == "P3-workflow-secret" for f in findings))

    def test_workflows_outside_the_workflow_directory_are_not_read(self):
        write(self.root, ".github/ISSUE_TEMPLATE/bug.yaml", "body: paste your service_role key here? no.\n")
        self.assertEqual(policy_check.run(self.root), [])

    def test_annotation_format(self):
        finding = policy_check.Finding("P1-banned-package", "apps/mobile/pubspec.yaml", 3, "msg")
        self.assertEqual(finding.annotation(), "::error file=apps/mobile/pubspec.yaml,line=3,title=P1-banned-package::msg")


if __name__ == "__main__":
    unittest.main()
