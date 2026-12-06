import 'package:clock/clock.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

Matcher _code(String code) =>
    isA<AppError>().having((AppError e) => e.code, 'code', code);

void main() {
  late MockDatabase db;
  late MockBehavior behavior;
  late MockMeetSubscriptionRepository repo;
  late MockSubscriptionStore store;

  setUp(() {
    db = MockDatabase();
    behavior = MockBehavior(latency: Duration.zero);
    repo = MockMeetSubscriptionRepository(db, behavior);
    store = MockSubscriptionStore(db);
  });

  test('the billing reference is one per person, and not their id', () async {
    final ref = await repo.customerRef();
    expect(await repo.customerRef(), ref);
    expect(ref, isNot(contains(behavior.currentUserId)));
    expect(
      ref,
      matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-a[0-9a-f]{3}-')),
    );
    behavior.currentUserId = 'user-kofi';
    expect(await repo.customerRef(), isNot(ref));
  });

  test('never subscribed: not VIP', () async {
    expect(await repo.getMySubscription(), MeetSubscription.none);
  });

  test('the server learns of a purchase on sync, not before', () async {
    await store.logIn(await repo.customerRef());
    final outcome = await store.purchase(r'$rc_monthly');
    expect(outcome, isA<StorePurchased>());
    expect((outcome as StorePurchased).entitled, isTrue);

    expect((await repo.getMySubscription()).isVip, isFalse);
    final synced = await repo.syncFromStore();
    expect(synced.isVip, isTrue);
    expect(synced.status, 'active');
    expect(synced.productId, MockSubscriptionStore.productId);
    expect((await repo.getMySubscription()).isVip, isTrue);
  });

  test('a second sync within ten seconds is rate limited', () async {
    await repo.syncFromStore();
    await expectLater(
      repo.syncFromStore(),
      throwsA(_code(ErrorCodes.rateLimited)),
    );
  });

  test('VIP lapses when the period ends', () async {
    await store.logIn(await repo.customerRef());
    await store.purchase(r'$rc_weekly');
    await repo.syncFromStore();
    final later = clock.now().add(const Duration(days: 8));
    await withClock(Clock.fixed(later), () async {
      final s = await repo.getMySubscription();
      expect(s.isVip, isFalse);
      expect(s.status, 'expired');
    });
  });

  group('the fake store', () {
    test('refuses to buy for an anonymous customer', () async {
      expect(await store.purchase(r'$rc_monthly'), isA<StorePurchaseFailed>());
      expect(db.meet.storeEntitlements, isEmpty);
    });

    test('answers a forced outcome once', () async {
      await store.logIn('ref');
      store.nextOutcome = const StorePurchaseCancelled();
      expect(
        await store.purchase(r'$rc_monthly'),
        isA<StorePurchaseCancelled>(),
      );
      expect(await store.purchase(r'$rc_monthly'), isA<StorePurchased>());
    });

    test('restore reports whether the vip entitlement is live', () async {
      await store.logIn('ref');
      expect((await store.restore() as StorePurchased).entitled, isFalse);
      await store.purchase(r'$rc_weekly');
      expect((await store.restore() as StorePurchased).entitled, isTrue);
    });

    test('with no key every call throws', () async {
      final off = MockSubscriptionStore(db, available: false);
      expect(off.isAvailable, isFalse);
      await expectLater(off.getOffering(), throwsStateError);
      await expectLater(off.logIn('ref'), throwsStateError);
    });
  });
}
