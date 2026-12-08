part of 'mock_repositories.dart';

/// Suskii Meet VIP, the server's side, mirroring `my_meet_subscription`,
/// `meet_billing_customer_ref` and the `meet-subscription` function. The
/// store's side is [MockSubscriptionStore], which writes
/// `MockMeetDatabase.storeEntitlements` the way RevenueCat records a
/// purchase; this repository reads it only on [syncFromStore].
class MockMeetSubscriptionRepository extends _MockMeetRepo
    implements MeetSubscriptionRepository {
  MockMeetSubscriptionRepository(super.db, super.behavior);

  /// The function refuses a second sync within this window.
  static const Duration syncInterval = Duration(seconds: 10);

  @override
  Future<MeetSubscription> getMySubscription() async {
    await gate();
    return _current();
  }

  @override
  Future<MeetSubscription> syncFromStore() async {
    await gate();
    final now = _now;
    final last = meet.lastSubscriptionSync[_uid];
    if (last != null && now.difference(last) < syncInterval) {
      throw const AppError(ErrorCodes.rateLimited);
    }
    meet.lastSubscriptionSync[_uid] = now;
    final ref = meet.billingRefs[_uid];
    final ends = ref == null ? null : meet.storeEntitlements[ref];
    if (ends != null) {
      meet.subscriptions[_uid] = MeetSubscription(
        isVip: ends.isAfter(now),
        status: ends.isAfter(now) ? 'active' : 'expired',
        store: 'play_store',
        productId: MockSubscriptionStore.productId,
        environment: 'sandbox',
        currentPeriodEndsAt: ends,
        willRenew: ends.isAfter(now),
      );
    }
    final tiers = ref == null ? null : meet.storeTiers[ref];
    if (tiers != null) {
      meet.heldTiers[_uid] = Map<String, DateTime>.of(tiers);
    }
    return _current();
  }

  /// `my_meet_entitlements()`, from the tiers the server has learned on a
  /// sync. The legacy single VIP subscription counts as `vip`.
  @override
  Future<MeetEntitlements> getMyEntitlements() async {
    await gate();
    final held = _heldTiers();
    return MeetEntitlements(
      entitlements: <String>[
        for (final t in MeetTier.values)
          if (held.containsKey(t.wire)) t.wire,
      ],
      perks: _perks().toList()..sort(),
      subscriptions: <MeetEntitlementSubscription>[
        for (final e in held.entries)
          MeetEntitlementSubscription(
            entitlement: e.key,
            active: true,
            status: 'active',
            store: 'play_store',
            // RevenueCat's own product id, as REST v2 reports it: never a
            // store sku.
            productId: 'prod_${e.key}_1a2b3c',
            currentPeriodEndsAt: e.value,
            willRenew: true,
          ),
      ],
    );
  }

  @override
  Future<String> customerRef() async {
    await gate();
    return meet.billingRefs.putIfAbsent(_uid, _uuid);
  }

  MeetSubscription _current() {
    final sub = meet.subscriptions[_uid];
    if (sub == null) return MeetSubscription.none;
    final ends = sub.currentPeriodEndsAt;
    if (sub.isVip && ends != null && !ends.isAfter(_now)) {
      return MeetSubscription(
        isVip: false,
        status: 'expired',
        store: sub.store,
        productId: sub.productId,
        environment: sub.environment,
        currentPeriodEndsAt: ends,
        willRenew: false,
      );
    }
    return sub;
  }

  static final math.Random _random = math.Random();

  /// A random v4-shaped uuid: like the server's, derived from nothing.
  static String _uuid() {
    String hex(int n) => <String>[
      for (var i = 0; i < n; i++) _random.nextInt(16).toRadixString(16),
    ].join();
    return '${hex(8)}-${hex(4)}-4${hex(3)}-a${hex(3)}-${hex(12)}';
  }
}
