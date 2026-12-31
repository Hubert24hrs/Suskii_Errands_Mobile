import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

List<String> _found(String typed) => <String>[
  for (final country in issuingCountries)
    if (country.matches(typed)) country.code,
];

/// That the list has the server's codes and no other is tested in
/// `server_rules_test.dart`.
void main() {
  test('every country has a name of its own', () {
    final names = issuingCountries.map((country) => country.name);
    expect(names.toSet(), hasLength(issuingCountries.length));
    // Texts people read have no long dash and no hyphen between two spaces,
    // and the apostrophe is the one that is typed.
    expect(names, everyElement(isNot(matches(' - |[–—’‘]'))));
    expect(names, everyElement(isNot(matches(r'^\s|\s$|^$'))));
  });

  test('the list reads from A to Z, marked letters with the plain ones', () {
    const plain = <String, String>{
      'Å': 'A',
      'ô': 'o',
      'ç': 'c',
      'é': 'e',
      'ã': 'a',
      'í': 'i',
      'ü': 'u',
    };
    final names = <String>[
      for (final country in issuingCountries)
        country.name
            .split('')
            .map((letter) => plain[letter] ?? letter)
            .join()
            .toLowerCase()
            .replaceAll(RegExp('[^a-z]'), ''),
    ];
    expect(names, <String>[...names]..sort());
    expect(names.first, 'afghanistan');
    expect(names.last, 'zimbabwe');
  });

  test('a country is found by its two letters', () {
    expect(IssuingCountry.byCode('NG')?.name, 'Nigeria');
    expect(IssuingCountry.byCode('RW')?.name, 'Rwanda');
    expect(IssuingCountry.byCode('CI')?.name, "Côte d'Ivoire");
    expect(IssuingCountry.byCode('XX'), isNull);
    expect(IssuingCountry.byCode('ng'), isNull);
    expect(IssuingCountry.byCode(''), isNull);
    expect(IssuingCountry.byCode(null), isNull);
  });

  group('the search field', () {
    test('an empty one shows them all', () {
      expect(_found(''), hasLength(issuingCountries.length));
      expect(_found('  '), hasLength(issuingCountries.length));
    });

    test('a part of the name is enough', () {
      expect(_found('nigeria'), <String>['NG']);
      expect(_found(' NIGER '), <String>['NE', 'NG']);
      expect(_found('south afr'), <String>['ZA']);
      expect(_found('nowhere'), isEmpty);
      expect(_found('123'), isEmpty);
    });

    test('accents and punctuation make no difference', () {
      for (final typed in <String>[
        "Côte d'Ivoire",
        'cote d ivoire',
        'COTE D’IVOIRE',
        'cote divoire',
        'co\u0302te',
      ]) {
        expect(_found(typed), <String>['CI'], reason: typed);
      }
      for (final typed in <String>[
        'Trinidad & Tobago',
        'trinidad and tobago',
        'trinidad tobago',
      ]) {
        expect(_found(typed), <String>['TT'], reason: typed);
      }
      expect(_found('St. Lucia'), <String>['LC']);
      expect(_found('saint lucia'), <String>['LC']);
      expect(_found('sao tome'), <String>['ST']);
      expect(_found('reunion'), <String>['RE']);
      expect(_found('st kitts'), <String>['KN']);
      expect(_found('turkiye'), <String>['TR']);
    });

    test('the two letters find it, and so do the names people use', () {
      expect(_found('gh'), contains('GH'));
      expect(_found('rw'), contains('RW'));
      expect(_found('ivory coast'), <String>['CI']);
      expect(_found('uk'), contains('GB'));
      expect(_found('England'), <String>['GB']);
      expect(_found('usa'), <String>['US']);
      expect(_found('DRC'), <String>['CD']);
      expect(_found('dr congo'), <String>['CD']);
      expect(_found('congo'), <String>['CD', 'CG']);
      expect(_found('swaziland'), <String>['SZ']);
      expect(_found('turkey'), <String>['TR']);
      expect(_found('burma'), <String>['MM']);
    });
  });
}
