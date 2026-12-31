import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums.dart';
import '../geo_point.dart';
import '../money.dart';
import 'id_type.dart';

part 'catalog.freezed.dart';
part 'catalog.g.dart';

@freezed
abstract class ServiceCategory with _$ServiceCategory {
  const factory ServiceCategory({
    required String id,

    /// Localization key, not display text.
    required String labelKey,
    required String iconKey,
    required bool allowsCustom,

    /// Offer TTL for this category (spec default: 10 minutes).
    @Default(600) int offerTtlSeconds,

    /// Max counter rounds per negotiation thread (spec default: 5).
    @Default(5) int maxCounterRounds,

    /// Proof-of-execution required before the provider can mark a job of
    /// this category complete (spec: job_lifecycle.proof; backend
    /// `service_categories.proof_requirements`). Keys are [ProofKind] wire
    /// values ('photo', 'receipt', 'signature'), values the required count.
    /// Server-owned; empty map = no proofs required.
    @Default(<String, int>{}) Map<String, int> proofRequirements,

    /// Stored names by language code (`service_categories.display_names`,
    /// 20261103120100). Always has `en` on a real backend; empty in fixtures
    /// that predate it, where [labelKey] names the translation instead.
    @Default(<String, String>{}) Map<String, String> displayNames,

    /// Short descriptions for the service picker, by language code.
    @Default(<String, String>{}) Map<String, String> descriptions,

    /// False for a service no longer offered. It stays in the catalogue so
    /// requests that used it keep its name; pickers list active ones only.
    @Default(true) bool active,
  }) = _ServiceCategory;

  factory ServiceCategory.fromJson(Map<String, dynamic> json) =>
      _$ServiceCategoryFromJson(json);
}

/// Server-computed price band for a category (price intelligence feature):
/// P25/P50/P75 percentiles of completed jobs. Advisory only — the spec
/// forbids AI setting prices. [basis] tells the UI whether the band comes
/// from completed-job history or from rules (label rules bands as a rough
/// guide, ai-design §9).
@freezed
abstract class PriceBand with _$PriceBand {
  const factory PriceBand({
    required Money p25,
    required Money p50,
    required Money p75,
    required int sampleSize,
    required PriceBandConfidence confidence,
    required PriceBandBasis basis,
  }) = _PriceBand;

  factory PriceBand.fromJson(Map<String, dynamic> json) =>
      _$PriceBandFromJson(json);
}

@freezed
abstract class EmergencyNumber with _$EmergencyNumber {
  const factory EmergencyNumber({
    required String labelKey,
    required String number,
  }) = _EmergencyNumber;

  factory EmergencyNumber.fromJson(Map<String, dynamic> json) =>
      _$EmergencyNumberFromJson(json);
}

/// Client-safe subset of a country pack. All country behaviour is data.
/// One place a provider can serve (a `cities` row): a stable code for the
/// server and a name for people.
@freezed
abstract class ServiceArea with _$ServiceArea {
  const factory ServiceArea({required String code, required String name}) =
      _ServiceArea;

  factory ServiceArea.fromJson(Map<String, dynamic> json) =>
      _$ServiceAreaFromJson(json);
}

