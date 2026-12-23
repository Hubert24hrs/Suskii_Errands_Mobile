import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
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

/// Every chat and every message can be reached (finding M8). The server
/// answers both in pages: 30 chats, 50 messages.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  Future<TestApp> open(
    WidgetTester tester,
    String route, {
    required void Function(MockMeetDatabase meet) prepare,
    List<Override> overrides = const <Override>[],
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: overrides,
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = true;
    prepare(app.database.meet);
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container.read(routerProvider).go(route);
    await settle(tester);
    return app;
  }

  /// Drags [area] by [by] until [target] is drawn, as somebody would who is
  /// looking for it: each page that comes makes the list longer.
  Future<void> look(
    WidgetTester tester,
    Finder target, {
    required Finder area,
    required double by,
  }) async {
    for (var i = 0; i < 90 && target.evaluate().isEmpty; i++) {
      await tester.drag(area, Offset(0, by));
      await settle(tester);
    }
    expect(target, findsOneWidget);
  }

  group('the list of chats', () {
    testWidgets('goes on past the first thirty', (tester) async {
      final app = await open(
        tester,
        AppRoutes.meetChats,
        prepare: (meet) => addMeetChats(meet, 70),
      );
      await look(
        tester,
        byKey('meet.chat.meet-c-x70'),
        area: find.byType(RefreshIndicator),
        by: -500,
      );
      // All of them, and nobody twice.
      final chats = app.container.read(meetConversationsProvider).requireValue;
      expect(chats, hasLength(72));
      expect(chats.map((c) => c.conversationId).toSet(), hasLength(72));
      // The end is the end.
      expect(find.byType(CircularProgressIndicator), findsNothing);

      // One that is written in again comes to the top, still once.
      final meet = app.database.meet;
      meet.conversations['meet-c-x70']!.messages.add(
        MockMeetMessage(
          id: 900,
          sender: 'meet-p-x70',
          kind: MeetMessageKind.text,
          body: 'Me again',
          at: clock.now().toUtc(),
        ),
      );
      meet.changes.add('message');
      await settle(tester);
      final again = app.container.read(meetConversationsProvider).requireValue;
      expect(again, hasLength(72));
      expect(again.first.conversationId, 'meet-c-x70');
      await app.dispose(tester);
    });

    testWidgets('with a few chats has nothing more to fetch', (tester) async {
      final app = await open(
        tester,
        AppRoutes.meetChats,
        prepare: (meet) => addMeetChats(meet, 3),
      );
      await look(
        tester,
        byKey('meet.chat.meet-c-x3'),
        area: find.byType(RefreshIndicator),
        by: -300,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('says the day of a chat that is not from today', (
      tester,
    ) async {
      final app = await open(
        tester,
        AppRoutes.meetChats,
        prepare: (meet) => addMeetChats(meet, 3),
      );
      await look(
        tester,
        byKey('meet.chat.meet-c-x3'),
        area: find.byType(RefreshIndicator),
        by: -300,
      );
      final at = app.database.meet.conversations['meet-c-x3']!.messages.last.at
          .toLocal();
      final m = MaterialLocalizations.of(
        tester.element(byKey('meet.chat.meet-c-x3')),
      );
      final text = at.year == clock.now().year
          ? m.formatShortMonthDay(at)
          : m.formatShortDate(at);
      expect(
        find.descendant(
          of: byKey('meet.chat.meet-c-x3'),
          matching: find.text(text),
        ),
        findsOneWidget,
      );
      await app.dispose(tester);
    });
  });

  testWidgets('a chat past the first thirty, opened from a profile or a match, '
      'has its name and its whole menu', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meetChatPath('meet-c-x60'),
      prepare: (meet) => addMeetChats(meet, 70),
    );
    expect(find.text('Person 60'), findsOneWidget);
    await tester.tap(byKey('meet.menu.meet-p-x60'));
    await settle(tester);
    expect(byKey('meet.menu.report'), findsOneWidget);
    expect(byKey('meet.menu.block'), findsOneWidget);
    await tester.tap(byKey('meet.menu.unmatch'));
    await settle(tester);
    await tester.tap(byKey('meet.unmatch.confirm'));
    await settle(tester);
    expect(app.database.meet.matches['meet-m-x60']!.closed, isTrue);
    await app.dispose(tester);
  });

  testWidgets('an icebreaker in such a chat can be reported too', (
    tester,
  ) async {
    final app = await open(
      tester,
      AppRoutes.meetGamePath('meet-r-old'),
      prepare: (meet) {
        addMeetChats(meet, 70);
        meet.rounds['meet-r-old'] = MockMeetRound(
          id: 'meet-r-old',
          conversationId: 'meet-c-x60',
          gameKey: 'this_or_that',
          prompt: 'Tea or coffee?',
          options: const <String>['Tea', 'Coffee'],
          startedBy: 'meet-p-x60',
          createdAt: clock.now().toUtc(),
        );
      },
    );
    expect(find.text('Tea or coffee?'), findsOneWidget);
    expect(byKey('meet.menu.meet-p-x60'), findsOneWidget);
    await app.dispose(tester);
  });

  group('the messages of a chat', () {
    MockMeetConversation kofi(MockMeetDatabase meet) =>
        meet.conversations['meet-c-2']!;

    Future<void> scrollBack(WidgetTester tester, String line) =>
        look(tester, find.text(line), area: find.byType(ListView), by: 500);

    Future<void> scrollOn(WidgetTester tester, String line) =>
        look(tester, find.text(line), area: find.byType(ListView), by: -300);

    testWidgets('go back to the first one', (tester) async {
      final app = await open(
        tester,
        AppRoutes.meetChatPath('meet-c-2'),
        prepare: (meet) => fillMeetChat(kofi(meet), 130),
      );
      expect(find.text('Line 130'), findsOneWidget);
      await scrollBack(tester, 'Line 1');
      // The tip about staying safe stands where the chat begins.
      expect(find.text(l10n.meetSafetyTipTitle), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('stay complete when new ones arrive while the old are read', (
      tester,
    ) async {
      final app = await open(
        tester,
        AppRoutes.meetChatPath('meet-c-2'),
        prepare: (meet) => fillMeetChat(kofi(meet), 130),
      );
      await scrollBack(tester, 'Line 60');
      final meet = app.database.meet;
      for (var i = 131; i <= 140; i++) {
        kofi(meet).messages.add(
          MockMeetMessage(
            id: 1000 + i,
            sender: 'meet-p-kofi',
            kind: MeetMessageKind.text,
            body: 'Line $i',
            at: clock.now().toUtc(),
          ),
        );
        meet.changes.add('message');
        await settle(tester);
      }
      // The newest page is now 91 to 140: 81 to 90 were only ever in the one
      // before it.
      for (final line in <int>[80, 81, 85, 90, 91, 131, 140]) {
        await scrollOn(tester, 'Line $line');
      }
      await app.dispose(tester);
    });

    testWidgets('an old one can be reacted to', (tester) async {
      final app = await open(
        tester,
        AppRoutes.meetChatPath('meet-c-2'),
        prepare: (meet) => fillMeetChat(kofi(meet), 130),
      );
      await scrollBack(tester, 'Line 3');
      await tester.longPress(find.text('Line 3'));
      await settle(tester);
      await tester.tap(find.text('👍'));
      await settle(tester);
      expect(kofi(app.database.meet).messages[2].reactions, <String, String>{
        'meet-p-ada': '👍',
      });
      expect(
        find.descendant(
          of: byKey('meet.message.1003'),
          matching: find.text('👍'),
        ),
        findsOneWidget,
      );

      // And the same tap again takes it away.
      await tester.longPress(find.text('Line 3'));
      await settle(tester);
      await tester.tap(find.text('👍').last);
      await settle(tester);
      expect(kofi(app.database.meet).messages[2].reactions, isEmpty);
      expect(find.text('👍'), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('a page that does not come can be asked for again', (
      tester,
    ) async {
      late _NoOlder chat;
      final app = await open(
        tester,
        AppRoutes.meetChatPath('meet-c-2'),
        prepare: (meet) => fillMeetChat(kofi(meet), 130),
        overrides: <Override>[
          meetChatRepositoryProvider.overrideWith(
            (Ref ref) => chat = _NoOlder(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
        ],
      );
      final retry = find.text(l10n.actionRetry);
      await look(tester, retry, area: find.byType(ListView), by: 500);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      // What was there is still there.
      expect(find.text('Line 81'), findsOneWidget);

      chat.offline = false;
      await tester.tap(retry);
      await settle(tester);
      expect(retry, findsNothing);
      await scrollBack(tester, 'Line 1');
      await app.dispose(tester);
    });
  });

  for (final (String what, MeetTier tier, String tab)
      in <(String, MeetTier, String)>[
        ('liked you', MeetTier.gold, 'likes'),
        ('looked at your profile', MeetTier.premium, 'views'),
      ]) {
    testWidgets('all sixty people who $what are there', (tester) async {
      final app = await open(
        tester,
        AppRoutes.meetLikes,
        prepare: (meet) {
          final now = clock.now().toUtc();
          meet.heldTiers['user-ada'] = <String, DateTime>{
            tier.wire: now.add(const Duration(days: 20)),
          };
          for (final p in addMeetPeople(meet, 60)) {
            final at = now.subtract(
              Duration(days: 1, minutes: meet.swipes.length),
            );
            if (tab == 'likes') {
              meet.swipes['${p.profileId}|meet-p-ada'] = MockMeetSwipe(
                action: SwipeAction.like,
                kind: LikeKind.like,
                at: at,
              );
            } else {
              meet.visits['meet-p-ada']![p.profileId] = at;
            }
          }
        },
      );
      if (tab == 'views') {
        await tester.tap(find.textContaining(l10n.meetViewedYou));
        await settle(tester);
      }
      await look(
        tester,
        byKey('meet.tile.meet-p-x60'),
        area: find.byType(TabBarView),
        by: -600,
      );
      await app.dispose(tester);
    });
  }
}

/// No connection for the older messages, until [offline] is taken away.
class _NoOlder extends MockMeetChatRepository {
  _NoOlder(super.db, super.behavior);

  bool offline = true;

  @override
  Future<MeetMessagePage> messages(
    String conversationId, {
    int? beforeId,
    int limit = 50,
  }) => offline && beforeId != null
      ? Future<MeetMessagePage>.error(const AppError(ErrorCodes.network))
      : super.messages(conversationId, beforeId: beforeId, limit: limit);
}
