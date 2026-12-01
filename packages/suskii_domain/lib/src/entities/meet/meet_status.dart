// ignore_for_file: invalid_annotation_target

import 'package:freezed_annotation/freezed_annotation.dart';

import 'discovery.dart';

part 'meet_status.freezed.dart';
part 'meet_status.g.dart';

/// 24-hour statuses. Never a feed (D13): the audience is the poster's
/// matches, or matches plus people who liked them.
enum StatusKind {
  text('text'),

  /// Photo-verified profiles only; reviewed by a person before it is shown.
  photo('photo');

  const StatusKind(this.wire);
  final String wire;
}

enum StatusAudience {
  @JsonValue('matches')
  matches('matches'),
  @JsonValue('matches_and_admirers')
  matchesAndAdmirers('matches_and_admirers');

  const StatusAudience(this.wire);
  final String wire;
}

enum StatusState {
  @JsonValue('processing')
  processing,

  /// Held for a person: "waiting for review".
  @JsonValue('pending_review')
  pendingReview,
  @JsonValue('live')
  live,
  @JsonValue('removed')
  removed,
  @JsonValue('expired')
  expired,
}

/// The eight text-status backgrounds (`g1` … `g8`).
const List<String> kStatusBackgrounds = <String>[
  'g1',
  'g2',
  'g3',
  'g4',
  'g5',
  'g6',
  'g7',
  'g8',
];

@freezed
abstract class MeetStatusItem with _$MeetStatusItem {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetStatusItem({
    required String id,
    required StatusKind kind,
    String? body,
    String? backgroundKey,
    String? mediaPath,
    String? thumbPath,
    required DateTime expiresAt,
    @Default(false) bool seen,

    /// Own statuses only.
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    StatusState? state,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    StatusAudience? audience,

    /// Own statuses only: "Seen by N".
    int? viewCount,
  }) = _MeetStatusItem;

  factory MeetStatusItem.fromJson(Map<String, dynamic> json) =>
      _$MeetStatusItemFromJson(json);
}

/// One ring in the story row: own first, then unseen, then seen.
@freezed
abstract class StatusRingEntry with _$StatusRingEntry {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory StatusRingEntry({
    required MeetCardLite profile,
    required bool isMe,
    @Default(<MeetStatusItem>[]) List<MeetStatusItem> statuses,
  }) = _StatusRingEntry;

  const StatusRingEntry._();

  factory StatusRingEntry.fromJson(Map<String, dynamic> json) =>
      _$StatusRingEntryFromJson(json);

  bool get allSeen => statuses.every((s) => s.seen);
}

@freezed
abstract class MeetStatusPostResult with _$MeetStatusPostResult {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetStatusPostResult({
    required String statusId,
    required StatusState state,
  }) = _MeetStatusPostResult;

  factory MeetStatusPostResult.fromJson(Map<String, dynamic> json) =>
      _$MeetStatusPostResultFromJson(json);
}

/// Somebody who viewed the poster's status. Only matches and super-interest
/// senders are named, so never imply this is everybody.
@immutable
class MeetStatusViewer {
  const MeetStatusViewer({required this.profile, required this.viewedAt});

  final MeetCardLite profile;
  final DateTime viewedAt;
}

/// A text status to post. Photo statuses carry the two inbox paths instead.
@immutable
class MeetStatusDraft {
  const MeetStatusDraft.text({
    required String this.body,
    required String this.backgroundKey,
    this.audience = StatusAudience.matches,
  }) : kind = StatusKind.text,
       inboxPath = null,
       thumbInboxPath = null;

  const MeetStatusDraft.photo({
    required String this.inboxPath,
    required String this.thumbInboxPath,
    this.body,
    this.audience = StatusAudience.matches,
  }) : kind = StatusKind.photo,
       backgroundKey = null;

  final StatusKind kind;
  final String? body;
  final String? backgroundKey;
  final String? inboxPath;
  final String? thumbInboxPath;
  final StatusAudience audience;
}
