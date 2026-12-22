import 'package:suskii_data/suskii_data.dart';
import 'package:test/test.dart';

/// Answers `meet_ended_chats` with [rows], as the server does.
class _Gateway implements SupabaseGateway {
  _Gateway(this.rows);

  final List<Map<String, dynamic>> rows;
  final List<String> called = <String>[];

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    called.add(function);
    return rows;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('the ended chats are read as the server gives them', () async {
    final gateway = _Gateway(<Map<String, dynamic>>[
      <String, dynamic>{
        'conversation_id': 'c-1',
        'profile_id': 'p-1',
        'first_name': 'Kofi',
        'ended_at': '2026-12-20T09:00:00Z',
        'message_id': 41,
        'preview': 'Haha',
      },
      // The profile was deleted, and the last thing was a game card.
      <String, dynamic>{
        'conversation_id': 'c-2',
        'profile_id': 'p-2',
        'first_name': null,
        'ended_at': '2026-12-19T09:00:00Z',
        'message_id': 7,
        'preview': null,
      },
    ]);
    final chats = await SupabaseMeetSafetyRepository(gateway).endedChats();
    expect(gateway.called, <String>['meet_ended_chats']);
    expect(chats.map((c) => c.firstName), <String?>['Kofi', null]);
    expect(chats.first.messageId, 41);
    expect(chats.first.preview, 'Haha');
    expect(chats.first.endedAt, DateTime.utc(2026, 12, 20, 9));
    expect(chats.last.profileId, 'p-2');
    expect(chats.last.preview, isNull);
  });
}
