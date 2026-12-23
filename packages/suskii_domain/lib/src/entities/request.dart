import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums.dart';
import '../geo_point.dart';
import '../money.dart';
import 'offer.dart';

part 'request.freezed.dart';
part 'request.g.dart';

/// A pickup/destination: free-text label (landmark-based addressing is the
/// norm in our markets) plus optional coordinates.
@freezed
abstract class PlaceRef with _$PlaceRef {
  const factory PlaceRef({
    required String label,
    GeoPoint? point,
    String? landmarkNote,
  }) = _PlaceRef;

  factory PlaceRef.fromJson(Map<String, dynamic> json) =>
      _$PlaceRefFromJson(json);
}

@freezed
abstract class JobRequest with _$JobRequest {
  const factory JobRequest({
    required String id,
    required String customerId,
    required String categoryId,
    required bool isCustomCategory,
    required String description,
    required List<String> mediaPaths,
    required PlaceRef pickup,
    required Urgency urgency,
    required JobStatus status,
    required DateTime createdAt,
    PlaceRef? destination,
    DateTime? scheduledAt,
    Money? preferredPrice,
    Money? itemFloat,
    Money? declaredValue,
    Money? agreedPrice,

    /// Server-computed money breakdown for the agreed price. Null until AGREED.
    PriceBreakdown? agreedBreakdown,
    String? providerId,

    /// Who does the work. A business may hand a paid job to one of its
    /// workers; for everybody else this is the provider again, or null until
    /// the payment.
    String? workerId,
    DateTime? expiresAt,

    /// When the customer confirmed the work, or it was confirmed for them.
    /// Null until then.
    DateTime? finishedAt,

    /// The offer thread the customer picked by countering it (2026-12-10).
    /// While set, every other provider's bid is on hold and the request is
    /// out of their feeds; it clears when the pick fails or is released.
    String? pickedThreadId,
  }) = _JobRequest;

  factory JobRequest.fromJson(Map<String, dynamic> json) =>
      _$JobRequestFromJson(json);
}

/// How long a finished job stays among the active ones before it moves to
/// history (owner, 2026-12-08: "should stay for only one week").
const Duration finishedJobStaysActive = Duration(days: 7);

extension JobRequestLists on JobRequest {
  /// Whether the job belongs among the active ones rather than in history:
  /// anything still under way, and a finished job for a week after it was
  /// confirmed. Cancelled, expired and refunded jobs go straight to history.
  bool showsAmongActive(DateTime now) {
    if (!status.isFinished) return !status.isTerminal;
    final at = finishedAt;
    return at != null && now.difference(at) < finishedJobStaysActive;
  }
}

/// How long after the customer confirmed the two sides can still write and
/// call (`chat_window_hours_after_confirm`, 24 unless staff change it).
const Duration contactAfterConfirm = Duration(hours: 24);

/// The other side of an errand, as somebody on it reports and blocks them.
/// `personId` is who they deal with: the customer, or whoever comes to the
/// door. `accountId` is whose block closes the conversation on the server:
/// the customer, or the provider who took the job, which is the business when
/// one sent a worker. `canBlock` is false for that worker: the conversation is
/// closed for a block between the customer and the business, so a block of the
/// worker's own would change nothing in it.
typedef ErrandOtherSide = ({String personId, String accountId, bool canBlock});

extension JobRequestPeople on JobRequest {
  /// Who the customer meets: the worker a business sent, or the provider.
  String? get atTheDoorId => workerId ?? providerId;

  /// Whether [userId] runs this job: the offer was theirs, or a business
  /// handed it to them. The server lets both do every step of it.
  bool isRunBy(String? userId) =>
      userId != null && (providerId == userId || workerId == userId);

  /// Whether [userId] is one of the people on this errand: whoever placed it,
  /// or whoever runs it. The server takes a ticket and an SOS about an errand
  /// from them alone. A colleague sees an errand of their business too.
  bool hasOnIt(String? userId) =>
      userId != null && (customerId == userId || isRunBy(userId));

  /// Whether [userId] was handed this job by the business that took it. The
  /// money is the business's, so nothing about earnings is theirs to read.
  bool isHandedTo(String? userId) =>
      userId != null && workerId == userId && providerId != userId;

  /// The other side of this errand for [userId], or null while there is none
  /// or when they are not on it.
  ErrandOtherSide? otherSideOf(String? userId) {
    final provider = providerId;
    if (userId == null || provider == null) return null;
    if (userId == customerId) {
      return (
        personId: workerId ?? provider,
        accountId: provider,
        canBlock: true,
      );
    }
    // Before the payment the provider is not told who the customer is.
    if (!isRunBy(userId) || customerId.isEmpty) return null;
    return (
      personId: customerId,
      accountId: customerId,
      canBlock: !isHandedTo(userId),
    );
  }
}

extension AcceptedErrand on OfferRequest {
  /// The errand as its provider's job before the customer has paid: the price
  /// from the job itself, the rest as the feed told it. No address, no
  /// photos, and not whose it is.
  JobRequest asUnpaidJob({
    required String providerId,
    required DateTime createdAt,
    Money? agreedPrice,
  }) => JobRequest(
    id: requestId,
    customerId: '',
    categoryId: categoryId,
    isCustomCategory: isCustomCategory,
    description: description ?? '',
    mediaPaths: const <String>[],
    pickup: PlaceRef(label: '', point: area),
    destination: hasDestination ? const PlaceRef(label: '') : null,
    urgency: urgency,
    status: status,
    createdAt: createdAt,
    scheduledAt: scheduledAt,
    itemFloat: itemFloat,
    agreedPrice: agreedPrice,
    providerId: providerId,
  );
}

extension JobRequestContact on JobRequest {
  /// Whether there is a conversation to read, open or closed. It starts when
  /// a provider is on the job, which is after the payment.
  bool get hasConversation => switch (status) {
    JobStatus.draft ||
    JobStatus.published ||
    JobStatus.offersReceived ||
    JobStatus.negotiating ||
    JobStatus.agreed ||
    JobStatus.paymentPending ||
    JobStatus.paidHeld ||
    JobStatus.cancelled ||
    JobStatus.expired => false,
    JobStatus.assigned ||
    JobStatus.enRoute ||
    JobStatus.arrived ||
    JobStatus.inProgress ||
    JobStatus.completedByProvider ||
    JobStatus.confirmed ||
    JobStatus.settlementPending ||
    JobStatus.settled ||
    JobStatus.closed ||
    JobStatus.disputed ||
    JobStatus.refunded => true,
  };

  /// Whether the two sides can write and call now, as `private.chat_is_open`:
  /// a message or a call before or after that is refused.
  bool contactIsOpen(DateTime now) {
    if (status == JobStatus.disputed) return true;
    if (!hasConversation || status.isTerminal) return false;
    final at = finishedAt;
    return at == null || now.difference(at) < contactAfterConfirm;
  }
}
