/// Suskii Meet VIP (design §5.6, "Silver"): one auto-renewing subscription
/// sold through the app store and tracked by RevenueCat.
///
/// The server is the source of truth for the perks: [MeetSubscription] is
/// its view (`my_meet_subscription()`, or the `meet-subscription` function's
/// `sync`). What the store SDK says on the device only drives hints in the
/// UI, never a perk.
class MeetSubscription {
  const MeetSubscription({
    required this.isVip,
    this.status,
    this.store,
    this.productId,
    this.environment,
    this.currentPeriodEndsAt,
    this.willRenew,
  });

  /// Never subscribed.
  static const MeetSubscription none = MeetSubscription(isVip: false);

  /// The wire row of `my_meet_subscription()`; every field but `is_vip` may
  /// be null for somebody who never subscribed.
  factory MeetSubscription.fromJson(Map<String, dynamic> json) {
    final ends = json['current_period_ends_at'];
    return MeetSubscription(
      isVip: json['is_vip'] == true,
      status: json['status'] as String?,
      store: json['store'] as String?,
      productId: json['product_id'] as String?,
      environment: json['environment'] as String?,
      currentPeriodEndsAt: ends is String ? DateTime.tryParse(ends) : null,
      willRenew: json['will_renew'] as bool?,
    );
  }

  final bool isVip;
  final String? status;

  /// `play_store` or `app_store` (RevenueCat's names), or null.
  final String? store;
  final String? productId;

  /// `production` or `sandbox`.
  final String? environment;
  final DateTime? currentPeriodEndsAt;
  final bool? willRenew;

  @override
  bool operator ==(Object other) =>
      other is MeetSubscription &&
      other.isVip == isVip &&
      other.status == status &&
      other.store == store &&
      other.productId == productId &&
      other.environment == environment &&
      other.currentPeriodEndsAt == currentPeriodEndsAt &&
      other.willRenew == willRenew;

  @override
  int get hashCode => Object.hash(
    isVip,
    status,
    store,
    productId,
    environment,
    currentPeriodEndsAt,
    willRenew,
  );

  @override
  String toString() =>
      'MeetSubscription(isVip: $isVip, status: $status, store: $store, '
      'productId: $productId, ends: $currentPeriodEndsAt)';
}

/// One package of the store's current offering, as the paywall shows it.
/// The price is only ever the store's own formatted string.
class StorePackage {
  const StorePackage({
    required this.id,
    required this.productId,
    required this.title,
    required this.priceString,
    this.period,
    this.introPriceString,
    this.introPeriod,
    this.introCycles,
  });

  /// The package identifier within the offering (what [SubscriptionStore.purchase]
  /// takes).
  final String id;

  /// The store product id. On Play it may be `subscription:base_plan`.
  final String productId;
  final String title;

  /// Formatted by the store, currency included.
  final String priceString;

  /// ISO 8601 duration (`P1W`, `P1M`, `P1Y`), or null.
  final String? period;

  /// The store's introductory offer, formatted by the store, or null when
  /// the product has none (or the person no longer qualifies).
  final String? introPriceString;

  /// The intro price's billing period (ISO 8601) and how many of them.
  final String? introPeriod;
  final int? introCycles;

  @override
  bool operator ==(Object other) =>
      other is StorePackage &&
      other.id == id &&
      other.productId == productId &&
      other.title == title &&
      other.priceString == priceString &&
      other.period == period &&
      other.introPriceString == introPriceString &&
      other.introPeriod == introPeriod &&
      other.introCycles == introCycles;

  @override
  int get hashCode => Object.hash(
    id,
    productId,
    title,
    priceString,
    period,
    introPriceString,
    introPeriod,
    introCycles,
  );
}

/// What a purchase or a restore came to.
sealed class StorePurchaseOutcome {
  const StorePurchaseOutcome();
}

/// The store took the payment (or found the subscription, on restore).
/// [entitled] is the SDK's own reading of the `vip` entitlement: a hint for
/// the UI, never a perk.
final class StorePurchased extends StorePurchaseOutcome {
  const StorePurchased({required this.entitled, this.transactionId});
  final bool entitled;

  /// The store's transaction id for this purchase, when the store gave one.
  /// Only a lookup key for the server (`boost_sync`), never proof.
  final String? transactionId;
}

/// The person closed the store's sheet. Silent in the UI.
final class StorePurchaseCancelled extends StorePurchaseOutcome {
  const StorePurchaseCancelled();
}

/// The store accepted the order but the payment is not through yet (Play's
/// pending payment methods).
final class StorePurchasePending extends StorePurchaseOutcome {
  const StorePurchasePending();
}

/// The store refused. [code] is one of [StoreErrorCodes].
final class StorePurchaseFailed extends StorePurchaseOutcome {
  const StorePurchaseFailed(this.code);
  final String code;
}

/// Why a store call failed, independent of the SDK behind it.
abstract final class StoreErrorCodes {
  static const String network = 'store_network';
  static const String notAllowed = 'store_not_allowed';
  static const String alreadyOwned = 'store_already_owned';
  static const String unavailable = 'store_unavailable';
  static const String failed = 'store_failed';
}

/// The device's app store, behind RevenueCat in the app and a fake in the
/// mocks and tests, so screens never touch the SDK.
abstract interface class SubscriptionStore {
  /// False when this build carries no store key for the platform: nothing
  /// else on this interface may then be called.
  bool get isAvailable;

  /// Once, at startup. A no-op when already configured.
  Future<void> configure();

  /// Identifies the store customer by the server's billing reference
  /// (`meet_billing_customer_ref()`), never an email, phone or auth id.
  Future<void> logIn(String customerRef);

  /// On sign-out, so the next person on the handset starts anonymous.
  Future<void> logOut();

  /// The packages of the current offering; empty when none is set up.
  Future<List<StorePackage>> getOffering();

  /// The packages of the offering named [offeringId] (`premium`, `gold`,
  /// `vip`, `boosts`); empty when the store has no such offering. Their ids
  /// are unique across offerings, so [purchase] takes them as they are.
  Future<List<StorePackage>> getOfferingById(String offeringId);

  Future<StorePurchaseOutcome> purchase(String packageId);

  /// Restores earlier purchases on this store account. A success is
  /// [StorePurchased]; [StorePurchased.entitled] says whether any of them
  /// carries the `vip` entitlement.
  Future<StorePurchaseOutcome> restore();

  /// The store's own id for the active subscription that grants
  /// [entitlement] (`premium`, `gold`, `vip`) in the store this device buys
  /// from (on Play the subscription id, `meet_gold`), or null when none
  /// does. Only for opening the store's management page: the server's
  /// `product_id` is RevenueCat's internal id, which no store recognises.
  Future<String?> heldProductId(String entitlement);
}
