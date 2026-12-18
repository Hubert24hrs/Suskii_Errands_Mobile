import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/shared/job_card.dart';

import '../support/harness.dart';

/// A tab is kept alive between visits, so what it shows has to be reloaded on
/// the way in or it stays as it was when the tab was first opened. Found on
/// the phone against staging (2026-12-17/18): the Requests list (K.5), Meet's
/// verified tick on the Account tab (K.6) and Explore's area map after a
/// Rewind (K.7). Each test changes the data behind a tab while the member is
/// elsewhere, comes back through the tab bar, and expects the change without
/// a pull-to-refresh or a restart.
void main() {
  Future<void> tapTab(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text(label),
      ),
    );
    await settle(tester);
  }

  Future<TestApp> signedIn(WidgetTester tester, {bool meet = false}) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    if (meet) app.database.meet.v5 = true;
    await signInThroughUi(tester);
    return app;
  }

  Future<void> go(WidgetTester tester, TestApp app, String route) async {
    app.container.read(routerProvider).go(route);
    await settle(tester);
  }

  testWidgets('Requests reloads when its tab is opened again (K.5)', (
    tester,
  ) async {
    final app = await signedIn(tester);
    await go(tester, app, AppRoutes.customerRequests);

    final shown = <String>[
      for (final card in tester.widgetList<JobCard>(find.byType(JobCard)))
        card.job.id,
    ];
    expect(shown, isNotEmpty, reason: 'the fixture customer has requests');
    final gone = shown.first;
    final card = find.byWidgetPredicate(
      (w) => w is JobCard && w.job.id == gone,
    );
    expect(card, findsOneWidget);

    app.database.requests.remove(gone);
    await tapTab(tester, 'Home');
    await tapTab(tester, 'Requests');

    expect(card, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('the verified tick shows when Account is opened again (K.6)', (
    tester,
  ) async {
    final app = await signedIn(tester, meet: true);
    final meet = app.database.meet;
    meet.features.add(MeetFeature.photoVerification);
    final me = meet.people[meet.profileOf[app.behavior.currentUserId]]!
      ..verified = false;
    await go(tester, app, AppRoutes.meetMe);

    final tile = find.byKey(const ValueKey<String>('meet.account.verify'));
    expect(
      find.descendant(of: tile, matching: find.text('Get verified')),
      findsOneWidget,
    );

    // A moderator approves the selfie while the member is on another tab.
    me.verified = true;
    await tapTab(tester, 'Chats');
    await tapTab(tester, 'Account');

    expect(
      find.descendant(of: tile, matching: find.text('Verified')),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('the area map reloads when Explore is opened again (K.7)', (
    tester,
  ) async {
    final app = await signedIn(tester, meet: true);
    final meet = app.database.meet;
    meet.heldTiers[app.behavior.currentUserId] = <String, DateTime>{
      MeetTier.gold.wire: DateTime.now().toUtc().add(const Duration(days: 30)),
    };
    await go(tester, app, AppRoutes.meetExplore);
    await tester.tap(
      find.byKey(const ValueKey<String>('meet.explore.segment.map')),
    );
    await settle(tester);

    final areas = find.byKey(const ValueKey<String>('meet.explore.areas'));
    expect(areas, findsOneWidget, reason: 'Gold sees the area map');
    // Not the member's own profile: without an area it is incomplete, and the
    // map refuses to load at all.
    final myId = meet.profileOf[app.behavior.currentUserId];
    final others = meet.people.values.where((p) => p.profileId != myId);
    final label = others
        .map((p) => p.areaLabel)
        .whereType<String>()
        .firstWhere(
          (l) => find
              .descendant(of: areas, matching: find.text(l))
              .evaluate()
              .isNotEmpty,
        );

    // Everyone else in that area leaves the pool while the member is on
    // Activity, as a pass or a Rewind changes who the map counts.
    for (final p in others) {
      if (p.areaLabel == label) p.areaLabel = null;
    }
    await tapTab(tester, 'Activity');
    await tapTab(tester, 'Explore');

    expect(
      find.descendant(of: areas, matching: find.text(label)),
      findsNothing,
    );
    await app.dispose(tester);
  });
}
