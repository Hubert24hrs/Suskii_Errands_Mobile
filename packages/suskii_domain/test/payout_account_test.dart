import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

void main() {
  group('canonicalPayoutAccountNumber mirrors add_payout_account', () {
    String? canon(String country, PayoutRail rail, String input) =>
        canonicalPayoutAccountNumber(
          countryCode: country,
          rail: rail,
          input: input,
        );

    test('a Nigerian bank account is a ten-digit NUBAN', () {
      expect(canon('NG', PayoutRail.bank, '0123456789'), '0123456789');
      expect(canon('NG', PayoutRail.bank, '012 345 6789'), '0123456789');
      expect(canon('NG', PayoutRail.bank, '012-345-6789'), '0123456789');
      expect(canon('NG', PayoutRail.bank, '012345678'), isNull);
      expect(canon('NG', PayoutRail.bank, '01234567890'), isNull);
      expect(canon('NG', PayoutRail.bank, '01234abc89'), isNull);
      expect(canon('NG', PayoutRail.bank, ''), isNull);
    });

    test('a Rwandan MoMo number in local form becomes 2507xxxxxxxx', () {
      expect(canon('RW', PayoutRail.mobileMoney, '0788123456'), '250788123456');
      expect(canon('RW', PayoutRail.mobileMoney, '788123456'), '250788123456');
      expect(
        canon('RW', PayoutRail.mobileMoney, '+250 788 123 456'),
        '250788123456',
      );
      expect(canon('rw', PayoutRail.mobileMoney, '250788123456'), isNotNull);
    });

    test('a Rwandan MoMo number that is not 2507 is refused', () {
      expect(canon('RW', PayoutRail.mobileMoney, '0688123456'), isNull);
      expect(canon('RW', PayoutRail.mobileMoney, '250688123456'), isNull);
      expect(canon('RW', PayoutRail.mobileMoney, '07881234'), isNull);
    });

    test('a Kenyan M-Pesa number in local form becomes 2547… or 2541…', () {
      expect(
        canon('KE', PayoutRail.mobileMoney, '0712 345 678'),
        '254712345678',
      );
      expect(canon('KE', PayoutRail.mobileMoney, '0110123456'), '254110123456');
      expect(canon('KE', PayoutRail.mobileMoney, '712345678'), '254712345678');
      expect(
        canon('KE', PayoutRail.mobileMoney, '+254 712 345 678'),
        '254712345678',
      );
    });

    test('a Kenyan number that is not a mobile is refused', () {
      expect(canon('KE', PayoutRail.mobileMoney, '0612345678'), isNull);
      expect(canon('KE', PayoutRail.mobileMoney, '254612345678'), isNull);
      expect(canon('KE', PayoutRail.mobileMoney, '07123456'), isNull);
    });

    test('mobile money elsewhere needs an international number', () {
      expect(
        canon('NG', PayoutRail.mobileMoney, '2348031234567'),
        '2348031234567',
      );
      expect(canon('NG', PayoutRail.mobileMoney, '08031234567'), isNull);
    });

    test('a bank account elsewhere is 6 to 20 digits', () {
      expect(canon('RW', PayoutRail.bank, '000400012345'), '000400012345');
      expect(canon('RW', PayoutRail.bank, '12345'), isNull);
      expect(canon('RW', PayoutRail.bank, '1' * 21), isNull);
    });
  });

  test('holder names and institution codes', () {
    expect(isValidPayoutHolderName('  Ada Obi  '), isTrue);
    expect(isValidPayoutHolderName(' A '), isFalse);
    expect(isValidPayoutHolderName('x' * 121), isFalse);
    expect(isValidPayoutInstitutionCode('058'), isTrue);
    expect(isValidPayoutInstitutionCode('MPS'), isTrue);
    expect(isValidPayoutInstitutionCode('M'), isFalse);
    expect(isValidPayoutInstitutionCode('MT N'), isFalse);
  });

  group('PayoutAccount.status reads verified_at and name_check', () {
    PayoutAccount account({DateTime? verifiedAt, PayoutNameCheck? check}) =>
        PayoutAccount(
          id: 'a',
          countryCode: 'RW',
          rail: PayoutRail.mobileMoney,
          institutionCode: 'MTN',
          holderName: 'Ada',
          isDefault: true,
          createdAt: DateTime.utc(2026, 12),
          verifiedAt: verifiedAt,
          nameCheck: check,
        );
    final at = DateTime.utc(2026, 12, 5);

    test('no answer yet is checking, and not usable', () {
      expect(account().status, PayoutAccountStatus.checking);
      expect(account().isUsable, isFalse);
    });
    test('matched is verified', () {
      final a = account(verifiedAt: at, check: PayoutNameCheck.matched);
      expect(a.status, PayoutAccountStatus.verified);
      expect(a.isUsable, isTrue);
    });
    test('not_available is usable with the name unchecked', () {
      final a = account(verifiedAt: at, check: PayoutNameCheck.notAvailable);
      expect(a.status, PayoutAccountStatus.verifiedNameUnchecked);
      expect(a.isUsable, isTrue);
    });
    test('an answer without verification is a failure', () {
      final a = account(check: PayoutNameCheck.failed);
      expect(a.status, PayoutAccountStatus.failed);
      expect(a.isUsable, isFalse);
    });
  });
}
