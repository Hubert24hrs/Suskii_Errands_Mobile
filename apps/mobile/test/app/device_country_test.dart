import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/device_country.dart';

void main() {
  group('countryFromSignals', () {
    test('the network the phone is on wins over the SIM', () {
      expect(countryFromSignals(network: 'ke', sim: 'ng'), 'KE');
    });

    test('a network the app does not serve falls through to the SIM', () {
      expect(countryFromSignals(network: 'us', sim: 'ng'), 'NG');
    });

    test('with no carrier (iOS, Wi-Fi only) the time zone answers', () {
      expect(countryFromSignals(timeZone: 'Africa/Accra'), 'GH');
      expect(countryFromSignals(network: '', timeZone: 'Africa/Kampala'), 'UG');
    });

    test('Rwanda is served: a phone in Kigali is not put in Nigeria', () {
      expect(countryFromSignals(network: 'rw', sim: 'rw'), 'RW');
      expect(countryFromSignals(timeZone: 'Africa/Kigali'), 'RW');
      expect(countryFromSignals(localeRegions: <String?>['RW']), 'RW');
      expect(countryDialCodes['RW'], '250');
    });

    test(
      "Côte d'Ivoire is served: a phone in Abidjan is not put in Nigeria",
      () {
        expect(countryFromSignals(network: 'ci', sim: 'ci'), 'CI');
        expect(countryFromSignals(timeZone: 'Africa/Abidjan'), 'CI');
        expect(countryFromSignals(localeRegions: <String?>['CI']), 'CI');
        expect(countryDialCodes['CI'], '225');
      },
    );

    test('then the region the person set, first served one', () {
      expect(
        countryFromSignals(
          timeZone: 'Europe/London',
          localeRegions: <String?>[null, 'GB', 'za'],
        ),
        'ZA',
      );
    });

    test('nothing served: null, and the server falls back', () {
      expect(
        countryFromSignals(
          network: 'fr',
          timeZone: 'Europe/Paris',
          localeRegions: <String?>['FR'],
        ),
        isNull,
      );
    });
  });
}
