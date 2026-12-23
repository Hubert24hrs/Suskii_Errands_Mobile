import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/meet_providers.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// The card stacks behind Home's chips (finding M15): they go on for as long
/// as there are people, pass over nobody, and at the day's limit say when
/// there are more instead of that nobody is here.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  Future<(TestApp, _ShortPages)> open(
    WidgetTester tester, {
    void Function(MockMeetDatabase meet)? prepare,
  }) async {
    late _ShortPages explore;
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: [
        meetExploreRepositoryProvider.overrideWith(
          (ref) => explore = _ShortPages(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    final meet = app.database.meet..v5 = true;
    // Nobody in the spotlight, so that a page is what it asks for.
    meet.boosts.clear();
    prepare?.call(meet);
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container
        .read(routerProvider)
        .go(AppRoutes.meetStackPath(ExploreTab.nearby));
    await settle(tester);
    return (app, explore);
  }

  Future<void> pass(WidgetTester tester) async {
    await tester.tap(byKey('meet.pass'));
    await settle(tester);
  }

  /// Whom Ada has passed.
  Set<String> passed(TestApp app) => <String>{
    for (final key in app.database.meet.swipes.keys)
      if (key.startsWith('meet-p-ada|')) key.split('|').last,
  };

  testWidgets('everybody comes up, a page after the other', (tester) async {
    final (app, explore) = await open(tester);
    final before = passed(app);
    final everybody = (await app.run(
      tester,
      () => explore.everybody(),
    )).map((c) => c.profileId).toSet();
    // More than one page, or this says nothing.
    expect(everybody.length, greaterThan(2 * _ShortPages.size));

    for (var i = 0; i < everybody.length; i++) {
      expect(byKey('meet.stack.empty'), findsNothing, reason: 'after $i');
      expect(byKey('meet.stack.deck'), findsOneWidget, reason: 'after $i');
      await pass(tester);
    }
    expect(passed(app).difference(before), everybody);
    expect(byKey('meet.stack.empty'), findsOneWidget);
    expect(find.text(l10n.meetStackEmpty), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('at the limit of the day it says when there are more people', (
    tester,
  ) async {
    final (app, _) = await open(
      tester,
      prepare: (meet) => meet.nearbyMaxPerDay = _ShortPages.size,
    );
    for (var i = 0; i < _ShortPages.size; i++) {
      await pass(tester);
    }
    expect(byKey('meet.explore.refreshes'), findsOneWidget);
    expect(byKey('meet.stack.empty'), findsNothing);
    // No plans on sale: nothing to buy is offered.
    expect(find.text(l10n.meetExploreMoreTitle), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('and offers Gold where plans are on sale', (tester) async {
    final (app, _) = await open(
      tester,
      prepare: (meet) => meet
        ..nearbyMaxPerDay = _ShortPages.size
        ..features.add(MeetFeature.vip),
    );
    for (var i = 0; i < _ShortPages.size; i++) {
      await pass(tester);
    }
    expect(byKey('meet.explore.refreshes'), findsOneWidget);
    expect(find.text(l10n.meetExploreMoreTitle), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a page that does not come says so and can be asked for again', (
    tester,
  ) async {
    final (app, explore) = await open(tester);
    explore.offline = true;
    for (var i = 0; i < _ShortPages.size; i++) {
      await pass(tester);
    }
    expect(byKey('meet.stack.empty'), findsNothing);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    explore.offline = false;
    await tester.tap(find.text(l10n.actionRetry));
    await settle(tester);
    expect(byKey('meet.stack.deck'), findsOneWidget);
    await app.dispose(tester);
  });
}

/// Pages of three, so that a test meets their end.
class _ShortPages extends MockMeetExploreRepository {
  _ShortPages(super.db, super.behavior);

  static const int size = 3;

  bool offline = false;

  Future<List<ExploreCard>> everybody() async =>
      (await super.explore(limit: 50)).items;

  @override
  Future<ExplorePage> explore({
    ExploreTab tab = ExploreTab.nearby,
    int offset = 0,
    int limit = 24,
  }) async {
    if (offline) throw const AppError(ErrorCodes.network);
    return super.explore(tab: tab, offset: offset, limit: size);
  }
}
