import 'package:clock/clock.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// `requests` as PostgREST would serve it: newest first, strictly before the
/// cursor, at most `limit` rows.
class _Gateway implements SupabaseGateway {
  _Gateway(this.rows);

  final List<Map<String, dynamic>> rows;
  final List<int?> limits = <int?>[];

  @override
  String? get currentAuthUserId => 'c1';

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
    limits.add(limit);
    final out =
        rows
            .where((r) => inValues!.contains(r['status']))
            .where(
              (r) =>
                  ltValue == null ||
                  (r['created_at'] as String).compareTo(ltValue as String) < 0,
            )
            .toList()
          ..sort(
            (a, b) => (b['created_at'] as String).compareTo(
              a['created_at'] as String,
            ),
          );
    return limit == null ? out : out.take(limit).toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _row(
  String id,
  String status,
  String createdAt, {
  String? confirmedAt,
  String customer = 'c1',
  Object? jobs,
}) => <String, dynamic>{
  'id': id,
  'customer_id': customer,
  'is_custom_category': false,
  'description': 'Errand $id',
  'urgency': 'standard',
  'status': status,
  'pickup_label': 'Opebi Road',
  'currency': 'NGN',
  'created_at': createdAt,
  'service_categories': <String, dynamic>{'key': 'shopping'},
  if (confirmedAt != null)
    'jobs': <String, dynamic>{
      'provider_id': 'p1',
      'agreed_amount_minor': 200000,
      'currency': 'NGN',
      'confirmed_at': confirmedAt,
    },
  'jobs': ?jobs,
};

Map<String, dynamic> _job({required String provider, String? worker}) =>
    <String, dynamic>{
      'provider_id': provider,
      'worker_id': worker,
      'agreed_amount_minor': 200000,
      'currency': 'NGN',
      'confirmed_at': null,
    };

void main() {
  final now = DateTime.utc(2026, 12, 8, 12);

  test("history drops last week's finished jobs before the page limit", () {
    // Three finished this week (still among the active ones), newer than
    // the two cancelled a month ago that belong in history.
    final gateway = _Gateway(<Map<String, dynamic>>[
      for (var i = 0; i < 3; i++)
        _row(
          'recent$i',
          'confirmed',
          '2026-12-0${5 + i}T10:00:00Z',
          confirmedAt: '2026-12-0${5 + i}T12:00:00Z',
        ),
      _row('old0', 'cancelled', '2026-11-02T10:00:00Z'),
      _row('old1', 'cancelled', '2026-11-01T10:00:00Z'),
    ]);
    return withClock(Clock.fixed(now), () async {
      final history = await SupabaseRequestRepository(gateway)
          .getMyRequestHistory(limit: 2);
      expect(history.map((JobRequest r) => r.id), <String>['old0', 'old1']);
      // Every read is still bounded by the page size.
      expect(gateway.limits, everyElement(2));
    });
  });

  // C10: the server lets the provider of a job read its request, for good.
  test('the jobs a person does for others are not among their requests', () {
    final gateway = _Gateway(<Map<String, dynamic>>[
      _row(
        'mine',
        'in_progress',
        '2026-12-07T10:00:00Z',
        jobs: _job(provider: 'p1'),
      ),
      _row(
        'for-chidi',
        'in_progress',
        '2026-12-06T10:00:00Z',
        customer: 'c2',
        jobs: _job(provider: 'c1'),
      ),
      _row(
        'handed-to-me',
        'assigned',
        '2026-12-05T10:00:00Z',
        customer: 'c2',
        jobs: <Object?>[_job(provider: 'p1', worker: 'c1')],
      ),
      // Placed for the business by a colleague.
      _row('our-business', 'published', '2026-12-04T10:00:00Z', customer: 'c3'),
    ]);
    return withClock(Clock.fixed(now), () async {
      final active = await SupabaseRequestRepository(gateway).getMyActiveJobs();
      expect(active.map((JobRequest r) => r.id), <String>[
        'mine',
        'our-business',
      ]);
    });
  });

  test('history skips them without coming up short', () {
    final gateway = _Gateway(<Map<String, dynamic>>[
      for (var i = 0; i < 4; i++)
        _row(
          'for-others$i',
          'closed',
          '2026-11-1${9 - i}T10:00:00Z',
          customer: 'c2',
          jobs: _job(provider: 'c1'),
        ),
      _row('old0', 'cancelled', '2026-11-02T10:00:00Z'),
      _row('old1', 'cancelled', '2026-11-01T10:00:00Z'),
    ]);
    return withClock(Clock.fixed(now), () async {
      final history = await SupabaseRequestRepository(gateway)
          .getMyRequestHistory(limit: 2);
      expect(history.map((JobRequest r) => r.id), <String>['old0', 'old1']);
    });
  });

  test('a short page from the server ends the read', () {
    final gateway = _Gateway(<Map<String, dynamic>>[
      _row('old0', 'cancelled', '2026-11-02T10:00:00Z'),
    ]);
    return withClock(Clock.fixed(now), () async {
      final history = await SupabaseRequestRepository(gateway)
          .getMyRequestHistory();
      expect(history.map((JobRequest r) => r.id), <String>['old0']);
      expect(gateway.limits, hasLength(1));
    });
  });
}
