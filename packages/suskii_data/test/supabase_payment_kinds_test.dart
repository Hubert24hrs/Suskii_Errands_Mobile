import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// The payments of one job, as the table holds them.
class _Gateway implements SupabaseGateway {
  _Gateway(this.rows);

  final List<Map<String, dynamic>> rows;
  List<Object>? askedKinds;

  @override
  Stream<List<Map<String, dynamic>>> streamRows(
    String table, {
    String columns = '*',
    String? filterColumn,
    Object? filterValue,
    List<String> topics = const <String>[],
    Duration every = const Duration(seconds: 15),
    Stream<void>? nudges,
  }) => Stream<List<Map<String, dynamic>>>.value(
    List<Map<String, dynamic>>.of(rows),
  );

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
    askedKinds = inValues;
    return <Map<String, dynamic>>[
      for (final row in rows.reversed)
        if (inValues == null || inValues.contains(row['kind'])) row,
    ].take(limit ?? rows.length).toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _payment(String id, String kind, String createdAt) =>
    <String, dynamic>{
      'id': id,
      'request_id': 'r1',
      'amount_minor': 100,
      'currency': 'NGN',
      'method': 'card',
      'status': 'pending',
      'created_at': createdAt,
      'kind': kind,
    };

void main() {
  // A top-up approved, then a tip left before the top-up was paid.
  final rows = <Map<String, dynamic>>[
    _payment('p-job', 'job', '2026-12-15T09:00:00Z'),
    _payment('p-top', 'float_top_up', '2026-12-15T10:00:00Z'),
    _payment('p-tip', 'tip', '2026-12-15T11:00:00Z'),
  ];

  test('the payment page never takes a tip for the job charge', () async {
    final payment = await SupabasePaymentRepository(_Gateway(rows))
        .watchPaymentForJob('r1')
        .first;
    expect(payment!.id, 'p-top');
    expect(payment.kind, PaymentKind.floatTopUp);
  });

  test('nor does the one-off read', () async {
    final gateway = _Gateway(rows);
    final payment = await SupabasePaymentRepository(gateway)
        .getPaymentForJob('r1');
    expect(payment!.id, 'p-top');
    expect(gateway.askedKinds, <Object>['job', 'float_top_up']);
  });

  test('only a tip is no charge at all', () async {
    final payment = await SupabasePaymentRepository(
      _Gateway(<Map<String, dynamic>>[rows.last]),
    ).watchPaymentForJob('r1').first;
    expect(payment, isNull);
  });
}
