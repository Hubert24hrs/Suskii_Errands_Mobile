import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums.dart';
import '../money.dart';

part 'item_float.freezed.dart';

/// The provider's request for more goods money than the customer prepaid
/// (`request_float_top_up`, OD-04). One per job; nothing is charged until the
/// customer approves it and pays it on the payment page. Every figure is the
/// server's.
@freezed
abstract class FloatTopUp with _$FloatTopUp {
  const factory FloatTopUp({
    required String id,
    required String jobId,

    /// The float as it was prepaid.
    required Money float,

    /// What the receipt says the goods cost: more than [float].
    required Money spent,

    /// The difference the customer is asked to pay (before the payment fee,
    /// which the payment itself carries).
    required Money amount,
    required FloatTopUpStatus status,

    /// The customer's deadline; unanswered by then, it expires.
    required DateTime respondBy,
    required DateTime createdAt,
    String? receiptPath,

    /// The `float_top_up` payment, once the customer approves.
    String? paymentId,
    DateTime? respondedAt,
    DateTime? paidAt,
  }) = _FloatTopUp;

  const FloatTopUp._();

  /// Still waiting on the customer: an answer, or the payment after a yes.
  bool get isOpen =>
      status == FloatTopUpStatus.requested ||
      status == FloatTopUpStatus.approved;

  /// It ended without the money: the provider is reimbursed the float and
  /// the difference is theirs to dispute.
  bool get endedUnpaid =>
      status == FloatTopUpStatus.declined || status == FloatTopUpStatus.expired;
}

/// The goods money on an errand with an item float, as its two participants
/// see it: what was prepaid, the receipt the provider filed, and whether it
/// has been approved and released (`jobs.item_float_*`, `float_top_ups`).
///
/// A receipt is filed with `submit_float_receipt` (spent no more than the
/// float) or comes with a top-up (`request_float_top_up`). The customer
/// approves it (`approve_float_receipt`); left alone, the server approves it
/// `AppBootstrap.floatAutoApproveHours` after the provider marked the job
/// complete, or after the receipt was filed when that was later. Release reimburses the provider and refunds what was not spent.
@freezed
abstract class ItemFloat with _$ItemFloat {
  const factory ItemFloat({
    required String jobId,

    /// Prepaid with the job payment.
    required Money float,

    /// What the provider says the goods cost; null until a receipt is filed.
    Money? spent,

    /// The receipt photo in the `receipts` bucket, under the job's folder.
    String? receiptPath,

    /// When the receipt was approved and the float released.
    DateTime? approvedAt,

    /// What the provider was reimbursed at release.
    Money? reimbursed,

    /// When the provider marked the job complete.
    DateTime? completedAt,

    /// When the receipt was last filed or changed
    /// (`jobs.item_float_submitted_at`).
    DateTime? submittedAt,
    FloatTopUp? topUp,
  }) = _ItemFloat;

  const ItemFloat._();

  bool get receiptFiled => spent != null;

  /// Where the auto-approval clock starts: the later of completion and
  /// filing, as the server's sweep counts it. Null until the job is marked
  /// complete.
  DateTime? get autoApproveFrom {
    final completed = completedAt;
    final submitted = submittedAt;
    if (completed == null) return null;
    return submitted != null && submitted.isAfter(completed)
        ? submitted
        : completed;
  }

  bool get isReleased => approvedAt != null;

  /// A receipt the customer can approve now: filed, not yet released, and
  /// no top-up still waiting on them.
  bool get awaitingApproval =>
      receiptFiled && !isReleased && !(topUp?.isOpen ?? false);
}
