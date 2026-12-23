import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

typedef _Stream = ({
  String table,
  String columns,
  String? filterColumn,
  Object? filterValue,
  List<String> topics,
});

/// `sos_incidents` as the signed-in [uid] reads it, and the RPCs called.
class _Gateway implements SupabaseGateway {
  _Gateway({
    this.uid = 'u1',
    this.rows = const <Map<String, dynamic>>[],
    this.answers,
  });

  /// What the RPCs answer, one after the other; `s1` where none is given.
  final List<Object?>? answers;

  final String? uid;
  final List<Map<String, dynamic>> rows;
  final List<(String, String?, Object?, String?, List<Object>?)> lists =
      <(String, String?, Object?, String?, List<Object>?)>[];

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
    lists.add((table, column, value, inColumn, inValues));
    return rows;
  }

  final List<_Stream> streams = <_Stream>[];
  final List<(String, Map<String, Object?>)> calls =
      <(String, Map<String, Object?>)>[];

  @override
  String? get currentAuthUserId => uid;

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
    streams.add((
      table: table,
      columns: columns,
      filterColumn: filterColumn,
      filterValue: filterValue,
      topics: topics,
    ));
    return Stream<List<Map<String, dynamic>>>.value(
      rows.map(Map<String, dynamic>.from).toList(),
    );
  }

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    calls.add((function, args));
    return answers == null ? 's1' : answers!.removeAt(0);
  }

  @override
  Future<Map<String, dynamic>?> selectSingle(
    String table,
    String columns, {
    required String column,
    required Object value,
  }) async => _row('s1', 'u1', 'open', '2026-12-20T09:00:00Z');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _row(
  String id,
  String raisedBy,
  String status,
  String at,
) => <String, dynamic>{
  'id': id,
  'request_id': 'r1',
  'raised_by': raisedBy,
  'point': null,
  'status': status,
  'trusted_contacts_notified': 0,
  'created_at': at,
  'resolved_at': null,
};

