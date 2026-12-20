import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:suskii_domain/suskii_domain.dart';

/// A one-shot position, or the reason there is none. The reason is what the
/// server records against a manual arrival, so it is a short stable code.
class LocationReading {
  const LocationReading.fix(GeoPoint this.point) : missingReason = null;
  const LocationReading.missing(String this.missingReason) : point = null;

  final GeoPoint? point;
  final String? missingReason;
}

/// Where asking for location left things, for a screen that cannot go on
/// without it and says what to do next.
enum LocationAccess {
  granted,

  /// Refused this time; asking again shows the system prompt again.
  denied,

  /// Refused for good ("Don't allow" twice, or "Don't ask again"): only the
  /// app's page in the phone's settings can allow it now.
  blocked,

  /// Allowed, but location is switched off on the phone.
  serviceOff,
}

/// The device's position: one reading for a check the server makes (the
/// arrival geofence), or a stream while a provider is on a job (the
/// customer's live map, ADR-0009). Neither throws nor blocks for long; the
/// caller falls back to a manual path, or to no map.
abstract interface class DeviceLocation {
  /// True when asking would show the system prompt: never asked, or refused
  /// once. The app explains why before it asks.
  Future<bool> canAsk();

  /// Shows the system permission prompt (While using the app / Only this
  /// time / Don't allow) whenever it can still be shown, then, on Android,
  /// the Play services prompt to switch location on if it is off. Never
  /// throws.
  Future<LocationAccess> ensureAccess();

  /// One fresh fix. [allowLastKnown] lets a slow fix fall back to the
  /// phone's last known position, which may be minutes or hours old: only
  /// for a point the person then checks (an address to start from), never
  /// for one the server treats as live (the arrival geofence, tracking).
  Future<LocationReading> current({bool allowLastKnown = false});

  /// The phone's last known position, only when location permission is
  /// already granted: never shows the system prompt, never waits for a fix.
  /// Null otherwise. For where a map starts, which the person then checks.
  Future<GeoPoint?> lastKnownIfGranted();

  /// A position to send with an SOS alert, only when location permission is
  /// already granted. Never shows a prompt of any kind: not the permission
  /// prompt, and not Play services' prompt to switch location on. A fresh
  /// fix if one comes within [wait], else a last known position no older
  /// than [maxAge]. Null otherwise, and never throws.
  Future<GeoPoint?> positionForAlert({
    Duration wait = const Duration(seconds: 4),
    Duration maxAge = const Duration(minutes: 5),
  });

  /// Opens this app's page in the phone's settings, where a refused
  /// location permission can be allowed again. False when it cannot.
  Future<bool> openSettings();

  /// Opens the phone's location switch, for a reading that failed because
  /// location is off on the phone ('location_off'). False when it cannot.
  Future<bool> openLocationSettings();

  /// Positions while the app is in the foreground, one per [distanceFilter]
  /// metres moved. Empty (not an error) when location is off or refused:
  /// the job goes on without a live map rather than failing.
  Stream<LiveFix> watch({int distanceFilter = 20});
}

class GeolocatorDeviceLocation implements DeviceLocation {
  const GeolocatorDeviceLocation();

  @override
  Future<bool> canAsk() async {
    try {
      return await Geolocator.checkPermission() == LocationPermission.denied;
    } on Object {
      return false;
    }
  }

