import 'dart:async';

import 'package:clock/clock.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

const String _me = 'tayo';

/// `jobs` and `requests` as the server would answer Tayo: a request only
/// once it is among [requests], which is what row security decides.
class _Gateway implements SupabaseGateway {
  _Gateway({required this.jobs, required this.requests});

  final List<Map<String, dynamic>> jobs;
  final List<Map<String, dynamic>> requests;
  final List<int> idsPerRead = <int>[];
  List<String>? topics;

  /// What `my_offer_requests` answers, null for a call that fails.
  List<Map<String, dynamic>>? errands = <Map<String, dynamic>>[];
  int errandReads = 0;

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    expect(function, 'my_offer_requests');
    errandReads++;
    return errands ?? (throw const AppError(ErrorCodes.network));
  }

  @override
  String? get currentAuthUserId => _me;

  @override
  Stream<T> streamRead<T>(
    Future<T> Function() read, {
    List<String> topics = const <String>[],
    Duration every = const Duration(seconds: 15),
  }) {
    this.topics = topics;
    return Stream<T>.fromFuture(read());
  }

  @override
  Future<List<Map<String, dynamic>>> selectWhereAny(
    String table,
    String columns, {
    required List<String> anyOf,
    required String value,
    required String orderBy,
    bool ascending = true,
    int? limit,
  }) async {
    expect(table, 'jobs');
    final rows = jobs.where((job) => anyOf.any((c) => job[c] == value)).toList()
      ..sort((a, b) => '${b[orderBy]}'.compareTo('${a[orderBy]}'));
    return limit == null ? rows : rows.take(limit).toList();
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
    expect((table, inColumn), ('requests', 'id'));
    idsPerRead.add(inValues!.length);
    return requests
        .where((r) => inValues.contains(r['id']))
        .where(
          (r) => ltValue == null || '${r[ltColumn]}'.compareTo('$ltValue') < 0,
        )
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _job(
  String id, {
  required String provider,
  String? worker,
  String? assignedAt = '2026-12-07T10:05:00Z',
  String? confirmedAt,
  String? settledAt,
  String createdAt = '2026-12-07T10:00:00Z',
}) => <String, dynamic>{
  'request_id': id,
  'provider_id': provider,
  'worker_id': worker,
  'agreed_amount_minor': 200000,
  'currency': 'NGN',
  'assigned_at': assignedAt,
  'confirmed_at': confirmedAt,
  'settled_at': settledAt,
  'created_at': createdAt,
};

/// A row of `my_offer_requests`.
Map<String, dynamic> _errand(String id, String status) => <String, dynamic>{
  'thread_id': 'thread-$id',
  'request_id': id,
  'category_key': 'shopping',
  'is_custom_category': false,
  'custom_category_label': null,
  'description': 'Errand $id',
  'urgency': 'standard',
  'pickup_approx_lat': 6.45,
  'pickup_approx_lng': 3.4,
  'has_destination': true,
  'scheduled_at': null,
  'item_float_minor': null,
  'currency': 'NGN',
  'request_status': status,
};

Map<String, dynamic> _request(
  Map<String, dynamic> job,
  String status, {
  String createdAt = '2026-12-07T09:00:00Z',
}) => <String, dynamic>{
  'id': job['request_id'],
  'customer_id': 'chidi',
  'is_custom_category': false,
  'description': 'Errand ${job['request_id']}',
  'urgency': 'standard',
  'status': status,
  'pickup_label': 'Opebi Road',
  'currency': 'NGN',
  'created_at': createdAt,
  'service_categories': <String, dynamic>{'key': 'shopping'},
  'jobs': <String, dynamic>{
    ...job,
    'agreed_amount_minor': 200000,
    'currency': 'NGN',
  },
};

void main() {
  final now = DateTime.utc(2026, 12, 8, 12);

  // V4: both lists asked only for jobs whose offer was theirs.
  group('a job a business handed to its worker', () {
    final handed = _job('handed', provider: 'bola', worker: _me);
    final done = _job(
      'handed-done',
      provider: 'bola',
      worker: _me,
      confirmedAt: '2026-11-20T10:00:00Z',
      settledAt: '2026-11-21T10:00:00Z',
    );
    // Theirs from the start: after the payment both columns name them.
    final own = _job(
      'own',
      provider: _me,
      worker: _me,
      createdAt: '2026-12-06T10:00:00Z',
    );
    final ownDone = _job(
      'own-done',
      provider: _me,
      worker: _me,
      confirmedAt: '2026-11-10T10:00:00Z',
      settledAt: '2026-11-11T10:00:00Z',
    );
    final somebodyElses = _job('other', provider: 'bola', worker: 'seun');
    late _Gateway gateway;

    setUp(() {
      gateway = _Gateway(
        jobs: <Map<String, dynamic>>[handed, done, own, ownDone, somebodyElses],
        requests: <Map<String, dynamic>>[
          _request(own, 'assigned', createdAt: '2026-12-06T09:00:00Z'),
          _request(handed, 'assigned'),
          _request(ownDone, 'closed', createdAt: '2026-11-09T10:00:00Z'),
          _request(done, 'closed', createdAt: '2026-11-19T10:00:00Z'),
          _request(somebodyElses, 'assigned'),
        ],
      );
    });

    test('is among their live jobs, and their own is there once', () async {
      final jobs = await withClock(
        Clock.fixed(now),
        () => SupabaseProviderRepository(gateway).watchMyJobs().first,
      );
      expect(jobs.map((j) => j.id), <String>['handed', 'own']);
      expect(jobs.first.isHandedTo(_me), isTrue);
      expect(jobs.last.isHandedTo(_me), isFalse);
      // The alert that a job was handed over also refreshes the open list.
      expect(gateway.topics, contains('user:$_me'));
    });

    test('is in their history once it is done', () async {
      final history = await withClock(
        Clock.fixed(now),
        () => SupabaseProviderRepository(gateway).getMyJobsHistory(),
      );
      expect(history.map((j) => j.id), <String>['handed-done', 'own-done']);
    });

    test('and the next page starts after the last one shown', () async {
      final page = await withClock(
        Clock.fixed(now),
        () =>
            SupabaseProviderRepository(gateway)
                .getMyJobsHistory(cursor: '2026-11-19T10:00:00Z'),
      );
      expect(page.map((j) => j.id), <String>['own-done']);
    });
  });

  // V12: the provider may read the request only once the customer has paid.
  group('an accepted job the customer has not paid for', () {
    final accepted = _job(
      'accepted',
      provider: _me,
      assignedAt: null,
      createdAt: '2026-12-08T11:00:00Z',
    );
    final paid = _job('paid', provider: _me, worker: _me);
    late _Gateway gateway;

    Future<List<JobRequest>> live(SupabaseProviderRepository repo) =>
        withClock(Clock.fixed(now), () => repo.watchMyJobs().first);

    setUp(() {
      gateway = _Gateway(
        jobs: <Map<String, dynamic>>[accepted, paid],
        requests: <Map<String, dynamic>>[_request(paid, 'assigned')],
      );
    });

    test('is listed with its price and without the address', () async {
      gateway.errands = <Map<String, dynamic>>[_errand('accepted', 'agreed')];
      final jobs = await live(SupabaseProviderRepository(gateway));
      expect(jobs.map((j) => j.id), <String>['accepted', 'paid']);
      final job = jobs.first;
      expect(job.status, JobStatus.agreed);
      expect(job.agreedPrice, const Money(200000, 'NGN'));
      expect(job.description, 'Errand accepted');
      expect(job.pickup.label, isEmpty);
      expect(job.destination, const PlaceRef(label: ''));
      expect(job.customerId, isEmpty);
    });

    test('is gone when the customer cancelled, and asked about once', () async {
      gateway.errands = <Map<String, dynamic>>[
        _errand('accepted', 'cancelled'),
      ];
      final repo = SupabaseProviderRepository(gateway);
      expect((await live(repo)).map((j) => j.id), <String>['paid']);
      expect((await live(repo)).map((j) => j.id), <String>['paid']);
      expect(gateway.errandReads, 1);
    });

    test('never keeps the paid ones back', () async {
      gateway.errands = null;
      final jobs = await live(SupabaseProviderRepository(gateway));
      expect(jobs.map((j) => j.id), <String>['paid']);
    });

    test('is read as any other once it is paid', () async {
      gateway
        ..errands = <Map<String, dynamic>>[_errand('accepted', 'agreed')]
        // Paid between the two reads: the request is there already.
        ..requests.add(
          _request(accepted, 'assigned', createdAt: '2026-12-08T10:00:00Z'),
        );
      final jobs = await live(SupabaseProviderRepository(gateway));
      expect(jobs.map((j) => j.id), <String>['accepted', 'paid']);
      expect(jobs.first.pickup.label, 'Opebi Road');
      expect(gateway.errandReads, 0);
    });
  });

  // A job confirmed more than a week ago was dropped from the live list
  // unread, and history leaves out what is still open: a dispute that took
  // staff longer than that was in neither.
  test(
    'a job is in one of the two lists, however long a dispute takes',
    () async {
      Map<String, dynamic> confirmed(String id, {String? settledAt}) => _job(
        id,
        provider: _me,
        worker: _me,
        confirmedAt: '2026-11-29T10:00:00Z',
        settledAt: settledAt,
      );
      final disputed = confirmed('disputed');
      final decided = confirmed('decided', settledAt: '2026-12-07T10:00:00Z');
      final receiptMissing = confirmed('receipt-missing');
      final repo = SupabaseProviderRepository(
        _Gateway(
          jobs: <Map<String, dynamic>>[disputed, decided, receiptMissing],
          requests: <Map<String, dynamic>>[
            _request(disputed, 'disputed'),
            _request(decided, 'settled'),
            _request(receiptMissing, 'confirmed'),
          ],
        ),
      );
      final live = await withClock(
        Clock.fixed(now),
        () => repo.watchMyJobs().first,
      );
      final history = await withClock(Clock.fixed(now), repo.getMyJobsHistory);
      expect(live.map((j) => j.id), <String>['disputed']);
      expect(history.map((j) => j.id), <String>['decided', 'receipt-missing']);
    },
  );

  test('a long history is read in pieces the server takes', () async {
    final jobs = <Map<String, dynamic>>[
      for (var i = 0; i < 250; i++)
        _job(
          'old$i',
          provider: _me,
          worker: _me,
          confirmedAt: '2026-10-01T10:00:00Z',
          settledAt: '2026-10-02T10:00:00Z',
        ),
    ];
    final gateway = _Gateway(
      jobs: jobs,
      requests: <Map<String, dynamic>>[
        for (final job in jobs) _request(job, 'closed'),
      ],
    );
    final repo = SupabaseProviderRepository(gateway);
    final history = await withClock(Clock.fixed(now), repo.getMyJobsHistory);
    expect(history, hasLength(20));
    expect(gateway.idsPerRead, <int>[100, 100, 50]);

    // None of them can be active, so the live list reads no request at all.
    gateway.idsPerRead.clear();
    final live = await withClock(
      Clock.fixed(now),
      () => repo.watchMyJobs().first,
    );
    expect(live, isEmpty);
    expect(gateway.idsPerRead, isEmpty);
  });
}
