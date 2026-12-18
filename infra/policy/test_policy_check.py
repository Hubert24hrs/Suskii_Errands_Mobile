import base64
import json
import os
import tempfile
import unittest
from pathlib import Path

import policy_check


def write(root: Path, relative: str, content: str) -> None:
    path = root / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


# Fake credentials are assembled at runtime so secret scanners do not flag this file.
def jwt(payload: dict) -> str:
    def part(value: dict) -> str:
        return base64.urlsafe_b64encode(json.dumps(value, separators=(",", ":")).encode()).decode().rstrip("=")

    return ".".join([part({"alg": "HS256", "typ": "JWT"}), part(payload), "c2lnbmF0dXJl"])


def signing_secret(raw: bytes) -> str:
    return "whsec" + "_" + base64.b64encode(raw).decode()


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

    def test_secret_names_outside_client_roots_are_fine(self):
        write(self.root, "supabase/functions/x.ts", "Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')\n")
        write(self.root, ".github/workflows/deploy.yaml", "env:\n  KEY: ${{ secrets.SUPABASE_SERVICE_ROLE_KEY }}\n")
        self.assertEqual(policy_check.run(self.root), [])

    def test_a_service_role_jwt_is_caught_at_every_alignment(self):
        # Supabase's own key puts the claim after `iss` and `ref`, where a single literal misses it.
        payloads = [
            {"iss": "supabase", "ref": "abcdefghijklmnopqrst", "role": "service_role", "iat": 1, "exp": 2},
            {"role": "service_role"},
            {"a": 1, "role": "service_role"},
            {"ab": 1, "role": "service_role"},
        ]
        for number, payload in enumerate(payloads):
            write(self.root, f"apps/web-admin/src/k{number}.ts", f"const key = '{jwt(payload)}';\n")
        findings = policy_check.run(self.root)
        self.assertEqual(sorted(f.path for f in findings), [f"apps/web-admin/src/k{n}.ts" for n in range(4)])
        self.assertEqual({f.rule for f in findings}, {"P3-client-secret"})

    def test_an_anon_jwt_is_not_a_secret(self):
        anon = jwt({"iss": "supabase", "ref": "abcdefghijklmnopqrst", "role": "anon", "iat": 1, "exp": 2})
        write(self.root, "apps/web-customer/.env.example", f"NEXT_PUBLIC_SUPABASE_ANON_KEY={anon}\n")
        self.assertEqual(policy_check.run(self.root), [])

    def test_key_material_is_caught_anywhere_in_the_repository(self):
        service = jwt({"iss": "supabase", "ref": "abcdefghijklmnopqrst", "role": "service_role"})
        revenuecat = "sk" + "_" + "a1B2c3D4" * 4
        write(self.root, ".github/workflows/deploy.yaml", f"env:\n  KEY: {service}\n")
        write(self.root, "scripts/seed.sh", f"export RC_KEY={revenuecat}\n")
        write(self.root, "supabase/config.toml", f'secret = "{signing_secret(os.urandom(32))}"\n')
        write(self.root, "services/x/server.mjs", "const k = '" + "FLWSECK" + "_TEST-abcdef1234567890';\n")
        write(self.root, "apps/web-customer/public/pay.html", f"<script>const k = '{revenuecat}'</script>\n")
        findings = {(f.rule, f.path) for f in policy_check.run(self.root)}
        self.assertEqual(findings, {
            ("P5-key-material", ".github/workflows/deploy.yaml"),
            ("P5-key-material", "scripts/seed.sh"),
            ("P5-key-material", "supabase/config.toml"),
            ("P5-key-material", "services/x/server.mjs"),
            ("P3-client-secret", "apps/web-customer/public/pay.html"),
        })

    def test_a_placeholder_signing_secret_is_not_a_secret(self):
        write(self.root, ".github/workflows/ci.yaml",
              f"SEND_SMS_HOOK_SECRETS: v1,{signing_secret(b'ci-only-placeholder-not-a-secret')}\n")
        write(self.root, "supabase/.env.example", f"SEND_SMS_HOOK_SECRETS=v1,{signing_secret(bytes(32))}\n")
        self.assertEqual(policy_check.run(self.root), [])

    def test_a_private_key_counts_with_its_body_not_as_a_template(self):
        header = "-----BEGIN " + "PRIVATE KEY-----"
        write(self.root, "supabase/functions/x_test.ts", "const pem = `" + header + "\\n${b64}\\n`;\n")
        self.assertEqual(policy_check.run(self.root), [])
        body = base64.b64encode(os.urandom(48)).decode()
        write(self.root, "infra/keys/server.txt", f"{header}\n{body}\n")
        self.assertEqual([(f.rule, f.path, f.line) for f in policy_check.run(self.root)],
                         [("P5-key-material", "infra/keys/server.txt", 1)])

    def test_forbidden_android_permissions(self):
        write(self.root, "apps/mobile/android/app/src/main/AndroidManifest.xml",
              '<uses-permission android:name="android.permission.READ_CONTACTS"/>\n'
              '<uses-permission android:name="android.permission.RECEIVE_SMS"/>\n')
        self.assertEqual([f.rule for f in policy_check.run(self.root)], ["P4-android-permission"] * 2)

    def test_build_and_dependency_directories_are_skipped(self):
        write(self.root, "apps/mobile/build/pubspec.lock", "flutterwave_standard:\n")
        write(self.root, "apps/web/node_modules/x/package.json", '{"name": "flutterwave_standard"}')
        self.assertEqual(policy_check.run(self.root), [])

    def test_annotation_format(self):
        finding = policy_check.Finding("P1-banned-package", "apps/mobile/pubspec.yaml", 3, "msg")
        self.assertEqual(finding.annotation(), "::error file=apps/mobile/pubspec.yaml,line=3,title=P1-banned-package::msg")


if __name__ == "__main__":
    unittest.main()
