import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/meet_providers.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';
import '../support/meet_world.dart';

/// url_launcher's default platform in a test: its method channel.
const MethodChannel _launcher = MethodChannel(
  'plugins.flutter.io/url_launcher',
);

/// The way into Meet (owner, 2026-12-22): the date of birth, Continue, and
/// one line that joining is agreeing to the terms. No checkboxes and no page
/// of rules. Somebody under 18 gets a gentle note, not a punishment.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final joinLine = '${l10n.meetGateTermsPrefix} ${l10n.meetGateTermsLink}.';

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  /// Signed in as somebody Meet is open to who has never joined it.
  Future<TestApp> newcomer(
    WidgetTester tester, {
    MeetAccessRepository? access,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: [
        if (access != null)
          meetAccessRepositoryProvider.overrideWithValue(access),
      ],
    );
    neverJoinedMeet(app.database.meet);
    await signInThroughUi(tester);
    return app;
  }

  Future<void> openMeet(WidgetTester tester, TestApp app) async {
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
  }

  String path(TestApp app) => app.container.read(routerProvider).state.uri.path;

  bool canContinue(WidgetTester tester) =>
      tester
          .widget<InkWell>(
            find.descendant(
              of: byKey('meet.gate.continue'),
              matching: find.byType(InkWell),
            ),
          )
          .onTap !=
      null;

  testWidgets('joining is a date, Continue and one line with a link', (
    tester,
  ) async {
    final app = await newcomer(tester);
    await openMeet(tester, app);

    expect(find.text(l10n.meetGateTitle), findsOneWidget);
    expect(find.text(l10n.meetGateIntro), findsOneWidget);
    expect(find.text(joinLine), findsOneWidget);
    // Nothing to tick, and the guidelines are the link in that line only.
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text(l10n.meetGuidelines), findsNothing);
    expect(canContinue(tester), isFalse);

    await pickMeetAge(tester, 25);
    expect(canContinue(tester), isTrue);
    await tester.tap(byKey('meet.gate.continue'));
    await settle(tester);

    final meet = app.database.meet;
    expect(meet.eligibility['user-ada'], MeetEligibility.eligible);
    expect(meet.acceptedGuidelines['user-ada'], meet.guidelinesVersion);
    expect(byKey('meet.gate.dob'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('OK without choosing gives no date of birth', (tester) async {
    final app = await newcomer(tester);
    await openMeet(tester, app);
    Future<void> openAndSayOk() async {
      await tester.tap(byKey('meet.gate.dob'));
      await settle(tester);
      // The years most people choose from are on screen.
      expect(find.text('${DateTime.now().year - 25}'), findsWidgets);
      await tester.tap(find.text('OK'));
      await settle(tester);
    }

    await openAndSayOk();
    expect(byKey('meet.gate.age'), findsNothing);
    expect(canContinue(tester), isFalse);

    // One that was chosen stays when the picker is opened again.
    await pickMeetAge(tester, 24);
    await openAndSayOk();
    expect(find.text(l10n.meetGateAge(24)), findsOneWidget);
    expect(canContinue(tester), isTrue);
    await app.dispose(tester);
  });

  // 1 January would do that, to everybody who turns 18 in that year.
  testWidgets(
    'the year alone does not make somebody of 17 an adult',
    (tester) => withClock(Clock.fixed(DateTime(2027, 1, 2, 12)), () async {
      final app = await newcomer(tester);
      await openMeet(tester, app);
      await tester.tap(byKey('meet.gate.dob'));
      await settle(tester);
      final year = find.text('2009').last;
      await tester.ensureVisible(year);
      await tester.tap(year);
      await settle(tester);
      await tester.tap(find.text('OK'));
      await settle(tester);
      expect(find.text(l10n.meetGateAge(17)), findsOneWidget);
      await tester.tap(byKey('meet.gate.continue'));
      await settle(tester);
      expect(
        app.database.meet.eligibility['user-ada'],
        MeetEligibility.refused,
      );
      await app.dispose(tester);
    }),
  );

  testWidgets('the terms open in the browser, and coming back keeps the date', (
    tester,
  ) async {
    final opened = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_launcher, (
      MethodCall call,
    ) async {
      if (call.method == 'launch') {
        opened.add((call.arguments as Map<Object?, Object?>)['url']! as String);
      }
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _launcher,
        null,
      ),
    );
    final app = await newcomer(tester);
    await openMeet(tester, app);
    final picked = await pickMeetAge(tester, 25);
    final date = MaterialLocalizations.of(
      tester.element(byKey('meet.gate.dob')),
    ).formatFullDate(picked);
    expect(find.text(date), findsOneWidget);

    await tester.tapOnText(find.textRange.ofSubstring(l10n.meetGateTermsLink));
    await settle(tester);
    expect(opened, <String>[MockMeetDatabase.guidelinesUrl]);

    // Away and back, with the state read again: once well, once offline.
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
      ..handleAppLifecycleStateChanged(AppLifecycleState.paused)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    app.container.invalidate(meetAccessProvider);
    await settle(tester);
    app.behavior.offline = true;
    app.container.invalidate(meetAccessProvider);
    await settle(tester);
    app.behavior.offline = false;

    expect(find.text(date), findsOneWidget);
    expect(canContinue(tester), isTrue);
    await app.dispose(tester);
  });

  testWidgets('a retry keeps its key, a corrected date gets a new one', (
    tester,
  ) async {
    final access = _LostAnswers();
    final app = await newcomer(tester, access: access);
    await openMeet(tester, app);

    Future<void> submit() async {
      await tester.tap(byKey('meet.gate.continue'));
      await settle(tester);
    }

    await pickMeetAge(tester, 25);
    await submit();
    await submit();
    await pickMeetAge(tester, 24);
    await submit();

    final [first, retry, corrected] = access.keys;
    expect(retry, first);
    expect(corrected, isNot(first));
    await app.dispose(tester);
  });

  testWidgets('changed guidelines are asked the same way: line, link, '
      'Continue', (tester) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    app.database.meet
      ..v5 = true
      ..guidelinesVersion = 2;
    await signInThroughUi(tester);
    await openMeet(tester, app);

    expect(find.text(l10n.meetGuidelinesUpdated), findsOneWidget);
    expect(
      find.text('${l10n.meetGuidelinesTermsPrefix} ${l10n.meetGateTermsLink}.'),
      findsOneWidget,
    );
    expect(find.byType(Checkbox), findsNothing);
    await tester.tap(byKey('meet.gate.continue'));
    await settle(tester);
    expect(app.database.meet.acceptedGuidelines['user-ada'], 2);
    expect(find.text(l10n.meetGuidelinesUpdated), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('the age is said beside the date, and under 18 is told gently', (
    tester,
  ) async {
    final app = await newcomer(tester);
    await openMeet(tester, app);
    expect(byKey('meet.gate.age'), findsNothing);
    await pickMeetAge(tester, 24);
    expect(find.text(l10n.meetGateAge(24)), findsOneWidget);
    // Under 18 is said too, and the server decides: Continue still works.
    await pickMeetAge(tester, 16);
    expect(find.text(l10n.meetGateAge(16)), findsOneWidget);
    await tester.tap(byKey('meet.gate.continue'));
    await settle(tester);

    expect(app.database.meet.eligibility['user-ada'], MeetEligibility.refused);
    expect(find.text(l10n.meetNotYetTitle), findsOneWidget);
    expect(find.text(l10n.meetNotYetBody), findsOneWidget);
    expect(byKey('meet.gate.dob'), findsNothing);
    // Neither a ban nor the words for an account that cannot use Meet.
    expect(find.byIcon(Icons.do_not_disturb_on_outlined), findsNothing);
    expect(find.text(l10n.meetGateRefusedTitle), findsNothing);
    final note = byKey('meet.gate.refused');
    final scheme = Theme.of(tester.element(note)).colorScheme;
    for (final words in tester.widgetList<RichText>(
      find.descendant(of: note, matching: find.byType(RichText)),
    )) {
      final color = words.text.style?.color;
      expect(color, isNot(anyOf(scheme.primary, scheme.error)));
    }
    // Errands are for adults too, so nothing here points at them.
    expect(find.byTooltip(l10n.meetBackToErrands), findsNothing);

    await tester.tap(byKey('meet.gate.back'));
    await settle(tester);
    expect(path(app), AppRoutes.customerHome);

    // The server says not yet for 30 days; then the normal page is back.
    app.database.meet.refusedAt['user-ada'] = DateTime.now().subtract(
      const Duration(days: 30),
    );
    app.container.invalidate(meetAccessProvider);
    await settle(tester);
    await openMeet(tester, app);
    expect(find.text(l10n.meetNotYetTitle), findsNothing);
    await pickMeetAge(tester, 24);
    await tester.tap(byKey('meet.gate.continue'));
    await settle(tester);
    expect(app.database.meet.eligibility['user-ada'], MeetEligibility.eligible);
    await app.dispose(tester);
  });

  for (final (eligibility, supportLink) in <(MeetEligibility, Finder)>[
    (MeetEligibility.refused, find.text(l10n.meetNotYetSupport)),
    (MeetEligibility.unavailable, find.text(l10n.meetContactSupport)),
  ]) {
    testWidgets('${eligibility.name}: support opens in provider mode and back '
        'returns', (tester) async {
      final app = await newcomer(tester);
      app.database.meet.eligibility['user-ada'] = eligibility;
      await app.run(
        tester,
        () => app.container
            .read(modeControllerProvider.notifier)
            .switchMode(UserMode.provider),
      );
      await settle(tester);
      app.container.invalidate(meetAccessProvider);
      await openMeet(tester, app);
      await tester.tap(supportLink);
      await settle(tester);
      expect(find.text(l10n.supportTitle), findsOneWidget);

      await tester.pageBack();
      await settle(tester);
      expect(supportLink, findsOneWidget);
      expect(path(app), AppRoutes.meetWelcome);
      await app.dispose(tester);
    });
  }

  // The public child-safety page: open Suskii Meet, then the safety centre.
  // Nobody has to be let in first, a child least of all.
  for (final eligibility in <MeetEligibility>[
    MeetEligibility.none,
    MeetEligibility.refused,
    MeetEligibility.unavailable,
  ]) {
    testWidgets('${eligibility.name}: a child-safety concern can be raised '
        'from the door', (tester) async {
      final app = await newcomer(tester);
      app.database.meet.eligibility['user-ada'] = eligibility;
      app.container.invalidate(meetAccessProvider);
      await openMeet(tester, app);
      expect(path(app), AppRoutes.meetWelcome);

      await tester.tap(find.text(l10n.meetSafetyCentre));
      await settle(tester);
      await tester.ensureVisible(byKey('meet.safety.childSafety'));
      await settle(tester);
      await tester.tap(byKey('meet.safety.childSafety'));
      await settle(tester);
      await tester.tap(byKey('meet.report.send'));
      await settle(tester);
      expect(find.text(l10n.meetReportSent), findsOneWidget);
      expect(app.database.meet.reports.single['reason'], 'child_safety');

      await tester.pageBack();
      await settle(tester);
      expect(path(app), AppRoutes.meetWelcome);
      expect(byKey('meet.gate.close'), findsOneWidget);
      await app.dispose(tester);
    });
  }

  testWidgets('a link straight to the safety centre is followed', (
    tester,
  ) async {
    final app = await newcomer(tester);
    app.container.read(routerProvider).go(AppRoutes.meetSafety);
    await settle(tester);
    expect(byKey('meet.safety.childSafety'), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    // To whatever lies underneath, and not round to the link again.
    expect(byKey('meet.safety.childSafety'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('nor does it wait for a finished profile', (tester) async {
    final app = await newcomer(tester);
    app.database.meet
      ..eligibility['user-ada'] = MeetEligibility.eligible
      ..acceptedGuidelines['user-ada'] = app.database.meet.guidelinesVersion;
    app.container.invalidate(meetAccessProvider);
    await openMeet(tester, app);
    expect(path(app), AppRoutes.meetOnboarding);
    await tester.tap(find.byTooltip(l10n.meetSafetyCentre));
    await settle(tester);
    expect(byKey('meet.safety.childSafety'), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    expect(byKey('meet.onboarding.name'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('the way to the safety centre fits a small phone in large text', (
    tester,
  ) async {
    final app = await newcomer(tester);
    await openMeet(tester, app);
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await settle(tester);
    expect(tester.takeException(), isNull);
    final link = tester.getRect(byKey('meet.gate.safety'));
    expect(
      link.left,
      greaterThan(tester.getRect(byKey('meet.gate.close')).right),
    );
    expect(link.right, lessThanOrEqualTo(320));
    await app.dispose(tester);
  });

  testWidgets('any other refusal keeps its neutral words', (tester) async {
    final app = await newcomer(tester);
    app.database.meet.eligibility['user-ada'] = MeetEligibility.unavailable;
    app.container.invalidate(meetAccessProvider);
    await openMeet(tester, app);
    expect(find.text(l10n.meetGateRefusedTitle), findsOneWidget);
    expect(find.text(l10n.meetGateRefusedBody), findsOneWidget);
    expect(find.text(l10n.meetNotYetTitle), findsNothing);
    await app.dispose(tester);
  });
}

/// Meet is open and nobody has checked in; every check-in reaches the server
/// and its answer is lost.
class _LostAnswers implements MeetAccessRepository {
  final List<String> keys = <String>[];

  @override
  Future<MeetState> getState() async => const MeetState(
    v5: true,
    eligibility: MeetEligibility.none,
    guidelines: MeetGuidelines(requiredVersion: 1),
  );

  @override
  Future<MeetCheckInResult> checkIn({
    required DateTime birthDate,
    required int guidelinesVersion,
    required String idempotencyKey,
  }) async {
    keys.add(idempotencyKey);
    throw const AppError(ErrorCodes.network);
  }

  @override
  Future<void> acceptGuidelines({
    required int version,
    required String idempotencyKey,
  }) async {}
}
