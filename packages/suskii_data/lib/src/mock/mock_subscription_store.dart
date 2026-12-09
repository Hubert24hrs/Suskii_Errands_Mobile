import 'package:clock/clock.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'fixtures.dart';

/// A fake app store for the mock backend and for tests: what RevenueCat
/// would do, without a store. A purchase records an entitlement for the
/// logged-in billing reference in `MockMeetDatabase.storeEntitlements`,
/// which the server learns only when the app syncs.
///
/// Tests steer it with [available], [packages] and [nextOutcome], and read
/// back [configured], [logIns] and [logOuts].
class MockSubscriptionStore implements SubscriptionStore {
  MockSubscriptionStore(this.db, {this.available = true});

  final MockDatabase db;

  /// False: as a build with no store key; every call then throws, so a
  /// screen that calls the store anyway fails its test.
  bool available;

  static const String productId = 'meet_vip';

  /// Fake store data, formatted the way the store would.
  List<StorePackage> packages = const <StorePackage>[
    StorePackage(
      id: r'$rc_weekly',
      productId: 'meet_vip:vip-weekly',
      title: 'Suskii Meet VIP (weekly)',
      priceString: '₦900.00',
      period: 'P1W',
    ),
    StorePackage(
      id: r'$rc_monthly',
      productId: 'meet_vip:vip-monthly',
      title: 'Suskii Meet VIP (monthly)',
      priceString: '₦2,500.00',
      period: 'P1M',
    ),
  ];

  /// The three tier offerings (ADR-0036) as the store would format them.
  /// There is no `boosts` offering by default, as before the consumables
  /// are set up; [boostOffering] is what a test adds to sell them.
  Map<String, List<StorePackage>> offerings = <String, List<StorePackage>>{
    'premium': const <StorePackage>[
      StorePackage(
        id: r'premium/$rc_weekly',
        productId: 'meet_premium:premium-weekly',
        title: 'Suskii Meet Premium (weekly)',
        priceString: '₦700.00',
        period: 'P1W',
      ),
      StorePackage(
        id: r'premium/$rc_monthly',
        productId: 'meet_premium:premium-monthly',
        title: 'Suskii Meet Premium (monthly)',
        priceString: '₦2,000.00',
        period: 'P1M',
        introPriceString: '₦1,800.00',
        introPeriod: 'P1M',
        introCycles: 2,
      ),
      StorePackage(
        id: r'premium/$rc_annual',
        productId: 'meet_premium:premium-annual',
        title: 'Suskii Meet Premium (yearly)',
        priceString: '₦16,000.00',
        period: 'P1Y',
      ),
    ],
    'gold': const <StorePackage>[
      StorePackage(
        id: r'gold/$rc_weekly',
        productId: 'meet_gold:gold-weekly',
        title: 'Suskii Meet Gold (weekly)',
        priceString: '₦1,500.00',
        period: 'P1W',
      ),
      StorePackage(
        id: r'gold/$rc_monthly',
        productId: 'meet_gold:gold-monthly',
        title: 'Suskii Meet Gold (monthly)',
        priceString: '₦4,500.00',
        period: 'P1M',
      ),
      StorePackage(
        id: r'gold/$rc_annual',
        productId: 'meet_gold:gold-annual',
        title: 'Suskii Meet Gold (yearly)',
        priceString: '₦36,000.00',
        period: 'P1Y',
      ),
    ],
    'vip': const <StorePackage>[
      StorePackage(
        id: r'vip/$rc_weekly',
        productId: 'meet_vip:vip-weekly',
        title: 'Suskii Meet VIP (weekly)',
        priceString: '₦900.00',
        period: 'P1W',
      ),
    ],
  };

  /// The `boosts` offering as the store would format it (ADR-0047).
  static const List<StorePackage> boostOffering = <StorePackage>[
    StorePackage(
      id: r'boosts/meet_boost_30',
      productId: 'meet_boost_30',
      title: 'Meet boost, 30 minutes',
      priceString: r'$1.25',
    ),
    StorePackage(
      id: r'boosts/meet_boost_45',
      productId: 'meet_boost_45',
      title: 'Meet boost, 45 minutes',
      priceString: r'$1.45',
    ),
    StorePackage(
      id: r'boosts/meet_boost_60',
      productId: 'meet_boost_60',
      title: 'Meet boost, 60 minutes',
      priceString: r'$2.00',
    ),
  ];

