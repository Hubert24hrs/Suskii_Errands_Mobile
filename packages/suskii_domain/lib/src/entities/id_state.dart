import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums.dart';
import 'catalog.dart';
import 'verification.dart';

part 'id_state.freezed.dart';

/// The two steps that make one ID where the country asks for both.
const Set<KycStepKind> idSteps = <KycStepKind>{
  KycStepKind.governmentId,
  KycStepKind.idDocumentCapture,
};

/// How far an ID has come. It has two halves, the number (`government_id`)
/// and the photo of it (`id_document_capture`), and people see one ID.
enum IdStage {
  /// Neither half is on file.
  notStarted,

  /// The number is on file and waits for its photo. No officer looks at it
  /// before that.
  photoMissing,

  /// A photo is on file and the number was never sent.
  numberMissing,

  /// Nothing is left to send: an officer has at least one half to look at and
  /// the other is not refused.
  waiting,

  /// The number was refused. A photo that waits or is approved stays, unless
  /// the reason asks for a new one.
  numberRefused,

  /// The photo was refused. A number that waits or is approved stays, unless
  /// the ID has run out: the next one may have another number.
  photoRefused,

  bothRefused,
  verified,

  /// A half that was approved has run out.
  expired,
}

/// The call that sends what is still wanted.
enum IdSending {
  nothing,

  /// The whole form: `submit_identity` with a photo.
  numberAndPhoto,

  /// `submit_identity` without a photo: the one on file stays.
  numberOnly,

  /// `submit_kyc_step` with the photo, for the number that is on file.
  photoOnly,
}

/// What the form does about the kind of ID.
enum IdKindRule {
  /// Nothing is on file that says the kind, so the person chooses it. The
  /// server forgets the kind together with a number it refuses.
  ask,

  /// The form starts with the kind on file, and the person may change it.
  known,

  /// The kind on file stays, also one the country no longer offers: a photo
  /// is the photo of that ID.
  fixed,
}

@freezed
abstract class IdState with _$IdState {
  const factory IdState({
    required IdStage stage,
    required IdSending sending,
    required IdKindRule kindRule,

    /// The kind on file, in the pack's word for it. Null while [kindRule] is
    /// [IdKindRule.ask]. It can be null with [IdKindRule.fixed] too, for a
    /// number that waits or is approved and of which the server names no kind:
    /// the photo is then asked for without one.
    String? idType,

    /// Why a half was refused, each a localization key. Null for a half that
    /// is not refused.
    String? numberReasonKey,
    String? photoReasonKey,

    /// Whether the person may take another ID instead of finishing this one:
    /// the whole form with a new photo. An approved number cannot be changed.
    @Default(false) bool anotherIdAllowed,

    /// The ID behind an approved number has run out. Its successor is sent as
    /// a photo as long as it kept the number. One with a new number is refused
    /// until staff have taken the approval back, so its holder has to write to
    /// them first.
    @Default(false) bool newNumberNeedsStaff,
  }) = _IdState;
}

const String _ranOut = 'kycRejectDocExpired';

/// The reasons whose words send the person for a new picture. An officer may
/// give them for the number as well.
const Set<String> _wantNewPhoto = <String>{_ranOut, 'kycRejectDocUnreadable'};

