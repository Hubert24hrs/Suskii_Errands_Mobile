// ignore_for_file: invalid_annotation_target

import 'package:freezed_annotation/freezed_annotation.dart';

import 'discovery.dart';

part 'meet_chat.freezed.dart';
part 'meet_chat.g.dart';

/// Meet chat is text and lone emoji only (D4): no images, voice notes or
/// links. `game` messages carry `{round_id}` and are drawn as a game card.
enum MeetMessageKind {
  @JsonValue('text')
  text,
  @JsonValue('emoji')
  emoji,
  @JsonValue('game')
  game,
  @JsonValue('system')
  system,
  @JsonValue('flirt')
  flirt,
  @JsonValue('call')
  call,
}

enum MeetConversationStatus {
  @JsonValue('open')
  open,
  @JsonValue('closed')
  closed,
}

/// The six free reactions (D8: never a gift in a chat). The server stores
/// the red heart with its variation selector.
const List<String> kMeetReactionEmoji = <String>[
  '\u{2764}\u{FE0F}',
  '\u{1F602}',
  '\u{1F525}',
  '\u{1F62E}',
  '\u{1F622}',
  '\u{1F44D}',
];

/// The quick replies on the match screen (§6.3), sent as `emoji` messages.
const List<String> kMeetQuickReplies = <String>[
  '\u{1F44B}',
  '\u{1F609}',
  '\u{2764}\u{FE0F}',
  '\u{1F60D}',
];

@freezed
abstract class MeetLastMessage with _$MeetLastMessage {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetLastMessage({
    required int id,
    required bool fromMe,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    MeetMessageKind? kind,

    /// At most 80 characters; null for a removed message or a game card.
    String? preview,
    required DateTime at,
  }) = _MeetLastMessage;

  factory MeetLastMessage.fromJson(Map<String, dynamic> json) =>
      _$MeetLastMessageFromJson(json);
}

/// A row of `meet_conversations()`. Only open conversations are listed.
@freezed
abstract class MeetConversation with _$MeetConversation {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetConversation({
    required String conversationId,
    required MeetCardLite profile,
    required MeetConversationStatus status,

    /// `match`, or `reach` (an accepted request, M2).
    @Default('match') String origin,
    MeetLastMessage? lastMessage,
    @Default(0) int unread,

    /// Set while the match is pending: the 24-hour ring.
    DateTime? matchExpiresAt,
  }) = _MeetConversation;

  factory MeetConversation.fromJson(Map<String, dynamic> json) =>
      _$MeetConversationFromJson(json);
}

/// A row of `meet_ended_chats()`: a chat the member was in and can no longer
/// open, with the other one's last message. A report from it names that
/// message, as `meet_message`.
@freezed
abstract class MeetEndedChat with _$MeetEndedChat {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetEndedChat({
    required String conversationId,
    required String profileId,

    /// Null once they have deleted their Meet profile.
    String? firstName,
    required DateTime endedAt,
    required int messageId,

    /// At most 80 characters; null for anything but words and an emoji.
    String? preview,
  }) = _MeetEndedChat;

  factory MeetEndedChat.fromJson(Map<String, dynamic> json) =>
      _$MeetEndedChatFromJson(json);
}

@freezed
abstract class MeetReaction with _$MeetReaction {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetReaction({required String emoji, required bool fromMe}) =
      _MeetReaction;

  factory MeetReaction.fromJson(Map<String, dynamic> json) =>
      _$MeetReactionFromJson(json);
}

/// A message. Ids are bigints on the server, small enough to stay exact as
/// a Dart (and JavaScript) number.
@freezed
abstract class MeetMessage with _$MeetMessage {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetMessage({
    required int id,
    required bool fromMe,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    MeetMessageKind? kind,

    /// Null once [removed] (a moderation decision): draw "Message removed".
    String? body,
    @Default(<String, dynamic>{}) Map<String, dynamic> payload,
    @Default(<MeetReaction>[]) List<MeetReaction> reactions,
    required DateTime createdAt,
    @Default(false) bool removed,
  }) = _MeetMessage;

  const MeetMessage._();

  factory MeetMessage.fromJson(Map<String, dynamic> json) =>
      _$MeetMessageFromJson(json);

  /// The round a `game` message opens.
  String? get roundId => payload['round_id'] as String?;
}

/// How many messages one page of a chat holds. A page with fewer reaches back
/// to the first one.
const int kMeetMessagePage = 50;

/// A page of messages, newest first, and how far the other person has read
/// (null when they keep read receipts off).
@immutable
class MeetMessagePage {
  const MeetMessagePage({required this.messages, this.peerLastReadId});

  final List<MeetMessage> messages;
  final int? peerLastReadId;
}

enum MeetSendStatus {
  @JsonValue('sent')
  sent,

  /// Not delivered (the contact filter, D2): keep the draft, draw no
  /// bubble, show the safety banner for [MeetSendResult.reason].
  @JsonValue('blocked')
  blocked,
}

/// `meet_send_message`. A refusal is a status, never an exception (D24):
/// the strike it records must survive.
@freezed
abstract class MeetSendResult with _$MeetSendResult {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetSendResult({
    required MeetSendStatus status,
    int? messageId,

    /// For a block: the category (`contact`, `solicitation`, `scam`,
    /// `sexual`, `underage`, `harassment`, `not_allowed`). For a sent
    /// message: `platform` when it named a platform on its own, which earns
    /// the keep-it-on-Suskii tip.
    String? reason,

    /// The composer is disabled until then (third strike in a day).
    DateTime? restrictedUntil,
  }) = _MeetSendResult;

  const MeetSendResult._();

  factory MeetSendResult.fromJson(Map<String, dynamic> json) =>
      _$MeetSendResultFromJson(json);

  bool get delivered => status == MeetSendStatus.sent;
}

/// A typing indicator from the other member (`meet.typing`). Never stored;
/// hide it about 6 s after the last one.
@immutable
class MeetTyping {
  const MeetTyping({required this.profileId, required this.at});

  final String profileId;
  final DateTime at;
}
