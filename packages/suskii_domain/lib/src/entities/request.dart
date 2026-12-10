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
    DateTime? expiresAt,

    /// Hired with Confirm hire, not paid in the app (ADR-0025): the customer
    /// pays the provider in person when the work is done.
    @Default(false) bool directPayment,

    /// On a direct job with a goods cap ([itemFloat]): what the provider
    /// recorded the goods cost, which the customer repays with the agreed
    /// price. Null until recorded.
    Money? goodsSpent,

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

extension JobRequestDirectPayment on JobRequest {
  /// What the customer pays the provider in person on a direct job: the
  /// agreed price plus the goods, once recorded. Null before a price is
  /// agreed.
  Money? get directAmountDue {
    final agreed = agreedPrice;
    if (agreed == null) return null;
    final goods = goodsSpent;
    return goods == null ? agreed : agreed + goods;
  }

  /// A direct job with a goods cap whose goods have not been recorded yet:
  /// the provider cannot mark it done until they are.
  bool get awaitsGoodsReceipt =>
      directPayment && itemFloat != null && goodsSpent == null;
}
