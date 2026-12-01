// ignore_for_file: invalid_annotation_target

import 'package:freezed_annotation/freezed_annotation.dart';

import 'meet_state.dart';

part 'meet_profile.freezed.dart';
part 'meet_profile.g.dart';

/// What somebody is on Meet for. There are no orientation labels (D5).
enum MeetIntent {
  @JsonValue('love')
  love,
  @JsonValue('friendship')
  friendship,
  @JsonValue('hangout')
  hangout,

  /// "Open to see": shown under Everyone in the filters.
  @JsonValue('open')
  open,
}

/// Optional and hidden by default (D5, §8.7). Never shown unless the owner
/// turns `show_gender` on.
enum MeetGender {
  @JsonValue('woman')
  woman,
  @JsonValue('man')
  man,
}

/// "Show me": filters what the owner sees, never who sees them, and is never
/// displayed or readable by staff (D5).
enum Seeking {
  @JsonValue('women')
  women,
  @JsonValue('men')
  men,
  @JsonValue('everyone')
  everyone,
}

enum MeetPhotoStatus {
  @JsonValue('processing')
  processing,

  /// Stored and waiting for a person (every photo is approved first, D3).
  @JsonValue('pending_review')
  pendingReview,
  @JsonValue('approved')
  approved,
  @JsonValue('rejected')
  rejected,
  @JsonValue('removed')
  removed,

  /// The file could not be used; [MeetOwnPhoto.failureReason] says why.
  @JsonValue('failed')
  failed,
}

/// The approximate area (a ~5 km cell, never a position; §8.6).
@freezed
abstract class MeetArea with _$MeetArea {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetArea({String? label, String? cityCode, DateTime? setAt}) =
      _MeetArea;

  factory MeetArea.fromJson(Map<String, dynamic> json) =>
      _$MeetAreaFromJson(json);
}

/// The caller's own profile (`meet_get_my_profile().profile`,
/// `meet_save_profile`). Gender is the owner's own value, whatever
/// [showGender] says.
@freezed
abstract class MeetOwnProfile with _$MeetOwnProfile {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetOwnProfile({
    required String id,
    String? firstName,
    String? bio,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    MeetIntent? intent,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
    MeetGender? gender,
    @Default(false) bool showGender,
    @Default(<String>[]) List<String> interests,
    MeetArea? area,
    required MeetProfileStatus status,
    @Default(false) bool discoverable,
    @Default(false) bool paused,
    @Default(false) bool verified,
    @Default(false) bool held,
    String? textModeration,
    @Default(<MeetCompletenessStep>[]) List<MeetCompletenessStep> completeness,
    int? version,
  }) = _MeetOwnProfile;

  factory MeetOwnProfile.fromJson(Map<String, dynamic> json) =>
      _$MeetOwnProfileFromJson(json);
}

/// One of the owner's photos in any state. Only the owner sees anything but
/// [MeetPhotoStatus.approved].
@freezed
abstract class MeetOwnPhoto with _$MeetOwnPhoto {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetOwnPhoto({
    required String id,
    required int position,
    required MeetPhotoStatus status,

    /// A person's decision (`not_a_person`, `explicit`, …). An under-18
    /// appearance arrives as `other`: naming it would say what was noticed.
    String? reasonCode,

    /// Why the file itself failed (`bad_type`, `too_large`, …).
    String? failureReason,
    String? mediaPath,
    String? thumbPath,
  }) = _MeetOwnPhoto;

  factory MeetOwnPhoto.fromJson(Map<String, dynamic> json) =>
      _$MeetOwnPhotoFromJson(json);
}

@freezed
abstract class MeetOwnPrompt with _$MeetOwnPrompt {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetOwnPrompt({
    required String id,
    required String promptKey,
    required String answer,
    required int position,

    /// `clean` or `held` (waiting for a person; shown to nobody else).
    required String moderation,
  }) = _MeetOwnPrompt;

  factory MeetOwnPrompt.fromJson(Map<String, dynamic> json) =>
      _$MeetOwnPromptFromJson(json);
}

/// The distance bands a person may choose as their maximum (km).
const List<int> kMeetMaxBandKm = <int>[5, 10, 25, 50, 100];

@freezed
abstract class MeetDiscoveryPrefs with _$MeetDiscoveryPrefs {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetDiscoveryPrefs({
    @Default(Seeking.everyone) Seeking seeking,
    @Default(18) int ageMin,
    @Default(60) int ageMax,
    @Default(50) int maxBandKm,
    @Default(<MeetIntent>[]) List<MeetIntent> intents,
  }) = _MeetDiscoveryPrefs;

