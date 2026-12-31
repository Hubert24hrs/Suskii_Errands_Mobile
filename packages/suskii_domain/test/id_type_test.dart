import 'dart:convert';

import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

CountryPack _pack({
  List<String> kinds = const <String>[],
  Map<String, IdTypeDetails> details = const <String, IdTypeDetails>{},
}) => CountryPack(
  countryCode: 'RW',
  status: CountryStatus.live,
  currencyCode: 'RWF',
  supportedLanguages: const <String>['en'],
  defaultLanguage: 'en',
  launchCities: const <String>[],
  emergencyNumbers: const <EmergencyNumber>[],
  offerTtlSeconds: 600,
  maxNegotiationRounds: 5,
  acceptedIdTypes: kinds,
  idTypeDetails: details,
);

void main() {
  group('what the server says about a kind', () {
    test('every word of it is read', () {
      final details = idTypeDetailsFromWire(
        jsonDecode('''
          {"nin": {"label": "NIN", "number_label": "Your NIN",
                   "number_hint": " 11 digits ", "keyboard": "digits",
                   "photo": "none", "photo_hint": "The NIN slip"},
           "passport": {"keyboard": "text", "photo": "required"}}
        '''),
      );
      expect(details, <String, IdTypeDetails>{
        'nin': const IdTypeDetails(
          label: 'NIN',
          numberLabel: 'Your NIN',
          numberHint: '11 digits',
          keyboard: IdKeyboard.digits,
          needsPhoto: false,
          photoHint: 'The NIN slip',
        ),
        'passport': const IdTypeDetails(keyboard: IdKeyboard.text),
      });
    });

    test('anything that is no such object is read as nothing said', () {
      for (final value in <Object?>[
        null,
        '',
        'nin',
        12,
        1.5,
        true,
        <Object?>[],
        <Object?>[
          'nin',
          <String, Object?>{'label': 'NIN'},
        ],
        <String, Object?>{},
        <Object?, Object?>{12: 'twelve', null: null},
      ]) {
        expect(idTypeDetailsFromWire(value), isEmpty, reason: '$value');
      }
    });

    test('an entry that cannot be read does not take the others with it', () {
      final details = idTypeDetailsFromWire(<String, Object?>{
        'nin': null,
        'bvn': 'eleven digits',
        'voters_card': 11,
        'ghana_card': <Object?>['label', 'Ghana Card'],
        'sa_id': <String, Object?>{'label': 'South African ID'},
      });
      expect(details, <String, IdTypeDetails>{
        'sa_id': const IdTypeDetails(label: 'South African ID'),
      });
    });

    test('a word that is no word leaves the app its own', () {
      final details = idTypeDetailsFromWire(<String, Object?>{
        'nin': <String, Object?>{
          'label': '',
          'number_label': '   ',
          'number_hint': 11,
          'keyboard': 'phone',
          'photo': null,
          'photo_hint': <String>['a', 'b'],
          'something_new': <String, Object?>{'deep': true},
        },
      });
      expect(details['nin'], const IdTypeDetails());
    });

    test('only the word none takes the photo away', () {
      for (final photo in <Object?>[
        'required',
        'optional',
        'None',
        'no',
        '',
        false,
        0,
        null,
      ]) {
        expect(
          idTypeDetailsFromWire(<String, Object?>{
            'nin': <String, Object?>{'photo': photo},
          })['nin']?.needsPhoto,
          isTrue,
          reason: '$photo',
        );
      }
      final pack = _pack(
        details: idTypeDetailsFromWire(<String, Object?>{
          'nin': <String, Object?>{'photo': 'none'},
        }),
      );
      expect(pack.idTypeNeedsPhoto('nin'), isFalse);
      expect(pack.idTypeNeedsPhoto('passport'), isTrue);
    });

    test('the pack reads it from its own JSON just as calmly', () {
      final json = _pack(
        kinds: const <String>['nin'],
        details: const <String, IdTypeDetails>{
          'nin': IdTypeDetails(
            label: 'NIN',
            numberLabel: 'Your NIN',
            numberHint: '11 digits',
            keyboard: IdKeyboard.digits,
            needsPhoto: false,
            photoHint: 'The slip',
          ),
          'passport': IdTypeDetails(),
        },
      ).toJson();
      Map<String, IdTypeDetails> readBack(Map<String, dynamic> pack) =>
          CountryPack.fromJson(
            jsonDecode(jsonEncode(pack)) as Map<String, dynamic>,
          ).idTypeDetails;
      expect(readBack(json), hasLength(2));
      expect(
        readBack(json)['nin'],
        const IdTypeDetails(
          label: 'NIN',
          numberLabel: 'Your NIN',
          numberHint: '11 digits',
          keyboard: IdKeyboard.digits,
          needsPhoto: false,
          photoHint: 'The slip',
        ),
      );
      for (final value in <Object?>[null, 12, 'nin', <Object?>[]]) {
        expect(
          readBack(<String, dynamic>{...json, 'idTypeDetails': value}),
          isEmpty,
          reason: '$value',
        );
      }
      expect(readBack(json..remove('idTypeDetails')), isEmpty);
    });
  });

  group('the kinds a form offers', () {
    test('Nigeria has three and an older server does not say so', () {
      expect(fallbackIdTypes, <String>['nin', 'passport', 'drivers_licence']);
      expect(_pack().offeredIdTypes, fallbackIdTypes);
    });

    test('the pack decides the order', () {
      final rwanda = <String>[
        'national_id',
        'passport',
        'drivers_licence',
        'resident_id',
        'refugee_id',
      ];
      expect(_pack(kinds: rwanda).offeredIdTypes, rwanda);
      expect(
        _pack(kinds: rwanda.reversed.toList()).offeredIdTypes,
        rwanda.reversed,
      );
    });

    test('a kind without any words is left out', () {
      const kinds = <String>['alien_id', 'passport', 'nin_slip', 'cni'];
      expect(_pack(kinds: kinds).offeredIdTypes, <String>['passport']);
      // The server has to name the kind and its number; one of them alone is
      // not enough for a form.
      expect(
        _pack(
          kinds: kinds,
          details: const <String, IdTypeDetails>{
            'alien_id': IdTypeDetails(
              label: 'Alien ID',
              numberLabel: 'Alien ID number',
            ),
            'nin_slip': IdTypeDetails(label: 'NIN slip'),
            'cni': IdTypeDetails(numberLabel: 'CNI number'),
            // Described, and not taken here.
            'student_card': IdTypeDetails(
              label: 'Student card',
              numberLabel: 'Card number',
            ),
          },
        ).offeredIdTypes,
        <String>['alien_id', 'passport'],
      );
    });

    test('a known kind is known however it is written', () {
      // The server compares the letters alone (private.canonical_id_type).
      for (final written in <String>[
        'drivers_licence',
        'driversLicence',
        'DRIVERS LICENCE',
        'Passport',
        'Ghana card',
      ]) {
        expect(isKnownIdType(written), isTrue, reason: written);
        expect(_pack(kinds: <String>[written]).offeredIdTypes, <String>[
          written,
        ]);
      }
      for (final other in <String>['', '  ', '123', 'nin_slip', 'passports']) {
        expect(isKnownIdType(other), isFalse, reason: other);
      }
    });

    test('a kind the pack names twice is offered once', () {
      expect(
        _pack(kinds: <String>['passport', 'nin', 'passport']).offeredIdTypes,
        <String>['passport', 'nin'],
      );
    });

    test('nothing is offered where no kind has words', () {
      expect(_pack(kinds: <String>['alien_id', '']).offeredIdTypes, isEmpty);
    });
  });

  test('only a passport and a licence say which country they are from', () {
    expect(idTypesWithIssuingCountry, <String>{'passport', 'drivers_licence'});
    expect(knownIdTypes, containsAll(idTypesWithIssuingCountry));
    expect(knownIdTypes, containsAll(fallbackIdTypes));
  });
}
