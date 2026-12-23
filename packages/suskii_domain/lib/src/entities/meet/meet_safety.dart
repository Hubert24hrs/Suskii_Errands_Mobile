// ignore_for_file: invalid_annotation_target

import 'package:freezed_annotation/freezed_annotation.dart';

part 'meet_safety.freezed.dart';
part 'meet_safety.g.dart';

/// Report reasons, in the order the sheet lists them (§8.4): the child-safety
/// and money reasons first.
enum MeetReportReason {
  underage('underage'),
  childSafety('child_safety'),
  askingForGifts('asking_for_gifts'),
  scamOrMoneyRequest('scam_or_money_request'),
  sexualContent('sexual_content'),
  harassment('harassment'),
  fakeOrImpersonation('fake_or_impersonation'),
  contactSharing('contact_sharing'),
  hate('hate'),
  threatOrViolence('threat_or_violence'),
  spam('spam'),
  offlineSafety('offline_safety'),
  other('other');

  const MeetReportReason(this.wire);
  final String wire;

  /// Read before every other report, and hides the subject at once (D16).
  bool get childSafetyPriority =>
      this == MeetReportReason.underage || this == MeetReportReason.childSafety;
}

/// What a report is about. [none] is the child-safety concern with no
/// subject (the safety centre's route), and takes no subject id.
enum MeetSubjectKind {
  profile('meet_profile'),
  photo('meet_photo'),
  prompt('meet_prompt'),
  message('meet_message'),
  status('meet_status'),
  gameAnswer('meet_game_answer'),
  none('none');

  const MeetSubjectKind(this.wire);
  final String wire;
}

/// Somebody the caller blocked in Meet. Read only through
/// `meet_blocked_profiles()`, never from `public.blocks`.
@freezed
abstract class BlockedProfile with _$BlockedProfile {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory BlockedProfile({
    required String profileId,
    String? firstName,
    required DateTime blockedAt,
  }) = _BlockedProfile;

  factory BlockedProfile.fromJson(Map<String, dynamic> json) =>
      _$BlockedProfileFromJson(json);
}

enum VerificationPoseStatus {
  /// A new pose to copy, valid until [VerificationPose.expiresAt].
  @JsonValue('issued')
  issued,

  /// One attempt is already waiting for a person: show "in review".
  @JsonValue('submitted')
  submitted,
}

/// The pose prompt for a photo-verification selfie. Upload one JPEG to
/// `meet-verify/<auth uid>/<verificationId>.jpg` before [expiresAt].
@freezed
abstract class VerificationPose with _$VerificationPose {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory VerificationPose({
    required String verificationId,
    required String poseKey,
    DateTime? expiresAt,
    @Default(VerificationPoseStatus.issued) VerificationPoseStatus status,
  }) = _VerificationPose;

  factory VerificationPose.fromJson(Map<String, dynamic> json) =>
      _$VerificationPoseFromJson(json);
}

/// What a report looks like to the person who made it: an id, and whether
/// the person it is about was blocked with it. Nothing lets a reporter read
/// a report back.
@immutable
class MeetReportReceipt {
  const MeetReportReceipt({required this.reportId, this.blocked = false});

  final String reportId;
  final bool blocked;
}
