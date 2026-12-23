import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

void main() {
  test('an address is searched for on one line, with single spaces', () {
    expect(
      addressSearchText('  12 Admiralty Way,\r\n\tLekki  Phase 1\u0000 '),
      '12 Admiralty Way, Lekki Phase 1',
    );
    expect(addressSearchText(' \n '), isEmpty);
  });
}
