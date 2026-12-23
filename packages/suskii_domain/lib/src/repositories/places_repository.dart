import '../entities/place.dart';
import '../geo_point.dart';

/// The customer's home address (2026-12-01), asked for right after sign-in
/// and from the profile, and used to prefill the request form; and turning a
/// position into an address and an address into a position.
abstract interface class PlacesRepository {
  /// Null when none is set.
  Future<HomePlace?> getHomePlace();

  /// Sets or moves the home address (`set_home_place`). One key per save
  /// intent; a retry replays it.
  Future<HomePlace> setHomePlace(
    String label,
    GeoPoint point, {
    required String idempotencyKey,
  });

  /// A readable address for [point] (the `geocode` Edge Function, Google
  /// Geocoding API), or null when there is none. Throws
  /// `ERR_FEATURE_UNAVAILABLE` when geocoding is not set up; the caller asks
  /// the customer to type the address instead.
  Future<String?> reverseGeocode(GeoPoint point, {String? language});

  /// Where the typed address [text] is in [countryCode] (the same function,
  /// the other way round), or null when nothing matches. Only for an address
  /// somebody asked to find, never while they type: half of one can match
  /// another place. Throws `ERR_FEATURE_UNAVAILABLE` like [reverseGeocode],
  /// and `ERR_RATE_LIMITED` when the caller's hourly allowance is spent.
  Future<FoundAddress?> searchAddress(
    String text, {
    required String countryCode,
    String? language,
  });
}
