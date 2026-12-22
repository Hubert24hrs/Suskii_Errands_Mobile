import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// A gateway whose `geocode` answers [answer] and keeps what it was asked.
class _Gateway implements SupabaseGateway {
  _Gateway(this.answer);

  final Map<String, dynamic> answer;
  final List<(String, Map<String, Object?>)> asked =
      <(String, Map<String, Object?>)>[];

  @override
  Future<Map<String, dynamic>> invokeFunction(
    String name,
    Map<String, Object?> body,
  ) async {
    asked.add((name, body));
    return answer;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The address search over the `geocode` Edge Function (2026-12-22).
void main() {
  test('asks for the address on one line, in the country given', () async {
    final gateway = _Gateway(<String, dynamic>{
      'label': ' 12 Admiralty Way, Lekki Phase 1, Lagos ',
      'lat': 6.4459,
      // A whole number arrives as an int.
      'lng': 3,
    });
    final found = await SupabasePlacesRepository(gateway).searchAddress(
      ' 12 Admiralty Way\nLekki ',
      countryCode: 'ng',
      language: 'en',
    );
    expect(gateway.asked.single.$1, 'geocode');
    expect(gateway.asked.single.$2, <String, Object?>{
      'address': '12 Admiralty Way Lekki',
      'country_code': 'NG',
      'language': 'en',
    });
    expect(found!.label, '12 Admiralty Way, Lekki Phase 1, Lagos');
    expect(found.point, const GeoPoint(latitude: 6.4459, longitude: 3));
  });

  test('nothing found, or half an answer, is no address', () async {
    for (final answer in <Map<String, dynamic>>[
      <String, dynamic>{'label': null, 'lat': null, 'lng': null},
      <String, dynamic>{'label': 'Lagos', 'lat': 6.4, 'lng': null},
      <String, dynamic>{'label': ' ', 'lat': 6.4, 'lng': 3.4},
      <String, dynamic>{},
    ]) {
      expect(
        await SupabasePlacesRepository(_Gateway(answer))
            .searchAddress('12 Admiralty Way', countryCode: 'NG'),
        isNull,
      );
    }
  });
}
