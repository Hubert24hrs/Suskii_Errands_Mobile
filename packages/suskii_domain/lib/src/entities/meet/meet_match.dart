// ignore_for_file: invalid_annotation_target

import 'package:freezed_annotation/freezed_annotation.dart';

import 'discovery.dart';

part 'meet_match.freezed.dart';
part 'meet_match.g.dart';

/// `contracts/v1/state-machines/meet_match.json`. Expired and closed matches
/// are never returned: they simply disappear.
enum MeetMatchStatus {
  /// Nobody has written yet; [MeetMatch.expiresAt] counts down 24 hours.
  @JsonValue('pending')
  pending,

  /// The first message was delivered; the timer no longer means anything.
  @JsonValue('active')
  active,
}

@freezed
abstract class MeetMatch with _$MeetMatch {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetMatch({
    required String matchId,
    String? conversationId,
    required MeetCardLite profile,
    required MeetMatchStatus status,
    required DateTime expiresAt,
    @Default(false) bool engaged,
  }) = _MeetMatch;

  const MeetMatch._();

  factory MeetMatch.fromJson(Map<String, dynamic> json) =>
      _$MeetMatchFromJson(json);

  /// The draining ring is drawn only while pending; never extend the timer
  /// on the client.
  bool get counting => status == MeetMatchStatus.pending;

  /// Time left at [now], clamped at zero. Meaningless once [engaged].
  Duration remainingAt(DateTime now) {
    final left = expiresAt.difference(now);
    return left.isNegative ? Duration.zero : left;
  }
}
