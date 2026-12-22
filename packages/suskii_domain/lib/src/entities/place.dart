import '../geo_point.dart';

/// The customer's home address (`my_home_place`): a saved place marked as
/// home, and the default pickup for a new request.
final class HomePlace {
  const HomePlace({required this.id, required this.label, required this.point});

  final String id;
  final String label;
  final GeoPoint point;
}

/// Where a typed address is (`PlacesRepository.searchAddress`), and what the
/// map calls it.
final class FoundAddress {
  const FoundAddress({required this.label, required this.point});

  final String label;
  final GeoPoint point;
}

/// The shortest and longest address the search takes (the `geocode` Edge
/// Function's own limits).
const int minAddressSearchLength = 3;
const int maxAddressSearchLength = 200;

/// [typed] as the search takes it: one line, single spaces. The server
/// refuses control characters, and an address pasted from a message can
/// carry line breaks.
String addressSearchText(String typed) =>
    typed.replaceAll(RegExp(r'[\s\p{Cc}]+', unicode: true), ' ').trim();
