import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/feature_switches.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// The mock bootstrap with the server's switches replaced by [flags]: what a
/// real backend sends when it has no row for a switch, or has it off.
class _Switches implements BootstrapRepository {
  _Switches(this.inner, this.flags);

  final BootstrapRepository inner;
  final Map<String, bool> flags;

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) async {
    final boot = await inner.getBootstrap(countryCode: countryCode);
    return boot.copyWith(featureFlags: flags);
  }

  @override
  Stream<AppNotification> watchNotifications() => inner.watchNotifications();
}

Override _switches(Map<String, bool> flags) =>
    bootstrapRepositoryProvider.overrideWith(
      (ref) => _Switches(
        MockBootstrapRepository(
          ref.watch(mockDatabaseProvider),
          ref.watch(mockBehaviorProvider),
        ),
        flags,
      ),
    );

/// A build that has a backend configured, as every release build has. The
/// repositories stay the mocks: only what the app decides from "is this the
/// demo build" changes.
const AppConfig _releaseConfig = AppConfig(
  flavor: AppFlavor.prod,
  supabaseUrl: 'https://project.invalid',
  supabaseAnonKey: 'public-anon-key',
  aiServiceBaseUrl: '',
  sentryDsn: '',
  privacyPolicyUrl: '',
  termsUrl: '',
  supportEmail: '',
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

/// A phone that gives no position, so Events lists the meet-ups at once
/// instead of waiting on the platform for a fix.
class _NoLocation implements DeviceLocation {
  const _NoLocation();

  @override
  Future<bool> canAsk() async => false;

  @override
  Future<LocationAccess> ensureAccess() async => LocationAccess.denied;

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      const LocationReading.missing('location_denied');

  @override
  Future<GeoPoint?> lastKnownIfGranted() async => null;

  @override
  Future<GeoPoint?> positionForAlert({
    Duration wait = const Duration(seconds: 4),
    Duration maxAge = const Duration(minutes: 5),
  }) async => null;

  @override
  Future<bool> openSettings() async => false;

  @override
  Future<bool> openLocationSettings() async => false;

  @override
  Stream<LiveFix> watch({int distanceFilter = 20}) =>
      const Stream<LiveFix>.empty();
}

const Size _tall = Size(412, 3200);
const Key _promosTile = ValueKey<String>('profile.promos');
const Key _referralsTile = ValueKey<String>('profile.referrals');

void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  Future<TestApp> signedIn(
    WidgetTester tester, {
    List<Override> overrides = const <Override>[],
    Size size = kPhoneSize,
  }) async {
    final app = await TestApp.pump(tester, size: size, overrides: overrides);
    await signInThroughUi(tester);
    return app;
  }

  Future<void> go(WidgetTester tester, TestApp app, String route) async {
    app.container.read(routerProvider).go(route, extra: const InAppLaunch());
    await settle(tester);
    expect(tester.takeException(), isNull, reason: route);
  }

  String location(TestApp app) =>
      app.container.read(routerProvider).state.matchedLocation;

  group('Promos and Referrals follow the server', () {
    testWidgets('switched on, the profile lists both and both pages open', (
      tester,
    ) async {
      // The whole list on screen at once, so "not there" below means absent
      // and not merely scrolled out of a lazy list.
      final app = await signedIn(tester, size: _tall);
      await go(tester, app, AppRoutes.customerProfile);
      expect(find.byKey(_promosTile), findsOneWidget);
      expect(find.byKey(_referralsTile), findsOneWidget);

      await go(tester, app, AppRoutes.customerPromos);
      expect(location(app), AppRoutes.customerPromos);
      await go(tester, app, AppRoutes.customerReferrals);
      expect(location(app), AppRoutes.customerReferrals);
      await app.dispose(tester);
    });

    testWidgets('a backend that sends no switch hides both', (tester) async {
      final app = await signedIn(
        tester,
        size: _tall,
        overrides: [_switches(const <String, bool>{})],
      );
      await go(tester, app, AppRoutes.customerProfile);
      expect(find.byKey(_promosTile), findsNothing);
      expect(find.byKey(_referralsTile), findsNothing);
      expect(find.text(l10n.profilePromos), findsNothing);
      expect(find.text(l10n.profileReferrals), findsNothing);
      // What sits beside them is still there.
      expect(find.text(l10n.profileWallet), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('each switch hides only its own page', (tester) async {
      final app = await signedIn(
        tester,
        size: _tall,
        overrides: [
          _switches(const <String, bool>{'promos': false, 'referrals': true}),
        ],
      );
      await go(tester, app, AppRoutes.customerProfile);
      expect(find.byKey(_promosTile), findsNothing);
      expect(find.byKey(_referralsTile), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets("a friend's code is asked for beside the phone number only "
        'while referrals are on', (tester) async {
      const code = ValueKey<String>('phone.friendCode');
      for (final on in <bool>[true, false]) {
        final app = await signedIn(
          tester,
          overrides: [
            _switches(<String, bool>{'referrals': on}),
          ],
        );
        await go(tester, app, AppRoutes.setupPhone);
        expect(find.byKey(code), on ? findsOneWidget : findsNothing);
        await app.dispose(tester);
      }
    });

    testWidgets('a link to a hidden page opens the profile instead', (
      tester,
    ) async {
      final app = await signedIn(
        tester,
        overrides: [_switches(const <String, bool>{})],
      );
      await go(tester, app, AppRoutes.customerPromos);
      expect(location(app), AppRoutes.customerProfile);
      await go(tester, app, AppRoutes.customerHome);
      await go(tester, app, AppRoutes.customerReferrals);
      expect(location(app), AppRoutes.customerProfile);
      await app.dispose(tester);
    });

    testWidgets('the payment page offers a promo code only when promos are '
        'switched on', (tester) async {
      final on = await signedIn(tester, size: _tall);
      await go(tester, on, AppRoutes.customerRequestPayPath('req-6'));
      expect(find.text(l10n.payPromoTitle), findsWidgets);
      expect(find.text(l10n.payMethodTitle), findsOneWidget);
      await on.dispose(tester);

      final off = await signedIn(
        tester,
        size: _tall,
        overrides: [_switches(const <String, bool>{})],
      );
      await go(tester, off, AppRoutes.customerRequestPayPath('req-6'));
      expect(find.text(l10n.payPromoTitle), findsNothing);
      expect(find.text(l10n.payPromoApply), findsNothing);
      // The rest of the page is unchanged: there is still a way to pay.
      expect(find.text(l10n.payMethodTitle), findsOneWidget);
      await off.dispose(tester);
    });

    testWidgets("Meet's Events page shows the referral code only when "
        'referrals are switched on', (tester) async {
      const card = ValueKey<String>('meet.events.invite');
      final noFix = deviceLocationProvider.overrideWithValue(
        const _NoLocation(),
      );
      final on = await signedIn(tester, size: _tall, overrides: [noFix]);
      await go(tester, on, AppRoutes.meetEvents);
      expect(find.byKey(card), findsOneWidget);
      await on.dispose(tester);

      final off = await signedIn(
        tester,
        size: _tall,
        overrides: [noFix, _switches(const <String, bool>{})],
      );
      await go(tester, off, AppRoutes.meetEvents);
      expect(find.byKey(card), findsNothing);
      expect(find.text(l10n.meetEventsInviteTitle), findsNothing);
      // The meet-ups themselves are still listed.
      expect(
        find.byKey(const ValueKey<String>('meet.events.trending')),
        findsOneWidget,
      );
      await off.dispose(tester);
    });
  });

  // C8: the switch is off until the staff console turns it on, and the server
  // then refuses every conversation.
  testWidgets('Ask Suskii follows its switch, for the pages that ask and for '
      'a link', (tester) async {
    bool? on(TestApp app) =>
        app.container.read(bootstrapProvider).value?.askSuskiiOn;

    final open = await signedIn(tester);
    expect(on(open), isTrue);
    await go(tester, open, AppRoutes.customerConcierge);
    expect(location(open), AppRoutes.customerConcierge);
    await open.dispose(tester);

    for (final flags in const <Map<String, bool>>[
      <String, bool>{'concierge.text': false},
      // A backend that has never heard of it.
      <String, bool>{},
    ]) {
      final app = await signedIn(tester, overrides: [_switches(flags)]);
      expect(on(app), isFalse);
      for (final link in <String>[
        AppRoutes.customerConcierge,
        '${AppRoutes.customerConciergeVoice}?conversationId=c-1',
      ]) {
        await go(tester, app, AppRoutes.customerRequests);
        await go(tester, app, link);
        expect(location(app), AppRoutes.customerHome, reason: '$flags $link');
      }
      await app.dispose(tester);
    }
  });

  // Shipped off: the published texts have to name the two answers first.
  testWidgets('the name and the birth date on an ID are asked for only while '
      'the server says so', (tester) async {
    Future<bool?> asked({
      bool switched = false,
      List<Override> overrides = const <Override>[],
    }) async {
      final app = await signedIn(tester, overrides: overrides);
      app.behavior.idDetailsAsked = switched;
      app.container.invalidate(bootstrapProvider);
      await settle(tester);
      final on = app.container.read(bootstrapProvider).value?.idDetailsOn;
      await app.dispose(tester);
      return on;
    }

    expect(await asked(), isFalse);
    expect(await asked(switched: true), isTrue);
    // A backend that has never heard of it.
    expect(
      await asked(overrides: [_switches(const <String, bool>{})]),
      isFalse,
    );
  });

  group('voice Ask Suskii belongs to the demo build alone', () {
    testWidgets('the demo build offers it', (tester) async {
      final app = await signedIn(tester);
      await go(tester, app, AppRoutes.customerConcierge);
      expect(find.byTooltip(l10n.conciergeVoice), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('a build with a backend does not, even when the backend says '
        'the language has voice', (tester) async {
      final app = await signedIn(
        tester,
        overrides: [
          appConfigProvider.overrideWithValue(_releaseConfig),
          supabaseGatewayProvider.overrideWithValue(null),
        ],
      );
      // The mock bootstrap says English has voice, as a production database
      // did until 20261220140000.
      expect(
        app.container.read(bootstrapProvider).value?.voiceLanguages['en'],
        isTrue,
      );
      await go(tester, app, AppRoutes.customerConcierge);
      expect(location(app), AppRoutes.customerConcierge);
      expect(find.byTooltip(l10n.conciergeVoice), findsNothing);
      expect(find.byIcon(Icons.mic_outlined), findsNothing);

      // And a link straight to the voice page lands on the text one.
      await go(tester, app, AppRoutes.customerHome);
      await go(
        tester,
        app,
        '${AppRoutes.customerConciergeVoice}?conversationId=c-1',
      );
      expect(location(app), AppRoutes.customerConcierge);
      await app.dispose(tester);
    });
  });
}
