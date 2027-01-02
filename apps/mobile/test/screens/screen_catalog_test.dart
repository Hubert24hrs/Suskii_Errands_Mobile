import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/app.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';
import '../support/kyc.dart';

/// Every route, rendered on the mock backend, in both themes and at 200%
/// text: a screen that throws, overflows or fails to lay out at the largest
/// text size the spec requires fails here (spec: text scaling to 200%).
///
/// Goldens for each route are recorded under `goldens/catalog/` with the
/// `golden` tag, so the default run stays fast and the recording is a
/// deliberate `flutter test --tags golden --update-goldens`.
///
/// The goldens run at [recordedAt]: the mock data is dated relative to the
/// clock and the wallet and earnings screens print those dates, so on the
/// wall clock the goldens drift a little every day.
const List<String> customerRoutes = <String>[
  AppRoutes.customerHome,
  AppRoutes.customerRequests,
  AppRoutes.customerMessages,
  AppRoutes.customerProfile,
  AppRoutes.customerRequestsNew,
  AppRoutes.customerConcierge,
  '/customer/requests/req-1',
  '/customer/requests/req-2',
  '/customer/requests/req-3/track',
  '/customer/requests/req-1/chat',
  '/customer/requests/req-6/pay',
  AppRoutes.customerWallet,
  AppRoutes.customerReferrals,
  AppRoutes.customerPromos,
  AppRoutes.disputes,
  '/disputes/disp-1',
  AppRoutes.customerSupport,
  '/customer/support/ticket-1',
  AppRoutes.customerSettings,
  AppRoutes.verifyCustomer,
  AppRoutes.providerOnboarding,
  AppRoutes.providerKyc,
];

const List<String> providerRoutes = <String>[
  AppRoutes.providerFeed,
  AppRoutes.providerJobs,
  AppRoutes.providerEarnings,
  AppRoutes.providerProfile,
  AppRoutes.providerOffers,
  AppRoutes.providerTools,
  AppRoutes.providerOrg,
];

/// Suskii Meet v5 (design §6.10), with `meet.v5` on in the mock. Light or
/// dark with the app over the doodle wallpaper.
const List<String> meetRoutes = <String>[
  AppRoutes.meetWelcome,
  AppRoutes.meetOnboarding,
  AppRoutes.meetDiscover,
  '/meet/profile/meet-p-zainab',
  '/meet/matches/meet-m-1',
  AppRoutes.meetLikes,
  AppRoutes.meetChats,
  '/meet/chats/meet-c-1',
  AppRoutes.meetStatusNew,
  '/meet/statuses/meet-p-chidi',
  AppRoutes.meetNearby,
  '/meet/events/meet-1',
  AppRoutes.meetNew,
  AppRoutes.meetMe,
  AppRoutes.meetMePhotos,
  AppRoutes.meetMePrivacy,
  AppRoutes.meetSafety,
  AppRoutes.meetFilters,
  AppRoutes.meetExplore,
  '/meet/stack/popular',
  AppRoutes.meetEvents,
  AppRoutes.meetRequests,
  AppRoutes.meetMeSettings,
  AppRoutes.meetMeBasics,
  AppRoutes.meetMePrefs,
  AppRoutes.meetMeVip,
];

final Clock recordedAt = Clock.fixed(DateTime.utc(2026, 9, 27, 12));

String _slug(String route) =>
    route.replaceAll(RegExp('^/'), '').replaceAll(RegExp('[^a-z0-9]+'), '_');

Future<TestApp> _signedIn(
  WidgetTester tester, {
  ThemeMode mode = ThemeMode.dark,
  double textScale = 1,
  bool provider = false,
}) async {
  final app = await TestApp.pump(tester, themeMode: mode, textScale: textScale);
  await signInThroughUi(tester);
  if (provider) {
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await settle(tester);
  }
  return app;
}

Future<void> _visit(WidgetTester tester, TestApp app, String route) async {
  // As the app itself opens each screen. A link from outside holds a call or
  // somebody's Meet profile or status behind a tap (InAppLaunch), which the
  // flows cover.
  app.container.read(routerProvider).go(route, extra: const InAppLaunch());
  await settle(tester);
  expect(tester.takeException(), isNull, reason: route);
  expect(
    app.container.read(routerProvider).state.matchedLocation,
    isNot(AppRoutes.startupError),
    reason: route,
  );
}

