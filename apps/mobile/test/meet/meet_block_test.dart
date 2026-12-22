import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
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

  Future<TestApp> open(
    WidgetTester tester,
    String route, {
    void Function(MockMeetDatabase meet)? prepare,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = true;
    prepare?.call(app.database.meet);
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

  /// The people whose cards have a key that starts with [prefix].
  List<String> shown(WidgetTester tester, String prefix) => <String>[
    for (final w in tester.widgetList(
      find.byWidgetPredicate((w) {
        final key = w.key;
        return key is ValueKey<String> &&
            key.value.startsWith('${prefix}meet-p-');
      }),
    ))
      (w.key! as ValueKey<String>).value.substring(prefix.length),
  ];

  // Home keeps the cards Rewind has brought back by itself. The server takes
  // no swipe on somebody blocked, so theirs could not even be passed.
  testWidgets('from a card that Rewind has brought back', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meetDiscover,
      prepare: (meet) => meet.heldTiers['user-ada'] = <String, DateTime>{
        'gold': DateTime.now().toUtc().add(const Duration(days: 30)),
      },
    );
    final id = shown(tester, 'meet.card.').last;
    await tester.tap(byKey('meet.pass'));
    await settle(tester);
    expect(shown(tester, 'meet.card.'), isNot(contains(id)));
    await tester.tap(byKey('meet.rewind'));
    await settle(tester);
    expect(shown(tester, 'meet.card.').last, id);

    await tester.tap(byKey('meet.card.more').hitTestable().last);
    await settle(tester);
    await confirm(tester);
    expect(blocked(app), contains(id));
    expect(shown(tester, 'meet.card.'), isNot(contains(id)));
    expect(byKey('meet.deck'), findsOneWidget);
    await app.dispose(tester);
  });

  // Explore keeps the people it has loaded, and Chats a row of those with a
  // boost: a block made on a profile has to reach both.
  for (final (String name, String route, String card)
      in <(String, String, String)>[
        ('the spotlight of Explore', AppRoutes.meetExplore, 'meet.spotlight.'),
        ('the people of Explore', AppRoutes.meetExplore, 'meet.tile.'),
        ('the row in Chats', AppRoutes.meetChats, 'meet.featured.'),
      ]) {
    testWidgets('from a profile opened in $name', (tester) async {
      final app = await open(tester, route);
      final id = shown(tester, card).first;
      await tester.ensureVisible(byKey('$card$id').first);
      await settle(tester);
      await tester.tap(byKey('$card$id').first);
      await settle(tester);
      await tester.tap(byKey('meet.menu.$id'));
      await settle(tester);
      await tester.tap(byKey('meet.menu.block'));
      await settle(tester);
      await tester.tap(byKey('meet.block.confirm'));
      await settle(tester);
      expect(blocked(app), contains(id));
      expect(find.text(l10n.meetTabExplore).hitTestable(), findsWidgets);
      expect(shown(tester, card), isNot(contains(id)));
      await app.dispose(tester);
    });
  }

  testWidgets('from a request that was sent, which keeps only the words', (
    tester,
  ) async {
    final app = await open(tester, AppRoutes.meetRequests);
    final now = DateTime.now();
    app.database.meet.reach.add(
      MockMeetReach(
        id: 'meet-r-9',
        from: 'meet-p-ada',
        to: 'meet-p-zainab',
        message: 'Is the book club still on?',
        createdAt: now,
        expiresAt: now.add(const Duration(days: 7)),
      ),
    );
    await tester.tap(find.text(l10n.meetRequestsSent));
    await settle(tester);
    await tester.tap(find.textContaining('Zainab'));
    await settle(tester);
    await tester.tap(byKey('meet.menu.meet-p-zainab'));
    await settle(tester);
    await tester.tap(byKey('meet.menu.block'));
    await settle(tester);
    await tester.tap(byKey('meet.block.confirm'));
    await settle(tester);
    // The words of the message that says so name her.
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(find.text('Is the book club still on?'), findsOneWidget);
    expect(find.textContaining('Zainab'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('Explore says that nobody is left, instead of loading for '
      'ever', (tester) async {
    final app = await open(tester, AppRoutes.meetExplore);
    final meet = app.database.meet;
    // All but one are gone since; the feed still shows them.
    final last = shown(tester, 'meet.tile.').first;
    final others = <String>{
      ...shown(tester, 'meet.tile.'),
      ...shown(tester, 'meet.spotlight.'),
    }..remove(last);
    meet.blocks['meet-p-ada'] = <String, DateTime>{
      ...?meet.blocks['meet-p-ada'],
      for (final id in meet.people.keys)
        if (id != 'meet-p-ada' && id != last) id: DateTime.now(),
    };
    expect(others, isNotEmpty);
    await tester.ensureVisible(byKey('meet.tile.$last').first);
    await settle(tester);
    await tester.tap(byKey('meet.tile.$last').first);
    await settle(tester);
    await tester.tap(byKey('meet.menu.$last'));
    await settle(tester);
    await tester.tap(byKey('meet.menu.block'));
    await settle(tester);
    await tester.tap(byKey('meet.block.confirm'));
    await settle(tester);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(byKey('meet.explore.empty'), findsOneWidget);
    await app.dispose(tester);
  });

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
