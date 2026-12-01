import '../geo_point.dart';

/// The customer's home address (`my_home_place`): a saved place marked as
/// home, and the default pickup for a new request.
final class HomePlace {
  const HomePlace({required this.id, required this.label, required this.point});

  final String id;
  final String label;
  final GeoPoint point;
}
