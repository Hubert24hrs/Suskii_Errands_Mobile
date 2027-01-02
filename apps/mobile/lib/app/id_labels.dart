import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import 'labels.dart';

// What a person reads about their ID. How far it has come and what is still to
// be sent is the domain's to say (`IdState`); here it only gets words.

/// Pending, Verified or Rejected (owner, 2026-12-30), and before them what is
/// missing.
String idStageLabel(AppLocalizations l10n, IdStage stage) => switch (stage) {
  IdStage.notStarted => l10n.kycStatusNotStarted,
  IdStage.photoMissing => l10n.idPhotoMissing,
  IdStage.numberMissing => l10n.idNumberMissing,
  IdStage.waiting => l10n.verificationPending,
  IdStage.numberRefused ||
  IdStage.photoRefused ||
  IdStage.bothRefused => l10n.verificationRejected,
  IdStage.verified => l10n.verificationVerified,
  IdStage.expired => l10n.verificationExpired,
};

/// One sentence to the stage: what is missing, what happens next, or why
/// something was refused.
String idStageBody(AppLocalizations l10n, IdState id) => switch (id.stage) {
  IdStage.notStarted => l10n.idNotStartedBody,
  IdStage.photoMissing => l10n.idPhotoMissingBody,
  IdStage.numberMissing => l10n.idNumberMissingBody,
  IdStage.waiting => l10n.idWaitingBody,
  IdStage.numberRefused ||
  IdStage.photoRefused ||
  IdStage.bothRefused => idRefusal(l10n, id),
  IdStage.verified => l10n.idVerifiedBody,
  IdStage.expired => l10n.idExpiredBody,
};

/// Why staff refused it. Two halves refused for two reasons get both.
String idRefusal(AppLocalizations l10n, IdState id) => <String>{
  if (id.stage != IdStage.photoRefused) _idReason(l10n, id.numberReasonKey),
  if (id.stage != IdStage.numberRefused) _idReason(l10n, id.photoReasonKey),
}.join('\n');

String _idReason(AppLocalizations l10n, String? key) => switch (key) {
  'kycRejectDocUnreadable' ||
  'kycRejectDocExpired' ||
  'kycRejectMismatch' => kycRejectionReasonLabel(l10n, key),
  // The word for any other speaks of a step, and nobody was shown one here.
  _ => l10n.idNotApproved,
};

/// The button that goes on from this stage, or null while nothing is left to
/// send.
String? idActionLabel(AppLocalizations l10n, IdStage stage) => switch (stage) {
  IdStage.notStarted => l10n.idActionStart,
  IdStage.photoMissing => l10n.idActionPhoto,
  IdStage.numberMissing => l10n.idActionNumber,
  IdStage.numberRefused ||
  IdStage.photoRefused ||
  IdStage.bothRefused ||
  IdStage.expired => l10n.idActionAgain,
  IdStage.waiting || IdStage.verified => null,
};

/// What the form says above its fields: which half is wanted and which one
/// stays, and why something was refused.
({String? keeps, String? why}) idFormIntro(AppLocalizations l10n, IdState id) =>
    switch (id.stage) {
      IdStage.notStarted ||
      IdStage.waiting ||
      IdStage.verified => (keeps: null, why: null),
      IdStage.photoMissing => (keeps: l10n.idPhotoMissingBody, why: null),
      IdStage.numberMissing => (keeps: l10n.idNumberMissingBody, why: null),
      IdStage.expired => (keeps: null, why: l10n.idExpiredBody),
      IdStage.numberRefused || IdStage.photoRefused || IdStage.bothRefused => (
        keeps: switch (id.sending) {
          IdSending.numberOnly => l10n.idOnlyNumberRefused,
          IdSending.photoOnly => l10n.idOnlyPhotoRefused,
          IdSending.numberAndPhoto || IdSending.nothing => null,
        },
        why: idRefusal(l10n, id),
      ),
    };

/// The words and the keyboard of the form for one kind of ID: the server's
/// where it has any for this country (`CountryPack.idTypeDetails`), else the
/// app's own.
class IdKindWords {
  const IdKindWords._({
    required this.label,
    required this.numberLabel,
    required this.numberHint,
    required this.keyboard,
    required this.photoHint,
  });

  factory IdKindWords.of(
    AppLocalizations l10n,
    String kind,
    CountryPack? pack,
  ) {
    final said = pack?.idTypeDetails[kind];
    final own = switch (kind) {
      'nin' => (
        number: l10n.idNumberNin,
        hint: l10n.idNumberNinHint,
        keyboard: IdKeyboard.digits,
        photo: l10n.idPhotoNin,
      ),
      'bvn' => (
        number: l10n.idNumberBvn,
        hint: l10n.idNumberBvnHint,
        keyboard: IdKeyboard.digits,
        photo: l10n.idPhotoOther,
      ),
      'passport' => (
        number: l10n.idNumberPassport,
        hint: l10n.idNumberPassportHint,
        keyboard: IdKeyboard.text,
        photo: l10n.idPhotoPassport,
      ),
      'drivers_licence' => (
        number: l10n.idNumberLicence,
        hint: l10n.idNumberLicenceHint,
        keyboard: IdKeyboard.text,
        photo: l10n.idPhotoLicence,
      ),
      'national_id' ||
      'resident_id' ||
      'refugee_id' ||
      'ghana_card' ||
      'voters_card' => (
        number: l10n.idNumberOther,
        hint: l10n.idNumberCardHint,
        keyboard: IdKeyboard.text,
        photo: l10n.idPhotoCard,
      ),
      _ => (
        number: l10n.idNumberOther,
        hint: l10n.idNumberOtherHint,
        keyboard: IdKeyboard.text,
        photo: l10n.idPhotoOther,
      ),
    };
    return IdKindWords._(
      label: said?.label ?? idTypeLabel(l10n, kind),
      numberLabel: said?.numberLabel ?? own.number,
      numberHint: said?.numberHint ?? own.hint,
      keyboard: said?.keyboard ?? own.keyboard,
      photoHint: said?.photoHint ?? own.photo,
    );
  }

  final String label;
  final String numberLabel;
  final String numberHint;
  final IdKeyboard keyboard;

  /// What to photograph.
  final String photoHint;
}

/// The title of the notice that comes with every approval of a KYC step.
const String kycApprovedTitleKey = 'notifKycApprovedTitle';

/// And of the one that comes when a step is refused, or its approval is taken
/// back.
const String kycRejectedTitleKey = 'notifKycRejectedTitle';

/// What to say about a notice the server names by its two keys, or null for
/// one this version has no words for. Read inside the app only: an alert on a
/// locked phone says nothing about an ID (ADR-0059).
({String title, String body})? noticeWords(
  AppLocalizations l10n,
  String? titleKey,
) => switch (titleKey) {
  kycApprovedTitleKey => (
    title: l10n.notifKycApprovedTitle,
    body: l10n.notifKycApprovedBody,
  ),
  kycRejectedTitleKey => (
    title: l10n.notifKycRejectedTitle,
    body: l10n.notifKycRejectedBody,
  ),
  _ => null,
};
