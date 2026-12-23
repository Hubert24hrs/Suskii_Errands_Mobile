import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

void main() {
  group('ExploreCard.fromJson', () {
    test('reads the explore shape', () {
      final c = ExploreCard.fromJson(<String, dynamic>{
        'profile_id': 'p1',
        'first_name': 'Zainab',
        'age': 27,
        'verified': true,
        'vip': true,
        'online': true,
        'km': 3,
        'mood': 'chill',
        'area_label': 'Lekki',
        'intent': 'friendship',
        'tags': <String>['trending'],
        'photos': <Map<String, dynamic>>[
          <String, dynamic>{
            'photo_id': 'ph1',
            'thumb_path': 't1',
            'path': 'p1',
          },
        ],
      });
      expect(c.firstName, 'Zainab');
      expect(c.vip, isTrue);
      expect(c.online, isTrue);
      expect(c.km, 3);
      expect(c.intent, MeetIntent.friendship);
      expect(c.hasTag('trending'), isTrue);
      expect(c.thumbPath, 't1');
    });

    test('the lite shape leaves the rest empty, and liked_at is the time', () {
      final c = ExploreCard.fromJson(<String, dynamic>{
        'profile_id': 'p2',
        'first_name': 'Femi',
        'liked_at': '2026-12-01T10:00:00Z',
        'super_interest': true,
      });
      expect(c.photos, isEmpty);
      expect(c.tags, isEmpty);
      expect(c.intent, isNull);
      expect(c.at, DateTime.utc(2026, 12, 1, 10));
      expect(c.superInterest, isTrue);
    });
  });

  group('MeetPerks', () {
    test('each perk names the lowest tier that carries it', () {
      expect(MeetPerks.tierFor(MeetPerks.profileVisitors), MeetTier.premium);
      expect(MeetPerks.tierFor(MeetPerks.seeLikes), MeetTier.gold);
      expect(MeetPerks.tierFor(MeetPerks.readReceipts), MeetTier.vip);
      expect(MeetPerks.tierFor('no_such_perk'), isNull);
      expect(MeetPerks.tierFor(null), isNull);
    });
  });

  group('MeetEntitlements', () {
    test('holds, perks and the top tier', () {
      const e = MeetEntitlements(
        entitlements: <String>['premium', 'gold'],
        perks: <String>[MeetPerks.seeLikes],
      );
      expect(e.holds(MeetTier.gold), isTrue);
      expect(e.holds(MeetTier.vip), isFalse);
      expect(e.hasPerk(MeetPerks.seeLikes), isTrue);
      expect(e.topTier, MeetTier.gold);
      expect(MeetEntitlements.none.topTier, isNull);
    });

    test('renewing: the plan a store goes on charging for', () {
      MeetEntitlements plan({required bool active, bool? willRenew}) =>
          MeetEntitlements.fromJson(<String, dynamic>{
            'subscriptions': <Map<String, dynamic>>[
              <String, dynamic>{
                'entitlement': 'gold',
                'active': active,
                'will_renew': willRenew,
              },
            ],
          });
      expect(plan(active: true, willRenew: true).renewing, isNotNull);
      // The card was refused and the store keeps trying it.
      expect(plan(active: false, willRenew: true).renewing, isNotNull);
      expect(plan(active: true).renewing, isNotNull);
      // Cancelled, and running to the end of what was paid for.
      expect(plan(active: true, willRenew: false).renewing, isNull);
      expect(plan(active: false).renewing, isNull);
      expect(MeetEntitlements.none.renewing, isNull);
    });
  });

  group('MeetBasics', () {
    test('toJson writes every key, so a cleared field is sent as null', () {
      const b = MeetBasics(heightCm: 180, zodiac: 'leo');
      final json = b.toJson();
      expect(json['height_cm'], 180);
      expect(json['zodiac'], 'leo');
      expect(json.containsKey('ethnicity'), isTrue);
      expect(json['ethnicity'], isNull);
    });
  });

  group('MeetBoostStatus', () {
    final now = DateTime.utc(2026, 12, 6, 12);

    test('active only before it ends', () {
      final s = MeetBoostStatus(
        hasPerk: true,
        activeUntil: now.add(const Duration(minutes: 10)),
      );
      expect(s.activeAt(now), isTrue);
      expect(s.activeAt(now.add(const Duration(minutes: 11))), isFalse);
    });

    test('the free boost needs the perk and nothing running', () {
      expect(const MeetBoostStatus().freeAvailableAt(now), isFalse);
      expect(const MeetBoostStatus(hasPerk: true).freeAvailableAt(now), isTrue);
      expect(
        MeetBoostStatus(
          hasPerk: true,
          nextFreeAt: now.add(const Duration(days: 2)),
        ).freeAvailableAt(now),
        isFalse,
      );
    });
  });
}
