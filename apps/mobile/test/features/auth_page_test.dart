import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/error_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/app/social_sign_in.dart';

import '../support/harness.dart';

/// The sign in page, which is the first thing a new person sees (owner,
/// 2026-12-22). The journeys through it are in `test/flows`.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  Finder key(String name) => find.byKey(ValueKey<String>('auth.$name'));

  /// From sign in to the step that takes the emailed code.
  Future<void> askForResetCode(WidgetTester tester) async {
    await tester.enterText(key('email'), 'ada@example.com');
    await tester.ensureVisible(key('forgot'));
    await tester.tap(key('forgot'));
    await settle(tester);
    await tester.tap(key('sendReset'));
    await settle(tester);
  }

  testWidgets('says what Suskii is, with Create account in sight beside Sign '
      'in on a small phone', (tester) async {
    // 360 x 640 with a status bar and a three button navigation bar.
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
    final app = await TestApp.pump(tester, size: const Size(360, 640));
    expect(find.text(l10n.authAbout), findsOneWidget);

    final signIn = tester.getRect(key('signIn'));
    final create = tester.getRect(key('toCreate'));
    expect(create.size, signIn.size);
    expect(create.top, greaterThan(signIn.bottom));
    expect(
      create.top,
      lessThan(
        key('google').evaluate().isEmpty
            ? double.infinity
            : tester.getRect(key('google')).top,
      ),
    );
    expect(create.bottom, lessThanOrEqualTo(640 - 48));

    // The terms and the privacy policy stay on the page.
    await tester.scrollUntilVisible(
      find.textContaining(l10n.authLegalPrefix, findRichText: true),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.textContaining(l10n.legalTerms, findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining(l10n.legalPrivacy, findRichText: true),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  // Accounts did not move to the new servers, and nothing can tell who had
  // one, so whoever is refused reads it (S3, D8).
  testWidgets('somebody whose account did not move is told to make it again, '
      'where the password and the reset code fail them', (tester) async {
    const again = 'Please create your account again';
    final app = await TestApp.pump(tester);
    expect(find.textContaining(again), findsNothing);

    await tester.enterText(key('email'), 'ada@example.com');
    await tester.enterText(key('password'), 'short');
    await tester.ensureVisible(key('signIn'));
    await tester.tap(key('signIn'));
    await settle(tester);
    expect(find.textContaining(again), findsOneWidget);
    expect(key('toCreate'), findsOneWidget);
    expect(key('forgot'), findsOneWidget);

    await askForResetCode(tester);
    expect(find.textContaining(again), findsOneWidget);
    await app.dispose(tester);
  });

  // The server sends one a minute, and refuses an earlier ask (E2).
  testWidgets('another code can be asked for once the server would send it', (
    tester,
  ) async {
    final app = await TestApp.pump(tester);
    await askForResetCode(tester);
    bool offered() => tester.widget<TextButton>(key('resend')).enabled;
    await tester.pump(const Duration(seconds: 50));
    expect(offered(), isFalse);
    await tester.pump(const Duration(seconds: 10));
    expect(offered(), isTrue);
    await app.dispose(tester);
  });

  // It said the password was too weak, and Back opened a sign in form that
  // did nothing: the reset code had already signed the person in (S9).
  testWidgets('a new password that is the old one says so, and Back then goes '
      'on signed in', (tester) async {
    final app = await TestApp.pump(tester);
    await app.run(
      tester,
      () => app.container
          .read(authRepositoryProvider)
          .signUpWithPassword('ada@example.com', 'errands2026'),
    );
    await askForResetCode(tester);
    await tester.enterText(key('code'), '123456');
    await tester.enterText(key('newPassword'), 'errands2026');
    await tester.ensureVisible(key('savePassword'));
    await tester.tap(key('savePassword'));
    await settle(tester);
    expect(find.text(l10n.errSamePassword), findsOneWidget);

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(
      app.container.read(routerProvider).state.matchedLocation,
      AppRoutes.customerHome,
    );
    await app.dispose(tester);
  });

  // It said "Please sign in to continue." (S12).
  testWidgets('a Google sign in that fails says so, and that a password still '
      'works', (tester) async {
    final app = await TestApp.pump(
      tester,
      overrides: <Override>[
        socialSignInProvider.overrideWithValue(const _FailingSocial()),
      ],
    );
    await tester.ensureVisible(key('google'));
    await tester.tap(key('google'));
    await settle(tester);
    expect(
      find.text(
        'Google sign-in did not work on this phone. Try again, or use your '
        'email and a password.',
      ),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  test('a code that is dead rather than wrong, and a staff account, are told '
      'what to do', () {
    String words(String code) => localizedError(l10n, AppError(code));
    expect(words(ErrorCodes.otpInvalid), contains('expired. Ask for a new'));
    expect(words(ErrorCodes.secondFactorRequired), contains('ask them'));
  });

  testWidgets('Create account is not cut short at 2x text', (tester) async {
    final app = await TestApp.pump(
      tester,
      size: const Size(360, 640),
      textScale: 2,
    );
    await tester.scrollUntilVisible(
      key('toCreate'),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    final label = tester.renderObject<RenderParagraph>(
      find.descendant(of: key('toCreate'), matching: find.byType(RichText)),
    );
    expect(label.text.toPlainText(), l10n.authCreateAccount);
    expect(label.didExceedMaxLines, isFalse);
    await app.dispose(tester);
  });
}

class _FailingSocial implements SocialSignIn {
  const _FailingSocial();

  @override
  bool get googleAvailable => true;

  @override
  bool get appleAvailable => false;

  @override
  Future<SocialCredential> obtain(SocialProvider provider) async =>
      throw SocialSignInFailed(provider);
}
