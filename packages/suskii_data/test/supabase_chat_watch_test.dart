import 'dart:async';

import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// A job whose conversation does not exist until the first `send_message`,
/// as on the server; [pings] stands in for a broadcast on `job:job-1`.
class _Gateway implements SupabaseGateway {
  String? conversation;
  final List<Map<String, dynamic>> messages = <Map<String, dynamic>>[];
  final StreamController<void> pings = StreamController<void>.broadcast();
  final List<List<String>> joined = <List<String>>[];
  int left = 0;

  void write(String sender, String body) {
    conversation ??= 'conv-1';
    messages.add(<String, dynamic>{
      'id': messages.length + 1,
      'conversation_id': conversation,
      'sender_id': sender,
      'type': 'text',
      'body': body,
      'media_path': null,
      'offer_id': null,
      'location': null,
      'created_at': '2026-12-19T23:0${messages.length}:00Z',
      'conversations': <String, dynamic>{'request_id': 'job-1'},
    });
  }

  @override
  String? get currentAuthUserId => 'customer';

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    expect(function, 'send_message');
    expect(args['p_request_id'], 'job-1');
    write('customer', args['p_body']! as String);
    return messages.length;
  }

  @override
  Future<Map<String, dynamic>?> selectSingle(
    String table,
    String columns, {
    required String column,
    required Object value,
  }) async {
    expect((table, column, value), ('conversations', 'request_id', 'job-1'));
    return conversation == null ? null : <String, dynamic>{'id': conversation};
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
    if (table == 'message_reads') return const <Map<String, dynamic>>[];
    expect(table, 'messages');
    return <Map<String, dynamic>>[
      for (final m in messages)
        if ('${m[column]}' == '$value') m,
    ];
  }

  // Like the real one: a tick at once, then one per broadcast or nudge.
  @override
  Stream<void> refreshes({
    List<String> topics = const <String>[],
    Duration every = const Duration(seconds: 15),
    Stream<void>? nudges,
  }) {
    joined.add(topics);
    final subs = <StreamSubscription<void>>[];
    late final StreamController<void> controller;
    controller = StreamController<void>(
      onListen: () {
        controller.add(null);
        subs
          ..add(pings.stream.listen(controller.add))
          ..add((nudges ?? const Stream<void>.empty()).listen(controller.add));
      },
      onCancel: () async {
        left++;
        for (final sub in subs) {
          await sub.cancel();
        }
      },
    );
    return controller.stream;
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
    expect((table, filterColumn), ('messages', 'conversation_id'));
    return refreshes(topics: topics, every: every, nudges: nudges).map(
      (_) => <Map<String, dynamic>>[
        for (final m in messages)
          if (m['conversation_id'] == filterValue) m,
      ],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Gateway gateway;
  late SupabaseChatRepository repository;
  late List<List<String?>> seen;
  late bool ended;
  late StreamSubscription<List<ChatMessage>> watching;

  setUp(() async {
    gateway = _Gateway();
    repository = SupabaseChatRepository(gateway);
    seen = <List<String?>>[];
    ended = false;
    watching = repository
        .watchMessages('job-1')
        .listen(
          (messages) => seen.add(<String?>[for (final m in messages) m.text]),
          onDone: () => ended = true,
        );
    await pumpEventQueue();
  });

  tearDown(() => watching.cancel());

  // Device run 2026-12-19: the stream ended after one empty list, so a chat
  // opened before the first message stayed empty until the app restarted.
  test('a chat opened before anybody wrote shows the first message', () async {
    expect(seen, <List<String?>>[<String?>[]]);
    expect(ended, isFalse);

    gateway
      ..write('provider', 'On my way')
      ..pings.add(null);
    await pumpEventQueue();

    expect(seen.last, <String?>['On my way']);
    expect(gateway.joined.every((t) => t.single == 'job:job-1'), isTrue);
  });

  test('the sender sees their own first message without a broadcast', () async {
    await repository.sendMessage(
      jobId: 'job-1',
      type: ChatMessageType.text,
      idempotencyKey: 'k-1',
      text: 'The parcel is at gate 2',
    );
    await pumpEventQueue();

    expect(seen.last, <String?>['The parcel is at gate 2']);
  });

  test('closing a chat that is still waiting stops listening', () async {
    await watching.cancel();
    await pumpEventQueue();

    expect(gateway.left, 1);
    expect(ended, isFalse);
  });
}
