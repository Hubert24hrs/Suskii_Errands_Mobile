import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

/// The RevenueCat entitlement the VIP products are attached to.
const String meetVipEntitlement = 'vip';

/// Every Meet entitlement: a purchase or restore holding any of them is
/// "entitled" for the UI's hint. The server still decides the perks.
const Set<String> meetEntitlements = <String>{'premium', 'gold', 'vip'};

/// The public RevenueCat key for the platform this build runs on, or empty
/// (no subscriptions on this platform).
String revenueCatKeyFor(AppConfig config, TargetPlatform platform) =>
    switch (platform) {
      TargetPlatform.android => config.revenueCatAndroidKey,
      TargetPlatform.iOS => config.revenueCatIosKey,
      _ => '',
    };

/// [SubscriptionStore] over `purchases_flutter` (docs/research/
/// revenuecat-api.md). Prices come only from the store's `priceString`.
/// Whatever the SDK says about the entitlement is a hint for the UI: the
/// server decides the perks.
class RevenueCatSubscriptionStore implements SubscriptionStore {
  RevenueCatSubscriptionStore(this._apiKey);

  final String _apiKey;

  /// Purchases is configured once per process, whatever builds this; the
  /// future is shared so a call racing startup's waits for it.
  static Future<void>? _configuring;
  static bool _configured = false;

  /// The last offering's packages by identifier, for [purchase].
  final Map<String, Package> _packages = <String, Package>{};

  @override
  bool get isAvailable => _apiKey.isNotEmpty;

  @override
  Future<void> configure() async {
    if (_configured || !isAvailable) return;
    try {
      // No app user id: the customer stays anonymous until [logIn] names it
      // by the server's billing reference.
      await (_configuring ??= Purchases.configure(
        PurchasesConfiguration(_apiKey),
      ));
      _configured = true;
    } on Object {
      _configuring = null;
      rethrow;
    }
  }

  @override
  Future<void> logIn(String customerRef) async {
    await configure();
    await Purchases.logIn(customerRef);
  }

  @override
  Future<void> logOut() async {
    if (!_configured) return;
    _packages.clear();
    try {
      await Purchases.logOut();
    } on PlatformException catch (e) {
      // Already anonymous: nothing to log out of.
      if (PurchasesErrorHelper.getErrorCode(e) !=
          PurchasesErrorCode.logOutWithAnonymousUserError) {
        rethrow;
      }
    }
  }

  @override
  Future<List<StorePackage>> getOffering() async {
    await configure();
    final offerings = await Purchases.getOfferings();
    final packages = offerings.current?.availablePackages ?? const <Package>[];
    // The tier offerings' entries ('gold/$rc_monthly') stay: a paywall may
    // still be about to buy one.
    _packages
      ..removeWhere((id, _) => !id.contains('/'))
      ..addEntries(packages.map((p) => MapEntry(p.identifier, p)));
    return <StorePackage>[for (final p in packages) _toStore(p, p.identifier)];
  }

  @override
  Future<List<StorePackage>> getOfferingById(String offeringId) async {
    await configure();
    final offerings = await Purchases.getOfferings();
    final packages =
        offerings.getOffering(offeringId)?.availablePackages ??
        const <Package>[];
    // The same package identifier ($rc_monthly) recurs in every offering,
    // so the id this store hands out names the offering too.
    final out = <StorePackage>[];
    for (final p in packages) {
      final id = '$offeringId/${p.identifier}';
      _packages[id] = p;
      out.add(_toStore(p, id));
    }
    return out;
  }

  static StorePackage _toStore(Package p, String id) {
    final product = p.storeProduct;
    final intro = product.introductoryPrice;
    return StorePackage(
      id: id,
      productId: product.identifier,
      title: product.title,
      priceString: product.priceString,
      period: product.subscriptionPeriod,
      introPriceString: intro?.priceString,
      introPeriod: intro?.period,
      introCycles: intro?.cycles,
    );
  }

  static bool _entitled(CustomerInfo info) => info.entitlements.active.values
      .any((e) => e.isActive && meetEntitlements.contains(e.identifier));

  /// The store this build sells through, which is the only one whose
  /// products it can replace or link to.
  static Store? get _deviceStore => switch (defaultTargetPlatform) {
    TargetPlatform.android => Store.playStore,
    TargetPlatform.iOS => Store.appStore,
    _ => null,
  };

  /// [entitlement] as this device's store holds it, or null: one bought on
  /// the other platform or in the Test Store is not this store's to touch.
  static EntitlementInfo? _heldHere(CustomerInfo info, String entitlement) {
    final held = info.entitlements.active[entitlement];
    return held != null && held.isActive && held.store == _deviceStore
        ? held
        : null;
  }

