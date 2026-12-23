import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// `provider_feed` hands out an errand without its address. The mock gave the
/// whole request away, and so nobody saw that the real card says nowhere
/// where the errand is.
void main() {
  test(
    'a feed card tells the area and neither names nor whose it is',
    () async {
      final db = MockDatabase();
      final behavior = MockBehavior(latency: Duration.zero);
      final posted = db.requests['req-feed-1']!;
      final cards = await MockProviderRepository(
        db,
        behavior,
      ).watchNearbyRequests().first;
      final card = cards.singleWhere((r) => r.id == posted.id);

      expect(card.pickup.label, isEmpty);
      expect(card.pickup.landmarkNote, isNull);
      expect(card.customerId, isEmpty);
      expect(card.destination, const PlaceRef(label: ''));
      final at = card.pickup.point!;
      final exact = posted.pickup.point!;
      expect(at, isNot(exact));
      expect(at.latitude, closeTo(exact.latitude, 0.005));
      expect((at.latitude * 100).roundToDouble() / 100, at.latitude);
      expect((at.longitude * 100).roundToDouble() / 100, at.longitude);
      expect(card.description, posted.description);
    },
  );
}
