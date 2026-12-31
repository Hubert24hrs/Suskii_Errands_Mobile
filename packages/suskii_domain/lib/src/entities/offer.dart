import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums.dart';
import '../geo_point.dart';
import '../money.dart';

part 'offer.freezed.dart';
part 'offer.g.dart';

@freezed
abstract class Offer with _$Offer {
  const factory Offer({
    required String id,
    required String requestId,
    required String providerId,
    required String providerName,

    /// Their average rating. It says nothing while [providerRatingCount] is
    /// 0: the server sends the platform's average from the first job on.
    required double providerRating,
    required TrustLevel providerTrustLevel,
    required Money amount,
    required OfferStatus status,

    /// Negotiation round (1-based). Server enforces max rounds per category.
    required int round,
    required DateTime createdAt,

    /// Which side wrote this row. A counter does not edit the offer it
    /// answers: the server marks that row `countered` and inserts a new
    /// `pending` row authored by the countering side, one round higher. Only
    /// the side that did NOT author a pending row may accept, counter or
    /// decline it; the author may only withdraw it.
    @Default(UserMode.provider) UserMode authorSide,
    String? message,

    /// Distance in meters at offer time (server-computed).
    int? distanceMeters,

    /// Estimated minutes for the provider to reach pickup (server-computed).
    int? etaMinutes,

    /// Server-computed estimated payout shown to the provider before submitting.
    PriceBreakdown? payoutEstimate,
    DateTime? expiresAt,

    /// The negotiation thread (one per provider per request). The customer's
    /// counter picks a thread: see [JobRequest.pickedThreadId].
    String? threadId,

    /// Jobs this provider has finished on Suskii. Null when their card could
    /// not be read, which is not the same as none.
    int? providerJobsCompleted,

    /// How many ratings [providerRating] is the average of; null as above.
    int? providerRatingCount,

    /// Whether Suskii has approved this provider's ID (`verified` on their
    /// card). It speaks of the person, also where a business name stands on
    /// the offer. False where the source does not say.
    @Default(false) bool providerVerified,
  }) = _Offer;

  factory Offer.fromJson(Map<String, dynamic> json) => _$OfferFromJson(json);
}

/// What one of a provider's own offers is about, as the feed showed it to
/// them (`my_offer_requests`): the request itself stays closed to them until
/// the customer has paid. Once the customer has chosen somebody else it is the
/// service alone, and [status] is `closed`.
@freezed
abstract class OfferRequest with _$OfferRequest {
  const factory OfferRequest({
    required String threadId,
    required String requestId,
    required String categoryId,
    required bool isCustomCategory,
    required Urgency urgency,

    /// Where the errand stands: agreed, waiting for the payment, cancelled.
    required JobStatus status,
    required bool hasDestination,
    String? customCategoryLabel,

    /// Null when staff took the words down, or the customer chose somebody
    /// else.
    String? description,

    /// The pickup rounded to about a kilometre, as in the feed.
    GeoPoint? area,
    DateTime? scheduledAt,
    Money? itemFloat,
  }) = _OfferRequest;
}

/// Negotiation turn helpers over the server's offer model (see
/// [Offer.authorSide]).
extension OfferTurn on Offer {
  /// Pending and written by the other side, so [side] may accept, counter or
  /// decline it.
  bool awaitsAnswerFrom(UserMode side) =>
      status == OfferStatus.pending && authorSide != side;

  /// Pending and written by [side], so [side] waits and may only withdraw.
  bool isOwnPendingFor(UserMode side) =>
      status == OfferStatus.pending && authorSide == side;
}

/// The current row of every negotiation thread, in the given order. A
/// `countered` row always has a newer row in its thread that answered it, so
/// it is history and never actionable; dropping those leaves one row per
/// thread.
List<Offer> currentOffers(Iterable<Offer> offers) => <Offer>[
  for (final Offer offer in offers)
    if (offer.status != OfferStatus.countered) offer,
];

/// One row of the server's `rank_offers`: a live offer plus its ranking
/// metadata. Rows arrive in server score order and the board displays that
/// order as-is — it is NOT a price sort (half the weight is price relative
/// to the other offers, the rest is reputation), so the client never
/// re-sorts and never presents it as "sorted by price".
@freezed
abstract class RankedOffer with _$RankedOffer {
  const factory RankedOffer({
    required String offerId,
    required String providerId,
    required String displayName,
    required Money amount,

    /// Server score (higher ranks first). Display-only: the wire sends
    /// numeric-as-string and the mapper parses it once via asDecimal.
    required double score,

    /// Provider rating in stars, from the wire's milli-rating. Shown next to
    /// [ratingCount] — a 5.0 from one job is not a 5.0 from two hundred.
    required double ratingAvg,
    required int ratingCount,

    /// Fraction of the provider's started jobs they completed (0–1), from
    /// the wire's basis points.
    required double completionRate,
    required RankedOfferFactors factors,

    /// How far the provider is from the pickup, in half-kilometre steps
    /// (never below 0.5). Null when the request has no map point or the
    /// provider has not shared a location in the last 30 minutes.
    double? distanceKm,
  }) = _RankedOffer;

  factory RankedOffer.fromJson(Map<String, dynamic> json) =>
      _$RankedOfferFromJson(json);
}

/// Why a ranked offer sits where it does — the card uses these to explain
/// the ranking instead of leaving it opaque.
@freezed
abstract class RankedOfferFactors with _$RankedOfferFactors {
  const factory RankedOfferFactors({
    /// Cheapest of the offers compared (price is half the score weight).
    required bool cheapest,

    /// Unrated/new provider — scored a neutral 0.6 by the server rather
    /// than zero, so newcomers are not starved.
    required bool newProvider,

    /// How many live offers the scores were computed against.
    required int offersCompared,
  }) = _RankedOfferFactors;

  factory RankedOfferFactors.fromJson(Map<String, dynamic> json) =>
      _$RankedOfferFactorsFromJson(json);
}

/// Authoritative money breakdown. ALWAYS server-computed — the UI renders
/// these values and never derives them.
@freezed
abstract class PriceBreakdown with _$PriceBreakdown {
  const factory PriceBreakdown({
    required Money gross,
    required Money platformCommission,
    required Money net,
    required Money providerPayout,

    /// Commission rate snapshot in basis points (1250 = 12.5%).
    required int commissionRateBps,
    Money? estimatedGatewayFee,
    Money? actualGatewayFee,
    Money? tip,
    Money? referralCommissionTotal,

    /// What a dispute took off the job price (`dispute_adjustment_minor`).
    /// After a split, [platformCommission] and [net] are the kept figures,
    /// so gross − adjustment − commission = net. Null when there was none.
    Money? disputeAdjustment,
  }) = _PriceBreakdown;

  factory PriceBreakdown.fromJson(Map<String, dynamic> json) =>
      _$PriceBreakdownFromJson(json);
}
