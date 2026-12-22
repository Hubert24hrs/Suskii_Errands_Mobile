import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// What a block does on the server (`messages_refuse_blocked`,
/// `offers_refuse_blocked`, `provider_feed`), on the mock.
void main() {
  late MockDatabase db;
  late MockBehavior behavior;
  late MockSafetyRepository safety;

  /// Under way: user-ada's errand, taken by provider-musa.
  const job = 'req-2';

  setUp(() {
    db = MockDatabase();
    behavior = MockBehavior(latency: Duration.zero);
    safety = MockSafetyRepository(db, behavior);
  });

  Matcher refusedAs(String code) =>
      throwsA(isA<AppError>().having((e) => e.code, 'code', code));

  Future<ChatMessage> write(String userId, String key) {
    behavior.currentUserId = userId;
    return MockChatRepository(db, behavior).sendMessage(
      jobId: job,
      type: ChatMessageType.text,
      idempotencyKey: key,
      text: 'Hello',
    );
  }

  test('neither side writes after a block, and both can again after', () async {
    await write('user-ada', 'k1');
    await safety.blockUser('provider-musa');
    expect(await safety.hasBlocked('provider-musa'), isTrue);
    await expectLater(write('user-ada', 'k2'), refusedAs('ERR_BLOCKED'));
    await expectLater(write('provider-musa', 'k3'), refusedAs('ERR_BLOCKED'));

    behavior.currentUserId = 'user-ada';
    await safety.unblockUser('provider-musa');
    expect(await safety.hasBlocked('provider-musa'), isFalse);
    await write('user-ada', 'k4');
  });

  test('a blocked pair is not matched and cannot bargain', () async {
    final open = db.requests.values.firstWhere(
      (r) => r.status == JobStatus.published && r.customerId != 'user-ada',
    );
    behavior.currentUserId = 'user-ada';
    final provider = MockProviderRepository(db, behavior);
    expect(
      (await provider.watchNearbyRequests().first).map((r) => r.id),
      contains(open.id),
    );
    behavior.currentUserId = open.customerId;
    await safety.blockUser('user-ada');

    behavior.currentUserId = 'user-ada';
    expect(
      (await provider.watchNearbyRequests().first).map((r) => r.id),
      isNot(contains(open.id)),
    );
    await expectLater(
      provider.submitOffer(
        requestId: open.id,
        amount: const Money(300000, 'NGN'),
        idempotencyKey: 'k1',
      ),
      refusedAs('ERR_BLOCKED'),
    );
  });

  test(
    'a retried report is one report, and nobody reports themselves',
    () async {
      for (var i = 0; i < 2; i++) {
        await safety.reportUser(
          userId: 'provider-musa',
          requestId: job,
          reason: UserReportReason.underage,
          details: '  ',
          idempotencyKey: 'k1',
        );
      }
      final report = db.userReports.single;
      expect(report.reason.wire, 'underage');
      expect(report.details, isNull);
      await expectLater(
        safety.reportUser(
          userId: 'user-ada',
          requestId: job,
          reason: UserReportReason.other,
          idempotencyKey: 'k2',
        ),
        refusedAs(ErrorCodes.invalidArgument),
      );
      await expectLater(
        safety.blockUser('user-ada'),
        refusedAs(ErrorCodes.invalidArgument),
      );
    },
  );
}
