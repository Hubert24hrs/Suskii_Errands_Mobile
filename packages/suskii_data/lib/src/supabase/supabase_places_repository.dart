import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';

/// PlacesRepository over `my_home_place` / `set_home_place` and the
/// `geocode` Edge Function.
class SupabasePlacesRepository implements PlacesRepository {
  SupabasePlacesRepository(this._gateway);

  final SupabaseGateway _gateway;

  @override
  Future<HomePlace?> getHomePlace() async {
    final rows = await _gateway.rpc('my_home_place');
    if (rows is! List || rows.isEmpty) return null;
    return _place(Map<String, dynamic>.from(rows.first as Map));
  }

  @override
  Future<HomePlace> setHomePlace(
    String label,
    GeoPoint point, {
    required String idempotencyKey,
  }) async {
    final id = await _gateway.rpc('set_home_place', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_label': label.trim(),
      'p_lat': point.latitude,
      'p_lng': point.longitude,
    });
    return HomePlace(id: id as String, label: label.trim(), point: point);
  }

  @override
  Future<String?> reverseGeocode(GeoPoint point, {String? language}) async {
    final answer = await _gateway.invokeFunction('geocode', <String, Object?>{
      'lat': point.latitude,
      'lng': point.longitude,
      'language': ?language,
    });
    final label = answer['label'];
    return label is String && label.trim().isNotEmpty ? label.trim() : null;
  }

  @override
  Future<FoundAddress?> searchAddress(
    String text, {
    required String countryCode,
    String? language,
  }) async {
    final answer = await _gateway.invokeFunction('geocode', <String, Object?>{
      'address': addressSearchText(text),
      'country_code': countryCode.toUpperCase(),
      'language': ?language,
    });
    final label = answer['label'];
    final lat = answer['lat'];
    final lng = answer['lng'];
    if (label is! String || label.trim().isEmpty) return null;
    if (lat is! num || lng is! num) return null;
    return FoundAddress(
      label: label.trim(),
      point: GeoPoint(latitude: lat.toDouble(), longitude: lng.toDouble()),
    );
  }

  static HomePlace _place(Map<String, dynamic> row) => HomePlace(
    id: row['place_id'] as String,
    label: row['label'] as String,
    point: GeoPoint(
      latitude: (row['lat'] as num).toDouble(),
      longitude: (row['lng'] as num).toDouble(),
    ),
  );
}
