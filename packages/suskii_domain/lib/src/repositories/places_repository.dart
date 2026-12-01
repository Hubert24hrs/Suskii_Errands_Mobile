import '../entities/place.dart';
import '../geo_point.dart';

/// The customer's home address and turning a position into an address
/// (2026-12-01): asked for right after sign-in and from the profile, and
/// used to prefill the request form.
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
}
