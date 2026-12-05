import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// Payout accounts and the `payments-client` Edge Function: the wire
/// mappings, and the mock "server" following `add_payout_account`'s rules.
void main() {
  group('payout account mappers', () {
    final row = <String, dynamic>{
      'id': '7b0e5b7e-0000-4000-8000-000000000001',
      'country_code': 'RW',
      'rail': 'mobile_money',
      'institution_code': 'MTN',
      'institution_name': 'MTN MoMo',
      'holder_name': 'Uwase Aline',
      'account_masked': '••••••••3456',
      'is_default': true,
      'verified_at': '2026-12-05T10:00:00+00:00',
      'name_check': 'not_available',
      'archived_at': null,
      'created_at': '2026-12-05T09:59:00+00:00',
    };

    test('a row maps to the entity', () {
      final account = payoutAccountFromRow(row);
      expect(account.id, row['id']);
      expect(account.countryCode, 'RW');
      expect(account.rail, PayoutRail.mobileMoney);
      expect(account.institutionCode, 'MTN');
      expect(account.institutionName, 'MTN MoMo');
      expect(account.accountMasked, '••••••••3456');
      expect(account.isDefault, isTrue);
      expect(account.nameCheck, PayoutNameCheck.notAvailable);
      expect(account.status, PayoutAccountStatus.verifiedNameUnchecked);
      expect(account.isUsable, isTrue);
    });

    test('a fresh row is checking; an unknown name_check is not trusted', () {
      final fresh = payoutAccountFromRow(<String, dynamic>{
        ...row,
        'verified_at': null,
        'name_check': null,
      });
      expect(fresh.status, PayoutAccountStatus.checking);
      expect(payoutNameCheckFromWire('maybe'), isNull);
      final failed = payoutAccountFromRow(<String, dynamic>{
        ...row,
        'verified_at': null,
        'name_check': 'failed',
      });
      expect(failed.status, PayoutAccountStatus.failed);
    });

    test('the column list never names the sealed number', () {
      expect(payoutAccountColumns, isNot(contains('ciphertext')));
      expect(payoutAccountColumns, isNot(contains('blind_index')));
      expect(payoutAccountColumns, contains('account_masked'));
    });

    test('rails round-trip', () {
      for (final rail in PayoutRail.values) {
        expect(payoutRailFromWire(payoutRailToWire(rail)), rail);
      }
    });

    test('default first, then newest', () {
      PayoutAccount a(String id, {bool d = false, int day = 1}) =>
          payoutAccountFromRow(<String, dynamic>{
            ...row,
            'id': id,
            'is_default': d,
            'created_at': '2026-12-0${day}T00:00:00+00:00',
          });
      final sorted = <PayoutAccount>[
        a('old'),
        a('new', day: 3),
        a('default', d: true, day: 2),
      ]..sort(comparePayoutAccounts);
      expect(sorted.map((x) => x.id), <String>['default', 'new', 'old']);
      final archived = payoutAccountFromRow(<String, dynamic>{
        ...row,
        'id': 'gone',
        'is_default': false,
        'archived_at': '2026-12-05T11:00:00+00:00',
      });
      expect(
        liveFirstPayoutAccounts(<PayoutAccount>[archived, ...sorted.reversed])
            .map((x) => x.id),
        <String>['default', 'new', 'old'],
      );
    });

    test('institutions keep their order and drop broken entries', () {
      final list = payoutInstitutionsFromJson(<String, dynamic>{
        'institutions': <Object?>[
          <String, dynamic>{
            'code': 'MTN',
            'name': 'MTN MoMo',
            'rail': 'mobile_money',
          },
          <String, dynamic>{
            'code': 'MPS',
            'name': 'Airtel Money',
            'rail': 'mobile_money',
          },
          <String, dynamic>{'code': '040', 'name': 'Bank of Kigali'},
          <String, dynamic>{'code': '', 'name': 'Nameless'},
          'junk',
        ],
      });
      expect(list.map((i) => i.code), <String>['MTN', 'MPS', '040']);
      expect(list[0].rail, PayoutRail.mobileMoney);
      expect(list[2].rail, PayoutRail.bank);
      expect(payoutInstitutionsFromJson(<String, dynamic>{}), isEmpty);
    });

    test('verify answers map, under_review included', () {
      final held = paymentVerificationFromJson(<String, dynamic>{
        'status': 'held',
      });
      expect(held.status, PaymentStatus.held);
      expect(held.underReview, isFalse);
      final review = paymentVerificationFromJson(<String, dynamic>{
        'status': 'pending',
        'under_review': true,
      });
      expect(review.status, PaymentStatus.pending);
      expect(review.underReview, isTrue);
      expect(
        paymentVerificationFromJson(<String, dynamic>{'status': 'failed'})
            .status,
        PaymentStatus.failed,
      );
    });
  });

  group('MockPayoutAccountRepository', () {
    late MockDatabase db;
    late MockBehavior behavior;
    late MockPayoutAccountRepository repo;

    setUp(() {
      db = MockDatabase();
      behavior = MockBehavior(latency: Duration.zero)
        ..paymentConfirmDelay = const Duration(milliseconds: 20);
      repo = MockPayoutAccountRepository(db, behavior);
    });

    Matcher code(String c) =>
        throwsA(isA<AppError>().having((e) => e.code, 'code', c));

    NewPayoutAccount bank(String number, {String code = '044'}) =>
        NewPayoutAccount(
          rail: PayoutRail.bank,
          institutionCode: code,
          institutionName: 'Access Bank',
          accountNumber: number,
          holderName: 'Adaeze Obi',
        );

    test('the seeded account is listed, verified and default', () async {
      final mine = await repo.getMyAccounts();
      expect(mine, hasLength(1));
      expect(mine.single.isDefault, isTrue);
      expect(mine.single.status, PayoutAccountStatus.verified);
    });

    test('adding makes it default, then the name check verifies it', () async {
      final id = await repo.addAccount(
        bank('111 222 3333'),
        idempotencyKey: 'k1',
      );
      var mine = await repo.getMyAccounts();
      expect(mine.first.id, id);
      expect(mine.first.isDefault, isTrue);
      expect(mine.first.status, PayoutAccountStatus.checking);
      expect(mine.first.accountMasked, endsWith('3333'));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      mine = await repo.getMyAccounts();
      expect(mine.first.status, PayoutAccountStatus.verified);
    });

    test('the same key replays instead of adding twice', () async {
      final a = await repo.addAccount(bank('1112223333'), idempotencyKey: 'k');
      final b = await repo.addAccount(bank('1112223333'), idempotencyKey: 'k');
      expect(b, a);
      expect(await repo.getMyAccounts(), hasLength(2));
    });

    test('bad numbers, duplicates and unknown operators are refused', () async {
      await expectLater(
        repo.addAccount(bank('12345'), idempotencyKey: 'a'),
        code(ErrorCodes.invalidArgument),
      );
      await expectLater(
        repo.addAccount(bank('0123456789', code: '058'), idempotencyKey: 'b'),
        code(ErrorCodes.invalidArgument),
      );
      await expectLater(
        repo.addAccount(
          const NewPayoutAccount(
            rail: PayoutRail.mobileMoney,
            institutionCode: 'MTN',
            institutionName: 'MTN MoMo',
            accountNumber: '2348031234567',
            holderName: 'Adaeze Obi',
          ),
          idempotencyKey: 'c',
        ),
        code(ErrorCodes.invalidArgument),
      );
    });

    test('three new accounts a day at most', () async {
      for (var i = 0; i < 3; i++) {
        await repo.addAccount(bank('111222333$i'), idempotencyKey: 'n$i');
      }
      await expectLater(
        repo.addAccount(bank('1112223339'), idempotencyKey: 'n9'),
        code(ErrorCodes.rateLimited),
      );
    });

    test('Rwanda: MoMo in local form, verified without a name check', () async {
      const rw = 'user-rw-test';
      db.users[rw] = db.users['user-ada']!.copyWith(id: rw, countryCode: 'RW');
      behavior.currentUserId = rw;
      final institutions = await repo.getInstitutions('RW');
      expect(institutions.first.rail, PayoutRail.mobileMoney);
      await repo.addAccount(
        const NewPayoutAccount(
          rail: PayoutRail.mobileMoney,
          institutionCode: 'MTN',
          institutionName: 'MTN MoMo',
          accountNumber: '0788 123 456',
          holderName: 'Uwase Aline',
        ),
        idempotencyKey: 'rw1',
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final mine = await repo.getMyAccounts();
      expect(mine.single.status, PayoutAccountStatus.verifiedNameUnchecked);
      expect(mine.single.accountMasked, endsWith('3456'));
    });

    test('archive moves the default; archived accounts drop out', () async {
      final id = await repo.addAccount(bank('1112223333'), idempotencyKey: 'k');
      await repo.archiveAccount(id);
      final mine = await repo.getMyAccounts();
      expect(mine.map((a) => a.id), <String>['pa-ada-1']);
      expect(mine.single.isDefault, isTrue);
      await expectLater(
        repo.archiveAccount(id),
        code(ErrorCodes.payoutAccountNotFound),
      );
      await expectLater(
        repo.setDefaultAccount(id),
        code(ErrorCodes.payoutAccountNotFound),
      );
    });

    test('withdrawing needs a verified default account', () async {
      final wallet = MockWalletRepository(db, behavior);
      await repo.archiveAccount('pa-ada-1');
      await expectLater(
        wallet.requestWithdrawal(
          const Money(100000, 'NGN'),
          idempotencyKey: 'w',
        ),
        code(ErrorCodes.payoutAccountNotFound),
      );
    });
  });
}
