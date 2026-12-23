// ignore_for_file: invalid_annotation_target

import 'package:freezed_annotation/freezed_annotation.dart';

part 'meet_state.freezed.dart';
part 'meet_state.g.dart';

/// Suskii Meet v5 (ADR-0026). Every Meet entity parses the contracts/v1 wire
/// shape directly (snake_case keys, `fromJson`), so the Supabase repositories
/// and the mocks share one decoder and the authored fixtures in
/// `contracts/v1/fixtures/meet` can be loaded as they are.
///
/// The only person id a client ever holds is a Meet profile id (D15), never
/// an auth uid.

/// The Meet features `meet_get_state().features` can list (design §3.3). A
/// name the app does not know is kept as a string and ignored.
enum MeetFeature {
  discovery('discovery'),
  nearby('nearby'),
  chat('chat'),
  statuses('statuses'),
  games('games'),
  photoVerification('photo_verification'),

  /// M2: the VIP subscription can be offered (`meet.vip`).
  vip('vip');

  const MeetFeature(this.wire);
  final String wire;
}

enum MeetEligibility {
  @JsonValue('none')
  none,
  @JsonValue('eligible')
  eligible,

  /// Under 18 at check-in. Answered for 30 days after the refusal, then
  /// [none] again, which offers the date once more. Until a new check-in
  /// passes nothing in Meet opens.
  @JsonValue('refused')
  refused,

  /// A barred device or a revoked eligibility. No reason is ever given.
  @JsonValue('unavailable')
  unavailable,
}

enum MeetProfileStatus {
  @JsonValue('draft')
  draft,

  /// Photos submitted, none approved yet.
  @JsonValue('pending_review')
  pendingReview,
  @JsonValue('active')
  active,

  /// Allowed by the `meet_profiles.status` CHECK and handled by the
  /// close-matches trigger, though no function writes it yet. Also what a
  /// status this build does not know parses as: not active, so the profile
  /// is treated as unusable rather than failing the whole of
  /// `meet_get_state`.
  @JsonValue('removed')
  removed,
}

/// What the profile still lacks, in the order the server lists it.
enum MeetCompletenessStep {
  @JsonValue('photo')
  photo,
  @JsonValue('area')
  area,
  @JsonValue('bio')
  bio,
  @JsonValue('interests')
  interests,
  @JsonValue('prompt')
  prompt,
}

/// A temporary limit on one kind of action (`meet_restrictions.scope`).
enum MeetRestrictionScope {
  @JsonValue('messages')
  messages,
  @JsonValue('new_conversations')
  newConversations,
  @JsonValue('likes')
  likes,
  @JsonValue('statuses')
  statuses,
  @JsonValue('reach')
  reach,
  @JsonValue('all')
  all,
}

@freezed
abstract class MeetGuidelines with _$MeetGuidelines {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetGuidelines({
    required int requiredVersion,
    int? acceptedVersion,
    String? url,
  }) = _MeetGuidelines;

  const MeetGuidelines._();

  factory MeetGuidelines.fromJson(Map<String, dynamic> json) =>
      _$MeetGuidelinesFromJson(json);

  /// A new version was published and the person has not accepted it: every
  /// Meet function but the ways out answers ERR_MEET_GUIDELINES_OUTDATED.
  bool get outdated =>
      acceptedVersion == null || acceptedVersion! < requiredVersion;
}

/// The caller's own profile as `meet_get_state` summarises it.
@freezed
abstract class MeetProfileSummary with _$MeetProfileSummary {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetProfileSummary({
    required String id,
    @JsonKey(unknownEnumValue: MeetProfileStatus.removed)
    required MeetProfileStatus status,
    required bool discoverable,
    required bool paused,
    required bool verified,
    required bool held,
    @Default(<MeetCompletenessStep>[]) List<MeetCompletenessStep> completeness,
  }) = _MeetProfileSummary;

  factory MeetProfileSummary.fromJson(Map<String, dynamic> json) =>
      _$MeetProfileSummaryFromJson(json);
}

@freezed
abstract class MeetRestriction with _$MeetRestriction {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetRestriction({
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    MeetRestrictionScope? scope,
    required DateTime endsAt,
  }) = _MeetRestriction;

  factory MeetRestriction.fromJson(Map<String, dynamic> json) =>
      _$MeetRestrictionFromJson(json);
}

/// A suspension from Meet. [endsAt] null is permanent.
@freezed
abstract class MeetSuspension with _$MeetSuspension {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetSuspension({DateTime? endsAt}) = _MeetSuspension;

  factory MeetSuspension.fromJson(Map<String, dynamic> json) =>
      _$MeetSuspensionFromJson(json);
}

/// Badge counts for the Meet shell. [requests] are the message requests that
/// wait for an answer.
@freezed
abstract class MeetUnread with _$MeetUnread {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetUnread({
    @Default(0) int chats,
    @Default(0) int likes,
    @Default(0) int matches,
    @Default(0) int requests,
  }) = _MeetUnread;

  factory MeetUnread.fromJson(Map<String, dynamic> json) =>
      _$MeetUnreadFromJson(json);
}

/// `meet_get_state()`: everything the router needs to decide where `/meet`
/// goes. With [v5] false the app shows today's meet-ups page, unchanged.
@freezed
abstract class MeetState with _$MeetState {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetState({
    required bool v5,
    @Default(<String>[]) List<String> features,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    MeetEligibility? eligibility,
    MeetGuidelines? guidelines,
    MeetProfileSummary? profile,
    @Default(<MeetRestriction>[]) List<MeetRestriction> restrictions,
    MeetSuspension? suspension,
    MeetUnread? unread,
  }) = _MeetState;

  const MeetState._();

  factory MeetState.fromJson(Map<String, dynamic> json) =>
      _$MeetStateFromJson(json);

  /// Meet v5 is off for this person: the legacy meet-ups page.
  static const MeetState off = MeetState(v5: false);

  bool has(MeetFeature feature) => v5 && features.contains(feature.wire);

  bool get suspended => suspension != null;

  /// The end of the restriction on [scope] (or on everything) still running
  /// at [now], or null.
  DateTime? restrictedUntil(MeetRestrictionScope scope, DateTime now) {
    DateTime? until;
    for (final r in restrictions) {
      if ((r.scope == scope || r.scope == MeetRestrictionScope.all) &&
          r.endsAt.isAfter(now) &&
          (until == null || r.endsAt.isAfter(until))) {
        until = r.endsAt;
      }
    }
    return until;
  }
}

enum MeetCheckInStatus {
  @JsonValue('eligible')
  eligible,

  /// Under 18, or another try within 30 days of that answer, whatever date it
  /// names. The app shows a calm page.
  @JsonValue('refused')
  refused,
  @JsonValue('unavailable')
  unavailable,
}

/// `meet_check_in` answers a refusal rather than raising it (D24): raising
/// would roll back the record that the refusal exists to keep.
@freezed
abstract class MeetCheckInResult with _$MeetCheckInResult {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetCheckInResult({
    required MeetCheckInStatus status,
    int? age,
  }) = _MeetCheckInResult;

  factory MeetCheckInResult.fromJson(Map<String, dynamic> json) =>
      _$MeetCheckInResultFromJson(json);
}
