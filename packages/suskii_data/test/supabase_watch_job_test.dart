import 'dart:async';

import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// One errand as row security answers a reader: nothing while it is closed to
/// them. Like the real one, the stream says so once, and then only changes.
class _Gateway implements SupabaseGateway {
  final StreamController<List<Map<String, dynamic>>> _rows =
      StreamController<List<Map<String, dynamic>>>();
  Map<String, dynamic>? _row;

  Future<void> answers(String? status) async {
    _row = status == null
        ? null
        : <String, dynamic>{
            'id': 'job-1',
            'customer_id': 'chidi',
            'is_custom_category': false,
            'description': 'Buy rice and oil',
            'urgency': 'standard',
            'status': status,
            'pickup_label': 'Opebi Road',
            'currency': 'NGN',
            'created_at': '2026-12-07T09:00:00Z',
            'service_categories': <String, dynamic>{'key': 'shopping'},
          };
    _rows.add(<Map<String, dynamic>>[?_row]);
    await pumpEventQueue();
  }

  @override
  Stream<List<Map<String, dynamic>>> streamRows(
    String table, {
    String columns = '*',
    String? filterColumn,
    Object? filterValue,
    List<String> topics = const <String>[],
    Duration every = const Duration(seconds: 15),
    Stream<void>? nudges,
  }) {
    expect((table, filterColumn, filterValue), ('requests', 'id', 'job-1'));
    return _rows.stream;
  }

  @override
  Future<Map<String, dynamic>?> selectSingle(
    String table,
    String columns, {
    required String column,
    required Object value,
  }) async => _row;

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
    expect(table, 'request_media');
    return const <Map<String, dynamic>>[];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 28b: an errand closed to its reader said nothing at all, so the page that
/// waited for it stayed grey.
void main() {
  late _Gateway gateway;
  late List<Object> heard;
  late bool ended;
  late StreamSubscription<JobRequest> watching;

  setUp(() {
    gateway = _Gateway();
    heard = <Object>[];
    ended = false;
    watching = SupabaseRequestRepository(gateway)
        .watchJob('job-1')
        .listen(
          (job) => heard.add(job.status),
          onError: (Object error) => heard.add((error as AppError).code),
          onDone: () => ended = true,
        );
  });

  tearDown(() => watching.cancel());

  test('a closed errand is said to be, and opens on the same stream', () async {
    await gateway.answers(null);
    expect(heard, <Object>[ErrorCodes.requestNotFound]);
    expect(ended, isFalse);

    await gateway.answers('assigned');
    await gateway.answers('en_route');
    expect(heard, <Object>[
      ErrorCodes.requestNotFound,
      JobStatus.assigned,
      JobStatus.enRoute,
    ]);
  });

  test('one that was shown keeps its last state when it closes', () async {
    await gateway.answers('assigned');
    await gateway.answers(null);
    expect(heard, <Object>[JobStatus.assigned]);
    expect(ended, isFalse);
  });
}
