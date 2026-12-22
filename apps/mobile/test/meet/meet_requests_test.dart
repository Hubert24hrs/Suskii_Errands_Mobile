import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// Message requests are hard to miss (finding M19). Amaka wrote to Ada, Kofi
/// has two messages she has not read, and her match with Chidi is new.
void main() {
  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  /// The number on a tab of Meet's bar.
  Finder onBar(String number) => find.descendant(
    of: find.byType(NavigationBar),
    matching: find.text(number),
  );
  Finder onIcon(String number) => find.descendant(
    of: byKey('meet.chats.requests'),
    matching: find.text(number),
  );

  Future<TestApp> openChats(WidgetTester tester, {int requests = 1}) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = true;
    // No likes, so the only number on the bar is that of Chats.
    app.database.meet.likesSeen.add('meet-p-ada');
    final first = app.database.meet.reach.single;
    for (var i = 2; i <= requests; i++) {
      app.database.meet.reach.add(
        MockMeetReach(
          id: 'meet-r-$i',
          from: first.from,
          to: first.to,
          message: first.message,
          createdAt: first.createdAt,
          expiresAt: first.expiresAt,
        ),
      );
    }
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container.read(routerProvider).go(AppRoutes.meetChats);
    await settle(tester);
    return app;
  }

  testWidgets('the badges count them, until they are answered', (tester) async {
    final app = await openChats(tester);
    expect(onBar('3'), findsOneWidget);
    expect(onIcon('1'), findsOneWidget);

    await tester.tap(byKey('meet.chats.requests'));
    await settle(tester);
    await tester.tap(byKey('meet.request.decline.meet-r-1'));
    await settle(tester);
    app.container.read(routerProvider).pop();
    await settle(tester);
    expect(onBar('2'), findsOneWidget);
    expect(onIcon('1'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a long number in large text stays on the screen', (
    tester,
  ) async {
    final app = await openChats(tester, requests: 12);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await settle(tester);
    final pill = find
        .ancestor(of: onIcon('9+'), matching: find.byType(Container))
        .first;
    expect(tester.getRect(pill).right, lessThanOrEqualTo(kPhoneSize.width));
    await app.dispose(tester);
  });

  testWidgets('a request that was accepted is a match that can be ended', (
    tester,
  ) async {
    final app = await openChats(tester);
    await tester.tap(byKey('meet.chats.requests'));
    await settle(tester);
    await tester.tap(byKey('meet.request.accept.meet-r-1'));
    await settle(tester);
    // In the chat with Amaka.
    await tester.tap(byKey('meet.menu.meet-p-amaka'));
    await settle(tester);
    await tester.tap(byKey('meet.menu.unmatch'));
    await settle(tester);
    await tester.tap(byKey('meet.unmatch.confirm'));
    await settle(tester);
    final match = app.database.meet.matches.values.singleWhere(
      (m) => m.a == 'meet-p-amaka' || m.b == 'meet-p-amaka',
    );
    expect(match.closed, isTrue);
    await app.dispose(tester);
  });
}