void main() {
  // B15: the server's functions existed and nothing in the app called them.
  group('reporting and blocking', () {
    test(
      'a report names the person, the errand and a code staff know',
      () async {
        final gateway = _Gateway();
        await SupabaseSafetyRepository(gateway).reportUser(
          userId: 'u2',
          requestId: 'r1',
          reason: UserReportReason.childSafety,
          details: 'What happened.',
          idempotencyKey: 'k1',
        );
        final (function, args) = gateway.calls.single;
        expect(function, 'report_user');
        expect(args, <String, Object?>{
          'p_idempotency_key': 'k1',
          'p_reason_code': 'child_safety',
          'p_subject_user_id': 'u2',
          'p_request_id': 'r1',
          'p_details': 'What happened.',
        });
      },
    );

    test('every reason is one the console has words for', () {
      expect(UserReportReason.values.map((r) => r.wire), <String>[
        'threat_or_violence',
        'offline_safety',
        'harassment',
        'sexual_content',
        'scam_or_money_request',
        'fake_or_impersonation',
        'hate',
        'underage',
        'child_safety',
        'other',
      ]);
    });

    test('a block and its undoing', () async {
      final gateway = _Gateway();
      final safety = SupabaseSafetyRepository(gateway);
      await safety.blockUser('u2', reason: UserReportReason.harassment);
      await safety.unblockUser('u2');
      expect(gateway.calls.first.$1, 'block_user');
      expect(gateway.calls.first.$2, <String, Object?>{
        'p_user_id': 'u2',
        'p_reason_code': 'harassment',
      });
      expect(gateway.calls.last.$1, 'unblock_user');
      expect(gateway.calls.last.$2, <String, Object?>{'p_user_id': 'u2'});
    });

    test("whether somebody is blocked is read from one's own blocks", () async {
      final gateway = _Gateway(
        rows: <Map<String, dynamic>>[
          <String, dynamic>{'blocked_id': 'u2'},
        ],
      );
      expect(await SupabaseSafetyRepository(gateway).hasBlocked('u2'), isTrue);
      final (table, column, value, inColumn, inValues) = gateway.lists.single;
      expect((table, column, value), ('blocks', 'blocker_id', 'u1'));
      expect(inColumn, 'blocked_id');
      expect(inValues, <Object>['u2']);
      expect(
        await SupabaseSafetyRepository(_Gateway()).hasBlocked('u2'),
        isFalse,
      );
    });
  });

  group('watching an alert', () {
    test("refreshes on the raiser's own topic, never the job's", () async {
      final gateway = _Gateway();
      await SupabaseSafetyRepository(gateway).watchActiveSos('r1').first;
      final stream = gateway.streams.single;
      expect(stream.table, 'sos_incidents');
      expect(stream.filterColumn, 'request_id');
      expect(stream.filterValue, 'r1');
      expect(stream.columns, contains('raised_by'));
      expect(stream.topics, <String>['user:u1']);
    });

    test("shows the person's own open alert and not the other "
        "participant's", () async {
      final gateway = _Gateway(
        rows: <Map<String, dynamic>>[
          _row('s-theirs', 'u2', 'open', '2026-12-20T10:00:00Z'),
          _row('s-mine', 'u1', 'acknowledged', '2026-12-20T09:00:00Z'),
        ],
      );
      final alert = await SupabaseSafetyRepository(gateway)
          .watchActiveSos('r1')
          .first;
      expect(alert?.id, 's-mine');
      expect(alert?.status, SosStatus.active);
    });

    test("another person's alert alone is no alert", () async {
      final gateway = _Gateway(
        rows: <Map<String, dynamic>>[
          _row('s-theirs', 'u2', 'open', '2026-12-20T10:00:00Z'),
        ],
      );
      expect(
        await SupabaseSafetyRepository(gateway).watchActiveSos('r1').first,
        isNull,
      );
    });

    test('a closed alert is no alert', () async {
      final gateway = _Gateway(
        rows: <Map<String, dynamic>>[
          _row('s-old', 'u1', 'false_alarm', '2026-12-20T09:00:00Z'),
        ],
      );
      expect(
        await SupabaseSafetyRepository(gateway).watchActiveSos('r1').first,
        isNull,
      );
    });

    test('signed out: no topic and no alert', () async {
      final gateway = _Gateway(
        uid: null,
        rows: <Map<String, dynamic>>[
          _row('s-theirs', 'u2', 'open', '2026-12-20T10:00:00Z'),
        ],
      );
      expect(
        await SupabaseSafetyRepository(gateway).watchActiveSos('r1').first,
        isNull,
      );
      expect(gateway.streams.single.topics, isEmpty);
    });
  });

  group('raising an alert', () {
    test('sends the position with the key and the errand', () async {
      final gateway = _Gateway();
      final alert = await SupabaseSafetyRepository(gateway).triggerSos(
        jobId: 'r1',
        idempotencyKey: 'k1',
        location: const GeoPoint(latitude: 6.45, longitude: 3.39),
      );
      expect(alert.id, 's1');
      final (function, args) = gateway.calls.single;
      expect(function, 'raise_sos');
      expect(args, <String, Object?>{
        'p_idempotency_key': 'k1',
        'p_request_id': 'r1',
        'p_lat': 6.45,
        'p_lng': 3.39,
      });
    });

    test('a position that is no place on Earth is not sent', () async {
      for (final impossible in <GeoPoint>[
        const GeoPoint(latitude: 6.45, longitude: 183.39),
        const GeoPoint(latitude: -96.45, longitude: 3.39),
        const GeoPoint(latitude: double.nan, longitude: 3.39),
      ]) {
        final gateway = _Gateway();
        await SupabaseSafetyRepository(
          gateway,
        ).triggerSos(jobId: 'r1', idempotencyKey: 'k1', location: impossible);
        final (_, args) = gateway.calls.single;
        expect(args['p_lat'], isNull, reason: '$impossible');
        expect(args['p_lng'], isNull, reason: '$impossible');
      }
    });
  });

  group('sharing a trip', () {
    Map<String, Object?> share(String id, {String? token, String? url}) =>
        <String, Object?>{
          'share_id': id,
          'token': token,
          'url': url,
          'expires_at': '2026-12-22T14:30:00Z',
        };

    test('a link whose answer was lost is made again, once, with a new '
        'key', () async {
      final gateway = _Gateway(
        answers: <Object?>[
          share('lost'),
          share('new', token: 't', url: 'https://x.example/en/trip#t'),
        ],
      );
      final result = await SupabaseSafetyRepository(gateway)
          .createTripShareLink('r1', idempotencyKey: 'k1');
      expect(result.id, 'new');
      expect(result.url, 'https://x.example/en/trip#t');
      final keys = gateway.calls.map((c) => c.$2['p_idempotency_key']).toList();
      expect(keys, hasLength(2));
      expect(keys.toSet(), hasLength(2));
    });

    test('without an address for the page there is no link, and it is asked '
        'for once', () async {
      final gateway = _Gateway(answers: <Object?>[share('s', token: 't')]);
      await expectLater(
        SupabaseSafetyRepository(gateway)
            .createTripShareLink('r1', idempotencyKey: 'k1'),
        throwsA(isA<AppError>()),
      );
      expect(gateway.calls, hasLength(1));
    });

    test('stopping names the link', () async {
      final gateway = _Gateway(answers: <Object?>[true]);
      await SupabaseSafetyRepository(gateway).stopTripShare('s1');
      expect(gateway.calls.single.$1, 'revoke_trip_share');
      expect(gateway.calls.single.$2, <String, Object?>{'p_share_id': 's1'});
    });
  });
}
