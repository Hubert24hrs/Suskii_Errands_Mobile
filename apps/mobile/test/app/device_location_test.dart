import 'dart:async' show Completer;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart' show AndroidSettings;
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';
import 'package:suskii_domain/suskii_domain.dart';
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

Position _fix(DateTime at, {bool mocked = false}) => Position(
  latitude: 6.45,
  longitude: 3.39,
  timestamp: at,
  accuracy: 10,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
  isMocked: mocked,
);

/// What an SOS alert finds: [permission], the location switch, a fresh fix
/// ([fresh], or none in time) and the cache ([last]). Counts every call that
/// can bring up a prompt.
class _AlertPlatform extends GeolocatorPlatform {
  _AlertPlatform({
    this.permission = LocationPermission.whileInUse,
    this.serviceOn = true,
    this.fresh,
    this.hangs = false,
    this.last,
  });

  final LocationPermission permission;
  final bool serviceOn;
  final Position? fresh;
  final bool hangs;
  final Position? last;
  int fixes = 0;
  int requests = 0;
  LocationSettings? asked;

  @override
  Future<bool> isLocationServiceEnabled() async => serviceOn;

  @override
  Future<LocationPermission> checkPermission() async => permission;

  @override
  Future<LocationPermission> requestPermission() async {
    requests++;
    return LocationPermission.whileInUse;
  }

  @override
  Future<Position> getCurrentPosition({LocationSettings? locationSettings}) {
    fixes++;
    asked = locationSettings;
    if (hangs) return Completer<Position>().future;
    final position = fresh;
    return position == null
        ? Future<Position>.error(TimeoutException())
        : Future<Position>.value(position);
  }

  @override
  Future<Position?> getLastKnownPosition({
    bool forceLocationManager = false,
  }) async => last;
}

/// Never asked: asking would show the system prompt.
class _NotAskedPlatform extends _CachedOnlyPlatform {
  int requests = 0;

  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.denied;

  @override
  Future<LocationPermission> requestPermission() async {
    requests++;
    return LocationPermission.whileInUse;
  }
}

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

  test('a map start uses the cached position when already allowed', () async {
    final point = await const GeolocatorDeviceLocation().lastKnownIfGranted();
    expect(point?.latitude, 6.45);
  });

  test('a map start never asks for permission', () async {
    final platform = _NotAskedPlatform();
    GeolocatorPlatform.instance = platform;
    final point = await const GeolocatorDeviceLocation().lastKnownIfGranted();
    expect(point, isNull);
    expect(platform.requests, 0);
  });

  group('a position for an SOS alert', () {
    final now = DateTime.utc(2026, 12, 20, 9);
    const location = GeolocatorDeviceLocation();

    Future<GeoPoint?> read(
      _AlertPlatform platform, {
      Duration wait = const Duration(seconds: 4),
    }) {
      GeolocatorPlatform.instance = platform;
      return withClock(
        Clock.fixed(now),
        () => location.positionForAlert(wait: wait),
      );
    }

    test('a fresh fix where the app may already read one', () async {
      final platform = _AlertPlatform(fresh: _fix(now));
      final point = await read(platform);
      expect(point?.latitude, 6.45);
      expect(point?.longitude, 3.39);
      expect(platform.requests, 0);
    });

    test('never asks: without permission there is no position', () async {
      for (final permission in <LocationPermission>[
        LocationPermission.denied,
        LocationPermission.deniedForever,
        LocationPermission.unableToDetermine,
      ]) {
        final platform = _AlertPlatform(
          permission: permission,
          fresh: _fix(now),
          last: _fix(now),
        );
        expect(await read(platform), isNull, reason: '$permission');
        expect(platform.requests, 0);
        expect(platform.fixes, 0);
      }
    });

    test(
      'no fresh fix in time: a cached one from the last few minutes',
      () async {
        final platform = _AlertPlatform(
          last: _fix(now.subtract(const Duration(minutes: 2))),
        );
        expect((await read(platform))?.latitude, 6.45);
      },
    );

    test('an older cached one is not sent as where the person is', () async {
      final platform = _AlertPlatform(
        last: _fix(now.subtract(const Duration(minutes: 20))),
      );
      expect(await read(platform), isNull);
    });

    test('a fix that does not come is not waited for', () async {
      final platform = _AlertPlatform(
        hangs: true,
        last: _fix(now.subtract(const Duration(minutes: 1))),
      );
      final point = await read(
        platform,
        wait: const Duration(milliseconds: 50),
      );
      expect(point?.latitude, 6.45);
      expect(platform.fixes, 1);
    });

    test('location switched off: no fix is asked for, which would bring up '
        "Play services' prompt, but the cache is still used", () async {
      final platform = _AlertPlatform(
        serviceOn: false,
        fresh: _fix(now),
        last: _fix(now.subtract(const Duration(minutes: 1))),
      );
      expect((await read(platform))?.latitude, 6.45);
      expect(platform.fixes, 0);
    });

    test('a mocked position is not sent', () async {
      expect(
        await read(_AlertPlatform(fresh: _fix(now, mocked: true))),
        isNull,
      );
      expect(await read(_AlertPlatform(last: _fix(now, mocked: true))), isNull);
    });

    test("on Android the fix skips Play services' settings check, which can "
        'show a dialog even with location on', () async {
      final platform = _AlertPlatform(fresh: _fix(now));
      await read(platform);
      final asked = platform.asked;
      expect(asked, isA<AndroidSettings>());
      expect((asked! as AndroidSettings).forceLocationManager, isTrue);
      expect(asked.timeLimit, const Duration(seconds: 4));
    });

    test('on iOS it asks with plain settings', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final platform = _AlertPlatform(fresh: _fix(now));
        expect((await read(platform))?.latitude, 6.45);
        expect(platform.asked, isNot(isA<AndroidSettings>()));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
