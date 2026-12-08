import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/revenuecat_store.dart';

/// The SDK talks to the native side over this channel only, so faking it
/// shows exactly what a purchase would ask Play for.
const MethodChannel _channel = MethodChannel('purchases_flutter');

Map<String, Object?> _entitlement(String id, String product, String store) =>
    <String, Object?>{
      'identifier': id,
      'isActive': true,
      'willRenew': true,
      'latestPurchaseDate': '2026-12-01T00:00:00Z',
      'originalPurchaseDate': '2026-12-01T00:00:00Z',
      'productIdentifier': product,
      'isSandbox': true,
      'ownershipType': 'PURCHASED',
      'store': store,
      'periodType': 'NORMAL',
      'expirationDate': '2027-01-01T00:00:00Z',
      'productPlanIdentifier': store == 'PLAY_STORE' ? '$id-monthly' : null,
      'verification': 'NOT_REQUESTED',
    };

Map<String, Object?> _customerInfo(Map<String, Object?> active) =>
    <String, Object?>{
      'entitlements': <String, Object?>{
        'all': active,
        'active': active,
        'verification': 'NOT_REQUESTED',
      },
      'allPurchaseDates': <String, Object?>{},
      'activeSubscriptions': <String>[],
      'allPurchasedProductIdentifiers': <String>[],
      'nonSubscriptionTransactions': <Object?>[],
      'firstSeen': '2026-12-01T00:00:00Z',
      'originalAppUserId': 'cust_ref',
      'allExpirationDates': <String, Object?>{},
      'requestDate': '2026-12-08T00:00:00Z',
    };

Map<String, Object?> _offering(String id, String product) => <String, Object?>{
  'identifier': id,
  'serverDescription': id,
  'metadata': <String, Object>{},
  'availablePackages': <Object?>[
    <String, Object?>{
      'identifier': r'$rc_monthly',
      'packageType': 'MONTHLY',
      'product': <String, Object?>{
        'identifier': product,
        'description': id,
        'title': id,
        'price': 6.99,
        'priceString': r'$6.99',
        'currencyCode': 'USD',
        'productCategory': 'SUBSCRIPTION',
        'subscriptionPeriod': 'P1M',
      },
      'presentedOfferingContext': <String, Object?>{'offeringIdentifier': id},
    },
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, Object?> held;
  late List<MethodCall> calls;

  setUp(() {
    held = <String, Object?>{};
    calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'getOfferings':
              return <String, Object?>{
                'all': <String, Object?>{
                  'gold': _offering('gold', 'meet_gold:gold-monthly'),
                  'vip': _offering('vip', 'meet_vip:vip-weekly'),
                },
                'current': null,
              };
            case 'getCustomerInfo':
              return _customerInfo(held);
            case 'purchasePackage':
              return <String, Object?>{
                'customerInfo': _customerInfo(held),
                'transaction': <String, Object?>{
                  'transactionIdentifier': 't1',
                  'productIdentifier': 'meet_gold',
                  'purchaseDate': '2026-12-08T00:00:00Z',
                },
              };
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  Map<Object?, Object?> purchaseArgs() =>
      calls.singleWhere((c) => c.method == 'purchasePackage').arguments
          as Map<Object?, Object?>;

  group('RevenueCatSubscriptionStore.purchase', () {
    test('Gold on Play replaces a Premium held on Play', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      held = <String, Object?>{
        'premium': _entitlement('premium', 'meet_premium', 'PLAY_STORE'),
      };
      await RevenueCatSubscriptionStore('key').purchase(r'gold/$rc_monthly');
      expect(purchaseArgs()['googleOldProductIdentifier'], 'meet_premium');
      expect(purchaseArgs()['storeReplacementMode'], 'WITH_TIME_PRORATION');
    });

    test('VIP stacks: it replaces nothing, Premium or Gold held', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      held = <String, Object?>{
        'premium': _entitlement('premium', 'meet_premium', 'PLAY_STORE'),
        'gold': _entitlement('gold', 'meet_gold', 'PLAY_STORE'),
      };
      await RevenueCatSubscriptionStore('key').purchase(r'vip/$rc_monthly');
      expect(purchaseArgs()['googleOldProductIdentifier'], isNull);
      expect(purchaseArgs()['storeReplacementMode'], isNull);
    });

    test('a Premium from another store is not for Play to replace', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      held = <String, Object?>{
        'premium': _entitlement('premium', 'meet_premium', 'TEST_STORE'),
      };
      await RevenueCatSubscriptionStore('key').purchase(r'gold/$rc_monthly');
      expect(purchaseArgs()['googleOldProductIdentifier'], isNull);
    });

    test('Gold with no Premium held is a plain purchase', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await RevenueCatSubscriptionStore('key').purchase(r'gold/$rc_monthly');
      expect(purchaseArgs()['googleOldProductIdentifier'], isNull);
    });

    test('on iOS the App Store upgrades within its group itself', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      held = <String, Object?>{
        'premium': _entitlement('premium', 'meet_premium', 'APP_STORE'),
      };
      await RevenueCatSubscriptionStore('key').purchase(r'gold/$rc_monthly');
      expect(purchaseArgs()['googleOldProductIdentifier'], isNull);
      expect(calls.where((c) => c.method == 'getCustomerInfo'), isEmpty);
    });
  });

  group('RevenueCatSubscriptionStore.heldProductId', () {
    test('names the store product behind the entitlement', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      held = <String, Object?>{
        'gold': _entitlement('gold', 'meet_gold', 'PLAY_STORE'),
      };
      final store = RevenueCatSubscriptionStore('key');
      expect(await store.heldProductId('gold'), 'meet_gold');
      expect(await store.heldProductId('vip'), isNull);
    });

    test('one held in another store is no link for this one', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      held = <String, Object?>{
        'gold': _entitlement('gold', 'meet_gold', 'TEST_STORE'),
      };
      expect(
        await RevenueCatSubscriptionStore('key').heldProductId('gold'),
        isNull,
      );
    });
  });
}
