import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// Reporting a meet-up and blocking its host (finding M2), and one our team
/// took down (finding M3). Ada is signed in; Chidi hosts `meet-1` and
/// `meet-3`, Ada hosts `meet-2`. Meet is off for her unless a test says so:
/// the meet-ups are for everybody.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));
  final sheet = find.byType(BottomSheet);
  String path(TestApp app) => app.container.read(routerProvider).state.uri.path;

  Future<TestApp> signedIn(
    WidgetTester tester, {
    double textScale = 1,
    List<Override> overrides = const <Override>[],
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      textScale: textScale,
      overrides: <Override>[
        deviceLocationProvider.overrideWithValue(const _NoLocation()),
        ...overrides,
      ],
    );
    await signInThroughUi(tester);
    return app;
  }

  Future<void> go(WidgetTester tester, TestApp app, String route) async {
    app.container.read(routerProvider).go(route);
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await settle(tester);
    await tester.tap(finder);
    await settle(tester);
  }

  /// The menu's "Report this meet-up", or its "Block the host".
  Future<void> open(
    WidgetTester tester, {
    String entry = 'report',
    String meetup = 'meet-1',
  }) async {
    await tap(tester, byKey('meet.menu.$meetup').first);
    await tap(tester, byKey('meet.menu.$entry'));
  }

  Future<void> send(WidgetTester tester) =>
      tap(tester, byKey('meet.report.send'));

  testWidgets('a report blocks the host and takes the meet-up away', (
    tester,
  ) async {
    final app = await signedIn(tester);
    await go(tester, app, AppRoutes.meet);
    await tap(tester, byKey('meet.card.meet-1'));

    await open(tester);
    expect(find.text(l10n.meetupReport), findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text('Saturday book club')),
      findsOneWidget,
    );
    // Reasons in words, and nothing goes without one.
    expect(find.text(l10n.meetReportScam), findsOneWidget);
    expect(find.text(l10n.meetupReportFake), findsOneWidget);
    await send(tester);
    expect(app.database.meetupReports, isEmpty);
    expect(
      tester.widget<SwitchListTile>(byKey('meet.report.block')).value,
      isTrue,
    );
    // On to begin with, so what comes with it is said beside it.
    expect(find.text(l10n.meetupBlockNote), findsOneWidget);
    expect(l10n.meetupBlockNote, contains('errands'));

    await tap(tester, byKey('meet.report.scam_or_money_request'));
    await tester.enterText(
      find.descendant(of: sheet, matching: find.byType(TextField)),
      'Asked for a deposit.',
    );
    await send(tester);

    final report = app.database.meetupReports.single;
    expect(report.meetupId, 'meet-1');
    expect(report.reason, 'scam_or_money_request');
    expect(report.details, 'Asked for a deposit.');
    expect(find.text(l10n.meetupReportSentBlocked), findsOneWidget);
    // Back on the list, without anything this host puts on.
    expect(path(app), AppRoutes.meet);
    expect(byKey('meet.card.meet-1'), findsNothing);
    expect(byKey('meet.card.meet-3'), findsNothing);
    expect(byKey('meet.card.meet-2'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('opened from a link, a block still leaves the page', (
    tester,
  ) async {
    final app = await signedIn(tester);
    await go(tester, app, AppRoutes.meetDetailPath('meet-1'));
    await open(tester, entry: 'block');
    // They asked for the block, so it is not a choice; the reason is.
    expect(find.text(l10n.meetupBlockWhy), findsOneWidget);
    expect(l10n.meetupBlockWhy, contains(l10n.meetupBlockNote));
    expect(byKey('meet.report.block'), findsNothing);
    await send(tester);
    expect(app.database.meetupHostBlocks, isEmpty);
    await tap(tester, byKey('meet.report.harassment'));
    await send(tester);
    expect(app.database.meetupHostBlocks, <(String, String)>{
      ('user-ada', 'user-chidi'),
    });
    expect(path(app), AppRoutes.meet);
    expect(find.text(l10n.meetupReportSentBlocked), findsOneWidget);
    await app.dispose(tester);
  });

  // The server lists there only hosts who have a Meet profile, so the page
  // must not say that nobody is blocked.
  testWidgets('with nobody to list, the Blocked page speaks of Meet profiles', (
    tester,
  ) async {
    final app = await signedIn(tester);
    app.database.meet.v5 = true;
    await go(tester, app, AppRoutes.meetDetailPath('meet-1'));
    await open(tester, entry: 'block');
    await tap(tester, byKey('meet.report.harassment'));
    await send(tester);
    await go(tester, app, AppRoutes.meetMeBlocked);
    expect(find.text("You haven't blocked any Meet profiles"), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('without the block the meet-up stays, and the report is '
      'confirmed there', (tester) async {
    final app = await signedIn(tester);
    await go(tester, app, AppRoutes.meetDetailPath('meet-1'));
    await open(tester);
    await tap(tester, byKey('meet.report.spam'));
    await tap(tester, byKey('meet.report.block'));
    await send(tester);
    expect(app.database.meetupReports, hasLength(1));
    expect(app.database.meetupHostBlocks, isEmpty);
    expect(sheet, findsNothing);
    expect(find.text(l10n.meetReportSent), findsOneWidget);
    expect(path(app), AppRoutes.meetDetailPath('meet-1'));
    expect(find.text('Saturday book club'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a host has nothing to report about their own', (tester) async {
    final app = await signedIn(tester);
    await go(tester, app, AppRoutes.meetDetailPath('meet-2'));
    expect(byKey('meet.cancel'), findsOneWidget);
    expect(byKey('meet.menu.meet-2'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a refusal is said inside the sheet', (tester) async {
    final app = await signedIn(tester);
    for (var i = 0; i < 20; i++) {
      app.database.meetupReports.add((
        by: 'user-ada',
        meetupId: 'meet-3',
        reason: 'spam',
        details: null,
        at: DateTime.now(),
      ));
    }
    await go(tester, app, AppRoutes.meetDetailPath('meet-1'));
    await open(tester);
    await tap(tester, byKey('meet.report.spam'));
    await send(tester);
    expect(
      find.descendant(of: sheet, matching: find.text(l10n.meetReportLimit)),
      findsOneWidget,
    );
    expect(app.database.meetupReports, hasLength(20));
    await app.dispose(tester);
  });

  testWidgets('a retry is the same report; changed words are a new one', (
    tester,
  ) async {
    final keys = <String>[];
    final app = await signedIn(
      tester,
      overrides: <Override>[
        meetupRepositoryProvider.overrideWith(
          (Ref ref) => _LostAnswers(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            keys,
          ),
        ),
      ],
    );
    await go(tester, app, AppRoutes.meetDetailPath('meet-1'));
    await open(tester);
    await tap(tester, byKey('meet.report.spam'));
    await tap(tester, byKey('meet.report.block'));
    await send(tester);
    expect(
      find.descendant(of: sheet, matching: find.text(l10n.errNetwork)),
      findsOneWidget,
    );
    await send(tester);
    await tester.enterText(
      find.descendant(of: sheet, matching: find.byType(TextField)),
      'The same post every day.',
    );
    await settle(tester);
    await send(tester);
    expect(keys, hasLength(3));
    expect(keys[1], keys[0]);
    expect(keys[2], isNot(keys[0]));
    expect(app.database.meetupReports, hasLength(2));
    await app.dispose(tester);
  });

  testWidgets('a sheet closed while the report is on its way still says what '
      'became of it', (tester) async {
    final answers = <Completer<void>>[];
    final app = await signedIn(
      tester,
      overrides: <Override>[
        meetupRepositoryProvider.overrideWith(
          (Ref ref) => _SlowAnswers(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            answers,
          ),
        ),
      ],
    );
    Future<void> sendAndClose() async {
      await open(tester);
      await tap(tester, byKey('meet.report.spam'));
      await send(tester);
      await tester.tapAt(const Offset(20, 20));
      await settle(tester);
      expect(sheet, findsNothing);
    }

    await go(tester, app, AppRoutes.meetDetailPath('meet-1'));
    await sendAndClose();
    answers.last.completeError(const AppError(ErrorCodes.network));
    await settle(tester);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    expect(app.database.meetupReports, isEmpty);

    await sendAndClose();
    answers.last.complete();
    await settle(tester);
    expect(find.text(l10n.meetupReportSentBlocked), findsOneWidget);
    expect(find.text('Saturday book club'), findsNothing);
    expect(find.text(l10n.errNotFound), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('from an event card inside Meet', (tester) async {
    final app = await signedIn(tester);
    app.database.meet.v5 = true;
    await go(tester, app, AppRoutes.meet);
    await go(tester, app, AppRoutes.meetEvents);
    expect(byKey('meet.card.meet-1'), findsWidgets);
    expect(byKey('meet.card.meet-2'), findsWidgets);
    expect(byKey('meet.menu.meet-2'), findsNothing);

    await open(tester);
    await tap(tester, byKey('meet.report.threat_or_violence'));
    await send(tester);
    expect(find.text(l10n.meetupReportSentBlocked), findsOneWidget);
    expect(path(app), AppRoutes.meetEvents);
    expect(byKey('meet.card.meet-1'), findsNothing);
    expect(byKey('meet.card.meet-3'), findsNothing);
    expect(byKey('meet.card.meet-2'), findsWidgets);
    await app.dispose(tester);
  });

  testWidgets('one our team took down is cancelled to somebody going', (
    tester,
  ) async {
    final app = await signedIn(tester);
    await app.run(
      tester,
      () => app.container
          .read(meetupRepositoryProvider)
          .joinMeetup('meet-1', idempotencyKey: 'k-join'),
    );
    app.database.meetupsTakenDown.add('meet-1');
    await go(tester, app, AppRoutes.meetDetailPath('meet-1'));
    expect(find.text('Saturday book club'), findsOneWidget);
    expect(find.text(l10n.meetCancelled), findsOneWidget);
    expect(find.text(l10n.meetCancelledBody), findsOneWidget);
    // Its host is not named, and nobody is going to it any more.
    expect(find.textContaining(l10n.meetHostedBy('').trim()), findsNothing);
    expect(find.text(l10n.meetAttendees), findsNothing);
    expect(find.text(l10n.meetGoing(7)), findsNothing);
    expect(byKey('meet.leave'), findsNothing);
    // They can still say what was wrong with it.
    expect(byKey('meet.menu.meet-1'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a child-safety concern about nobody asks for no reason', (
    tester,
  ) async {
    final app = await signedIn(tester);
    app.database.meet.v5 = true;
    await go(tester, app, AppRoutes.meet);
    await go(tester, app, AppRoutes.meetSafety);
    await tap(tester, byKey('meet.safety.childSafety'));
    expect(find.byType(ChoiceChip), findsNothing);
    await send(tester);
    expect(find.text(l10n.meetReportSent), findsOneWidget);
    expect(app.database.meet.reports.single['reason'], 'child_safety');
    await app.dispose(tester);
  });

  testWidgets('the sheet and the page fit twice the text size', (tester) async {
    final app = await signedIn(tester, textScale: 2);
    await go(tester, app, AppRoutes.meetDetailPath('meet-1'));
    await open(tester, entry: 'block');
    await tap(tester, byKey('meet.report.hate'));
    expect(tester.takeException(), isNull);
    await app.dispose(tester);
  });
}

class _NoLocation implements DeviceLocation {
  const _NoLocation();

  @override
  Future<bool> canAsk() async => false;

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      const LocationReading.missing('denied');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The first two reports reach the server and their answers are lost.
class _LostAnswers extends MockMeetupRepository {
  _LostAnswers(super.db, super.behavior, this.keys);

  final List<String> keys;

  @override
  Future<MeetReportReceipt> reportMeetup(
    String meetupId, {
    required MeetReportReason reason,
    String? details,
    bool block = true,
    required String idempotencyKey,
  }) async {
    keys.add(idempotencyKey);
    final receipt = await super.reportMeetup(
      meetupId,
      reason: reason,
      details: details,
      block: block,
      idempotencyKey: idempotencyKey,
    );
    if (keys.length < 3) throw const AppError(ErrorCodes.network);
    return receipt;
  }
}

/// Each report waits for the test to let it through, or to fail it.
class _SlowAnswers extends MockMeetupRepository {
  _SlowAnswers(super.db, super.behavior, this.answers);

  final List<Completer<void>> answers;

  @override
  Future<MeetReportReceipt> reportMeetup(
    String meetupId, {
    required MeetReportReason reason,
    String? details,
    bool block = true,
    required String idempotencyKey,
  }) async {
    final answer = Completer<void>();
    answers.add(answer);
    await answer.future;
    return super.reportMeetup(
      meetupId,
      reason: reason,
      details: details,
      block: block,
      idempotencyKey: idempotencyKey,
    );
  }
}
