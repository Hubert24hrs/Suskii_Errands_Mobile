import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/meet_providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/meet/boost/boost_sheet.dart';

import '../support/harness.dart';

/// Paid boosts (ADR-0047) on the mock backend with the fake store: the sheet
/// sells a boost only when the store has the `boosts` offering and the
/// server says paid boosts are on; a purchase is credited by the server's
/// sync, never by the app; a cancelled purchase says and grants nothing.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Future<TestApp> open(WidgetTester tester, {bool offering = true}) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    app.database.meet.v5 = true;
    app.database.meet.features.add(MeetFeature.vip);
    await signInThroughUi(tester);
    final store =
        app.container.read(subscriptionStoreProvider) as MockSubscriptionStore;
    if (offering) {
      store.offerings['boosts'] = MockSubscriptionStore.boostOffering;
    }
    return app;
  }

  Future<void> openSheet(WidgetTester tester, TestApp app) async {
    app.container.read(routerProvider).go(AppRoutes.meetDiscover);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey<String>('meet.boost')));
    await settle(tester);
    expect(find.byType(MeetBoostSheet), findsOneWidget);
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey<String>(key));
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await settle(tester);
  }

  bool buyEnabled(WidgetTester tester) =>
      tester
          .widget<SButton>(find.byKey(const ValueKey<String>('meet.boost.buy')))
          .onPressed !=
      null;

  MockSubscriptionStore store(TestApp app) =>
      app.container.read(subscriptionStoreProvider) as MockSubscriptionStore;

  int paidBoosts(TestApp app) => app.database.meet.paidBoostStarts.length;

  testWidgets('without a boosts offering the sheet says coming soon', (
    tester,
  ) async {
    final app = await open(tester, offering: false);
    await openSheet(tester, app);
    expect(find.text(l10n.meetBoostComingSoon), findsOneWidget);
    expect(find.text(l10n.meetBoostSoonNote), findsOneWidget);
    expect(buyEnabled(tester), isFalse);
    await app.dispose(tester);
  });

  testWidgets('with paid boosts off on the server it stays coming soon', (
    tester,
  ) async {
    final app = await open(tester);
    app.database.meet.paidBoostsEnabled = false;
    await openSheet(tester, app);
    expect(find.text(l10n.meetBoostComingSoon), findsOneWidget);
    expect(find.text(r'$1.45'), findsNothing);
    expect(buyEnabled(tester), isFalse);
    await app.dispose(tester);
  });

  testWidgets('a purchase is credited by the server and the sheet closes', (
    tester,
  ) async {
    final app = await open(tester);
    await openSheet(tester, app);
    // The store's own localised prices, and 45 minutes chosen by default.
    expect(find.text(r'$1.25'), findsOneWidget);
    expect(find.text(r'$2.00'), findsOneWidget);
    expect(find.text(l10n.meetBoostFor(45, r'$1.45')), findsOneWidget);

    await tapKey(tester, 'meet.boost.tile.60');
    expect(find.text(l10n.meetBoostFor(60, r'$2.00')), findsOneWidget);
    expect(buyEnabled(tester), isTrue);
    await tapKey(tester, 'meet.boost.buy');

    expect(store(app).purchases, <String>['boosts/meet_boost_60']);
    expect(paidBoosts(app), 1);
    final (profile, start) = app.database.meet.paidBoostStarts.single;
    final (_, end) = app.database.meet.boosts[profile]!.firstWhere(
      (b) => b.$1 == start,
    );
    expect(end.difference(start), const Duration(minutes: 60));
    expect(find.byType(MeetBoostSheet), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a cancelled purchase grants nothing and keeps the sheet', (
    tester,
  ) async {
    final app = await open(tester);
    await openSheet(tester, app);
    store(app).nextOutcome = const StorePurchaseCancelled();
    await tapKey(tester, 'meet.boost.buy');
    expect(paidBoosts(app), 0);
    expect(find.byType(MeetBoostSheet), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a store failure is explained and grants nothing', (
    tester,
  ) async {
    final app = await open(tester);
    await openSheet(tester, app);
    store(app).nextOutcome = const StorePurchaseFailed(StoreErrorCodes.network);
    await tapKey(tester, 'meet.boost.buy');
    expect(paidBoosts(app), 0);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a pending payment says so and grants nothing yet', (
    tester,
  ) async {
    final app = await open(tester);
    await openSheet(tester, app);
    store(app).nextOutcome = const StorePurchasePending();
    await tapKey(tester, 'meet.boost.buy');
    expect(paidBoosts(app), 0);
    expect(find.text(l10n.meetBoostPending), findsOneWidget);
    await app.dispose(tester);
  });
}
