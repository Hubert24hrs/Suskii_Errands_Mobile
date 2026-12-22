import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/in_app_launch.dart';
import 'package:suskii_mobile/app/meet_providers.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';
import '../support/meet_world.dart';

/// What Meet says at a limit is when it really ends: the day a pause on
/// messages is over (finding M16), 24 hours for message requests (M17), and
/// midnight for icebreakers (M20).
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  Future<TestApp> open(
    WidgetTester tester,
    String route,
    void Function(MockMeetDatabase meet) prepare,
  ) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    final meet = app.database.meet..v5 = true;
    prepare(meet);
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container.read(routerProvider).go(route, extra: const InAppLaunch());
    await settle(tester);
    return app;
  }

  for (final (String name, String route, String composer)
      in <(String, String, String)>[
        ('a chat', AppRoutes.meetChatPath('meet-c-2'), 'meet.chat.composer'),
        (
          'a new match',
          AppRoutes.meetMatchPath('meet-m-1'),
          'meet.match.reply',
        ),
      ]) {
    testWidgets('$name says on which day a pause on messages ends', (
      tester,
    ) async {
      // What a moderator's pause lasts.
      final until = clock.now().add(const Duration(hours: 72));
      final app = await open(
        tester,
        route,
        (meet) => meet.restrictions['user-ada'] = <MeetRestriction>[
          MeetRestriction(
            scope: MeetRestrictionScope.messages,
            endsAt: until.toUtc(),
          ),
        ],
      );
      await tester.ensureVisible(byKey(composer));
      await settle(tester);
      final m = MaterialLocalizations.of(tester.element(byKey(composer)));
      expect(
        find.text(
          'You can send messages again on ${m.formatMediumDate(until)}, '
          '${m.formatTimeOfDay(TimeOfDay.fromDateTime(until))}',
        ),
        findsOneWidget,
      );
      await app.dispose(tester);
    });
  }

  testWidgets('an eleventh message request is told about the 24 hours', (
    tester,
  ) async {
    final app = await open(tester, AppRoutes.meetProfilePath('meet-p-zainab'), (
      meet,
    ) {
      final now = clock.now().toUtc();
      meet.heldTiers['user-ada'] = <String, DateTime>{
        MeetTier.premium.wire: now.add(const Duration(days: 20)),
      };
      // The oldest was sent yesterday evening: after midnight, and still
      // one of the ten.
      for (final (i, p) in addMeetPeople(meet, 10).indexed) {
        final at = now.subtract(Duration(hours: 23 - i));
        meet.reach.add(
          MockMeetReach(
            id: 'meet-r-x$i',
            from: 'meet-p-ada',
            to: p.profileId,
            message: 'Hello',
            createdAt: at,
            expiresAt: at.add(const Duration(days: 7)),
          ),
        );
      }
    });
    await tester.tap(byKey('meet.profile.message'));
    await settle(tester);
    await tester.enterText(byKey('meet.reach.text'), 'Hello there');
    await settle(tester);
    await tester.tap(byKey('meet.reach.send'));
    await settle(tester);
    expect(
      find.text('You can send 10 requests in any 24 hours.'),
      findsOneWidget,
    );
    expect(find.text(l10n.errMeetDailyLimit), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('after five rounds the icebreakers are back at midnight', (
    tester,
  ) async {
    final app = await open(tester, AppRoutes.meetChatPath('meet-c-2'), (meet) {
      final day = clock.now();
      meet.signalsToday['meet-p-ada|round|${day.year}-${day.month}-${day.day}'] =
          5;
    });
    await tester.tap(byKey('meet.chat.games'));
    await settle(tester);
    expect(find.text(l10n.errMeetDailyLimit), findsWidgets);
    expect(find.text(l10n.meetGameLocked), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('an icebreaker closed for another reason is not promised', (
    tester,
  ) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: [
        meetGameRepositoryProvider.overrideWith(
          (ref) => _LockedGames(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = true;
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container.read(routerProvider).go(AppRoutes.meetChatPath('meet-c-2'));
    await settle(tester);
    await tester.tap(byKey('meet.chat.games'));
    await settle(tester);
    expect(find.text(l10n.meetGameLocked), findsOneWidget);
    expect(find.text(l10n.errMeetDailyLimit), findsNothing);
    await app.dispose(tester);
  });
}

/// One game, closed for a reason of its own.
class _LockedGames extends MockMeetGameRepository {
  _LockedGames(super.db, super.behavior);

  @override
  Future<List<MeetGame>> catalogue() async => const <MeetGame>[
    MeetGame(
      key: 'this_or_that',
      available: false,
      lockedReason: 'card_required',
      freeRoundsLeft: 5,
    ),
  ];
}