/// How a provider sends their ID, in the states people meet: the form, and
/// what the page of the documents says before and after it. [seen] gets the
/// name of each, which is also that of its picture.
Future<void> _idStates(
  WidgetTester tester,
  TestApp app,
  Future<void> Function(String name) seen,
) async {
  final l10n = lookupAppLocalizations(const Locale('en'));
  const waiting = KycStepStatus.inReview;
  const refused = KycStepStatus.rejected;
  const approved = KycStepStatus.verified;

  /// The page of somebody whose country asks for an ID and nothing else.
  Future<void> page(
    List<KycStep> steps, {
    KycStepStatus overall = KycStepStatus.inProgress,
  }) async {
    final me = app.behavior.currentUserId;
    app.database.kycProfiles[me] = ProviderKycProfile(
      userId: me,
      kind: ProviderKind.individual,
      serviceCategoryIds: const <String>[],
      serviceAreaIds: const <String>[],
      steps: steps,
      overallStatus: overall,
      submittedForReviewAt: DateTime.utc(2100),
    );
    await _visit(tester, app, AppRoutes.customerHome);
    await _visit(tester, app, AppRoutes.providerKyc);
  }

  await page(idNotStarted, overall: KycStepStatus.notStarted);
  await tapOn(tester, kycNext);
  await seen('provider_id_form');
  await chooseKind(tester, l10n.idNin);
  await seen('provider_id_form_nin');

  // With the name and the birth date asked for, and sent empty.
  app.behavior.idDetailsAsked = true;
  app.container.invalidate(bootstrapProvider);
  await settle(tester);
  await chooseKind(tester, l10n.idPassport);
  await tapOn(tester, idSend);
  await seen('provider_id_form_passport');
  await tapOn(tester, find.byKey(const ValueKey<String>('id.country')));
  await seen('provider_id_countries');

  await page(idHalves(KycStepStatus.inProgress, KycStepStatus.notStarted));
  await seen('provider_kyc_photo_missing');
  await page(idHalves(waiting, waiting), overall: waiting);
  await seen('provider_kyc_pending');
  await page(
    idHalves(waiting, refused, photoReason: 'kycRejectDocUnreadable'),
    overall: refused,
  );
  await seen('provider_kyc_rejected');
  await tapOn(tester, kycNext);
  await seen('provider_id_form_photo_refused');
  await page(idHalves(approved, approved), overall: approved);
  await seen('provider_kyc_verified');
}

