import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/meet_providers.dart';
import 'package:suskii_mobile/app/revenuecat_store.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/meet/vip/meet_vip_page.dart';

import '../support/harness.dart';

/// The three-tab Meet paywall on the mock backend with the fake store: the
/// Membership entry on Account follows `meet.vip`, a purchase syncs the
/// server and shows its answer, a cancelled purchase says nothing, and a
/// build with no store key never reaches the store.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Future<TestApp> open(
    WidgetTester tester, {
    bool vip = true,
    SubscriptionStore? store,
  }) async {
    final app = await TestApp.pump(
      tester,
      overrides: [
        if (store != null) subscriptionStoreProvider.overrideWithValue(store),
      ],
    );
    app.database.meet.v5 = true;
    if (vip) app.database.meet.features.add(MeetFeature.vip);
    await signInThroughUi(tester);
    return app;
  }

  Future<void> go(WidgetTester tester, TestApp app, String route) async {
    app.container.read(routerProvider).go(route);
    await settle(tester);
  }

  MockSubscriptionStore fakeStore(TestApp app) =>
      app.container.read(subscriptionStoreProvider) as MockSubscriptionStore;

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey<String>(key));
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await settle(tester);
  }

  testWidgets('a Gold purchase syncs the server, then Account shows it', (
    tester,
  ) async {
    final app = await open(tester);
    final store = fakeStore(app);
    final uid = app.behavior.currentUserId;
    // Sign-in logged the store in by the server's billing reference.
    expect(store.logIns, <String>[app.database.meet.billingRefs[uid]!]);

    await go(tester, app, AppRoutes.meetMe);
    expect(find.byKey(const ValueKey<String>('meet.me.vip')), findsOneWidget);
    expect(find.byType(MeetVipBadge), findsNothing);

    await tapKey(tester, 'meet.me.vip');
    // Gold is the default tab; prices are only ever the store's strings.
    expect(find.text(l10n.meetPaywallGoldHeadline), findsOneWidget);
    expect(find.text('₦1,500.00'), findsOneWidget);
    expect(find.text('₦4,500.00'), findsOneWidget);
    expect(find.text(l10n.meetPerkSeeLikes), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('meet.vip.legal')),
      findsOneWidget,
    );

    await tapKey(tester, r'meet.vip.package.gold/$rc_monthly');
    await tapKey(tester, 'meet.vip.subscribe');

    expect(store.purchases, <String>[r'gold/$rc_monthly']);
    expect(app.database.meet.lastSubscriptionSync[uid], isNotNull);
    expect(
      find.text(l10n.meetPaywallWelcome(l10n.meetTierGold)),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('meet.vip.active')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('meet.vip.subscribe')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('meet.vip.manage')),
      findsOneWidget,
    );
    // Manage links the store's own product, never the server's RevenueCat
    // product id, which no store recognises.
    expect(await store.heldProductId('gold'), 'meet_gold:gold-monthly');

    await go(tester, app, AppRoutes.meetMe);
    // Gold carries no VIP: the Me tab names the tier and shows no badge.
    expect(find.text(l10n.meetTierGold), findsOneWidget);
    expect(
      find.text(l10n.meetPaywallActive(l10n.meetTierGold)),
      findsOneWidget,
    );
    expect(find.text(l10n.meetVipEntryActive), findsNothing);
    expect(find.byType(MeetVipBadge), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a VIP purchase shows the VIP badge on Account', (tester) async {
    final app = await open(tester);
    await go(tester, app, AppRoutes.meetPaywallPath(MeetTier.vip));
    await tapKey(tester, r'meet.vip.package.vip/$rc_weekly');
    await tapKey(tester, 'meet.vip.subscribe');
    expect(fakeStore(app).purchases, <String>[r'vip/$rc_weekly']);

    await go(tester, app, AppRoutes.meetMe);
    expect(find.text(l10n.meetVipEntryActive), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('meet.me.vipBadge')),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('the tabs switch tiers, and an intro offer says what follows', (
    tester,
  ) async {
    final app = await open(tester);
    await go(tester, app, AppRoutes.meetPaywallPath(MeetTier.vip));
    expect(find.text(l10n.meetPaywallVipHeadline), findsOneWidget);
    expect(find.text(l10n.meetPerkThemes), findsOneWidget);

    await tapKey(tester, 'meet.vip.tab.premium');
    expect(find.text(l10n.meetPaywallPremiumHeadline), findsOneWidget);
    // The monthly plan is chosen by default and carries the intro price.
    expect(find.text(l10n.meetPaywallIntroBadge), findsOneWidget);
    expect(find.text(l10n.meetPaywallContinue('₦1,800.00')), findsOneWidget);
    expect(
      find.textContaining(
        l10n.meetPaywallIntroThen(
          l10n.meetVipPricePerMonth('₦1,800.00'),
          2,
          l10n.meetVipPricePerMonth('₦2,000.00'),
        ),
      ),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('a cancelled purchase is silent and syncs nothing', (
    tester,
  ) async {
    final app = await open(tester);
    final store = fakeStore(app)..nextOutcome = const StorePurchaseCancelled();
    await go(tester, app, AppRoutes.meetMeVip);
    await tapKey(tester, 'meet.vip.subscribe');

    expect(store.purchases, hasLength(1));
    expect(find.byType(SnackBar), findsNothing);
    expect(app.database.meet.lastSubscriptionSync, isEmpty);
    expect(find.byKey(const ValueKey<String>('meet.vip.active')), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a pending payment says so and grants nothing', (tester) async {
    final app = await open(tester);
    fakeStore(app).nextOutcome = const StorePurchasePending();
    await go(tester, app, AppRoutes.meetMeVip);
    await tapKey(tester, 'meet.vip.subscribe');

    expect(find.text(l10n.meetVipPending(l10n.meetTierGold)), findsOneWidget);
    expect(app.database.meet.lastSubscriptionSync, isEmpty);
    await app.dispose(tester);
  });

  testWidgets('restore finds the store subscription and syncs', (tester) async {
    final app = await open(tester);
    final uid = app.behavior.currentUserId;
    final ref = app.database.meet.billingRefs[uid]!;
    app.database.meet.storeTiers[ref] = <String, DateTime>{
      'gold': DateTime.now().toUtc().add(const Duration(days: 20)),
    };
    await go(tester, app, AppRoutes.meetMeVip);
    await tapKey(tester, 'meet.vip.restore');

    expect(fakeStore(app).restores, 1);
    expect(find.text(l10n.meetVipRestored(l10n.meetTierGold)), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('meet.vip.active')),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  // VIP is a plan of its own: somebody who paid for Premium or Gold must not
  // read that they bought it (finding M13).
  for (final (MeetTier tier, String name) in <(MeetTier, String)>[
    (MeetTier.premium, 'Premium'),
    (MeetTier.gold, 'Gold'),
    (MeetTier.vip, 'VIP'),
  ]) {
    testWidgets('buying $name, the store and the server name $name', (
      tester,
    ) async {
      final app = await open(tester);
      final store = fakeStore(app);
      final uid = app.behavior.currentUserId;
      await go(tester, app, AppRoutes.meetPaywallPath(tier));

      store.nextOutcome = const StorePurchasePending();
      await tapKey(tester, 'meet.vip.subscribe');
      expect(
        find.text(
          'Your payment is pending. '
          '$name starts as soon as the store confirms it.',
        ),
        findsOneWidget,
      );

      store.nextOutcome = const StorePurchaseFailed(
        StoreErrorCodes.alreadyOwned,
      );
      await tapKey(tester, 'meet.vip.subscribe');
      expect(
        find.text(
          'This store account already has $name. Tap Restore purchases.',
        ),
        findsOneWidget,
      );

      // Synced a moment ago, so the server is not asked again yet.
      app.database.meet.lastSubscriptionSync[uid] = DateTime.now().toUtc();
      await tapKey(tester, 'meet.vip.subscribe');
      expect(
        find.text('Your purchase went through. $name turns on in a moment.'),
        findsOneWidget,
      );
      await app.dispose(tester);
    });
  }

  testWidgets('a restore names the plan that is held, not the open tab', (
    tester,
  ) async {
    final app = await open(tester);
    final uid = app.behavior.currentUserId;
    final ref = app.database.meet.billingRefs[uid]!;
    await go(tester, app, AppRoutes.meetPaywallPath(MeetTier.vip));

    await tapKey(tester, 'meet.vip.restore');
    expect(
      find.text('No active plan was found on this store account.'),
      findsOneWidget,
    );

    app.database.meet.storeTiers[ref] = <String, DateTime>{
      'premium': DateTime.now().toUtc().add(const Duration(days: 20)),
    };
    app.database.meet.lastSubscriptionSync[uid] = DateTime.now().toUtc();
    await tapKey(tester, 'meet.vip.restore');
    expect(
      find.text('We found your plan in the store. It turns on in a moment.'),
      findsOneWidget,
    );

    app.database.meet.lastSubscriptionSync.clear();
    await tapKey(tester, 'meet.vip.restore');
    expect(find.text('Your Premium plan is restored.'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('another tab opened while the store answers changes nothing', (
    tester,
  ) async {
    final store = _SlowStore();
    final app = await open(tester, store: store);
    await go(tester, app, AppRoutes.meetPaywallPath(MeetTier.premium));
    await tapKey(tester, 'meet.vip.subscribe');
    await tapKey(tester, 'meet.vip.tab.vip');
    store.answer.complete(const StorePurchasePending());
    await settle(tester);
    expect(
      find.text(l10n.meetVipPending(l10n.meetTierPremium)),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('no store key: not available yet, and no store call', (
    tester,
  ) async {
    // The unavailable store throws on any call, so reaching it fails here.
    final app = await open(tester, store: const UnavailableSubscriptionStore());
    await go(tester, app, AppRoutes.meetMeVip);

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey<String>('meet.vip.unavailable')),
      findsOneWidget,
    );
    expect(find.text(l10n.meetVipUnavailable), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('meet.vip.subscribe')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('meet.vip.restore')),
      findsNothing,
    );
    expect(app.database.meet.billingRefs, isEmpty);
    await app.dispose(tester);
  });

  testWidgets('meet.vip off: no entry on Me, and the page redirects', (
    tester,
  ) async {
    final app = await open(tester, vip: false);
    await go(tester, app, AppRoutes.meetMe);
    expect(find.byKey(const ValueKey<String>('meet.me.vip')), findsNothing);

    await go(tester, app, AppRoutes.meetMeVip);
    expect(
      app.container.read(routerProvider).state.matchedLocation,
      isNot(AppRoutes.meetMeVip),
    );
    await app.dispose(tester);
  });

  group('meetVipManageUrl', () {
    test('Play: the subscription id and this app', () {
      expect(
        meetVipManageUrl(
          platform: TargetPlatform.android,
          packageName: 'com.suskiierrands.app',
          productId: 'meet_vip:vip-monthly',
        ),
        'https://play.google.com/store/account/subscriptions'
        '?sku=meet_vip&package=com.suskiierrands.app',
      );
    });

    test('Play without a product: the subscriptions list', () {
      expect(
        meetVipManageUrl(
          platform: TargetPlatform.android,
          packageName: 'com.suskiierrands.app',
        ),
        'https://play.google.com/store/account/subscriptions',
      );
    });

    test('iOS: Apple subscriptions', () {
      expect(
        meetVipManageUrl(
          platform: TargetPlatform.iOS,
          packageName: 'com.suskiierrands.app',
          productId: 'meet_vip',
        ),
        'https://apps.apple.com/account/subscriptions',
      );
    });
  });
}

/// A store that takes its time over a purchase.
class _SlowStore extends MockSubscriptionStore {
  _SlowStore() : super(MockDatabase());

  final Completer<StorePurchaseOutcome> answer =
      Completer<StorePurchaseOutcome>();

  @override
  Future<StorePurchaseOutcome> purchase(String packageId) => answer.future;
}
