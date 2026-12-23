import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// Records the read and answers with [rows].
class _Gateway implements SupabaseGateway {
  _Gateway(this.rows);

  final List<Map<String, dynamic>> rows;
  final List<Map<String, Object?>> reads = <Map<String, Object?>>[];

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
    reads.add(<String, Object?>{
      'table': table,
      'column': column,
      'value': value,
      'orderBy': orderBy,
      'ascending': ascending,
    });
    return rows;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What the safety team wrote to somebody about their own Meet account
/// (finding M7).
void main() {
  test('Supabase: only the notices about the Meet account, newest first, '
      'as text keys', () async {
    final gateway = _Gateway(<Map<String, dynamic>>[
      <String, dynamic>{
        'id': 9,
        'kind': 'meet_account',
        'title_key': 'notification.meet.warning.title',
        'body_key': 'notification.meet.warning.body',
        'deep_link': '/meet/me',
        'read_at': null,
        'created_at': '2026-12-20T09:00:00Z',
      },
    ]);
    final notices = await SupabaseMeetSafetyRepository(gateway)
        .accountNotices();
    expect(gateway.reads.single, <String, Object?>{
      'table': 'notifications',
      'column': 'kind',
      'value': 'meet_account',
      'orderBy': 'id',
      'ascending': false,
    });
    final notice = notices.single;
    expect(notice.id, '9');
    expect(notice.title, 'notification.meet.warning.title');
    expect(notice.body, 'notification.meet.warning.body');
    expect(notice.read, isFalse);
  });

  test('the mock gives only your own, newest first', () async {
    AppNotification notice(int id) => AppNotification(
      id: '$id',
      kind: 'meet_account',
      title: 'notification.meet.warning.title',
      body: 'notification.meet.warning.body',
      read: false,
      createdAt: DateTime.utc(2026, 12, id),
    );
    final db = MockDatabase()..meet.v5 = true;
    final behavior = MockBehavior(latency: Duration.zero);
    db.meet.accountNotices[behavior.currentUserId] = <AppNotification>[
      notice(1),
      notice(2),
    ];
    db.meet.accountNotices['user-somebody-else'] = <AppNotification>[notice(3)];
    final notices = await MockMeetSafetyRepository(
      db,
      behavior,
    ).accountNotices();
    expect(<String>[for (final n in notices) n.id], <String>['2', '1']);
  });
}