  factory MeetDiscoveryPrefs.fromJson(Map<String, dynamic> json) =>
      _$MeetDiscoveryPrefsFromJson(json);
}

/// The free safety controls (D6). M2 adds incognito and friends, which need
/// a card.
@freezed
abstract class MeetPrivacy with _$MeetPrivacy {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetPrivacy({
    @Default(true) bool hideFromErrandContacts,
    @Default(false) bool showGender,
    @Default(true) bool readReceipts,
  }) = _MeetPrivacy;

  factory MeetPrivacy.fromJson(Map<String, dynamic> json) =>
      _$MeetPrivacyFromJson(json);
}

/// The interest and prompt keys to offer. Their labels are l10n keys
/// (`meetInterest_<key>`, `meetPrompt_<key>`).
@freezed
abstract class MeetCatalogue with _$MeetCatalogue {
  const factory MeetCatalogue({
    @Default(<String>[]) List<String> interests,
    @Default(<String>[]) List<String> prompts,
  }) = _MeetCatalogue;

  factory MeetCatalogue.fromJson(Map<String, dynamic> json) =>
      _$MeetCatalogueFromJson(json);
}

/// `meet_get_my_profile()`. [profile] is null before onboarding starts.
@freezed
abstract class MeetMyProfile with _$MeetMyProfile {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetMyProfile({
    MeetOwnProfile? profile,
    @Default(<MeetOwnPhoto>[]) List<MeetOwnPhoto> photos,
    @Default(<MeetOwnPrompt>[]) List<MeetOwnPrompt> prompts,
    @Default(MeetDiscoveryPrefs()) MeetDiscoveryPrefs prefs,
    @Default(MeetPrivacy()) MeetPrivacy privacy,
    @Default(MeetCatalogue()) MeetCatalogue catalogue,
  }) = _MeetMyProfile;

  factory MeetMyProfile.fromJson(Map<String, dynamic> json) =>
      _$MeetMyProfileFromJson(json);
}

/// What `meet_save_profile` changes. A null field is left alone on the
/// server; to clear the gender send [MeetProfileDraft.clearGender].
@immutable
class MeetProfileDraft {
  const MeetProfileDraft({
    this.firstName,
    this.bio,
    this.intent,
    this.gender,
    this.clearGender = false,
    this.showGender,
    this.interests,
    this.sensitiveConsent,
  });

  final String? firstName;
  final String? bio;
  final MeetIntent? intent;
  final MeetGender? gender;

  /// Removes a gender set earlier (the server takes '' for "none").
  final bool clearGender;
  final bool? showGender;
  final List<String>? interests;

  /// Must be true the first time a gender is set (the `meet_sensitive_data`
  /// consent, D5); otherwise ERR_CONSENT_REQUIRED.
  final bool? sensitiveConsent;

  /// The value of `p_gender` on the wire.
  String? get genderWire =>
      clearGender ? '' : (gender == null ? null : _genderWire[gender]);

  static const Map<MeetGender, String> _genderWire = <MeetGender, String>{
    MeetGender.woman: 'woman',
    MeetGender.man: 'man',
  };
}

/// `meet_set_area`: only the city label and code come back; the coordinates
/// were discarded on the server.
@freezed
abstract class MeetAreaResult with _$MeetAreaResult {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetAreaResult({String? areaLabel, String? cityCode}) =
      _MeetAreaResult;

  factory MeetAreaResult.fromJson(Map<String, dynamic> json) =>
      _$MeetAreaResultFromJson(json);
}

@freezed
abstract class MeetPhotoSubmission with _$MeetPhotoSubmission {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetPhotoSubmission({
    required String photoId,
    required MeetPhotoStatus status,
  }) = _MeetPhotoSubmission;

  factory MeetPhotoSubmission.fromJson(Map<String, dynamic> json) =>
      _$MeetPhotoSubmissionFromJson(json);
}

/// Wire values for request arguments (`p_intent`, `p_seeking`, …).
extension MeetIntentWire on MeetIntent {
  String get wire => switch (this) {
    MeetIntent.love => 'love',
    MeetIntent.friendship => 'friendship',
    MeetIntent.hangout => 'hangout',
    MeetIntent.open => 'open',
  };
}

extension SeekingWire on Seeking {
  String get wire => switch (this) {
    Seeking.women => 'women',
    Seeking.men => 'men',
    Seeking.everyone => 'everyone',
  };
}
