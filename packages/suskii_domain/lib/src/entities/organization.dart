import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums.dart';
import '../money.dart';

part 'organization.freezed.dart';
part 'organization.g.dart';

/// A business provider (spec: business_accounts_and_fleets). Business
/// verification + owner KYC gate everything; payouts go to the org's verified
/// payout account.
@freezed
abstract class Organization with _$Organization {
  const factory Organization({
    required String id,
    required String name,
    required String ownerId,
    required VerificationStatus verificationStatus,
    required bool payoutAccountSet,
    required int memberCount,
    required int activeVehicleCount,

    /// What the person looking is in it; null when the server did not say.
    BusinessRole? myRole,
  }) = _Organization;

  const Organization._();

  factory Organization.fromJson(Map<String, dynamic> json) =>
      _$OrganizationFromJson(json);

  /// Only the owner decides who is on the team.
  bool get canManageTeam => myRole == BusinessRole.owner;

  /// Owners and dispatchers add vehicles and hand out vehicles and jobs. The
  /// server refuses a worker all of it.
  bool get canDispatch =>
      myRole == BusinessRole.owner || myRole == BusinessRole.dispatcher;
}

/// An invitation waiting for the signed-in user: the business and the role
/// it offers. Accepting makes them a member.
@freezed
abstract class OrgInvitation with _$OrgInvitation {
  const factory OrgInvitation({
    required String organizationId,
    required String organizationName,
    required BusinessRole role,
    required DateTime invitedAt,
  }) = _OrgInvitation;

  factory OrgInvitation.fromJson(Map<String, dynamic> json) =>
      _$OrgInvitationFromJson(json);
}

/// A member of an organization. Per-worker earnings are visible to the Owner
/// only (enforced server-side; the mock redacts them for other roles).
@freezed
abstract class OrgMember with _$OrgMember {
  const factory OrgMember({
    required String userId,
    required String displayName,
    required BusinessRole role,
    required VerificationStatus verificationStatus,
    required int jobsCompleted,

    /// Null when the viewer is not the owner.
    Money? earningsToDate,
  }) = _OrgMember;

  factory OrgMember.fromJson(Map<String, dynamic> json) =>
      _$OrgMemberFromJson(json);
}

/// Vehicle-registry entry (spec: type, plate, documents, assigned worker,
/// document expiry).
@freezed
abstract class Vehicle with _$Vehicle {
  const factory Vehicle({
    required String id,
    required String organizationId,
    required VehicleType type,
    required String plate,
    String? assignedWorkerId,
    DateTime? documentExpiry,
  }) = _Vehicle;

  factory Vehicle.fromJson(Map<String, dynamic> json) =>
      _$VehicleFromJson(json);
}

/// A business the signed-in user may act for (`my_business_accounts`): they
/// own it or dispatch for it. The registration number and tax id arrive
/// masked; the full values are sealed server-side and never come back.
@freezed
abstract class BusinessAccount with _$BusinessAccount {
  const factory BusinessAccount({
    required String organizationId,
    required String legalName,
    required BusinessRole role,
    required VerificationStatus verificationStatus,
    BusinessType? businessType,
    @Default(false) bool isCustomer,
    @Default(false) bool isProvider,
    @Default(false) bool suspended,
    String? registrationMasked,
    String? taxIdMasked,
    String? industry,
    String? addressLine,
    String? city,
    String? stateRegion,
    String? contactEmail,
    String? contactPhone,
  }) = _BusinessAccount;

  const BusinessAccount._();

  factory BusinessAccount.fromJson(Map<String, dynamic> json) =>
      _$BusinessAccountFromJson(json);

  bool get isOwner => role == BusinessRole.owner;

  /// A suspended business cannot place requests or send offers.
  bool get canOrder => !suspended && role != BusinessRole.worker;
}

/// What `register_business` takes. The registration number is sent once and
/// sealed; nothing reads it back in full.
@freezed
abstract class BusinessRegistrationInput with _$BusinessRegistrationInput {
  const factory BusinessRegistrationInput({
    required BusinessPurpose purpose,
    required String legalName,
    required String registrationNumber,
    required BusinessType businessType,
    String? taxId,
    String? industry,
    String? addressLine,
    String? city,
    String? stateRegion,
    String? contactEmail,
    String? contactPhone,
  }) = _BusinessRegistrationInput;

  factory BusinessRegistrationInput.fromJson(Map<String, dynamic> json) =>
      _$BusinessRegistrationInputFromJson(json);
}

/// A request placed for a business (`set_request_business_details`). A null
/// [organizationId] makes the draft a personal request again.
@freezed
abstract class RequestBusinessDetails with _$RequestBusinessDetails {
  const factory RequestBusinessDetails({
    String? organizationId,

    /// Filled when read back (getRequestBusinessDetails); ignored on write.
    String? organizationName,
    String? poReference,
    String? costCenter,
    String? onsiteContactName,
    String? onsiteContactPhone,
    @Default(false) bool invoiceRequired,
  }) = _RequestBusinessDetails;

  factory RequestBusinessDetails.fromJson(Map<String, dynamic> json) =>
      _$RequestBusinessDetailsFromJson(json);
}
