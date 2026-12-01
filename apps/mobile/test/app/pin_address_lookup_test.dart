import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/maps.dart';

/// The address under the map pin: one lookup when the map comes to rest,
/// none for a nudge, and a late answer for a spot left behind is dropped.
void main() {
  const lekki = GeoPoint(latitude: 6.4459, longitude: 3.4750);
  // About 11 m north: a nudge, the same address.
  const nudged = GeoPoint(latitude: 6.4460, longitude: 3.4750);
  // About 1.1 km north: somewhere else.
  const moved = GeoPoint(latitude: 6.4559, longitude: 3.4750);

  late List<GeoPoint> asked;
  late List<String> filled;
  PinAddressLookup lookup({Duration delay = Duration.zero}) {
    asked = <GeoPoint>[];
    filled = <String>[];
    return PinAddressLookup(
      lookUp: (GeoPoint p) async {
        asked.add(p);
        await Future<void>.delayed(delay);
        return 'at ${p.latitude}';
      },
      onAddress: filled.add,
    );
  }

  testWidgets('looks up once the map has rested, not while it moves', (
    tester,
  ) async {
    final l = lookup()..settled(lekki);
    await tester.pump(const Duration(milliseconds: 600));
    l.settled(moved);
    await tester.pump(const Duration(milliseconds: 600));
    expect(asked, isEmpty, reason: 'still moving');
    await tester.pump(const Duration(milliseconds: 700));
    expect(asked, <GeoPoint>[moved]);
    expect(filled, <String>['at ${moved.latitude}']);
    l.dispose();
  });

  testWidgets('a nudge keeps the address it has', (tester) async {
    final l = lookup()..mark(lekki);
    l.settled(nudged);
    await tester.pump(const Duration(seconds: 2));
    expect(asked, isEmpty);
    l.settled(moved);
    await tester.pump(const Duration(seconds: 2));
    expect(asked, <GeoPoint>[moved]);
    l.dispose();
  });

  testWidgets('Use my location looks up at once, and wins over a late answer', (
    tester,
  ) async {
    final l = lookup(delay: const Duration(milliseconds: 500))..settled(moved);
    await tester.pump(const Duration(milliseconds: 1300));
    // The pin's lookup is in flight; the button asks for another spot.
    final now = l.now(lekki);
    await tester.pump(const Duration(seconds: 1));
    await now;
    expect(asked, <GeoPoint>[moved, lekki]);
    expect(filled, <String>['at ${lekki.latitude}']);
    l.dispose();
  });

  testWidgets('no address is not an error, and fills nothing', (tester) async {
    final filled = <String>[];
    final l = PinAddressLookup(
      lookUp: (_) => Future<String?>.error(StateError('no geocoder')),
      onAddress: filled.add,
    );
    await l.now(lekki);
    expect(filled, isEmpty);
    l.dispose();
  });

  test('metres between two points', () {
    expect(metresBetween(lekki, nudged), closeTo(11, 1));
    expect(metresBetween(lekki, moved), closeTo(1112, 5));
  });
}
