import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums.dart';
import '../money.dart';

part 'dispute.freezed.dart';
part 'dispute.g.dart';

/// A dispute on a job (spec: added_features — dispute center with evidence,
/// SLA timers, partial/full refunds; payout is frozen while one is open).
/// Opening and resolving are server decisions; the client supplies the
/// reason key, details and evidence and renders the outcome.
///
/// Read as its participant sees it (`get_my_dispute` / `my_disputes`): the
/// server decides which side the viewer is on, which amounts they may see and
/// whether they may still add evidence. The other side's evidence is never
/// sent, only how many items there are.
@freezed
abstract class Dispute with _$Dispute {
  const factory Dispute({
    required String id,
    required String jobId,

    /// The opener's user id, where the read carries it.
    String? openedBy,

    /// Localization key (e.g. `disputeReasonItemNotDelivered`), never free
    /// text for the category itself.
    required String reasonKey,
    required DisputeStatus status,
    required DateTime createdAt,
    String? details,
    List<String>? evidencePaths,

    /// Response SLA (server timestamp — render against the clock offset).
    DateTime? slaDeadline,

    /// Localizable resolution summary key, set when resolved.
    String? resolutionNoteKey,

    /// Refund decided on the job price (partial or full). Null = no refund.
    Money? refundAmount,

    /// Which side of the job the signed-in person is on.
    DisputeRole? myRole,
    @Default(false) bool openedByMe,

    /// Suskii support opened it (a review of a paid job that stopped moving),
    /// not either side.
    @Default(false) bool openedByStaff,

    /// The decision, once a dispute officer has made it.
    DisputeOutcome? outcome,

    /// What this person has filed. The other side's items are never sent.
    @Default(<DisputeEvidence>[]) List<DisputeEvidence> myEvidence,
    @Default(0) int otherSideEvidenceCount,

    /// Questions a dispute officer has asked this person.
    @Default(<DisputeInfoRequest>[]) List<DisputeInfoRequest> infoRequests,

    /// When this person's evidence window closes; null when it is not open.
    DateTime? evidenceDueAt,
    @Default(false) bool canSubmitEvidence,
    @Default(false) bool canWithdraw,

    /// How many more photos this side may add (`photo_slots_left`).
    @Default(0) int photoSlotsLeft,

    /// Set once the evidence was erased (180 days after the end).
    DateTime? evidencePurgedAt,
  }) = _Dispute;

  factory Dispute.fromJson(Map<String, dynamic> json) =>
      _$DisputeFromJson(json);
}

/// A dispute officer's decision as one side of the job sees it. The amounts
/// are the server's and depend on the viewer: the customer is told what came
/// back to them, service charge included; the provider what they received.
@freezed
abstract class DisputeOutcome with _$DisputeOutcome {
  const factory DisputeOutcome({
    /// The wire key: `full_refund`, `partial_refund`, `released_to_provider`,
    /// `dispute_rejected` or `charged_back`.
    required String resolutionKey,

    /// What the officer wrote for both sides; null on older decisions.
    String? partyReason,
    DisputeFault? fault,
    DateTime? resolvedAt,

    /// The decision on the job price, before the service charge.
    Money? refundOnJob,

    /// Customer view only.
    Money? serviceChargeReturned,
    Money? customerReturned,

    /// Provider view only: what they received after commission.
    Money? providerReceived,
  }) = _DisputeOutcome;

  factory DisputeOutcome.fromJson(Map<String, dynamic> json) =>
      _$DisputeOutcomeFromJson(json);
}

/// One item this person filed: a photo (a `dispute-evidence` object) or a note.
@freezed
abstract class DisputeEvidence with _$DisputeEvidence {
  const factory DisputeEvidence({
    required String id,

    /// The wire kind: `photo`, `note`, `receipt` and so on.
    required String kind,
    String? storagePath,
    String? note,
    required DateTime createdAt,
  }) = _DisputeEvidence;

  factory DisputeEvidence.fromJson(Map<String, dynamic> json) =>
      _$DisputeEvidenceFromJson(json);
}

/// A dispute officer's question to this person, which reopens their window.
@freezed
abstract class DisputeInfoRequest with _$DisputeInfoRequest {
  const factory DisputeInfoRequest({
    required String id,
    required String message,
    DateTime? dueAt,
    required DateTime createdAt,
  }) = _DisputeInfoRequest;

  factory DisputeInfoRequest.fromJson(Map<String, dynamic> json) =>
      _$DisputeInfoRequestFromJson(json);
}
