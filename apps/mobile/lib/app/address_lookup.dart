import 'package:suskii_domain/suskii_domain.dart';

import 'device_location.dart';

/// Where the device is and, when Google knows one, the street address
/// there. [point] null means no position ([missingReason] says why); a
/// point without a [label] means the customer types the address.
class AddressLookup {
  const AddressLookup({this.point, this.label, this.missingReason});

  final GeoPoint? point;
  final String? label;
  final String? missingReason;

  bool get denied => missingReason == 'location_denied';
}

/// One position, then one reverse geocode. Never throws: a refused
/// permission, a phone with location off or a geocoder that is not set up
/// all end in the customer typing, which always works.
Future<AddressLookup> lookUpMyAddress(
  DeviceLocation location,
  PlacesRepository places, {
  String? language,
}) async {
  final reading = await location.current(allowLastKnown: true);
  final point = reading.point;
  if (point == null) {
    return AddressLookup(missingReason: reading.missingReason);
  }
  try {
    final label = await places.reverseGeocode(point, language: language);
    return AddressLookup(point: point, label: label);
  } on Object {
    return AddressLookup(point: point);
  }
}
