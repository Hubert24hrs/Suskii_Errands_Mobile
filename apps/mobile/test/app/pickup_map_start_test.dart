import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/maps.dart';

/// Where the pickup map opens with nothing better known, and when the map
/// coming to rest sets the pin (B2: an untouched default centre was posted
/// as the pickup, so an errand in Anambra went to Lagos).
void main() {
  final ng = defaultMapStart('NG');

  test('the default centre is the middle of the country, zoomed out', () {
    expect(ng.zoom, lessThanOrEqualTo(7));
    // Not Lagos Island: well over 300 km away.
    const lagos = GeoPoint(latitude: 6.4550, longitude: 3.3941);
    expect(metresBetween(ng.centre, lagos), greaterThan(300000));
    final rw = defaultMapStart('rw');
    expect(rw.centre.latitude, lessThan(0));
    // An unknown country falls back to the Nigerian start.
    expect(defaultMapStart(null).centre, ng.centre);
  });

  test('settling on the untouched default centre is not a pin', () {
    expect(
      pinCountsAsChosen(
        chosen: false,
        startCentre: ng.centre,
        target: ng.centre,
      ),
      isFalse,
    );
    // The camera settling a few metres off is still where it opened.
    expect(
      pinCountsAsChosen(
        chosen: false,
        startCentre: ng.centre,
        target: GeoPoint(
          latitude: ng.centre.latitude + 0.0001,
          longitude: ng.centre.longitude,
        ),
      ),
      isFalse,
    );
  });

  test('moving the map sets the pin', () {
    const awka = GeoPoint(latitude: 6.2104, longitude: 7.0741);
    expect(
      pinCountsAsChosen(chosen: false, startCentre: ng.centre, target: awka),
      isTrue,
    );
  });

  test('a touched map, a home or a position sets the pin wherever it is', () {
    expect(
      pinCountsAsChosen(
        chosen: true,
        startCentre: ng.centre,
        target: ng.centre,
      ),
      isTrue,
    );
  });
}
