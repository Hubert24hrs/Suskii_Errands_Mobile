import 'dart:async';

import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// ChatRepository over Supabase: `send_message` (idempotent, moderation and
/// chat-window rules server-side); reads stream the `messages` table scoped
/// to the job's conversation. Read receipts derive from the other
/// participant's `message_reads` pointer (the wire has no per-message read
/// timestamp).
class SupabaseChatRepository implements ChatRepository {
  SupabaseChatRepository(this._gateway);

  final SupabaseGateway _gateway;

  /// The job of each message this device sent: its own chat looks again at
  /// once rather than at the next broadcast or tick.
  final StreamController<String> _sent = StreamController<String>.broadcast();

  static const String _columns =
      'id, conversation_id, sender_id, type, body, media_path, offer_id, '
      'location, created_at, conversations(request_id)';

  @override
  Stream<List<ChatMessage>> watchMessages(String jobId) {
    final topics = <String>['job:$jobId'];
    const every = Duration(seconds: 10);
    Stream<void> nudges() => _sent.stream.where((sent) => sent == jobId);
    StreamSubscription<Object?>? source;
    var emitted = false;
    late final StreamController<List<ChatMessage>> out;

    void emit(List<ChatMessage> messages) {
      emitted = true;
      out.add(messages);
    }

    // As the gateway's own polls: an error only before anything was shown,
    // and after that the last good list stands until the next tick.
    void fail(Object error, StackTrace stack) {
      if (!emitted) out.addError(error, stack);
    }

    void follow(String conversation) {
      source = _gateway
          .streamRows(
            'messages',
            filterColumn: 'conversation_id',
            filterValue: conversation,
            topics: topics,
            every: every,
            nudges: nudges(),
          )
          .asyncMap((rows) => _messages(jobId, conversation, rows))
          .listen(emit, onError: fail);
    }

    // The first send_message creates the conversation, so a chat opened
    // before anybody wrote has none yet: wait for it. Ending here left the
    // chat empty for both sides until the app restarted (device run
    // 2026-12-19). The subscriptions are held here rather than in an async*
    // body because an async* generator sees a cancel only at its next yield,
    // and a quiet chat never yields: closing it would not stop its poll.
    out = StreamController<List<ChatMessage>>(
      onListen: () {
        source = _gateway
            .refreshes(topics: topics, every: every, nudges: nudges())
            .asyncMap((_) => _conversationId(jobId))
            .listen((conversation) {
              if (conversation == null) {
                if (!emitted) emit(const <ChatMessage>[]);
                return;
              }
              unawaited(source?.cancel());
              follow(conversation);
            }, onError: fail);
      },
      onCancel: () => source?.cancel(),
    );
    return out.stream;
  }

  Future<List<ChatMessage>> _messages(
    String jobId,
    String conversation,
    List<Map<String, dynamic>> rows,
  ) async {
    final read = await _otherReadPointer(conversation);
    final messages = <ChatMessage>[
      for (final row in rows)
        chatMessageFromRow(row, jobId: jobId, readAt: _readAtFor(row, read)),
    ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return List<ChatMessage>.unmodifiable(messages);
  }

  @override
  Future<ChatMessage> sendMessage({
    required String jobId,
    required ChatMessageType type,
    required String idempotencyKey,
    String? text,
    String? mediaPath,
    GeoPoint? location,
  }) async {
    // Returns the new message's id (bigint — opaque string on the entity).
    final id = await _gateway.rpc('send_message', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_request_id': jobId,
      'p_body': text,
      'p_type': chatMessageTypeToWire(type),
      'p_media_path': mediaPath,
      'p_lat': location?.latitude,
      'p_lng': location?.longitude,
    });
    _sent.add(jobId);
    final rows = await _gateway.selectList(
      'messages',
      _columns,
      column: 'id',
      value: SupabaseGateway.asId(id),
    );
    return chatMessageFromRow(rows.first, jobId: jobId);
  }

  @override
  Future<void> markMessagesRead(String jobId) async {
    final conversation = await _conversationId(jobId);
    if (conversation == null) return;
    final rows = await _gateway.selectList(
      'messages',
      'id',
      column: 'conversation_id',
      value: conversation,
      orderBy: 'id',
      ascending: false,
      limit: 1,
    );
    if (rows.isEmpty) return;
    await _gateway.rpc('mark_read', <String, Object?>{
      'p_request_id': jobId,
      // Opaque: a bigint id can exceed what a JSON number holds exactly.
      'p_last_message_id': SupabaseGateway.asId(rows.first['id']),
    });
  }

  Future<String?> _conversationId(String jobId) async {
    final row = await _gateway.selectSingle(
      'conversations',
      'id',
      column: 'request_id',
      value: jobId,
    );
    return row == null ? null : SupabaseGateway.asId(row['id']);
  }

  /// The other participant's (last_read_message_id, read_at), or null.
  Future<(int, DateTime)?> _otherReadPointer(String conversationId) async {
    final rows = await _gateway.selectList(
      'message_reads',
      'user_id, last_read_message_id, read_at',
      column: 'conversation_id',
      value: conversationId,
    );
    final myId = _gateway.currentAuthUserId;
    for (final row in rows) {
      if (row['user_id'] != myId) {
        return (
          SupabaseGateway.asMinorUnits(row['last_read_message_id']),
          SupabaseGateway.asTimestamp(row['read_at']),
        );
      }
    }
    return null;
  }

  /// A message reads as read when the other participant's pointer has passed
  /// it; the pointer's read_at stands in for a per-message timestamp.
  DateTime? _readAtFor(Map<String, dynamic> row, (int, DateTime)? pointer) {
    if (pointer == null) return null;
    final (lastRead, readAt) = pointer;
    return SupabaseGateway.asMinorUnits(row['id']) <= lastRead ? readAt : null;
  }
}
