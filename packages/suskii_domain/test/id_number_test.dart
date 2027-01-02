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
/// counts as `private.identity_number_fits` does, as far as it is certain.
void main() {
  final nigeria = _pack('NG');

  test('a Nigerian NIN and a BVN have eleven digits, however spaced', () {
    for (final type in <String>['nin', 'bvn']) {
      expect(nigeria.idNumberFits(type, '12345678901'), isTrue);
      expect(nigeria.idNumberFits(type, ' 1234-567 8901 '), isTrue);
      expect(nigeria.idNumberFits(type, '12345'), isFalse);
      expect(nigeria.idNumberFits(type, '123456789012'), isFalse);
      expect(nigeria.idNumberFits(type, '1234567890A'), isFalse);
      expect(nigeria.idNumberFits(type, ''), isFalse);
    }
  });

  test('a copied number may carry characters nobody sees', () {
    for (final copied in <String>[
      '\u200B12345678901',
      '123\u00A0456\u00A078901',
      '1234\u20115678\u2013901',
      '\uFEFF1234567\u202F8901\u2069',
      '12345678901\u2028',
      '1234/567.8901',
    ]) {
      expect(nigeria.idNumberFits('nin', copied), isTrue, reason: copied);
    }
    // What can be read counts: another letter, sign or script does not go.
    for (final other in <String>[
      '12345678901#',
      '12345_678901',
      '1234567890\u0661',
      '1234567890O',
    ]) {
      expect(nigeria.idNumberFits('nin', other), isFalse, reason: other);
    }
  });

  test('of anything else only an empty number is turned away', () {
    expect(nigeria.idNumberFits('passport', 'B1234'), isTrue);
    expect(nigeria.idNumberFits('voters_card', '12345'), isTrue);
    // Another country calls its own number a NIN.
    expect(_pack('UG').idNumberFits('nin', 'CM12345678ABCD'), isTrue);
    expect(_pack('RW').idNumberFits('national_id', '12345'), isTrue);
    expect(_pack('RW').idNumberFits('national_id', '1'), isTrue);
    // A kind the app does not know, and a form of number it does not know.
    expect(nigeria.idNumberFits('alien_id', 'AB#1'), isTrue);

    for (final nothing in <String>['', '  ', ' - ', '\u200B', '\u00A0./']) {
      expect(nigeria.idNumberFits('passport', nothing), isFalse);
      expect(_pack('RW').idNumberFits('national_id', nothing), isFalse);
    }
  });
}
