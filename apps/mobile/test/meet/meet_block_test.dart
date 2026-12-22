import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// Block, from the sheet behind the three dots of a card and behind a long
/// press on a chat. The sheet has closed by the time the question is
/// answered, and the block must happen all the same.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  Future<TestApp> open(WidgetTester tester, String route) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = true;
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container.read(routerProvider).go(route);
    await settle(tester);
    return app;
  }

  Set<String> blocked(TestApp app) =>
      app.database.meet.blocks['meet-p-ada']?.keys.toSet() ?? <String>{};

  /// Says yes to the question, in its own time.
  Future<void> confirm(WidgetTester tester) async {
    await tester.tap(byKey('meet.actions.block'));
    await settle(tester);
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(byKey('meet.block.confirm'));
    await settle(tester);
  }

  for (final (String name, String route) in <(String, String)>[
    ('Home', AppRoutes.meetDiscover),
    ('a chip of Home', AppRoutes.meetStackPath(ExploreTab.nearby)),
  ]) {
    testWidgets('from the card in front on $name', (tester) async {
      final app = await open(tester, route);
      final before = blocked(app);
      // The last drawn is the one in front.
      await tester.tap(byKey('meet.card.more').hitTestable().last);
      await settle(tester);
      await confirm(tester);
      final gone = blocked(app).difference(before);
      expect(gone, hasLength(1));
      final person = app.database.meet.people[gone.single]!;
      expect(
        find.text(l10n.meetBlockedDone(person.firstName!)),
        findsOneWidget,
      );
      expect(byKey('meet.card.${person.profileId}'), findsNothing);
      await app.dispose(tester);
    });
  }

  testWidgets('from a long press on a chat', (tester) async {
    final app = await open(tester, AppRoutes.meetChats);
    final before = blocked(app);
    final chat = app.database.meet.conversations['meet-c-2']!;
    await tester.longPress(byKey('meet.chat.meet-c-2'));
    await settle(tester);
    await confirm(tester);
    expect(blocked(app).difference(before), <String>{
      chat.a == 'meet-p-ada' ? chat.b : chat.a,
    });
    expect(byKey('meet.chat.meet-c-2'), findsNothing);
    await app.dispose(tester);
  });
}