  /// The next purchase answers this instead of succeeding, then resets.
  StorePurchaseOutcome? nextOutcome;

  bool configured = false;
  String? customerRef;
  final List<String> logIns = <String>[];
  int logOuts = 0;
  final List<String> purchases = <String>[];
  int restores = 0;

  /// The product bought per billing reference and tier, as the store
  /// remembers it.
  final Map<String, Map<String, String>> _products =
      <String, Map<String, String>>{};

  @override
  bool get isAvailable => available;

  void _check() {
    if (!available) throw StateError('No store key: the store must not run');
  }

  @override
  Future<void> configure() async {
    _check();
    configured = true;
  }

  @override
  Future<void> logIn(String customerRef) async {
    _check();
    this.customerRef = customerRef;
    logIns.add(customerRef);
  }

  @override
  Future<void> logOut() async {
    _check();
    customerRef = null;
    logOuts++;
  }

  @override
  Future<List<StorePackage>> getOffering() async {
    _check();
    return packages;
  }

  @override
  Future<List<StorePackage>> getOfferingById(String offeringId) async {
    _check();
    return offerings[offeringId] ?? const <StorePackage>[];
  }

  @override
  Future<StorePurchaseOutcome> purchase(String packageId) async {
    _check();
    purchases.add(packageId);
    final forced = nextOutcome;
    if (forced != null) {
      nextOutcome = null;
      return forced;
    }
    final ref = customerRef;
    final tier = packageId.contains('/') ? packageId.split('/').first : null;
    final tierPackage = tier == null
        ? null
        : offerings[tier]?.where((p) => p.id == packageId).firstOrNull;
    if (tier == 'boosts' && tierPackage != null) {
      // A consumable: the store records the sale; only the server's sync
      // turns it into a boost.
      if (ref == null) return const StorePurchaseFailed(StoreErrorCodes.failed);
      final tx = 'GPA.mock-${purchases.length}';
      db.meet.storeBoostPurchases.putIfAbsent(
        ref,
        () => <String, String>{},
      )[tx] = tierPackage.productId;
      return StorePurchased(entitled: false, transactionId: tx);
    }
    if (tierPackage != null) {
      if (ref == null) return const StorePurchaseFailed(StoreErrorCodes.failed);
      final days = switch (tierPackage.period) {
        'P1W' => 7,
        'P1Y' => 365,
        _ => 30,
      };
      db.meet.storeTiers.putIfAbsent(ref, () => <String, DateTime>{})[tier!] =
          clock.now().toUtc().add(Duration(days: days));
      _products.putIfAbsent(ref, () => <String, String>{})[tier] =
          tierPackage.productId;
      return const StorePurchased(entitled: true);
    }
    final package = packages.where((p) => p.id == packageId).firstOrNull;
    // A purchase on an anonymous customer would be stranded: the real app
    // always logs in first, so the fake refuses rather than hide that bug.
    if (ref == null || package == null) {
      return const StorePurchaseFailed(StoreErrorCodes.failed);
    }
    final days = package.period == 'P1W' ? 7 : 30;
    db.meet.storeEntitlements[ref] = clock.now().toUtc().add(
      Duration(days: days),
    );
    _products.putIfAbsent(ref, () => <String, String>{})[MeetTier.vip.wire] =
        package.productId;
    return const StorePurchased(entitled: true);
  }

  @override
  Future<StorePurchaseOutcome> restore() async {
    _check();
    restores++;
    final ref = customerRef;
    final now = clock.now().toUtc();
    final ends = ref == null ? null : db.meet.storeEntitlements[ref];
    final tiers = ref == null ? null : db.meet.storeTiers[ref];
    return StorePurchased(
      entitled:
          (ends != null && ends.isAfter(now)) ||
          (tiers?.values.any((e) => e.isAfter(now)) ?? false),
    );
  }

  @override
  Future<String?> heldProductId(String entitlement) async {
    _check();
    final ref = customerRef;
    if (ref == null) return null;
    final now = clock.now().toUtc();
    bool live(DateTime? ends) => ends != null && ends.isAfter(now);
    final held =
        live(db.meet.storeTiers[ref]?[entitlement]) ||
        (entitlement == MeetTier.vip.wire &&
            live(db.meet.storeEntitlements[ref]));
    if (!held) return null;
    // A subscription a test seeded straight into the store names no plan:
    // the subscription id alone.
    return _products[ref]?[entitlement] ?? 'meet_$entitlement';
  }
}
