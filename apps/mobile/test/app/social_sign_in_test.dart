import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/social_sign_in.dart';

const _config = AppConfig(
  flavor: AppFlavor.dev,
  supabaseUrl: '',
  supabaseAnonKey: '',
  aiServiceBaseUrl: '',
  sentryDsn: '',
  privacyPolicyUrl: '',
  termsUrl: '',
  supportEmail: '',
  googleWebClientId: 'web-client',
  googleIosClientId: '',
  googleMapsApiKey: '',
  firebaseApiKey: '',
  firebaseAppId: '',
  firebaseMessagingSenderId: '',
  firebaseProjectId: '',
  revenueCatAndroidKey: '',
  revenueCatIosKey: '',
);

Matcher _failed(SocialProvider provider) => throwsA(
  isA<SocialSignInFailed>().having((e) => e.provider, 'provider', provider),
);

/// S12: any failure but a cancel was worded "Please sign in to continue."
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<SocialCredential> google(_Google sdk) =>
      NativeSocialSignIn(_config, google: sdk).obtain(SocialProvider.google);

  test('whatever Google reports, but for a cancel, is a sign in that failed '
      'on this phone', () async {
    for (final code in GoogleSignInExceptionCode.values) {
      final attempt = google(
        _Google(onAuthenticate: () => throw GoogleSignInException(code: code)),
      );
      await expectLater(
        attempt,
        code == GoogleSignInExceptionCode.canceled
            ? throwsA(isA<SocialSignInCancelled>())
            : _failed(SocialProvider.google),
        reason: code.name,
      );
    }
  });

  test(
    'so are an answer without a token and an error of another kind',
    () async {
      await expectLater(
        google(_Google(onAuthenticate: _NoToken.new)),
        _failed(SocialProvider.google),
      );
      await expectLater(
        google(
          _Google(
            onAuthenticate: () => throw PlatformException(code: 'no_activity'),
          ),
        ),
        _failed(SocialProvider.google),
      );
    },
  );

  test(
    "and a start of Google's kit that failed, which is tried again",
    () async {
      final sdk = _Google(
        onInitialize: () => throw PlatformException(code: 'play_services'),
        onAuthenticate: _NoToken.new,
      );
      final signIn = NativeSocialSignIn(_config, google: sdk);
      for (var tries = 1; tries <= 2; tries++) {
        await expectLater(
          signIn.obtain(SocialProvider.google),
          _failed(SocialProvider.google),
        );
        expect(sdk.initializations, tries);
      }
    },
  );

  test('Apple follows the same rule', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    // Its kit answers nothing in a test, which is an error of another kind.
    await expectLater(
      NativeSocialSignIn(_config).obtain(SocialProvider.apple),
      _failed(SocialProvider.apple),
    );
  });
}

class _Google extends Fake implements GoogleSignIn {
  _Google({required this.onAuthenticate, this.onInitialize});

  final GoogleSignInAccount Function() onAuthenticate;
  final void Function()? onInitialize;
  int initializations = 0;

  @override
  Future<void> initialize({
    String? clientId,
    String? serverClientId,
    String? nonce,
    String? hostedDomain,
  }) async {
    initializations++;
    onInitialize?.call();
  }

  @override
  Future<GoogleSignInAccount> authenticate({
    List<String> scopeHint = const <String>[],
  }) async => onAuthenticate();
}

class _NoToken extends Fake implements GoogleSignInAccount {
  @override
  GoogleSignInAuthentication get authentication =>
      const GoogleSignInAuthentication(idToken: null);
}
