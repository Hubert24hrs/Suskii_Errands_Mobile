import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// What ends and what does not (finding M5): deleting a Meet profile stops
/// no plan, and a chat that closes can still be reported.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  Future<TestApp> open(
    WidgetTester tester,
    String route, {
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
    app.container.read(routerProvider).go(route);
    await settle(tester);
    return app;
  }

  void holdGold(TestApp app) =>
      app.database.meet.heldTiers['user-ada'] = <String, DateTime>{
        MeetTier.gold.wire: DateTime.now().add(const Duration(days: 20)),
      };

  Future<void> delete(WidgetTester tester) async {
    await tester.scrollUntilVisible(
      byKey('meet.me.delete'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await settle(tester);
    await tester.tap(byKey('meet.me.delete'));
    await settle(tester);
  }

  Future<void> deleteFromSafety(WidgetTester tester) async {
    await tester.scrollUntilVisible(
      byKey('meet.safety.delete'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await settle(tester);
    await tester.tap(byKey('meet.safety.delete'));
    await settle(tester);
    await tester.tap(byKey('meet.delete.confirm'));
    await settle(tester);
  }

  testWidgets('deleting says that chats close, with nothing about a plan to '
      'somebody who has none', (tester) async {
    final app = await open(tester, AppRoutes.meetMeSettings);
    await delete(tester);
    expect(find.text(l10n.meetDeleteProfileBody), findsOneWidget);
    expect(l10n.meetDeleteProfileBody, contains('30 days'));
    // Nothing leads the other person back to that copy (finding M5), so it
    // must not say that they can still report it.
    expect(l10n.meetDeleteProfileBody, isNot(contains('report')));
    expect(byKey('meet.delete.plan'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('somebody with a plan is told that it goes on', (tester) async {
    final app = await open(tester, AppRoutes.meetMeSettings, prepare: holdGold);
    await delete(tester);
    expect(
      find.text(l10n.meetDeleteProfilePlan(l10n.meetVipStorePlay)),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('the whole of it can be read at twice the text size', (
    tester,
  ) async {
    final app = await open(
      tester,
      AppRoutes.meetMeSettings,
      textScale: 2,
      prepare: holdGold,
    );
    await delete(tester);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(byKey('meet.delete.plan'));
    await settle(tester);
    expect(byKey('meet.delete.confirm').hitTestable(), findsOneWidget);
    await app.dispose(tester);
  });

  // "At any time inside Meet", says the privacy policy. Me, where the row is,
  // is closed to them.
  testWidgets('somebody suspended deletes their profile in the safety '
      'centre', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meetMeSettings,
      prepare: (app) => app.database.meet.suspensions['user-ada'] = null,
    );
    String path() => app.container
        .read(routerProvider)
        .routeInformationProvider
        .value
        .uri
        .path;
    expect(path(), AppRoutes.meetSafety);
    // What a refusal says they can do, they can do here.
    expect(l10n.errMeetSuspended, contains('delete your Meet profile there'));

    await deleteFromSafety(tester);
    expect(app.database.meet.people, isNot(contains('meet-p-ada')));
    expect(find.text(l10n.meetProfileDeleted), findsOneWidget);
    expect(byKey('meet.safety.delete'), findsNothing);
    // Still suspended, and still able to see who they blocked, once the
    // message no longer covers the row.
    expect(path(), AppRoutes.meetSafety);
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    await tester.tap(byKey('meet.safety.blocked'));
    await settle(tester);
    expect(find.text(l10n.meetBlockedEmpty), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('and so does somebody who does not take the changed '
      'guidelines', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meetMeSettings,
      prepare: (app) => app.database.meet.acceptedGuidelines['user-ada'] = 0,
    );
    await tester.tap(byKey('meet.gate.safety'));
    await settle(tester);
    await deleteFromSafety(tester);
    expect(app.database.meet.people, isNot(contains('meet-p-ada')));
    expect(find.text(l10n.meetProfileDeleted), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('everybody else has it in Me alone', (tester) async {
    final app = await open(tester, AppRoutes.meetSafety);
    await tester.drag(find.byType(ListView).last, const Offset(0, -3000));
    await settle(tester);
    expect(find.text(l10n.meetGuidelines), findsOneWidget);
    expect(byKey('meet.safety.delete'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a chat that closes keeps the name, the report and the block', (
    tester,
  ) async {
    final app = await open(tester, AppRoutes.meetChatPath('meet-c-2'));
    expect(find.text('Kofi'), findsOneWidget);

    // Kofi unmatches while the chat is open: it leaves both lists at once.
    final meet = app.database.meet;
    meet.conversations['meet-c-2']!.status = MeetConversationStatus.closed;
    meet.matches.values
            .singleWhere((m) => m.conversationId == 'meet-c-2')
            .closed =
        true;
    meet.changes.add('meet-c-2');
    await settle(tester);
    expect(find.text('Kofi'), findsOneWidget);

    await tester.enterText(byKey('meet.composer.field'), 'Hello?');
    await settle(tester);
    await tester.tap(byKey('meet.composer.send'));
    await settle(tester);
    expect(find.text(l10n.meetConversationClosed), findsOneWidget);
    expect(byKey('meet.composer.field'), findsNothing);

    // Held, his message goes straight to the report: there is nothing left
    // to react to.
    await tester.longPress(
      find.text('Hi! I saw you like cooking too. What do you make?'),
    );
    await settle(tester);
    expect(byKey('meet.report.spam'), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    await settle(tester);

    await tester.tap(byKey('meet.menu.meet-p-kofi'));
    await settle(tester);
    expect(byKey('meet.menu.report'), findsOneWidget);
    expect(byKey('meet.menu.block'), findsOneWidget);
    expect(byKey('meet.menu.unmatch'), findsNothing);
    await app.dispose(tester);
  });
}
