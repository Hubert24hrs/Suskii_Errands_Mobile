import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

void main() {
  group('MeetSubscription.fromJson', () {
    test('reads every field of my_meet_subscription()', () {
      final s = MeetSubscription.fromJson(<String, dynamic>{
        'is_vip': true,
        'status': 'active',
        'store': 'play_store',
        'product_id': 'meet_vip:vip-monthly',
        'environment': 'sandbox',
        'current_period_ends_at': '2026-12-31T10:00:00+00:00',
        'will_renew': true,
      });
      expect(s.isVip, isTrue);
      expect(s.status, 'active');
      expect(s.store, 'play_store');
      expect(s.productId, 'meet_vip:vip-monthly');
      expect(s.environment, 'sandbox');
      expect(s.currentPeriodEndsAt, DateTime.utc(2026, 12, 31, 10));
      expect(s.willRenew, isTrue);
    });

    test('never subscribed: nulls everywhere but is_vip', () {
      final s = MeetSubscription.fromJson(<String, dynamic>{
        'is_vip': false,
        'status': null,
        'store': null,
        'product_id': null,
        'environment': null,
        'current_period_ends_at': null,
        'will_renew': null,
      });
      expect(s, MeetSubscription.none);
    });

    test('the sync answer carries only some fields', () {
      final s = MeetSubscription.fromJson(<String, dynamic>{
        'is_vip': true,
        'status': 'active',
        'current_period_ends_at': '2026-12-31T10:00:00Z',
      });
      expect(s.isVip, isTrue);
      expect(s.store, isNull);
      expect(s.willRenew, isNull);
    });

    test('a missing is_vip is not VIP', () {
      expect(MeetSubscription.fromJson(<String, dynamic>{}).isVip, isFalse);
    });
  });

  test('meet.vip is a feature meet_get_state can list', () {
    expect(MeetFeature.vip.wire, 'vip');
    const state = MeetState(v5: true, features: <String>['vip']);
    expect(state.has(MeetFeature.vip), isTrue);
    expect(
      const MeetState(
        v5: false,
        features: <String>['vip'],
      ).has(MeetFeature.vip),
      isFalse,
    );
  });
}
