// ignore_for_file: invalid_annotation_target

import 'package:freezed_annotation/freezed_annotation.dart';

import 'meet_profile.dart';

part 'discovery.freezed.dart';
part 'discovery.g.dart';

/// Distance is only ever a band (D21, §8.6): never metres, never a position,
/// never a sort key.
enum DistanceBand {
  @JsonValue('under_5')
  under5('under_5'),
  @JsonValue('5_10')
  fiveToTen('5_10'),
  @JsonValue('10_25')
  tenToTwentyFive('10_25'),
  @JsonValue('25_50')
  twentyFiveToFifty('25_50'),
  @JsonValue('over_50')
  over50('over_50');

  const DistanceBand(this.wire);
  final String wire;
}

/// Activity, never presence (D20): there is no "online now".
enum ActivityBand {
  @JsonValue('today')
  today,
  @JsonValue('this_week')
  thisWeek,
}

/// A card tag (a subset of these). "Popular" never carries a number.
enum MeetCardTag {
  newHere('new_here'),
  popular('popular'),
  verified('verified');

  const MeetCardTag(this.wire);
  final String wire;
}

/// An approved photo as another person sees it. Paths are object names in
/// the private `meet-media` bucket, read through the authenticated endpoint;
/// never URLs (§2.7).
@freezed
abstract class MeetPhotoRef with _$MeetPhotoRef {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetPhotoRef({
    required String photoId,
    String? path,
    required String thumbPath,
    int? w,
    int? h,
  }) = _MeetPhotoRef;

  factory MeetPhotoRef.fromJson(Map<String, dynamic> json) =>
      _$MeetPhotoRefFromJson(json);
}

@freezed
abstract class MeetPromptAnswer with _$MeetPromptAnswer {
  const factory MeetPromptAnswer({
    required String key,
    required String answer,
  }) = _MeetPromptAnswer;

  factory MeetPromptAnswer.fromJson(Map<String, dynamic> json) =>
      _$MeetPromptAnswerFromJson(json);
}

/// Today's question as somebody answered it, shown only once the viewer has
/// answered too.
@freezed
abstract class DailyAnswer with _$DailyAnswer {
  const factory DailyAnswer({required String prompt, required String answer}) =
      _DailyAnswer;

  factory DailyAnswer.fromJson(Map<String, dynamic> json) =>
      _$DailyAnswerFromJson(json);
}

/// A full card: `meet_daily_set()` rows and `meet_get_profile()`.
@freezed
abstract class DiscoveryCard with _$DiscoveryCard {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory DiscoveryCard({
    required String profileId,
    required String firstName,
    int? age,

    /// Null unless the owner chose to show it.
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    MeetGender? gender,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    MeetIntent? intent,
    String? bio,
    @Default(<String>[]) List<String> interests,
    @Default(<String>[]) List<String> sharedInterests,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    DistanceBand? distanceBand,
    String? areaLabel,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    ActivityBand? active,
    @Default(<MeetPhotoRef>[]) List<MeetPhotoRef> photos,
    @Default(<MeetPromptAnswer>[]) List<MeetPromptAnswer> prompts,
    DailyAnswer? dailyAnswer,
    @Default(false) bool verified,
    @Default(<String>[]) List<String> tags,

    /// They sent a super interest. A plain like is never shown on a card.
    @Default(false) bool superInterestFromThem,
  }) = _DiscoveryCard;

  const DiscoveryCard._();

  factory DiscoveryCard.fromJson(Map<String, dynamic> json) =>
      _$DiscoveryCardFromJson(json);

  bool hasTag(MeetCardTag tag) => tags.contains(tag.wire);
}

/// The small card used in lists (matches, chats, likes, Nearby). Nearby adds
/// [distanceBand], [areaLabel] and [active].
@freezed
abstract class MeetCardLite with _$MeetCardLite {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetCardLite({
    required String profileId,
    required String firstName,
    int? age,
    @Default(false) bool verified,
    MeetPhotoRef? photo,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    DistanceBand? distanceBand,
    String? areaLabel,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    ActivityBand? active,
  }) = _MeetCardLite;

  factory MeetCardLite.fromJson(Map<String, dynamic> json) =>
      _$MeetCardLiteFromJson(json);
}

/// One `meet_nearby()` call. Each call returns people not yet shown today,
/// so keep earlier pages; once the day's cap is reached [cards] is empty and
/// [refreshesAt] says when it resets.
@immutable
class NearbyPage {
  const NearbyPage({required this.cards, this.refreshesAt});

  final List<MeetCardLite> cards;
  final DateTime? refreshesAt;

  bool get capped => refreshesAt != null;
}

enum SwipeAction {
  like('like'),
  pass('pass');

  const SwipeAction(this.wire);
  final String wire;
}

enum LikeKind {
  like('like'),
  superInterest('super_interest');

  const LikeKind(this.wire);
  final String wire;
}

/// `meet_swipe`. A like that completes a pair opens a pending match with a
/// 24-hour timer and its conversation.
@freezed
abstract class SwipeResult with _$SwipeResult {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory SwipeResult({
    required bool matched,
    String? matchId,
    String? conversationId,
    DateTime? expiresAt,
  }) = _SwipeResult;

  factory SwipeResult.fromJson(Map<String, dynamic> json) =>
      _$SwipeResultFromJson(json);
}

enum SignalKind {
  /// To anybody the caller may see.
  wink('wink'),

  /// To a match or conversation partner only.
  poke('poke');

  const SignalKind(this.wire);
  final String wire;
}

@freezed
abstract class SignalResult with _$SignalResult {
  const factory SignalResult({required int remaining}) = _SignalResult;

  factory SignalResult.fromJson(Map<String, dynamic> json) =>
      _$SignalResultFromJson(json);
}

/// `meet_likes_summary()`. Likers are counted, never named (M2 reveals
/// them); super interests and winks name their senders. "Viewed you" is a
/// count only (D14).
@freezed
abstract class LikesSummary with _$LikesSummary {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory LikesSummary({
    @Default(0) int likesCount,
    @Default(<MeetCardLite>[]) List<MeetCardLite> superInterests,
    @Default(<MeetCardLite>[]) List<MeetCardLite> winks,
    @Default(0) int viewsToday,
  }) = _LikesSummary;

  factory LikesSummary.fromJson(Map<String, dynamic> json) =>
      _$LikesSummaryFromJson(json);
}
