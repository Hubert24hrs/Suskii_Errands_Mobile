import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// Whoever unmatches, blocks or deletes their profile takes the chat off
/// every list. That was a way out of a report: the guidelines say that any
/// message can be reported, and nothing led to those any more.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  Finder byKey(String key) => find.byKey(ValueKey<String>(key));
  const words = 'Haha, your turn on the game!';

  Future<TestApp> openSafety(
    WidgetTester tester, {
    double textScale = 1,
    void Function(TestApp app)? prepare,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      textScale: textScale,
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = true;
    prepare?.call(app);
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container.read(routerProvider).go(AppRoutes.meetSafety);
    await settle(tester);
    return app;
  }

  /// Kofi, who wrote, ends the chat on his own phone.
  void leaves(TestApp app) {
    app.database.meet.matches['meet-m-2']!.closed = true;
    app.database.meet.conversations['meet-c-2']!.status =
        MeetConversationStatus.closed;
  }

  Future<void> openList(WidgetTester tester) async {
    await tester.scrollUntilVisible(
      byKey('meet.safety.endedChats'),
      100,
      scrollable: find.byType(Scrollable).last,
    );
    await settle(tester);
    await tester.tap(byKey('meet.safety.endedChats'));
    await settle(tester);
  }

  testWidgets('somebody who unmatched is reported from the safety centre', (
    tester,
  ) async {
    final app = await openSafety(tester, prepare: leaves);
    await openList(tester);
    // Chidi, whose chat goes on, is not on it.
    expect(byKey('meet.endedChat.meet-c-1'), findsNothing);
    expect(byKey('meet.endedChat.meet-c-2'), findsOneWidget);
    expect(find.text('Kofi'), findsOneWidget);
    expect(find.text(words), findsOneWidget);

    await tester.tap(byKey('meet.endedChat.meet-c-2'));
    await settle(tester);
    expect(find.text(l10n.meetReportTitle('Kofi')), findsOneWidget);
    await tester.ensureVisible(byKey('meet.report.harassment'));
    await tester.tap(byKey('meet.report.harassment'));
    await tester.pump();
    await tester.ensureVisible(byKey('meet.report.send'));
    await tester.tap(byKey('meet.report.send'));
    await settle(tester);

    final meet = app.database.meet;
    final said = meet.conversations['meet-c-2']!.messages.last;
    expect(said.body, words);
    expect(meet.reports.single['subject_kind'], 'meet_message');
    expect(meet.reports.single['subject_id'], '${said.id}');
    expect(meet.reports.single['reason'], 'harassment');
    // "Also block" was on, and no chat is needed for it.
    expect(meet.blocks['meet-p-ada'], contains(said.sender));
    expect(find.text(l10n.meetReportSent), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('so is somebody who deleted their profile', (tester) async {
    final app = await openSafety(
      tester,
      prepare: (app) {
        leaves(app);
        app.database.meet.people.remove(
          app.database.meet.conversations['meet-c-2']!.other('meet-p-ada'),
        );
      },
    );
    await openList(tester);
    expect(find.text(l10n.meetEndedChatsDeleted), findsOneWidget);
    expect(find.text(words), findsOneWidget);
    await tester.tap(byKey('meet.endedChat.meet-c-2'));
    await settle(tester);
    expect(find.text(l10n.meetReport), findsOneWidget);
    expect(byKey('meet.report.block'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('with no ended chat it says so', (tester) async {
    final app = await openSafety(tester);
    await openList(tester);
    expect(find.text(l10n.meetEndedChatsEmpty), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('somebody suspended can report too', (tester) async {
    final app = await openSafety(
      tester,
      prepare: (app) {
        leaves(app);
        app.database.meet.suspensions['user-ada'] = null;
      },
    );
    await openList(tester);
    expect(byKey('meet.endedChat.meet-c-2'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('it fits a small phone in large text', (tester) async {
    final app = await openSafety(tester, textScale: 2, prepare: leaves);
    tester.view.physicalSize = const Size(320, 568);
    await settle(tester);
    await openList(tester);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      byKey('meet.endedChat.meet-c-2'),
      100,
      scrollable: find.descendant(
        of: byKey('meet.endedChats'),
        matching: find.byType(Scrollable),
      ),
    );
    expect(tester.takeException(), isNull);
    await app.dispose(tester);
  });

  testWidgets('somebody without a Meet profile is not offered it', (
    tester,
  ) async {
    final app = await openSafety(
      tester,
      prepare: (app) {
        app.database.meet
          ..people.remove('meet-p-ada')
          ..profileOf.remove('user-ada');
      },
    );
    expect(byKey('meet.safety.childSafety'), findsOneWidget);
    expect(byKey('meet.safety.endedChats'), findsNothing);
    await app.dispose(tester);
  });
}