/// What is true about somebody's ID, from its two steps. A step that is not
/// listed counts as not started. Pass [photoNeeded] false for a kind on file
/// that goes without a picture (`CountryPack.idTypeNeedsPhoto`).
///
/// A photo on file can turn out to be a step without a file, which only the
/// server knows. It then answers a number sent alone with ERR_INVALID_ARGUMENT
/// and the detail `photo_path`, and the form has to ask for a photo after all.
IdState idStateOf({
  required KycStep? number,
  required KycStep? photo,
  bool photoNeeded = true,
}) {
  final onFile = number?.idType;
  var numberHalf = switch (number?.status) {
    // The server's word for a number whose photo is missing. Without a kind
    // there is no number behind it.
    KycStepStatus.inProgress when onFile != null => _Half.incomplete,
    final status => _halfOf(status),
  };
  var photoHalf = _halfOf(photo?.status);
  if (!photoNeeded && onFile != null) {
    if (numberHalf == _Half.incomplete) numberHalf = _Half.waiting;
    photoHalf = _Half.approved;
  }
  final photoRanOut =
      photoHalf == _Half.expired ||
      (photoHalf == _Half.refused && photo?.rejectionReasonKey == _ranOut);

  final (IdStage stage, IdSending sending) = switch ((numberHalf, photoHalf)) {
    // Another ID was issued by now, so its photo is a new one too.
    (_Half.expired, _) => (IdStage.expired, IdSending.numberAndPhoto),

    (_Half.none, _Half.none) => (IdStage.notStarted, IdSending.numberAndPhoto),
    (_Half.none, _Half.waiting || _Half.approved) => (
      IdStage.numberMissing,
      IdSending.numberOnly,
    ),
    (_Half.none, _Half.refused) => (
      IdStage.photoRefused,
      IdSending.numberAndPhoto,
    ),
    (_Half.none, _Half.expired) => (IdStage.expired, IdSending.numberAndPhoto),

    (_Half.refused, _Half.waiting || _Half.approved)
        when !_wantNewPhoto.contains(number?.rejectionReasonKey) =>
      (IdStage.numberRefused, IdSending.numberOnly),
    (_Half.refused, _Half.refused) => (
      IdStage.bothRefused,
      IdSending.numberAndPhoto,
    ),
    (_Half.refused, _) => (IdStage.numberRefused, IdSending.numberAndPhoto),

    // The number is on file from here on. While nobody has approved it, an ID
    // that has run out is followed by another one, with a number of its own.
    (_Half.incomplete || _Half.waiting, _Half.refused) when photoRanOut => (
      IdStage.photoRefused,
      IdSending.numberAndPhoto,
    ),
    (_Half.incomplete || _Half.waiting, _Half.expired) => (
      IdStage.expired,
      IdSending.numberAndPhoto,
    ),

    // Otherwise what is left is its photo.
    (_, _Half.refused) => (IdStage.photoRefused, IdSending.photoOnly),
    (_, _Half.expired) => (IdStage.expired, IdSending.photoOnly),
    (_Half.incomplete, _) ||
    (_, _Half.none) => (IdStage.photoMissing, IdSending.photoOnly),
    (_Half.approved, _Half.approved) => (IdStage.verified, IdSending.nothing),
    (_, _) => (IdStage.waiting, IdSending.nothing),
  };

  final kindRule = switch ((sending, numberHalf)) {
    (IdSending.photoOnly || IdSending.nothing, _) => IdKindRule.fixed,
    (_, _Half.incomplete || _Half.waiting || _Half.expired)
        when onFile != null =>
      IdKindRule.known,
    _ => IdKindRule.ask,
  };
  return IdState(
    stage: stage,
    sending: sending,
    kindRule: kindRule,
    idType: kindRule == IdKindRule.ask ? null : onFile,
    numberReasonKey: numberHalf == _Half.refused
        ? number?.rejectionReasonKey
        : null,
    photoReasonKey: photoHalf == _Half.refused
        ? photo?.rejectionReasonKey
        : null,
    anotherIdAllowed:
        numberHalf != _Half.approved &&
        (sending == IdSending.numberOnly || sending == IdSending.photoOnly),
    newNumberNeedsStaff: numberHalf == _Half.approved && photoRanOut,
  );
}

/// One half of the ID, as far as the table above tells the statuses apart.
enum _Half { none, incomplete, waiting, approved, refused, expired }

_Half _halfOf(KycStepStatus? status) => switch (status) {
  null ||
  KycStepStatus.notStarted ||
  KycStepStatus.consentPending ||
  KycStepStatus.inProgress => _Half.none,
  KycStepStatus.inReview => _Half.waiting,
  KycStepStatus.verified => _Half.approved,
  KycStepStatus.rejected => _Half.refused,
  KycStepStatus.expired => _Half.expired,
};

extension IdInOneForm on ProviderKycProfile {
  /// The ID as one thing, or null where the country does not ask for both
  /// halves: whatever it does ask for then keeps a place of its own.
  IdState? idState(CountryPack? pack) {
    KycStep? number;
    KycStep? photo;
    for (final step in steps) {
      if (!step.isRequired) continue;
      if (step.kind == KycStepKind.governmentId) number = step;
      if (step.kind == KycStepKind.idDocumentCapture) photo = step;
    }
    if (number == null || photo == null) return null;
    final kind = number.idType;
    return idStateOf(
      number: number,
      photo: photo,
      photoNeeded: kind == null || (pack?.idTypeNeedsPhoto(kind) ?? true),
    );
  }

  /// What the person has to send next, in the order of the server's list, or
  /// null once staff have everything the country asks for. An ID that is sent
  /// in one form counts once, as [KycStepKind.governmentId].
  KycStepKind? nextToSend(CountryPack? pack) {
    final id = idState(pack);
    for (final step in steps) {
      if (!step.isRequired) continue;
      if (id != null && idSteps.contains(step.kind)) {
        if (id.sending != IdSending.nothing) return KycStepKind.governmentId;
        continue;
      }
      switch (step.status) {
        case KycStepStatus.notStarted ||
            KycStepStatus.consentPending ||
            KycStepStatus.rejected ||
            KycStepStatus.expired:
          return step.kind;
        case KycStepStatus.inProgress ||
            KycStepStatus.inReview ||
            KycStepStatus.verified:
          break;
      }
    }
    return null;
  }

  /// When the person last sent something the country asks for.
  DateTime? get lastSentAt {
    DateTime? last;
    for (final step in steps) {
      final sent = step.submittedAt;
      if (!step.isRequired || sent == null) continue;
      if (last == null || sent.isAfter(last)) last = sent;
    }
    return last;
  }

  /// Whether everything is there and the server does not know yet that it is
  /// all (`submit_kyc_for_review`): that call got lost, or an older app left
  /// it to a button.
  ///
  /// Never for somebody verified. The server works their standing out again
  /// on every such call.
  bool needsHandOver(CountryPack? pack) {
    if (overallStatus == KycStepStatus.verified) return false;
    final sent = lastSentAt;
    if (sent == null || nextToSend(pack) != null) return false;
    final told = submittedForReviewAt;
    return told == null || sent.isAfter(told);
  }
}
