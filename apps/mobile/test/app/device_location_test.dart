import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';
import 'package:suskii_mobile/app/device_location.dart';

/// Permission granted, but no fresh fix in time: only a cached position.
class _CachedOnlyPlatform extends GeolocatorPlatform {
  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.whileInUse;

  @override
  Future<Position> getCurrentPosition({
    LocationSettings? locationSettings,
  }) async => throw TimeoutException();

  @override
  Future<Position?> getLastKnownPosition({
    bool forceLocationManager = false,
  }) async => Position(
    latitude: 6.45,
    longitude: 3.39,
    timestamp: DateTime.utc(2026),
    accuracy: 30,
    altitude: 0,
    altitudeAccuracy: 0,
    heading: 0,
    headingAccuracy: 0,
    speed: 0,
    speedAccuracy: 0,
  );
}

class TimeoutException implements Exception {}

void main() {
  late GeolocatorPlatform original;
  setUp(() {
    original = GeolocatorPlatform.instance;
    GeolocatorPlatform.instance = _CachedOnlyPlatform();
  });
  tearDown(() => GeolocatorPlatform.instance = original);

  test('a live reading never falls back to the cached position', () async {
    // The arrival geofence and tracking call this: a stale point would be
    // recorded as where the provider is now.
    final reading = await const GeolocatorDeviceLocation().current();
    expect(reading.point, isNull);
    expect(reading.missingReason, 'location_unavailable');
  });

  test('an address lookup may start from the cached position', () async {
    final reading = await const GeolocatorDeviceLocation().current(
      allowLastKnown: true,
    );
    expect(reading.point?.latitude, 6.45);
    expect(reading.missingReason, isNull);
  });
}
