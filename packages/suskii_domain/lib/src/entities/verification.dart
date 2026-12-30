import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums.dart';

part 'verification.freezed.dart';
part 'verification.g.dart';

/// One step of a KYC flow. [rejectionReasonKey] is a localization key, never
/// free text (criminal-history notes never reach the client per the spec).
@freezed
abstract class KycStep with _$KycStep {
  const factory KycStep({
    required KycStepKind kind,
    required KycStepStatus status,
    required int attemptCount,
    DateTime? submittedAt,
    DateTime? reviewedAt,
    String? rejectionReasonKey,

    /// Whether the person's country asks for it. One filed before the
    /// country stopped asking is still listed.
    @Default(true) bool isRequired,
  }) = _KycStep;

  factory KycStep.fromJson(Map<String, dynamic> json) =>
      _$KycStepFromJson(json);
}

/// A customer facial-verification session (consent → liveness + ID lookup →
/// result). Outcomes are decided server-side; the client only requests them.
@freezed
abstract class VerificationSession with _$VerificationSession {
  const factory VerificationSession({
    required String id,
    required KycStepKind kind,
    required KycStepStatus status,
    required DateTime updatedAt,
    String? rejectionReasonKey,
    DateTime? expiresAt,
  }) = _VerificationSession;

  factory VerificationSession.fromJson(Map<String, dynamic> json) =>
      _$VerificationSessionFromJson(json);
}

/// A provider's full KYC profile: onboarding choices plus every step's state.
/// [overallStatus] is a server-computed rollup of [steps].
@freezed
abstract class ProviderKycProfile with _$ProviderKycProfile {
  const factory ProviderKycProfile({
    required String userId,
    required ProviderKind kind,
    required List<String> serviceCategoryIds,
    required List<String> serviceAreaIds,
    required List<KycStep> steps,
    required KycStepStatus overallStatus,
    VehicleType? vehicleType,
    DateTime? submittedForReviewAt,
  }) = _ProviderKycProfile;

  factory ProviderKycProfile.fromJson(Map<String, dynamic> json) =>
      _$ProviderKycProfileFromJson(json);
}

/// Server-side payout-account name lookup result. [nameMatch] compares the
/// resolved account name against the verified identity — always computed
/// server-side, never derived by the client.
@freezed
abstract class PayoutAccountResult with _$PayoutAccountResult {
  const factory PayoutAccountResult({
    required String bankCode,
    required String maskedAccountNumber,
    required String resolvedName,
    required bool nameMatch,
  }) = _PayoutAccountResult;

  factory PayoutAccountResult.fromJson(Map<String, dynamic> json) =>
      _$PayoutAccountResultFromJson(json);
}

/// ---------------------------------------------------------------------------
/// Step input DTOs. KYC files are upload-only: they arrive as opaque
/// [uploadRef]s from signed-url uploads and are never read back by clients.
/// ---------------------------------------------------------------------------

/// They compare by value, so the same answers keep their idempotency key. No
/// generated toString: an ID or an account number must not reach a log line.
const Freezed _stepInput = Freezed(copyWith: false, toStringOverride: false);

@_stepInput
abstract class PoliceClearanceInput with _$PoliceClearanceInput {
  const factory PoliceClearanceInput({
    required String certificateNumber,
    required DateTime issueDate,
    required DateTime expiryDate,
    required String uploadRef,
  }) = _PoliceClearanceInput;
}

/// Government-ID lookup (`idType` is a kind the country pack offers, under
/// its name there: `nin`, `national_id`, `ghana_card`) and ID document
/// capture (add [uploadRef]).
@_stepInput
abstract class IdDocumentInput with _$IdDocumentInput {
  const factory IdDocumentInput({
    required String idType,
    required String idNumber,
    String? uploadRef,
  }) = _IdDocumentInput;
}

@_stepInput
abstract class AddressInput with _$AddressInput {
  const factory AddressInput({
    required String line1,
    required String city,
    required String state,
    String? line2,
    String? landmarkNote,
  }) = _AddressInput;
}

@_stepInput
abstract class GuarantorInput with _$GuarantorInput {
  const factory GuarantorInput({
    required String fullName,
    required String phoneE164,
    required String relationship,
  }) = _GuarantorInput;
}

@_stepInput
abstract class PayoutAccountInput with _$PayoutAccountInput {
  const factory PayoutAccountInput({
    required String bankCode,
    required String accountNumber,
  }) = _PayoutAccountInput;
}

@_stepInput
abstract class VehicleDocumentsInput with _$VehicleDocumentsInput {
  const factory VehicleDocumentsInput({
    required String licenceUploadRef,
    required String registrationUploadRef,
    String? insuranceUploadRef,
  }) = _VehicleDocumentsInput;
}

@_stepInput
abstract class CredentialsInput with _$CredentialsInput {
  const factory CredentialsInput({
    required String description,
    required List<String> uploadRefs,
  }) = _CredentialsInput;
}

class ProviderOnboardingInput {
  const ProviderOnboardingInput({
    required this.kind,
    required this.serviceCategoryIds,
    required this.serviceAreaIds,
    this.vehicleType,
    this.businessName,
  });

  final ProviderKind kind;
  final List<String> serviceCategoryIds;
  final List<String> serviceAreaIds;
  final VehicleType? vehicleType;
  final String? businessName;
}
