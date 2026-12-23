import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

CountryPack _pack(String country) => CountryPack(
  countryCode: country,
  status: CountryStatus.live,
  currencyCode: 'NGN',
  supportedLanguages: const <String>['en'],
  defaultLanguage: 'en',
  launchCities: const <String>[],
  emergencyNumbers: const <EmergencyNumber>[],
  offerTtlSeconds: 600,
  maxNegotiationRounds: 5,
);

/// P3: a NIN of five digits went to an officer as if it were one. The app
/// counts as `private.identity_number_fits` does.
void main() {
  final nigeria = _pack('NG');

  test('a Nigerian NIN and a BVN have eleven digits, however spaced', () {
    for (final type in <String>['nin', 'bvn']) {
      expect(nigeria.idNumberFits(type, '12345678901'), isTrue);
      expect(nigeria.idNumberFits(type, ' 1234-567 8901 '), isTrue);
      expect(nigeria.idNumberFits(type, '12345'), isFalse);
      expect(nigeria.idNumberFits(type, '123456789012'), isFalse);
      expect(nigeria.idNumberFits(type, '1234567890A'), isFalse);
    }
  });

  test('no other length is certain, so nothing else is turned away', () {
    expect(nigeria.idNumberFits('passport', 'B1234'), isTrue);
    expect(nigeria.idNumberFits('voters_card', '12345'), isTrue);
    // Another country calls its own number a NIN.
    expect(_pack('UG').idNumberFits('nin', 'CM12345678ABCD'), isTrue);
    expect(_pack('RW').idNumberFits('national_id', '12345'), isTrue);
  });
}
