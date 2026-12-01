import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/features/auth/auth_page.dart';

void main() {
  group('normalizePhone', () {
    test('a Nigerian number typed at home', () {
      expect(normalizePhone('0803 123 4567', 'NG'), '+2348031234567');
    });

    test('a Rwandan number typed at home: the trunk 0 becomes +250', () {
      expect(normalizePhone('078 812 3456', 'RW'), '+250788123456');
      expect(normalizePhone('0721234567', 'RW'), '+250721234567');
    });

    test('a Rwandan number without the trunk 0, or with the code', () {
      expect(normalizePhone('788123456', 'RW'), '+250788123456');
      expect(normalizePhone('250788123456', 'RW'), '+250788123456');
      expect(normalizePhone('00250788123456', 'RW'), '+250788123456');
      expect(normalizePhone('000250788123456', 'RW'), '+250788123456');
      expect(normalizePhone('+250 788 123 456', 'RW'), '+250788123456');
    });

    test('not a number', () {
      expect(normalizePhone('abc', 'RW'), isNull);
    });
  });
}
