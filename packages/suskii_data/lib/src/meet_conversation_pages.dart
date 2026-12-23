import 'dart:math' as math;

import 'package:suskii_domain/suskii_domain.dart';

/// The newest [limit] chats, read in as many pages as that takes: the server
/// answers a hundred at most, and goes on from the time of the last one.
Future<List<MeetConversation>> newestMeetConversations(
  MeetChatRepository chats,
  int limit,
) async {
  final page = math.min(limit, 100);
  final found = <String, MeetConversation>{};
  DateTime? before;
  while (found.length < limit) {
    final rows = await chats.conversations(before: before, limit: page);
    final had = found.length;
    for (final c in rows) {
      found.putIfAbsent(c.conversationId, () => c);
    }
    // One nobody has written in yet has no time to go on from. The last that
    // has one brings it again with the next page, where it counts once.
    before = rows.reversed.map((c) => c.lastMessage?.at).nonNulls.firstOrNull;
    if (rows.length < page || found.length == had || before == null) break;
  }
  return found.values.take(limit).toList();
}