@freezed
abstract class CountryPack with _$CountryPack {
  const factory CountryPack({
    required String countryCode,
    required CountryStatus status,
    required String currencyCode,
    required List<String> supportedLanguages,
    required String defaultLanguage,
    required List<String> launchCities,
    required List<EmergencyNumber> emergencyNumbers,
    required int offerTtlSeconds,
    required int maxNegotiationRounds,
    Money? minWithdrawal,

    /// Where a provider can work: in Nigeria the 36 states and the FCT.
    /// [ServiceArea.code] is what `update_provider_service_areas` takes.
    @Default(<ServiceArea>[]) List<ServiceArea> serviceAreas,

    /// The ways this country signs people in: some of `phone`, `email`,
    /// `google`, `apple`. Empty means every way the app has.
    @Default(<String>[]) List<String> signInMethods,

    /// How customers pay here, in the order to offer them
    /// (`countries.config.client.payment_methods`): Nigeria bank transfer,
    /// card and USSD; Rwanda mobile money and card. The first is the one
    /// already ticked. The server refuses a method the pack does not name.
    /// Empty means the pack names none.
    @Default(<PaymentMethod>[]) List<PaymentMethod> paymentMethods,

    /// The mobile money networks to name under mobile money, e.g. MTN MoMo.
    @Default(<String>[]) List<String> mobileMoneyNetworks,

    /// The kinds of ID a person here may give, under the pack's own names
    /// and in its order (`countries.config.client.accepted_id_types`):
    /// Nigeria `nin`, `passport`, `drivers_licence`; Rwanda `national_id`,
    /// `passport`, `drivers_licence`, `resident_id`, `refugee_id`. The server
    /// refuses any other kind. Empty means the pack names none. A form offers
    /// [CountryPackSignIn.offeredIdTypes].
    @Default(<String>[]) List<String> acceptedIdTypes,

    /// What the server says about a kind of ID in place of the app's own
    /// words, by kind (`countries.config.client.id_type_details`). Mostly
    /// empty.
    @JsonKey(fromJson: idTypeDetailsFromWire, toJson: idTypeDetailsToWire)
    @Default(<String, IdTypeDetails>{})
    Map<String, IdTypeDetails> idTypeDetails,
  }) = _CountryPack;

  factory CountryPack.fromJson(Map<String, dynamic> json) =>
      _$CountryPackFromJson(json);
}

extension CountryPackSignIn on CountryPack {
  /// Whether [method] (`phone`, `email`, `google`, `apple`) is offered here.
  bool offersSignIn(String method) =>
      signInMethods.isEmpty || signInMethods.contains(method);

  /// The methods the payment screen offers: the pack's own, or card alone
  /// when the pack names none. Never a method the pack leaves out, so
  /// Nigeria is never offered mobile money.
  List<PaymentMethod> get offeredPaymentMethods => paymentMethods.isEmpty
      ? const <PaymentMethod>[PaymentMethod.card]
      : paymentMethods;

  /// The ID kinds the verification forms offer: the pack's own in the pack's
  /// order, or [fallbackIdTypes] when it names none. A Rwandan is never
  /// offered a BVN. A kind that has no words anywhere, neither the app's nor
  /// the server's, is left out, so the list can be empty.
  List<String> get offeredIdTypes => <String>{
    for (final kind
        in acceptedIdTypes.isEmpty ? fallbackIdTypes : acceptedIdTypes)
      if (knownIdTypes.contains(kind) ||
          (idTypeDetails[kind]?.canStandAlone ?? false))
        kind,
  }.toList();

  /// Whether an ID of this kind is sent with a picture of it.
  bool idTypeNeedsPhoto(String idType) =>
      idTypeDetails[idType]?.needsPhoto ?? true;

  /// Whether [number] can be a [idType], as far as that is certain: a NIN and
  /// a BVN from Nigeria have eleven digits each, however they are spaced or
  /// copied. Of anything else only an empty one is turned away here; the
  /// server judges the rest (`private.identity_number_fits`).
  bool idNumberFits(String idType, String number) {
    final cleaned = cleanIdNumber(number);
    return countryCode == 'NG' && (idType == 'nin' || idType == 'bvn')
        ? RegExp(r'^[0-9]{11}$').hasMatch(cleaned)
        : cleaned.isNotEmpty;
  }
}

/// One blurred area on the "providers near you" map: the centre of a grid
/// cell (about 1 km) and how many providers are in it. Never a provider's
/// position; a cell with too few providers is not shown at all.
@freezed
abstract class NearbyArea with _$NearbyArea {
  const factory NearbyArea({required GeoPoint center, required int providers}) =
      _NearbyArea;

  factory NearbyArea.fromJson(Map<String, dynamic> json) =>
      _$NearbyAreaFromJson(json);
}

/// How many providers are online within [radiusMeters] of a point, and the
/// areas dense enough to show (`nearby_providers`).
@freezed
abstract class NearbyProviders with _$NearbyProviders {
  const factory NearbyProviders({
    required int total,
    required int radiusMeters,
    required List<NearbyArea> areas,
  }) = _NearbyProviders;

  factory NearbyProviders.fromJson(Map<String, dynamic> json) =>
      _$NearbyProvidersFromJson(json);
}
