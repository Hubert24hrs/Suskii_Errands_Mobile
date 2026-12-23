import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:test/test.dart';

/// Entering a friend's referral code, and what the app knows about it
/// (2026-12-22).
void main() {
  Matcher refused(String code) =>
      throwsA(isA<AppError>().having((AppError e) => e.code, 'code', code));

  group('on the mock', () {
    late MockDatabase db;
    late MockBehavior behavior;
    late MockReferralRepository repo;

    /// Somebody who has just joined: no errand and no job yet.
    void becomeNew(String id) {
      db.users[id] = db.users['user-ada']!.copyWith(id: id);
      behavior.currentUserId = id;
    }

    setUp(() {
      db = MockDatabase();
      behavior = MockBehavior(latency: Duration.zero);
      repo = MockReferralRepository(db, behavior);
      becomeNew('user-new');
    });

    Future<void> claim(String code, {String? key}) =>
        repo.claimCode(code, idempotencyKey: key ?? newIdempotencyKey());

    test('everybody has a code of the shape the server gives', () async {
      for (final id in db.users.keys) {
        final code = repo.codeOf(id);
        expect(referralCodeFrom(code), code, reason: id);
      }
      final mine = await repo.getSummary();
      expect(mine.code, repo.codeOf('user-new'));
      expect(mine.shareLink, referralShareLink(mine.code));
      expect(mine.hasReferrer, isFalse);
    });

    test('a friend sees that somebody joined, and it holds once', () async {
      final ada = repo.codeOf('user-ada');
      behavior.currentUserId = 'user-ada';
      final before = (await repo.getSummary()).invitedCount;

      behavior.currentUserId = 'user-new';
      await claim(ada, key: 'same-key-for-the-same-code');
      // A lost answer asked for again is the same claim, not a second one.
      await claim(ada, key: 'same-key-for-the-same-code');
      expect((await repo.getSummary()).hasReferrer, isTrue);
      await expectLater(
        claim(ada),
        refused(ErrorCodes.referralAlreadyAttributed),
      );

      behavior.currentUserId = 'user-ada';
      expect((await repo.getSummary()).invitedCount, before + 1);
    });

    test('refuses what the server refuses, in its order', () async {
      await expectLater(
        claim('ADA-7K2'),
        refused(ErrorCodes.referralCodeNotFound),
      );
      await expectLater(
        claim('ZZZZ9999'),
        refused(ErrorCodes.referralCodeNotFound),
      );
      await expectLater(
        claim(repo.codeOf('user-new')),
        refused(ErrorCodes.referralSelf),
      );
      expect((await repo.getSummary()).hasReferrer, isFalse);

      // Ada has posted errands, so it is too late for her.
      final newcomer = repo.codeOf('user-new');
      behavior.currentUserId = 'user-ada';
      await expectLater(claim(newcomer), refused(ErrorCodes.referralTooLate));
    });
  });

  group('on the server', () {
    test('sends the code with its key', () async {
      final gateway = _Gateway();
      await SupabaseReferralRepository(gateway)
          .claimCode('ADAK7M2Q', idempotencyKey: 'key-1');
      final (function, args) = gateway.calls.single;
      expect(function, 'claim_referral_code');
      expect(args, <String, Object?>{
        'p_idempotency_key': 'key-1',
        'p_code': 'ADAK7M2Q',
      });
    });

    test('knows whether somebody invited this person from their own row, '
        'not from the people they invited', () async {
      final gateway = _Gateway();
      final repo = SupabaseReferralRepository(gateway);
      expect((await repo.getSummary()).hasReferrer, isFalse);
      expect(gateway.read, <(String, String?, Object?)>[
        ('referrals', 'referee_id', 'user-a'),
      ]);
      gateway.invitedBy = true;
      expect((await repo.getSummary()).hasReferrer, isTrue);
    });
  });
}

/// Answers the reads of the referral summary, and keeps what was sent.
class _Gateway implements SupabaseGateway {
  bool invitedBy = false;
  final List<(String, Map<String, Object?>)> calls =
      <(String, Map<String, Object?>)>[];
  final List<(String, String?, Object?)> read = <(String, String?, Object?)>[];

  @override
  String? get currentAuthUserId => 'user-a';

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    calls.add((function, args));
    return switch (function) {
      'get_bootstrap' => <String, dynamic>{},
      'my_referral_code' => 'ADAK7M2Q',
      'claim_referral_code' => 'ref-1',
      _ => <dynamic>[],
    };
  }

  @override
  Future<List<Map<String, dynamic>>> selectList(
    String table,
    String columns, {
    String? column,
    Object? value,
    String? inColumn,
    List<Object>? inValues,
    String? ltColumn,
    Object? ltValue,
    String? orderBy,
    bool ascending = true,
    int? limit,
  }) async {
    read.add((table, column, value));
    return <Map<String, dynamic>>[
      if (invitedBy) <String, dynamic>{'id': 'ref-1'},
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
