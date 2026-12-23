import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

const Key _goOn = ValueKey<String>('country.closed.goOn');

/// How long [_Bootstrap] takes.
const Duration _answersIn = Duration(milliseconds: 200);

/// A phone in a country where Suskii is not open (owner, 2026-12-22). In the
/// mock, as at launch, Nigeria and Rwanda are open and the other five are not.
void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  /// The app opened on a phone in [country], with the countries new accounts
  /// are made in kept in [madeIn]. [asTheServer] answers the start data as a
  /// phone gets it, see [_Bootstrap].
  Future<TestApp> openedIn(
    WidgetTester tester,
    String? country, {
    List<String?>? madeIn,
    bool asTheServer = false,
    double textScale = 1,
    ThemeMode themeMode = ThemeMode.dark,
    Size size = kPhoneSize,
  }) => TestApp.pump(
    tester,
    textScale: textScale,
    themeMode: themeMode,
    size: size,
    overrides: <Override>[
      deviceCountryProvider.overrideWithValue(country),
      if (madeIn != null)
        authRepositoryProvider.overrideWith(
          (Ref ref) => _Auth(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            madeIn,
          ),
        ),
      if (asTheServer)
        bootstrapRepositoryProvider.overrideWith(
          (Ref ref) => _Bootstrap(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            ref.watch(authRepositoryProvider),
          ),
        ),
    ],
  );

  String at(TestApp app) =>
      app.container.read(routerProvider).state.matchedLocation;

  Future<void> goOn(WidgetTester tester) async {
    await tester.tap(find.byKey(_goOn));
    await settle(tester);
  }

  testWidgets('is told so before the sign in page, and where Suskii works', (
    tester,
  ) async {
    final app = await openedIn(tester, 'GH');
    expect(at(app), AppRoutes.closedCountry);
    expect(find.text("Suskii isn't open in Ghana yet"), findsOneWidget);
    expect(
      find.text("We'll open there soon. Suskii works in Nigeria today."),
      findsOneWidget,
    );
    expect(find.text('Go on in Nigeria'), findsOneWidget);

    await goOn(tester);
    expect(at(app), AppRoutes.auth);
    expect(app.container.read(selectedCountryProvider), 'NG');
    // The start data was asked for again, for that country.
    expect(app.container.read(bootstrapProvider).value?.closedCountry, isNull);
    await app.dispose(tester);
  });

  testWidgets('somebody with an account signs in from there as always', (
    tester,
  ) async {
    final app = await openedIn(tester, 'GH');
    await goOn(tester);
    await signInThroughUi(tester);
    expect(at(app), AppRoutes.customerHome);
    await app.dispose(tester);
  });

  testWidgets('a new account is made in the country they went on in', (
    tester,
  ) async {
    final madeIn = <String?>[];
    final app = await openedIn(tester, 'GH', madeIn: madeIn);
    await goOn(tester);
    final create = find.byKey(const ValueKey<String>('auth.toCreate'));
    await tester.ensureVisible(create);
    await tester.tap(create);
    await settle(tester);
    for (final (String field, String text) in <(String, String)>[
      ('auth.email', 'new@example.com'),
      ('auth.password', 'errands2026'),
      ('auth.passwordAgain', 'errands2026'),
    ]) {
      await tester.enterText(find.byKey(ValueKey<String>(field)), text);
    }
    final submit = find.byKey(const ValueKey<String>('auth.create'));
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await settle(tester);
    expect(madeIn, <String?>['NG']);
    await app.dispose(tester);
  });

  testWidgets('is asked again on the next start, while nobody is signed in', (
    tester,
  ) async {
    final first = await openedIn(tester, 'GH');
    await goOn(tester);
    expect(at(first), AppRoutes.auth);
    await first.dispose(tester);

    final next = await openedIn(tester, 'GH');
    expect(at(next), AppRoutes.closedCountry);
    await next.dispose(tester);
  });

  testWidgets('is let through as soon as Suskii opens there', (tester) async {
    final app = await openedIn(tester, 'GH');
    expect(at(app), AppRoutes.closedCountry);
    app.database.openCountries.add('GH');
    app.container.invalidate(bootstrapProvider);
    await settle(tester);
    expect(at(app), AppRoutes.auth);
    expect(app.container.read(selectedCountryProvider), 'GH');
    await app.dispose(tester);
  });

  testWidgets('is not shown where Suskii is open, or on a phone that names no '
      'country', (tester) async {
    for (final country in <String?>['NG', 'RW', null]) {
      final app = await openedIn(tester, country);
      expect(at(app), AppRoutes.auth, reason: '$country');
      await app.dispose(tester);
    }
  });

  testWidgets('is not shown to anybody signed in, and signing out is the sign '
      'in page', (tester) async {
    final app = await openedIn(tester, 'GH', asTheServer: true);
    expect(at(app), AppRoutes.closedCountry);
    await app.run(
      tester,
      () => app.container
          .read(authRepositoryProvider)
          .signInWithPassword('ada@example.com', 'errands2026'),
    );
    expect(at(app), AppRoutes.customerHome);
    app.container.read(routerProvider).go(AppRoutes.closedCountry);
    await settle(tester);
    expect(at(app), AppRoutes.customerHome);

    expect(app.container.read(bootstrapProvider).value?.closedCountry, isNull);
    await app.run(
      tester,
      () => app.container.read(authRepositoryProvider).signOut(),
    );
    expect(at(app), AppRoutes.auth);
    // The phone is still in Ghana, and the start data says so again: the sign
    // in page stays.
    await tester.pump(_answersIn);
    await settle(tester);
    expect(app.container.read(bootstrapProvider).value?.closedCountry, 'GH');
    expect(at(app), AppRoutes.auth);
    await app.dispose(tester);
  });

  testWidgets('and nobody typing on the sign in page is taken away from it', (
    tester,
  ) async {
    final app = await openedIn(tester, 'GH');
    await goOn(tester);
    await tester.enterText(
      find.byKey(const ValueKey<String>('auth.email')),
      'ada@example.com',
    );
    app.container.invalidate(bootstrapProvider);
    await settle(tester);
    expect(at(app), AppRoutes.auth);
    expect(find.text('ada@example.com'), findsOneWidget);
    await app.dispose(tester);
  });

  // RB-08 lets a country be closed again. Somebody with an account there kept
  // a start page with one button on it, which could only fail again.
  group('somebody whose own country was closed', () {
    const signOut = ValueKey<String>('startup.signOut');

    /// A phone that kept their session. While they are signed in the server
    /// answers for their own country, whichever one is asked for.
    Future<TestApp> opened(
      WidgetTester tester, {
      String refusal = ErrorCodes.countryDisabled,
      double textScale = 1,
      ThemeMode themeMode = ThemeMode.dark,
      Size size = kPhoneSize,
    }) => TestApp.pump(
      tester,
      textScale: textScale,
      themeMode: themeMode,
      size: size,
      overrides: <Override>[
        deviceCountryProvider.overrideWithValue('GH'),
        appConfigProvider.overrideWithValue(_withSupport),
        authRepositoryProvider.overrideWith(
          (Ref ref) => _Restored(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
        bootstrapRepositoryProvider.overrideWith(
          (Ref ref) => _OwnCountryClosed(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            ref.watch(authRepositoryProvider),
            refusal,
          ),
        ),
      ],
    );

    testWidgets('is told at once, and can sign out or write to support', (
      tester,
    ) async {
      final app = await opened(tester);
      expect(at(app), AppRoutes.startupError);
      expect(find.text(l10n.errCountryDisabled), findsOneWidget);
      expect(find.text(_withSupport.supportEmail), findsOneWidget);

      await tester.tap(find.byKey(signOut));
      await settle(tester);
      expect(at(app), AppRoutes.closedCountry);
      await goOn(tester);
      expect(at(app), AppRoutes.auth);
      await app.dispose(tester);
    });

    testWidgets('while somebody offline is offered only another try', (
      tester,
    ) async {
      final app = await opened(tester, refusal: ErrorCodes.network);
      expect(at(app), AppRoutes.startupError);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      expect(find.text(l10n.actionRetry), findsOneWidget);
      expect(find.byKey(signOut), findsNothing);
      expect(find.text(_withSupport.supportEmail), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('and reaches both on a small phone at the largest text', (
      tester,
    ) async {
      for (final mode in <ThemeMode>[ThemeMode.light, ThemeMode.dark]) {
        final app = await opened(
          tester,
          textScale: 2,
          themeMode: mode,
          size: const Size(320, 568),
        );
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.text(_withSupport.supportEmail));
        await tester.ensureVisible(find.byKey(signOut));
        await settle(tester);
        await tester.tap(find.byKey(signOut));
        await settle(tester);
        expect(at(app), AppRoutes.closedCountry);
        await app.dispose(tester);
      }
    });
  });

  testWidgets('the page reads on a small phone at the largest text, in light '
      'and dark', (tester) async {
    for (final mode in <ThemeMode>[ThemeMode.light, ThemeMode.dark]) {
      final app = await openedIn(
        tester,
        'CI',
        textScale: 2,
        themeMode: mode,
        size: const Size(320, 568),
      );
      expect(tester.takeException(), isNull);
      expect(
        find.text(l10n.closedCountryTitle(l10n.countryCi)),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byKey(_goOn));
      await goOn(tester);
      expect(at(app), AppRoutes.auth);
      await app.dispose(tester);
    }
  });
}

/// The start data as the server gives it. An account with a country of its
/// own is told of no closed one; the mock does not know who is signed in and
/// always says it. And the answer takes longer than a frame, so the app has
/// turned to the page for its new state before it comes.
class _Bootstrap extends MockBootstrapRepository {
  _Bootstrap(super.db, super.behavior, this.auth);

  final AuthRepository auth;

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) async {
    final session = await auth.authStateChanges().first;
    await Future<void>.delayed(_answersIn);
    final answer = await super.getBootstrap(countryCode: countryCode);
    return session.user == null ? answer : answer.copyWith(closedCountry: null);
  }
}

/// Signed in from the start, as a phone that kept its session is, until they
/// sign out.
class _Restored extends MockAuthRepository {
  _Restored(super.db, super.behavior);

  bool _kept = true;

  @override
  Stream<AuthState> authStateChanges() async* {
    if (_kept) {
      yield AuthState(
        status: AuthStatus.signedIn,
        user: db.users[behavior.currentUserId],
      );
      yield* super.authStateChanges().skip(1);
    } else {
      yield* super.authStateChanges();
    }
  }

  @override
  Future<void> signOut() {
    _kept = false;
    return super.signOut();
  }
}

/// No start data while somebody is signed in, for the reason given.
class _OwnCountryClosed extends MockBootstrapRepository {
  _OwnCountryClosed(super.db, super.behavior, this.auth, this.refusal);

  final AuthRepository auth;
  final String refusal;

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) async {
    final session = await auth.authStateChanges().first;
    if (session.user != null) throw AppError(refusal);
    return super.getBootstrap(countryCode: countryCode);
  }
}

const AppConfig _withSupport = AppConfig(
  flavor: AppFlavor.dev,
  supabaseUrl: '',
  supabaseAnonKey: '',
  aiServiceBaseUrl: '',
  sentryDsn: '',
  privacyPolicyUrl: '',
  termsUrl: '',
  supportEmail: 'support@example.com',
  googleWebClientId: '',
  googleIosClientId: '',
  googleMapsApiKey: '',
  firebaseApiKey: '',
  firebaseAppId: '',
  firebaseMessagingSenderId: '',
  firebaseProjectId: '',
  revenueCatAndroidKey: '',
  revenueCatIosKey: '',
);

/// Keeps the country each new account is made in.
class _Auth extends MockAuthRepository {
  _Auth(super.db, super.behavior, this.madeIn);

  final List<String?> madeIn;

  @override
  Future<void> signUpWithPassword(
    String email,
    String password, {
    String? countryCode,
    String? language,
  }) {
    madeIn.add(countryCode);
    return super.signUpWithPassword(
      email,
      password,
      countryCode: countryCode,
      language: language,
    );
  }
}