  /// Gold on Play replaces a Premium held there (ADR-0045): Play has no
  /// subscription groups, so a plain purchase bills both, and Gold already
  /// includes Premium. Time proration is accepted for every pair, a Gold
  /// that costs less per day included. VIP stacks and a boost is one-off,
  /// so neither replaces anything; Apple upgrades within its group itself.
  static Future<StoreProductChangeInfo?> _productChange(
    String packageId,
  ) async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        !packageId.startsWith('gold/')) {
      return null;
    }
    final premium = _heldHere(await Purchases.getCustomerInfo(), 'premium');
    if (premium == null) return null;
    // On Play this is the subscription id; the SDK drops any base plan.
    return StoreProductChangeInfo(
      premium.productIdentifier,
      replacementMode: StoreReplacementMode.withTimeProration,
    );
  }

  @override
  Future<StorePurchaseOutcome> purchase(String packageId) async {
    try {
      if (!_packages.containsKey(packageId)) {
        final slash = packageId.indexOf('/');
        await (slash < 0
            ? getOffering()
            : getOfferingById(packageId.substring(0, slash)));
      }
      final package = _packages[packageId];
      if (package == null) {
        return const StorePurchaseFailed(StoreErrorCodes.unavailable);
      }
      final result = await Purchases.purchase(
        PurchaseParams.package(
          package,
          productChangeInfo: await _productChange(packageId),
        ),
      );
      final tx = result.storeTransaction.transactionIdentifier;
      return StorePurchased(
        entitled: _entitled(result.customerInfo),
        transactionId: tx.isEmpty ? null : tx,
      );
    } on PlatformException catch (e) {
      return _outcome(PurchasesErrorHelper.getErrorCode(e));
    }
  }

  @override
  Future<StorePurchaseOutcome> restore() async {
    try {
      await configure();
      final info = await Purchases.restorePurchases();
      return StorePurchased(entitled: _entitled(info));
    } on PlatformException catch (e) {
      return _outcome(PurchasesErrorHelper.getErrorCode(e));
    }
  }

  @override
  Future<String?> heldProductId(String entitlement) async {
    try {
      await configure();
      final info = await Purchases.getCustomerInfo();
      return _heldHere(info, entitlement)?.productIdentifier;
    } on PlatformException {
      // Only a deep link hangs on it: the store's own list still works.
      return null;
    }
  }

  static StorePurchaseOutcome _outcome(PurchasesErrorCode code) =>
      switch (code) {
        PurchasesErrorCode.purchaseCancelledError =>
          const StorePurchaseCancelled(),
        PurchasesErrorCode.paymentPendingError => const StorePurchasePending(),
        PurchasesErrorCode.networkError => const StorePurchaseFailed(
          StoreErrorCodes.network,
        ),
        PurchasesErrorCode.purchaseNotAllowedError ||
        PurchasesErrorCode.insufficientPermissionsError =>
          const StorePurchaseFailed(StoreErrorCodes.notAllowed),
        PurchasesErrorCode.productAlreadyPurchasedError ||
        PurchasesErrorCode.receiptAlreadyInUseError ||
        PurchasesErrorCode.receiptInUseByOtherSubscriberError =>
          const StorePurchaseFailed(StoreErrorCodes.alreadyOwned),
        PurchasesErrorCode.productNotAvailableForPurchaseError ||
        PurchasesErrorCode.storeProblemError ||
        PurchasesErrorCode.configurationError => const StorePurchaseFailed(
          StoreErrorCodes.unavailable,
        ),
        _ => const StorePurchaseFailed(StoreErrorCodes.failed),
      };
}

/// A build with no key for this platform: nothing may call the store, and
/// the paywall says subscriptions are not available yet.
class UnavailableSubscriptionStore implements SubscriptionStore {
  const UnavailableSubscriptionStore();

  @override
  bool get isAvailable => false;

  Never _refuse() =>
      throw StateError('No store key for this platform: subscriptions off');

  @override
  Future<void> configure() async {}

  @override
  Future<void> logIn(String customerRef) async => _refuse();

  @override
  Future<void> logOut() async {}

  @override
  Future<List<StorePackage>> getOffering() async => _refuse();

  @override
  Future<List<StorePackage>> getOfferingById(String offeringId) async =>
      _refuse();

  @override
  Future<StorePurchaseOutcome> purchase(String packageId) async => _refuse();

  @override
  Future<StorePurchaseOutcome> restore() async => _refuse();

  @override
  Future<String?> heldProductId(String entitlement) async => _refuse();
}
