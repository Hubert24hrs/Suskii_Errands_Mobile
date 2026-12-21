import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:test/test.dart';

/// The account's own phone number (OD-79): the mock as the server behaves,
/// the wire mapping, and the two RPCs the Supabase repository calls.
void main() {
  group('MockUserRepository contact phone', () {
    late MockDatabase db;
    late MockBehavior behavior;
    late MockUserRepository users;

    setUp(() {
      db = MockDatabase();
      behavior = MockBehavior(latency: Duration.zero);
      users = MockUserRepository(db, behavior);
    });

    final invalid = throwsA(
      isA<AppError>().having(
        (AppError e) => e.code,
        'code',
        ErrorCodes.invalidArgument,
      ),
    );

    test(
      'the demo account has its number, masked as the server does',
      () async {
        final phone = await users.myContactPhone();
        expect(phone?.masked, '+234••••••5678');
        expect(phone?.verified, isTrue);
      },
    );

    test('a saved number comes back masked and unconfirmed', () async {
      behavior.currentUserId = 'user-chidi';
      db.users['user-chidi'] = db.users['user-chidi']!.copyWith(
        hasContactPhone: false,
      );
      db.contactPhones.remove('user-chidi');
      expect(await users.myContactPhone(), isNull);

      final saved = await users.setContactPhone(
        '+2348031234567',
        idempotencyKey: 'k1',
      );
      expect(saved.masked, '+234••••••4567');
      expect(saved.verified, isFalse);
      expect(await users.myContactPhone(), saved);
      expect(db.contactPhones['user-chidi']?.e164, '+2348031234567');
      expect(db.users['user-chidi']!.hasContactPhone, isTrue);
    });

    test('a national number takes the calling code of the account', () async {
      final saved = await users.setContactPhone(
        '0803 123 4567',
        idempotencyKey: 'k1',
      );
      expect(saved.masked, '+234••••••4567');
      expect(db.contactPhones['user-ada']?.e164, '+2348031234567');
    });

    test('anything else is refused, and nothing is stored', () async {
      final before = db.contactPhones['user-ada'];
      await expectLater(
        users.setContactPhone('not a number', idempotencyKey: 'k1'),
        invalid,
      );
      await expectLater(
        users.setContactPhone('00803 123 4567', idempotencyKey: 'k2'),
        invalid,
      );
      expect(db.contactPhones['user-ada'], before);
    });

    test(
      'a retry replays; the same key for another number is refused',
      () async {
        final first = await users.setContactPhone(
          '+2348031234567',
          idempotencyKey: 'k1',
        );
        expect(
          await users.setContactPhone('+2348031234567', idempotencyKey: 'k1'),
          first,
        );
        await expectLater(
          users.setContactPhone('+250781234567', idempotencyKey: 'k1'),
          throwsA(
            isA<AppError>().having(
              (AppError e) => e.code,
              'code',
              ErrorCodes.idempotencyKeyReused,
            ),
          ),
        );
      },
    );

    test(
      'a confirmation is kept for the same number, lost for a new one',
      () async {
        // Seeded confirmed, as a number once used to sign in is.
        final e164 = db.contactPhones['user-ada']!.e164;
        expect(db.contactPhones['user-ada']!.phone.verified, isTrue);
        final same = await users.setContactPhone(e164, idempotencyKey: 'k1');
        expect(same.verified, isTrue);
        final other = await users.setContactPhone(
          '+250781234567',
          idempotencyKey: 'k2',
        );
        expect(other.verified, isFalse);
        expect(other.masked, '+250•••••4567');
      },
    );
  });

  group('wire mapping', () {
    Map<String, dynamic> profile([Map<String, dynamic> extra = const {}]) =>
        <String, dynamic>{
          'user_id': 'u1',
          'display_name': 'Ada',
          'country_code': 'NG',
          'active_mode': 'customer',
          ...extra,
        };

    test('a source that predates the question is not asked it', () {
      expect(appUserFromProfileRow(profile()).hasContactPhone, isTrue);
    });

    test("get_bootstrap's has_contact_phone decides", () {
      expect(
        appUserFromProfileRow(
          profile(<String, dynamic>{'has_contact_phone': false}),
        ).hasContactPhone,
        isFalse,
      );
      expect(
        appUserFromProfileRow(
          profile(<String, dynamic>{'has_contact_phone': true}),
        ).hasContactPhone,
        isTrue,
      );
    });

    test(
      'a profiles row has a number only once contact_phone_set_at is set',
      () {
        expect(
          appUserFromProfileRow(
            profile(<String, dynamic>{'contact_phone_set_at': null}),
          ).hasContactPhone,
          isFalse,
        );
        expect(
          appUserFromProfileRow(
            profile(<String, dynamic>{
              'contact_phone_set_at': '2026-12-21T09:00:00+00:00',
            }),
          ).hasContactPhone,
          isTrue,
        );
      },
    );

    test('the own profile read selects contact_phone_set_at', () {
      expect(profileRowColumns, contains('contact_phone_set_at'));
    });

    test('the RPC result maps to the masked number', () {
      final phone = contactPhoneFromJson(<String, dynamic>{
        'masked': '+234••••••4567',
        'verified': false,
        'set_at': '2026-12-21T09:00:00.123456+00:00',
      });
      expect(phone.masked, '+234••••••4567');
      expect(phone.verified, isFalse);
      expect(phone.setAt, DateTime.utc(2026, 12, 21, 9, 0, 0, 123, 456));
    });

    test('a result without its time still maps', () {
      final phone = contactPhoneFromJson(<String, dynamic>{
        'masked': '+250•••••4567',
        'verified': true,
        'set_at': null,
      });
      expect(phone.masked, '+250•••••4567');
      expect(phone.verified, isTrue);
      expect(phone.setAt, DateTime.fromMillisecondsSinceEpoch(0, isUtc: true));
    });
  });

  group('SupabaseUserRepository contact phone', () {
    test('saves through set_contact_phone with the key', () async {
      final gateway = _Gateway(<String, dynamic>{
        'masked': '+250•••••4567',
        'verified': false,
        'set_at': '2026-12-21T09:00:00Z',
      });
      final saved = await SupabaseUserRepository(gateway)
          .setContactPhone('+250781234567', idempotencyKey: 'key-1');
      final (function, args) = gateway.calls.single;
      expect(function, 'set_contact_phone');
      expect(args, <String, Object?>{
        'p_phone': '+250781234567',
        'p_idempotency_key': 'key-1',
      });
      expect(saved.masked, '+250•••••4567');
    });

    test('reads through my_contact_phone; no number is null', () async {
      final gateway = _Gateway(null);
      expect(await SupabaseUserRepository(gateway).myContactPhone(), isNull);
      expect(gateway.calls.single.$1, 'my_contact_phone');
    });
  });
}

/// Answers every RPC with [answer] and records the calls.
class _Gateway implements SupabaseGateway {
  _Gateway(this.answer);

  final Object? answer;
  final List<(String, Map<String, Object?>)> calls =
      <(String, Map<String, Object?>)>[];

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    calls.add((function, args));
    return answer;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
