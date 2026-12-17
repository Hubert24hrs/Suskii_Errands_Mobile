import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// The three tables behind a job's goods money, and the RPCs that write it.
class _Gateway implements SupabaseGateway {
  _Gateway(this.tables);

  final Map<String, Map<String, dynamic>?> tables;
  final List<(String, Map<String, Object?>, bool)> calls =
      <(String, Map<String, Object?>, bool)>[];
  Object? answer;

  @override
  String? get currentAuthUserId => 'u1';

  @override
  Stream<void> refreshes({
    List<String> topics = const <String>[],
    Duration every = const Duration(seconds: 15),
    Stream<void>? nudges,
  }) => Stream<void>.value(null);

  @override
  Future<Map<String, dynamic>?> selectSingle(
    String table,
    String columns, {
    required String column,
    required Object value,
  }) async => tables[table];

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    calls.add((function, args, keepNulls));
    return answer;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const request = <String, dynamic>{
    'id': 'r1',
    'item_float_minor': 900000,
    'currency': 'NGN',
  };

  group('reading', () {
    test('no float, no goods money', () async {
      final gateway = _Gateway(<String, Map<String, dynamic>?>{
        'requests': <String, dynamic>{...request, 'item_float_minor': null},
      });
      expect(
        await SupabaseItemFloatRepository(gateway).watchItemFloat('r1').first,
        isNull,
      );
    });

    test('the float, the receipt and a top-up', () async {
      final gateway = _Gateway(<String, Map<String, dynamic>?>{
        'requests': request,
        'jobs': <String, dynamic>{
          'request_id': 'r1',
          'currency': 'NGN',
          'item_float_spent_minor': 900000,
          'item_float_receipt_path': 'r1/a.jpg',
          'item_float_approved_at': null,
          'item_float_released_minor': null,
          'completed_at': '2026-12-15T10:00:00Z',
        },
        'float_top_ups': <String, dynamic>{
          'id': 't1',
          'request_id': 'r1',
          'float_minor': 900000,
          'spent_minor': 1200000,
          'amount_minor': 300000,
          'currency': 'NGN',
          'receipt_path': 'r1/b.jpg',
          'status': 'declined',
          'payment_id': null,
          'respond_by': '2026-12-16T10:00:00Z',
          'responded_at': '2026-12-15T11:00:00Z',
          'paid_at': null,
          'created_at': '2026-12-15T10:00:00Z',
        },
      });
      final goods = (await SupabaseItemFloatRepository(gateway)
          .watchItemFloat('r1')
          .first)!;
      expect(goods.float, const Money(900000, 'NGN'));
      expect(goods.spent, const Money(900000, 'NGN'));
      expect(goods.receiptPath, 'r1/a.jpg');
      expect(goods.completedAt, DateTime.utc(2026, 12, 15, 10));
      expect(goods.isReleased, isFalse);
      expect(goods.awaitingApproval, isTrue);
      final topUp = goods.topUp!;
      expect(topUp.amount, const Money(300000, 'NGN'));
      expect(topUp.status, FloatTopUpStatus.declined);
      expect(topUp.endedUnpaid, isTrue);
    });
  });

  group('writing', () {
    test('a receipt passes its amount and its path', () async {
      final gateway = _Gateway(const <String, Map<String, dynamic>?>{});
      await SupabaseItemFloatRepository(gateway).submitReceipt(
        jobId: 'r1',
        spent: const Money(500000, 'NGN'),
        receiptPath: 'r1/a.jpg',
        idempotencyKey: 'k1',
      );
      final (name, args, _) = gateway.calls.single;
      expect(name, 'submit_float_receipt');
      expect(args, <String, Object?>{
        'p_idempotency_key': 'k1',
        'p_request_id': 'r1',
        'p_spent_minor': 500000,
        'p_storage_path': 'r1/a.jpg',
      });
    });

    test('a receipt of nothing sends its null path', () async {
      final gateway = _Gateway(const <String, Map<String, dynamic>?>{});
      await SupabaseItemFloatRepository(gateway).submitReceipt(
        jobId: 'r1',
        spent: const Money(0, 'NGN'),
        receiptPath: null,
        idempotencyKey: 'k1',
      );
      final (_, args, keepNulls) = gateway.calls.single;
      // p_storage_path has no default: omitted, no function would match.
      expect(args.containsKey('p_storage_path'), isTrue);
      expect(args['p_storage_path'], isNull);
      expect(keepNulls, isTrue);
    });

    test('approve, top-up and the answer to one', () async {
      final gateway = _Gateway(const <String, Map<String, dynamic>?>{});
      final repo = SupabaseItemFloatRepository(gateway);
      await repo.approveReceipt('r1', idempotencyKey: 'k1');
      gateway.answer = 't1';
      final id = await repo.requestTopUp(
        jobId: 'r1',
        spent: const Money(1200000, 'NGN'),
        receiptPath: 'r1/b.jpg',
        idempotencyKey: 'k2',
      );
      expect(id, 't1');
      gateway.answer = null;
      expect(
        await repo.respondToTopUp(
          topUpId: 't1',
          approve: false,
          idempotencyKey: 'k3',
        ),
        isNull,
      );
      expect(gateway.calls.map((c) => c.$1), <String>[
        'approve_float_receipt',
        'request_float_top_up',
        'respond_float_top_up',
      ]);
      expect(gateway.calls[1].$2['p_receipt_path'], 'r1/b.jpg');
      expect(gateway.calls[2].$2['p_approve'], isFalse);
    });
  });

  group('mappers', () {
    test('payment kinds', () {
      expect(paymentKindFromWire('float_top_up'), PaymentKind.floatTopUp);
      expect(paymentKindFromWire('tip'), PaymentKind.tip);
      expect(paymentKindFromWire(null), PaymentKind.job);
    });

    test('a remote config number, or the fallback', () {
      expect(positiveConfigInt(48, fallback: 24), 48);
      expect(positiveConfigInt('12', fallback: 24), 12);
      expect(positiveConfigInt(0, fallback: 24), 24);
      expect(positiveConfigInt(null, fallback: 24), 24);
    });
  });
}
