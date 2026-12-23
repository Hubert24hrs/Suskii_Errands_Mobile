import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// A status lasts six seconds, then the next one comes, and after the last
/// the page closes. None of that may happen under the menu, the report or
/// the question before a block: another status would be the one reported, and
/// what was being written would be gone.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));
  final sheet = find.byType(BottomSheet);

  /// Not `settle`: while a status runs, that lets three seconds go by.
  Future<void> wait(WidgetTester tester, Duration time) async {
    const step = Duration(milliseconds: 50);
    for (var t = Duration.zero; t < time; t += step) {
      await tester.pump(step);
    }
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(byKey(key));
    await wait(tester, const Duration(milliseconds: 400));
  }

  /// Opens Chidi's status, or his [two], from Chats.
  Future<TestApp> open(WidgetTester tester, {bool two = false}) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    final meet = app.database.meet..v5 = true;
    if (two) {
      meet.statuses.add(
        MockMeetStatus(
          id: 'meet-s-2',
          profileId: 'meet-p-chidi',
          kind: StatusKind.text,
          body: 'The second one',
          backgroundKey: 'g1',
          createdAt: clock.now().toUtc().subtract(const Duration(hours: 1)),
          audience: StatusAudience.matches,
          state: StatusState.live,
        ),
      );
    }
    final router = app.container.read(routerProvider)..go(AppRoutes.meet);
    await settle(tester);
    router.go(AppRoutes.meetChats);
    await settle(tester);
    unawaited(
      router.push(
        AppRoutes.meetStatusPath('meet-p-chidi'),
        extra: const InAppLaunch(),
      ),
    );
    await wait(tester, const Duration(milliseconds: 600));
    return app;
  }

  bool chidiBlocked(TestApp app) =>
      app.database.meet.isBlockedPair('meet-p-ada', 'meet-p-chidi');

  testWidgets('the status on screen is the one that is reported', (
    tester,
  ) async {
    final app = await open(tester, two: true);
    await wait(tester, const Duration(seconds: 4));
    await tap(tester, 'meet.menu.meet-p-chidi');
    await wait(tester, const Duration(seconds: 8));
    await tap(tester, 'meet.menu.report');
    await wait(tester, const Duration(seconds: 8));
    await tap(tester, 'meet.report.harassment');
    await tap(tester, 'meet.report.send');
    final report = app.database.meet.reports.single;
    expect(report['subject_kind'], 'meet_status');
    expect(report['subject_id'], 'meet-s-1');
    expect(find.text(l10n.meetReportSent), findsOneWidget);
    expect(chidiBlocked(app), isTrue);
    await app.dispose(tester);
  });

  testWidgets('the end of the last status does not take a report with it', (
    tester,
  ) async {
    final app = await open(tester);
    await tap(tester, 'meet.menu.meet-p-chidi');
    await tap(tester, 'meet.menu.report');
    await tap(tester, 'meet.report.harassment');
    await tester.enterText(
      find.descendant(of: sheet, matching: find.byType(TextField)),
      'What happened, in full',
    );
    await wait(tester, const Duration(seconds: 10));
    expect(find.text('What happened, in full'), findsOneWidget);
    await tap(tester, 'meet.report.send');
    expect(app.database.meet.reports.single['subject_id'], 'meet-s-1');
    expect(find.text(l10n.meetReportSent), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('nor the question before a block', (tester) async {
    final app = await open(tester);
    await tap(tester, 'meet.menu.meet-p-chidi');
    await tap(tester, 'meet.menu.block');
    await wait(tester, const Duration(seconds: 10));
    await tap(tester, 'meet.block.confirm');
    expect(chidiBlocked(app), isTrue);
    expect(byKey('meet.status.body'), findsNothing);
    await app.dispose(tester);
  });

  for (final reducedMotion in <bool>[false, true]) {
    testWidgets('closed again without a block, '
        '${reducedMotion ? 'it still waits for a tap' : 'it goes on'}', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reducedMotion);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final app = await open(tester, two: true);
      Future<void> closeWithoutChoosing() async {
        await tester.tapAt(const Offset(20, 400));
        await wait(tester, const Duration(milliseconds: 400));
      }

      await tap(tester, 'meet.menu.meet-p-chidi');
      await closeWithoutChoosing();
      await tap(tester, 'meet.menu.meet-p-chidi');
      await tap(tester, 'meet.menu.report');
      expect(sheet, findsOneWidget);
      await tester.tapAt(const Offset(20, 40));
      await wait(tester, const Duration(milliseconds: 400));
      expect(sheet, findsNothing);
      expect(find.text('The second one'), findsNothing);
      await wait(tester, const Duration(seconds: 6));
      expect(
        find.text('The second one'),
        reducedMotion ? findsNothing : findsOneWidget,
      );
      await app.dispose(tester);
    });
  }
}