  @override
  Future<LocationAccess> ensureAccess() async {
    try {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.deniedForever) {
        return LocationAccess.blocked;
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.unableToDetermine) {
        return LocationAccess.denied;
      }
      if (await Geolocator.isLocationServiceEnabled()) {
        return LocationAccess.granted;
      }
      // Asking for a fix with location off makes the fused provider check
      // the location settings, and Play services then shows its own "turn on
      // location" prompt. The fix itself is not wanted here.
      try {
        await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 20),
          ),
        );
      } on Object {
        // Refused or timed out; the check below decides.
      }
      return await Geolocator.isLocationServiceEnabled()
          ? LocationAccess.granted
          : LocationAccess.serviceOff;
    } on Object {
      return LocationAccess.denied;
    }
  }

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return const LocationReading.missing('location_off');
      }
      // Asked at the moment of use, never at launch (just-in-time
      // permissions); the rationale is the platform usage string.
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return const LocationReading.missing('location_denied');
      }
      Position position;
      try {
        position = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 20),
          ),
        );
      } on Object {
        // Indoors a fresh fix can take longer than anybody waits for a
        // button. The last known position is close enough to start an
        // address from, but it is not where the phone is now, so a caller
        // that reports a live position never gets it.
        if (!allowLastKnown) rethrow;
        final last = await Geolocator.getLastKnownPosition();
        if (last == null) rethrow;
        position = last;
      }
      // A mocked fix must not satisfy the geofence (threat model: GPS
      // spoofing to fake arrival); it becomes a manual arrival on the record.
      if (position.isMocked) {
        return const LocationReading.missing('location_mocked');
      }
      return LocationReading.fix(
        GeoPoint(latitude: position.latitude, longitude: position.longitude),
      );
    } on Object {
      return const LocationReading.missing('location_unavailable');
    }
  }

  @override
  Future<GeoPoint?> lastKnownIfGranted() async {
    try {
      final permission = await Geolocator.checkPermission();
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        return null;
      }
      final last = await Geolocator.getLastKnownPosition();
      if (last == null || last.isMocked) return null;
      return GeoPoint(latitude: last.latitude, longitude: last.longitude);
    } on Object {
      return null;
    }
  }

  @override
  Future<GeoPoint?> positionForAlert({
    Duration wait = const Duration(seconds: 4),
    Duration maxAge = const Duration(minutes: 5),
  }) async {
    try {
      final permission = await Geolocator.checkPermission();
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        return null;
      }
      Position? position;
      // With location switched off, asking for a fix would bring up Play
      // services' prompt to switch it on (see ensureAccess). With it on, a
      // fix through Play services still checks the phone's settings first,
      // and when Google Location Accuracy is off that check shows a dialog
      // over the sheet; Android's own location manager runs no such check.
      if (await Geolocator.isLocationServiceEnabled()) {
        try {
          position = await Geolocator.getCurrentPosition(
            locationSettings: defaultTargetPlatform == TargetPlatform.android
                ? AndroidSettings(
                    accuracy: LocationAccuracy.high,
                    timeLimit: wait,
                    forceLocationManager: true,
                  )
                : LocationSettings(
                    accuracy: LocationAccuracy.high,
                    timeLimit: wait,
                  ),
          ).timeout(wait);
        } on Object {
          position = null;
        }
      }
      if (position == null) {
        // The cache can be hours old, on iOS whatever this app last asked
        // for. The desk would take an old point for where the person is now,
        // which is worse than no point.
        final last = await Geolocator.getLastKnownPosition();
        if (last != null && clock.now().difference(last.timestamp) <= maxAge) {
          position = last;
        }
      }
      // A mocked fix would send the desk to a place nobody is.
      if (position == null || position.isMocked) return null;
      return GeoPoint(
        latitude: position.latitude,
        longitude: position.longitude,
      );
    } on Object {
      return null;
    }
  }

  @override
  Future<bool> openSettings() async {
    try {
      return await Geolocator.openAppSettings();
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> openLocationSettings() async {
    try {
      return await Geolocator.openLocationSettings();
    } on Object {
      return false;
    }
  }

  @override
  Stream<LiveFix> watch({int distanceFilter = 20}) async* {
    // Never asks: the permission was asked for at "Start journey".
    final permission = await Geolocator.checkPermission();
    if (permission != LocationPermission.whileInUse &&
        permission != LocationPermission.always) {
      return;
    }
    final positions = Geolocator.getPositionStream(
      locationSettings: LocationSettings(distanceFilter: distanceFilter),
    ).handleError((Object _) {}, test: (_) => true);
    await for (final position in positions) {
      yield LiveFix(
        point: GeoPoint(
          latitude: position.latitude,
          longitude: position.longitude,
        ),
        headingDegrees: position.heading >= 0 ? position.heading : null,
        speedMetresPerSecond: position.speed >= 0 ? position.speed : null,
        accuracyMetres: position.accuracy,
        isMock: position.isMocked,
      );
    }
  }
}

final deviceLocationProvider = Provider<DeviceLocation>(
  (ref) => const GeolocatorDeviceLocation(),
);
