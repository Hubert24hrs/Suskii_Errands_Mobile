import 'dart:async';

import 'package:suskii_data/suskii_data.dart';
import 'package:test/test.dart';

/// `meet_conversations` over [chats], newest first, as the server answers it:
/// a hundred rows at most, and with `p_before` only those last active before.
class _Gateway implements SupabaseGateway {
  _Gateway(this.chats);

  /// Id, when it was last active, and whether anybody has written in it.
  final List<(String, DateTime, bool)> chats;
  final List<Map<String, Object?>> asked = <Map<String, Object?>>[];

  @override
  String? get currentAuthUserId => 'u1';

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    expect(function, 'meet_conversations');
    asked.add(args);
    final limit = args['p_limit']! as int;
    expect(limit, inInclusiveRange(1, 100));
    final before = DateTime.tryParse(args['p_before'] as String? ?? '');
    return <Map<String, Object?>>[
      for (final (id, at, written)
          in chats
              .where((c) => before == null || c.$2.isBefore(before))
              .take(limit))
        <String, Object?>{
          'conversation_id': id,
          'profile': <String, Object?>{'profile_id': 'p-$id', 'first_name': id},
          'status': 'open',
          'origin': 'match',
          'last_message': written
              ? <String, Object?>{
                  'id': 1,
                  'from_me': false,
                  'kind': 'text',
                  'preview': 'Hello',
                  'at': at.toIso8601String(),
                }
              : null,
          'unread': 0,
          'match_expires_at': null,
        },
    ];
  }

  @override
  Stream<void> refreshes({
    List<String> topics = const <String>[],
    Duration every = const Duration(seconds: 15),
    Stream<void>? nudges,
  }) => Stream<void>.value(null);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// [n] chats a minute apart, `c1` the newest. The ones in [quiet] are empty.
List<(String, DateTime, bool)> _chats(int n, {Set<int> quiet = const {}}) =>
    <(String, DateTime, bool)>[
      for (var i = 1; i <= n; i++)
        (
          'c$i',
          DateTime.utc(2026, 12, 20).subtract(Duration(minutes: i)),
          !quiet.contains(i),
        ),
    ];

Future<List<String>> _ids(_Gateway gateway, int limit) async => <String>[
  for (final c in await SupabaseMeetChatRepository(
    gateway,
  ).watchConversations(limit: limit).first)
    c.conversationId,
];

/// The list of chats asks for more as it is scrolled (finding M8); the server
/// takes no more than a hundred at a time.
void main() {
  List<String> upTo(int n) => <String>[for (var i = 1; i <= n; i++) 'c$i'];

  test('thirty are one read, as before', () async {
    final gateway = _Gateway(_chats(80));
    expect(await _ids(gateway, 30), upTo(30));
    expect(gateway.asked, hasLength(1));
    expect(gateway.asked.single['p_limit'], 30);
  });

  test('more than a hundred come in pages, in order and once each', () async {
    final gateway = _Gateway(_chats(250));
    expect(await _ids(gateway, 240), upTo(240));
    expect(gateway.asked, hasLength(3));
  });

  test('it stops where the chats do', () async {
    final gateway = _Gateway(_chats(130));
    expect(await _ids(gateway, 300), upTo(130));
    expect(gateway.asked, hasLength(2));
  });

  test(
    'empty chats at the end of a page are neither lost nor doubled',
    () async {
      // They carry no time to go on from.
      final gateway = _Gateway(_chats(150, quiet: <int>{98, 99, 100}));
      expect(await _ids(gateway, 150), upTo(150));
    },
  );

  test('nobody yet', () async {
    final gateway = _Gateway(_chats(0));
    expect(await _ids(gateway, 60), isEmpty);
    expect(gateway.asked, hasLength(1));
  });
}