void main() {
  for (final double scale in <double>[1, 2]) {
    for (final ThemeMode mode in <ThemeMode>[ThemeMode.dark, ThemeMode.light]) {
      final label = '${mode.name} @${scale}x';
      testWidgets('customer screens render ($label)', (tester) async {
        final app = await _signedIn(tester, mode: mode, textScale: scale);
        for (final route in customerRoutes) {
          await _visit(tester, app, route);
        }
        await app.dispose(tester);
      });
      testWidgets('provider screens render ($label)', (tester) async {
        final app = await _signedIn(
          tester,
          mode: mode,
          textScale: scale,
          provider: true,
        );
        for (final route in providerRoutes) {
          await _visit(tester, app, route);
        }
        await app.dispose(tester);
      });
      testWidgets('meet screens render ($label)', (tester) async {
        final app = await _signedIn(tester, mode: mode, textScale: scale);
        app.database.meet.v5 = true;
        for (final route in meetRoutes) {
          await _visit(tester, app, route);
        }
        await app.dispose(tester);
      });
      testWidgets('first-run role screen renders ($label)', (tester) async {
        final app = await TestApp.pump(
          tester,
          themeMode: mode,
          textScale: scale,
        );
        final me = app.behavior.currentUserId;
        app.database.users[me] = app.database.users[me]!.copyWith(
          roleSelected: false,
        );
        await signInThroughUi(tester);
        expect(tester.takeException(), isNull);
        expect(
          app.container.read(routerProvider).state.matchedLocation,
          AppRoutes.chooseRole,
        );
        await tester.tap(find.byKey(const Key('role-provider')));
        await settle(tester);
        expect(tester.takeException(), isNull);
        await app.dispose(tester);
      });
      testWidgets('the phone number question renders ($label)', (tester) async {
        final app = await TestApp.pump(
          tester,
          themeMode: mode,
          textScale: scale,
        );
        final me = app.behavior.currentUserId;
        app.database.users[me] = app.database.users[me]!.copyWith(
          hasContactPhone: false,
        );
        await signInThroughUi(tester);
        expect(tester.takeException(), isNull);
        expect(
          app.container.read(routerProvider).state.matchedLocation,
          AppRoutes.setupPhone,
        );
        // With the refusal under the field, then as Settings opens it.
        final save = find.byKey(const ValueKey<String>('phone.save'));
        Future<void> tapSave() async {
          await tester.ensureVisible(save);
          await settle(tester);
          await tester.tap(save);
          await settle(tester);
        }

        await tapSave();
        expect(tester.takeException(), isNull);
        expect(find.text('Enter a valid mobile number.'), findsOneWidget);
        await tester.enterText(
          find.byKey(const ValueKey<String>('phone.number')),
          '0803 123 4567',
        );
        await tapSave();
        expect(
          app.container.read(routerProvider).state.matchedLocation,
          AppRoutes.customerHome,
        );
        await _visit(tester, app, '${AppRoutes.setupPhone}?from=settings');
        expect(
          app.container.read(routerProvider).state.matchedLocation,
          AppRoutes.setupPhone,
        );
        await app.dispose(tester);
      });
      // Disputes belong to neither mode: the provider reaches the same list
      // and page, and an old /customer/disputes link lands on the list.
      testWidgets('disputes render in provider mode ($label)', (tester) async {
        final app = await _signedIn(
          tester,
          mode: mode,
          textScale: scale,
          provider: true,
        );
        await _visit(tester, app, AppRoutes.disputes);
        expect(
          app.container.read(routerProvider).state.matchedLocation,
          AppRoutes.disputes,
        );
        // The page itself is the provider's side of disp-1's job when the
        // signed-in person is its provider; here it only has to render.
        await _visit(tester, app, AppRoutes.disputeDetailPath('disp-1'));
        expect(
          app.container.read(routerProvider).state.matchedLocation,
          AppRoutes.disputeDetailPath('disp-1'),
        );
        await _visit(tester, app, AppRoutes.customerDisputes);
        expect(
          app.container.read(routerProvider).state.matchedLocation,
          AppRoutes.disputes,
        );
        await app.dispose(tester);
      });
      // Not in the golden lists: a new route, rendered and exercised here.
      testWidgets('payout accounts and the add form render ($label)', (
        tester,
      ) async {
        final app = await _signedIn(
          tester,
          mode: mode,
          textScale: scale,
          provider: true,
        );
        await _visit(tester, app, AppRoutes.payoutAccounts);
        expect(find.text('GTBank'), findsOneWidget);
        await tester.tap(find.byKey(const Key('payout-add')));
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('payout-institution')), findsOneWidget);
        // Save with nothing typed: the form says what is wrong, nothing is sent.
        await tester.ensureVisible(find.byKey(const Key('payout-save')));
        await tester.tap(find.byKey(const Key('payout-save')));
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(
          app.database.payoutAccounts[app.behavior.currentUserId],
          hasLength(1),
        );
        await app.dispose(tester);
      });
      testWidgets('the ID of a provider renders in every state ($label)', (
        tester,
      ) async {
        final app = await _signedIn(tester, mode: mode, textScale: scale);
        await _idStates(tester, app, (name) async {
          expect(tester.takeException(), isNull, reason: name);
        });
        await app.dispose(tester);
      });
      testWidgets('the service picker renders ($label)', (tester) async {
        final app = await _signedIn(tester, mode: mode, textScale: scale);
        await _visit(tester, app, AppRoutes.customerRequestsNew);
        await tester.tap(find.byKey(const Key('service-picker-field')));
        await settle(tester);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('service-option-shopping')));
        await settle(tester);
        expect(tester.takeException(), isNull);
        await app.dispose(tester);
      });
    }
  }

  for (final ThemeMode mode in <ThemeMode>[ThemeMode.dark, ThemeMode.light]) {
    testWidgets(
      'catalog goldens: customer (${mode.name})',
      tags: 'golden',
      (tester) => withClock(recordedAt, () async {
        final app = await _signedIn(tester, mode: mode);
        for (final route in customerRoutes) {
          await _visit(tester, app, route);
          await expectLater(
            find.byType(SuskiiApp),
            matchesGoldenFile(
              '../goldens/catalog/${mode.name}/${_slug(route)}.png',
            ),
          );
        }
        await app.dispose(tester);
      }),
    );
    testWidgets(
      'catalog goldens: the ID of a provider (${mode.name})',
      tags: 'golden',
      (tester) => withClock(recordedAt, () async {
        final app = await _signedIn(tester, mode: mode);
        await _idStates(
          tester,
          app,
          (name) => expectLater(
            find.byType(SuskiiApp),
            matchesGoldenFile('../goldens/catalog/${mode.name}/$name.png'),
          ),
        );
        await app.dispose(tester);
      }),
    );
    testWidgets(
      'catalog goldens: meet (${mode.name})',
      tags: 'golden',
      (tester) => withClock(recordedAt, () async {
        final app = await _signedIn(tester, mode: mode);
        app.database.meet.v5 = true;
        for (final route in meetRoutes) {
          await _visit(tester, app, route);
          await expectLater(
            find.byType(SuskiiApp),
            matchesGoldenFile(
              '../goldens/catalog/${mode.name}/${_slug(route)}.png',
            ),
          );
        }
        await app.dispose(tester);
      }),
    );
    testWidgets(
      'catalog goldens: provider (${mode.name})',
      tags: 'golden',
      (tester) => withClock(recordedAt, () async {
        final app = await _signedIn(tester, mode: mode, provider: true);
        for (final route in providerRoutes) {
          await _visit(tester, app, route);
          await expectLater(
            find.byType(SuskiiApp),
            matchesGoldenFile(
              '../goldens/catalog/${mode.name}/${_slug(route)}.png',
            ),
          );
        }
        await app.dispose(tester);
      }),
    );
  }
}
