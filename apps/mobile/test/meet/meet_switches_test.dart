import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/in_app_launch.dart';
import 'package:suskii_mobile/app/meet_providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// Every part of Meet has a switch of its own on the server. With one off,
/// nothing on the other screens may still lead there: such a button would
/// only bring the person back to Discover, or say that the part is off.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) =>
      find.byKey(ValueKey<String>(key), skipOffstage: false);

  /// What leads to each part, by the screen it is on.
  final ways = <MeetFeature, Map<String, List<String>>>{
    MeetFeature.nearby: <String, List<String>>{
      AppRoutes.meetDiscover: <String>[
        'meet.chip.online',
        'meet.chip.popular',
        'meet.chip.nearYou',
        'meet.chip.sameGoal',
      ],
      AppRoutes.meetExplore: <String>['meet.explore.segments'],
    },
    MeetFeature.statuses: <String, List<String>>{
      AppRoutes.meetChats: <String>['meet.status.mine'],
    },
    MeetFeature.games: <String, List<String>>{
      AppRoutes.meetChatPath('meet-c-2'): <String>['meet.chat.games'],
      AppRoutes.meetMatchPath('meet-m-1'): <String>['meet.match.icebreaker'],
    },
    MeetFeature.photoVerification: <String, List<String>>{
      AppRoutes.meetDiscover: <String>['meet.verifyBanner'],
      AppRoutes.meetMe: <String>['meet.account.verify'],
      AppRoutes.meetMeSettings: <String>['meet.me.verify'],
    },
    MeetFeature.vip: <String, List<String>>{
      AppRoutes.meetDiscover: <String>['meet.boost'],
      AppRoutes.meetChats: <String>['meet.chats.boost'],
      AppRoutes.meetExplore: <String>[
        'meet.explore.boost',
        'meet.explore.seeAll',
      ],
      AppRoutes.meetLikes: <String>['meet.activity.rewind'],
      AppRoutes.meetMe: <String>['meet.account.boost', 'meet.me.vip'],
      AppRoutes.meetMePrefs: <String>['meet.prefs.badge'],
      // Nothing between Ada and Zainab yet, so a message takes Premium.
      AppRoutes.meetProfilePath('meet-p-zainab'): <String>[
        'meet.profile.message',
      ],
    },
  };

  for (final MapEntry(key: feature, value: screens) in ways.entries) {
    testWidgets('with ${feature.wire} off nothing leads to it', (tester) async {
      final app = await TestApp.pump(
        tester,
        prefs: const <String, Object>{'welcome_seen': true},
        // Tall, so that a page builds all it has: what is out of sight on a
        // phone would count as gone.
        size: const Size(390, 2400),
      );
      final meet = app.database.meet
        ..v5 = true
        ..features.addAll(MeetFeature.values);
      await signInThroughUi(tester);
      app.container.read(routerProvider).go(AppRoutes.meet);
      await settle(tester);

      for (final on in <bool>[true, false]) {
        if (!on) {
          meet.features.remove(feature);
          app.container.invalidate(meetAccessProvider);
          await settle(tester);
        }
        for (final MapEntry(key: route, value: keys) in screens.entries) {
          app.container
              .read(routerProvider)
              .go(route, extra: const InAppLaunch());
          await settle(tester);
          expect(
            app.container.read(routerProvider).state.uri.toString(),
            route,
          );
          for (final key in keys) {
            expect(
              byKey(key),
              on ? findsOneWidget : findsNothing,
              reason: '$key on $route, ${on ? 'on' : 'off'}',
            );
          }
        }
      }
      expect(find.text(l10n.meetFeatureOff), findsNothing);
      await app.dispose(tester);
    });
  }

  testWidgets('with no plans on sale, what was there stays', (tester) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    app.database.meet
      ..v5 = true
      ..features.remove(MeetFeature.vip);
    await signInThroughUi(tester);
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);

    // Explore without the map, a profile with a wink and a like, and
    // Activity saying who liked you without offering a plan.
    app.container.read(routerProvider).go(AppRoutes.meetExplore);
    await settle(tester);
    expect(byKey('meet.explore.segments'), findsOneWidget);
    expect(find.text(l10n.meetExploreMap), findsNothing);
    app.container
        .read(routerProvider)
        .go(
          AppRoutes.meetProfilePath('meet-p-zainab'),
          extra: const InAppLaunch(),
        );
    await settle(tester);
    expect(byKey('meet.profile.wink'), findsOneWidget);
    expect(byKey('meet.profile.like'), findsOneWidget);
    app.container.read(routerProvider).go(AppRoutes.meetLikes);
    await settle(tester);
    expect(byKey('meet.upsell.open'), findsNothing);
    await app.dispose(tester);
  });
}
