import 'dart:typed_data';

import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';

/// Row/jsonb → domain mappings shared by the Supabase repositories. Wire
/// values come from contracts/v1; anything unrecognized maps to the safest
/// default rather than throwing, because a new enum value on the server must
/// not break an old build.

UserMode userModeFromWire(Object? value) =>
    value == 'provider' ? UserMode.provider : UserMode.customer;

VerificationStatus verificationFromWire(Object? value) => switch (value) {
  'pending' => VerificationStatus.pending,
  'in_review' => VerificationStatus.inReview,
  'verified' => VerificationStatus.verified,
  'rejected' => VerificationStatus.rejected,
  _ => VerificationStatus.unverified,
};

TrustLevel trustLevelFromWire(Object? value) => switch (value) {
  'verified' => TrustLevel.verified,
  'trusted' => TrustLevel.trusted,
  'elite' => TrustLevel.elite,
  _ => TrustLevel.new_,
};

CountryStatus countryStatusFromWire(Object? value) => switch (value) {
  'beta' => CountryStatus.beta,
  'live' => CountryStatus.live,
  _ => CountryStatus.disabled,
};

/// A `profiles` row (own row, RLS-scoped) merged with the GoTrue identity for
/// phone/email, which the table deliberately does not carry.
AppUser appUserFromProfileRow(
  Map<String, dynamic> row, {
  String? phoneE164,
  String? email,
}) => AppUser(
  // profiles rows key the id as user_id; get_bootstrap's user object as id.
  id: SupabaseGateway.asId(row['user_id'] ?? row['id']),
  displayName: row['display_name'] as String? ?? '',
  // Nullable on a fresh signup before onboarding completes.
  countryCode: row['country_code'] as String? ?? '',
  preferredLanguage: row['language'] as String? ?? 'en',
  activeMode: userModeFromWire(row['active_mode']),
  customerVerification: verificationFromWire(row['customer_verification']),
  providerVerification: verificationFromWire(row['provider_verification']),
  trustLevel: trustLevelFromWire(row['trust_level']),
  createdAt: row['created_at'] == null
      ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
      : SupabaseGateway.asTimestamp(row['created_at']),
  phoneE164: phoneE164,
  email: email,
  // avatar_path is a storage path, not a URL — signed URLs are a later M9
  // slice (storage gateway), so photoUrl stays null for now.
  // get_bootstrap says `role_selected`; a profiles row has the timestamp. A
  // source with neither predates the role screen, so it counts as answered.
  roleSelected: row.containsKey('role_selected')
      ? row['role_selected'] != false
      : !row.containsKey('role_selected_at') || row['role_selected_at'] != null,
  signupRole: row['signup_role'] == null
      ? null
      : userModeFromWire(row['signup_role']),
  // The same reading for the phone number (OD-79): get_bootstrap says
  // `has_contact_phone`, a profiles row has the time it was saved, and a
  // source with neither predates the question.
  hasContactPhone: row.containsKey('has_contact_phone')
      ? row['has_contact_phone'] != false
      : !row.containsKey('contact_phone_set_at') ||
            row['contact_phone_set_at'] != null,
  providerStatus: providerStatusFromWire(row['provider_status']),
);

/// `set_contact_phone` and `my_contact_phone`: the caller's own number,
/// masked by the server.
ContactPhone contactPhoneFromJson(Map<String, dynamic> json) => ContactPhone(
  masked: json['masked'] as String? ?? '',
  verified: json['verified'] == true,
  // `my_contact_phone` reads the time from the profile through a left join.
  setAt: json['set_at'] == null
      ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
      : SupabaseGateway.asTimestamp(json['set_at']),
);

/// `get_bootstrap().user.provider_status`; null when the source has none.
ProviderStatus? providerStatusFromWire(Object? value) => switch (value) {
  'not_registered' => ProviderStatus.notRegistered,
  'pending_verification' => ProviderStatus.pendingVerification,
  'pending_approval' => ProviderStatus.pendingApproval,
  'approved' => ProviderStatus.approved,
  'rejected' => ProviderStatus.rejected,
  'suspended' => ProviderStatus.suspended,
  _ => null,
};

/// `my_ai_usage()`, and the `usage` object on a concierge reply.
AiUsage aiUsageFromJson(Map<String, dynamic> json) => AiUsage(
  dailyLimit: (json['daily_limit'] as num?)?.toInt() ?? 0,
  usedToday: (json['used_today'] as num?)?.toInt() ?? 0,
  remainingToday: (json['remaining_today'] as num?)?.toInt() ?? 0,
  monthlyLimit: (json['monthly_limit'] as num?)?.toInt() ?? 0,
  usedThisMonth: (json['used_this_month'] as num?)?.toInt() ?? 0,
  remainingThisMonth: (json['remaining_this_month'] as num?)?.toInt() ?? 0,
  dayResetsAt: SupabaseGateway.asTimestamp(json['day_resets_at']),
  monthResetsAt: SupabaseGateway.asTimestamp(json['month_resets_at']),
  credits: (json['credits'] as num?)?.toInt() ?? 0,
  suspendedUntil: json['suspended_until'] == null
      ? null
      : SupabaseGateway.asTimestamp(json['suspended_until']),
  available: json['available'] != false,
);

/// `cities` rows (`code, name`), sorted by name for a dropdown.
List<ServiceArea> serviceAreasFromRows(List<Map<String, dynamic>> rows) =>
    rows
        .map(
          (row) => ServiceArea(
            code: row['code'] as String,
            name: row['name'] as String,
          ),
        )
        .toList(growable: false)
      ..sort((a, b) => a.name.compareTo(b.name));

/// The `country_pack` object inside `get_bootstrap`'s payload. The emergency
/// numbers come from `client.emergency_numbers`, an empty list where the
/// pack lists none. Other fields the pack leaves out fall back to the spec
/// defaults.
CountryPack countryPackFromBootstrap(
  Map<String, dynamic> pack, {
  List<String> launchCities = const <String>[],
  List<ServiceArea> serviceAreas = const <ServiceArea>[],
}) {
  final currency = pack['currency'] as Map<String, dynamic>? ?? const {};
  final client = pack['client'] as Map<String, dynamic>? ?? const {};
  final emergency = client['emergency_numbers'] as List<dynamic>? ?? const [];
  return CountryPack(
    countryCode: pack['code'] as String,
    status: countryStatusFromWire(pack['status']),
    currencyCode: currency['code'] as String? ?? 'NGN',
    supportedLanguages:
        (pack['supported_languages'] as List<dynamic>? ?? const ['en'])
            .cast<String>(),
    defaultLanguage: pack['default_language'] as String? ?? 'en',
    launchCities: launchCities,
    serviceAreas: serviceAreas,
    emergencyNumbers: <EmergencyNumber>[
      for (final e in emergency)
        if (e is Map<String, dynamic>)
          EmergencyNumber(
            labelKey: e['label_key'] as String? ?? 'sosEmergencyGeneral',
            number: e['number'] as String? ?? '',
          ),
    ],
    offerTtlSeconds: (client['offer_ttl_seconds'] as num?)?.toInt() ?? 600,
    maxNegotiationRounds: (client['max_counter_rounds'] as num?)?.toInt() ?? 5,
    signInMethods: <String>[
      for (final m in client['sign_in_methods'] as List<dynamic>? ?? const [])
        if (m is String) m,
    ],
    paymentMethods: <PaymentMethod>[
      for (final m in client['payment_methods'] as List<dynamic>? ?? const [])
        if (knownPaymentMethodFromWire(m) case final PaymentMethod method)
          method,
    ],
    mobileMoneyNetworks: <String>[
      for (final n
          in client['mobile_money_networks'] as List<dynamic>? ?? const [])
        if (n is String) n,
    ],
    acceptedIdTypes: <String>[
      if (client['accepted_id_types'] case final List<dynamic> kinds)
        for (final kind in kinds)
          if (kind is String && kind.trim().isNotEmpty) kind.trim(),
    ],
    idTypeDetails: idTypeDetailsFromWire(client['id_type_details']),
  );
}

/// A pack's method name, or null for one this app does not know: unlike
/// [paymentMethodFromWire] it never falls back to card, so a pack can only
/// ever narrow what the payment screen offers.
PaymentMethod? knownPaymentMethodFromWire(Object? value) => switch (value) {
  'card' => PaymentMethod.card,
  'bank_transfer' => PaymentMethod.bankTransfer,
  'mobile_money' => PaymentMethod.mobileMoney,
  'ussd' => PaymentMethod.ussd,
  _ => null,
};

/// A `notifications` row. NOTE (M9 alignment, tracked in HANDOFF): the wire
/// carries title_key/body_key/params and never text; the domain model still
/// has pre-rendered title/body from the mock era, so the keys are mapped
/// through verbatim until the notification-center slice switches the model
/// to keys + params and renders from ARB.
AppNotification appNotificationFromRow(Map<String, dynamic> row) =>
    AppNotification(
      id: SupabaseGateway.asId(row['id']),
      kind: row['kind'] as String? ?? '',
      title: row['title_key'] as String? ?? '',
      body: row['body_key'] as String? ?? '',
      read: row['read_at'] != null,
      createdAt: SupabaseGateway.asTimestamp(row['created_at']),
      deeplink: row['deep_link'] as String?,
    );

/// A `get_price_band` row. Confidence is a display bucketing derived from the
/// sample size (not money arithmetic).
PriceBand priceBandFromRow(Map<String, dynamic> row) {
  final currency = row['currency'] as String;
  final sampleSize = (row['sample_size'] as num).toInt();
  return PriceBand(
    p25: Money(SupabaseGateway.asMinorUnits(row['p25_minor']), currency),
    p50: Money(SupabaseGateway.asMinorUnits(row['p50_minor']), currency),
    p75: Money(SupabaseGateway.asMinorUnits(row['p75_minor']), currency),
    sampleSize: sampleSize,
    confidence: sampleSize < 30
        ? PriceBandConfidence.low
        : sampleSize < 100
        ? PriceBandConfidence.medium
        : PriceBandConfidence.high,
    basis: row['basis'] == 'history'
        ? PriceBandBasis.history
        : PriceBandBasis.rules,
  );
}

/// A `service_categories` row. The domain `id` stays the category KEY (the
/// seed guarantees keys match the app fixtures and `create_request` resolves
/// `category_key`); the uuid is kept only in the repository's key→uuid map
/// for the RPCs that take `category_id`.
ServiceCategory serviceCategoryFromRow(Map<String, dynamic> row) {
  final requirements = <String, int>{};
  final raw = row['proof_requirements'];
  if (raw is Map<String, dynamic>) {
    for (final entry in raw.entries) {
      final count = (entry.value as num?)?.toInt() ?? 0;
      if (count > 0) requirements[entry.key] = count;
    }
  }
  return ServiceCategory(
    id: row['key'] as String,
    labelKey: row['name_key'] as String? ?? 'catCustom',
    iconKey: row['icon_key'] as String? ?? 'magic',
    allowsCustom: row['allows_custom'] as bool? ?? false,
    offerTtlSeconds: (row['offer_ttl_seconds'] as num?)?.toInt() ?? 600,
    maxCounterRounds: (row['max_counter_rounds'] as num?)?.toInt() ?? 5,
    proofRequirements: requirements,
    displayNames: _texts(row['display_names']),
    active: row['active'] as bool? ?? true,
    descriptions: _texts(row['descriptions']),
  );
}

/// A `{language: text}` object from the catalogue; anything else is dropped.
Map<String, String> _texts(Object? raw) => <String, String>{
  if (raw is Map)
    for (final entry in raw.entries)
      if (entry.key is String && entry.value is String && entry.value != '')
        entry.key as String: entry.value as String,
};

JobStatus jobStatusFromWire(Object? value) => switch (value) {
  'draft' => JobStatus.draft,
  'published' => JobStatus.published,
  'offers_received' => JobStatus.offersReceived,
  'negotiating' => JobStatus.negotiating,
  'agreed' => JobStatus.agreed,
  'payment_pending' => JobStatus.paymentPending,
  'paid_held' => JobStatus.paidHeld,
  'assigned' => JobStatus.assigned,
  'en_route' => JobStatus.enRoute,
  'arrived' => JobStatus.arrived,
  'in_progress' => JobStatus.inProgress,
  'completed_by_provider' => JobStatus.completedByProvider,
  'confirmed' => JobStatus.confirmed,
  'settlement_pending' => JobStatus.settlementPending,
  'settled' => JobStatus.settled,
  'closed' => JobStatus.closed,
  'expired' => JobStatus.expired,
  'disputed' => JobStatus.disputed,
  'refunded' => JobStatus.refunded,
  // Unknown values degrade to a terminal, non-actionable state.
  _ => JobStatus.cancelled,
};

String jobStatusToWire(JobStatus status) => switch (status) {
  JobStatus.draft => 'draft',
  JobStatus.published => 'published',
  JobStatus.offersReceived => 'offers_received',
  JobStatus.negotiating => 'negotiating',
  JobStatus.agreed => 'agreed',
  JobStatus.paymentPending => 'payment_pending',
  JobStatus.paidHeld => 'paid_held',
  JobStatus.assigned => 'assigned',
  JobStatus.enRoute => 'en_route',
  JobStatus.arrived => 'arrived',
  JobStatus.inProgress => 'in_progress',
  JobStatus.completedByProvider => 'completed_by_provider',
  JobStatus.confirmed => 'confirmed',
  JobStatus.settlementPending => 'settlement_pending',
  JobStatus.settled => 'settled',
  JobStatus.closed => 'closed',
  JobStatus.cancelled => 'cancelled',
  JobStatus.expired => 'expired',
  JobStatus.disputed => 'disputed',
  JobStatus.refunded => 'refunded',
};

OfferStatus offerStatusFromWire(Object? value) => switch (value) {
  'pending' => OfferStatus.pending,
  'countered' => OfferStatus.countered,
  'accepted' => OfferStatus.accepted,
  'declined' => OfferStatus.declined,
  'withdrawn' => OfferStatus.withdrawn,
  // Unknown values degrade to a terminal, non-actionable state.
  _ => OfferStatus.expired,
};

Urgency urgencyFromWire(Object? value) => switch (value) {
  'flexible' => Urgency.flexible,
  'urgent' => Urgency.urgent,
  'emergency' => Urgency.emergency,
  _ => Urgency.standard,
};

/// A point as the server sends it. A `geography` column read through
/// PostgREST arrives as hex EWKB (`0101000020E6100000…`), because PostGIS
/// gives `geography` no JSON cast, and every spatial column in the schema is a
/// `geography`. An RPC that builds GeoJSON sends
/// `{type: 'Point', coordinates: [lng, lat]}`. Both are read; anything else is
/// no point (audit 2026-12-19b, A.17).
GeoPoint? geoPointFromWire(Object? value) {
  if (value is String) return _geoPointFromEwkbHex(value);
  if (value is! Map<String, dynamic>) return null;
  final coords = value['coordinates'];
  if (coords is! List<dynamic> || coords.length < 2) return null;
  final lng = (coords[0] as num?)?.toDouble();
  final lat = (coords[1] as num?)?.toDouble();
  if (lat == null || lng == null) return null;
  return _validPoint(lat, lng);
}

final RegExp _hex = RegExp(r'^[0-9a-fA-F]+$');

/// (E)WKB: a byte-order byte, a uint32 geometry type (bit 0x20000000 says a
/// 4-byte SRID follows), then x (longitude) and y (latitude) as float64s.
GeoPoint? _geoPointFromEwkbHex(String hex) {
  if (hex.length < 42 || hex.length.isOdd || !_hex.hasMatch(hex)) return null;
  final bytes = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  final endian = switch (bytes[0]) {
    0 => Endian.big,
    1 => Endian.little,
    _ => null,
  };
  if (endian == null) return null;
  final data = ByteData.sublistView(bytes);
  final type = data.getUint32(1, endian);
  // 1 is a point; ISO WKB writes a point with Z or M as 1001, 2001 or 3001.
  if ((type & 0x0FFFFFFF) % 1000 != 1) return null;
  final at = (type & 0x20000000) != 0 ? 9 : 5;
  if (bytes.length < at + 16) return null;
  return _validPoint(
    data.getFloat64(at + 8, endian),
    data.getFloat64(at, endian),
  );
}

GeoPoint? _validPoint(double lat, double lng) =>
    lat.isFinite && lng.isFinite && lat.abs() <= 90 && lng.abs() <= 180
    ? GeoPoint(latitude: lat, longitude: lng)
    : null;

Money? moneyOrNull(Object? minorUnits, String currency) => minorUnits == null
    ? null
    : Money(SupabaseGateway.asMinorUnits(minorUnits), currency);

/// The `jobs` row joined to a request, mapped to the agreed-price breakdown.
/// Money columns stay null until the payment phase — the breakdown only
/// exists once the server has computed the commission (contract: jobs table).
PriceBreakdown? breakdownFromJobRow(Map<String, dynamic>? jobRow) {
  if (jobRow == null) return null;
  final gross = jobRow['agreed_amount_minor'];
  final commission = jobRow['commission_minor'];
  final net = jobRow['net_minor'];
  if (gross == null || commission == null || net == null) return null;
  final currency = jobRow['currency'] as String? ?? 'NGN';
  return PriceBreakdown(
    gross: Money(SupabaseGateway.asMinorUnits(gross), currency),
    platformCommission: Money(
      SupabaseGateway.asMinorUnits(commission),
      currency,
    ),
    net: Money(SupabaseGateway.asMinorUnits(net), currency),
    // The jobs table's net IS the provider payout basis (contract: jobs).
    providerPayout: Money(SupabaseGateway.asMinorUnits(net), currency),
    commissionRateBps: (jobRow['commission_rate_bps'] as num?)?.toInt() ?? 0,
    estimatedGatewayFee: moneyOrNull(
      jobRow['estimated_gateway_fee_minor'],
      currency,
    ),
    actualGatewayFee: moneyOrNull(jobRow['actual_gateway_fee_minor'], currency),
    tip: moneyOrNull(jobRow['tip_minor'], currency),
    // Zero is what every job without a split carries; only a real one is a line.
    disputeAdjustment: switch (jobRow['dispute_adjustment_minor']) {
      final Object minor when SupabaseGateway.asMinorUnits(minor) != 0 => Money(
        SupabaseGateway.asMinorUnits(minor),
        currency,
      ),
      _ => null,
    },
  );
}

PlaceRef _placeRef(String? label, Object? point, String? landmarkNote) =>
    PlaceRef(
      label: label ?? '',
      point: geoPointFromWire(point),
      landmarkNote: landmarkNote,
    );

/// A `requests` row with the `service_categories(key)` embed and the to-one
/// `jobs` embed. PostgREST returns a reverse-FK to-one as either an object or
/// a single-element array depending on the uniqueness metadata — both are
/// accepted. [mediaPaths] come from `request_media` (loaded separately to
/// avoid an N+1 on list queries).
JobRequest jobRequestFromRow(
  Map<String, dynamic> row, {
  List<String> mediaPaths = const <String>[],
}) {
  final currency = row['currency'] as String? ?? 'NGN';
  final isCustom = row['is_custom_category'] as bool? ?? false;
  final category = row['service_categories'];
  final categoryKey = category is Map<String, dynamic>
      ? category['key'] as String?
      : null;
  final jobsRaw = row['jobs'];
  Map<String, dynamic>? jobRow;
  if (jobsRaw is Map<String, dynamic>) {
    jobRow = jobsRaw;
  } else if (jobsRaw is List<dynamic> && jobsRaw.isNotEmpty) {
    jobRow = jobsRaw.first as Map<String, dynamic>;
  }
  final breakdown = breakdownFromJobRow(jobRow);
  final destinationLabel = row['destination_label'] as String?;
  return JobRequest(
    id: SupabaseGateway.asId(row['id']),
    customerId: SupabaseGateway.asId(row['customer_id']),
    categoryId: isCustom ? 'custom' : (categoryKey ?? 'custom'),
    isCustomCategory: isCustom,
    description: row['description'] as String? ?? '',
    mediaPaths: mediaPaths,
    pickup: _placeRef(
      row['pickup_label'] as String?,
      row['pickup_point'],
      row['pickup_landmark_note'] as String?,
    ),
    destination: destinationLabel == null
        ? null
        : _placeRef(
            destinationLabel,
            row['destination_point'],
            row['destination_landmark_note'] as String?,
          ),
    urgency: urgencyFromWire(row['urgency']),
    status: jobStatusFromWire(row['status']),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    scheduledAt: row['scheduled_at'] == null
        ? null
        : SupabaseGateway.asTimestamp(row['scheduled_at']),
    preferredPrice: moneyOrNull(row['preferred_price_minor'], currency),
    itemFloat: moneyOrNull(row['item_float_minor'], currency),
    declaredValue: moneyOrNull(row['declared_value_minor'], currency),
    agreedPrice: jobRow == null
        ? null
        : moneyOrNull(jobRow['agreed_amount_minor'], currency),
    agreedBreakdown: breakdown,
    providerId: jobRow?['provider_id'] as String?,
    workerId: jobRow?['worker_id'] as String?,
    expiresAt: row['expires_at'] == null
        ? null
        : SupabaseGateway.asTimestamp(row['expires_at']),
    finishedAt: jobRow?['confirmed_at'] == null
        ? null
        : SupabaseGateway.asTimestamp(jobRow!['confirmed_at']),
    pickedThreadId: row['picked_thread_id'] == null
        ? null
        : SupabaseGateway.asId(row['picked_thread_id']),
  );
}

/// An `offers` row. Provider display fields (name/rating/trust) come from a
/// `get_provider_card` row — the offers table deliberately does not denormalize
/// them. [card] is a `get_provider_card` row or null (unknown provider).
Offer offerFromRow(Map<String, dynamic> row, {Map<String, dynamic>? card}) {
  final currency = row['currency'] as String? ?? 'NGN';
  final round = (row['round'] as num?)?.toInt() ?? 1;
  return Offer(
    id: SupabaseGateway.asId(row['id']),
    requestId: SupabaseGateway.asId(row['request_id']),
    providerId: SupabaseGateway.asId(row['provider_id']),
    threadId: row['thread_id'] == null
        ? null
        : SupabaseGateway.asId(row['thread_id']),
    // A business provider is shown by its business name, not its owner's (2026-12-10).
    providerName: _cardName(card),
    // rating_avg_milli is an integer milli-rating (4250 → 4.25 stars).
    providerRating: ((card?['rating_avg_milli'] as num?)?.toInt() ?? 0) / 1000,
    providerRatingCount: (card?['rating_count'] as num?)?.toInt(),
    providerJobsCompleted: (card?['jobs_completed'] as num?)?.toInt(),
    providerTrustLevel: trustLevelFromWire(card?['trust_level']),
    // Only a clear yes: a card that does not say so gives no badge.
    providerVerified: card?['verified'] == true,
    amount: Money(SupabaseGateway.asMinorUnits(row['amount_minor']), currency),
    status: offerStatusFromWire(row['status']),
    round: round,
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    // Who wrote the row decides whose turn it is (ERR_OFFER_NOT_YOUR_TURN).
    // Rounds alternate starting with the provider, so a row selected without
    // the column still lands on the right side.
    authorSide: row['author_side'] == null
        ? (round.isOdd ? UserMode.provider : UserMode.customer)
        : userModeFromWire(row['author_side']),
    message: row['message'] as String?,
    expiresAt: row['expires_at'] == null
        ? null
        : SupabaseGateway.asTimestamp(row['expires_at']),
    // distanceMeters / etaMinutes / payoutEstimate are rank_offers display
    // fields — deferred (HANDOFF M9.2 follow-up).
  );
}

/// A `rank_offers` row (M9.10). `score` is numeric-as-string on the wire —
/// parsed once via [SupabaseGateway.asDecimal]; money stays integer minor
/// units. A missing or wrongly-shaped `factors` object degrades to neutral
/// defaults rather than failing the row.
RankedOffer rankedOfferFromRow(Map<String, dynamic> row) {
  final currency = row['currency'] as String? ?? 'NGN';
  final factorsWire = row['factors'];
  final factors = factorsWire is Map
      ? Map<String, dynamic>.from(factorsWire)
      : const <String, dynamic>{};
  return RankedOffer(
    offerId: SupabaseGateway.asId(row['offer_id']),
    providerId: SupabaseGateway.asId(row['provider_id']),
    displayName: row['display_name'] as String? ?? '',
    amount: Money(SupabaseGateway.asMinorUnits(row['amount_minor']), currency),
    score: SupabaseGateway.asDecimal(row['score']),
    // rating_avg_milli is an integer milli-rating (4250 → 4.25 stars).
    ratingAvg: ((row['rating_avg_milli'] as num?)?.toInt() ?? 0) / 1000,
    ratingCount: (row['rating_count'] as num?)?.toInt() ?? 0,
    // completion_rate_bps is basis points (9500 → 0.95).
    completionRate:
        ((row['completion_rate_bps'] as num?)?.toInt() ?? 0) / 10000,
    factors: RankedOfferFactors(
      cheapest: factors['cheapest'] == true,
      newProvider: factors['new_provider'] == true,
      offersCompared: (factors['offers_compared'] as num?)?.toInt() ?? 1,
    ),
    distanceKm: row['distance_km'] == null
        ? null
        : SupabaseGateway.asDecimal(row['distance_km']),
  );
}

/// The single `nearby_providers` row: a total and blurred grid cells.
NearbyProviders nearbyProvidersFromRow(Map<String, dynamic> row) {
  final areas = row['areas'];
  return NearbyProviders(
    total: (row['total'] as num?)?.toInt() ?? 0,
    radiusMeters: (row['radius_m'] as num?)?.toInt() ?? 5000,
    areas: <NearbyArea>[
      if (areas is List)
        for (final a in areas)
          if (a is Map)
            NearbyArea(
              center: GeoPoint(
                latitude: (a['lat'] as num).toDouble(),
                longitude: (a['lng'] as num).toDouble(),
              ),
              providers: (a['providers'] as num?)?.toInt() ?? 0,
            ),
    ],
  );
}

// ---------------------------------------------------------------------------
// M9.3: payments, job progress (PINs/proofs), ratings, safety.
// ---------------------------------------------------------------------------

PaymentStatus paymentStatusFromWire(Object? value) => switch (value) {
  'pending' => PaymentStatus.pending,
  'held' => PaymentStatus.held,
  'failed' => PaymentStatus.failed,
  'refunded' => PaymentStatus.refunded,
  'partially_refunded' => PaymentStatus.partiallyRefunded,
  _ => PaymentStatus.unpaid,
};

PaymentMethod paymentMethodFromWire(Object? value) => switch (value) {
  'bank_transfer' => PaymentMethod.bankTransfer,
  'mobile_money' => PaymentMethod.mobileMoney,
  'ussd' => PaymentMethod.ussd,
  _ => PaymentMethod.card,
};

/// A whole-number `remote_config` value (jsonb: a number, or a string an
/// operator typed), or [fallback] when it is missing, malformed or not
/// positive.
int positiveConfigInt(Object? value, {required int fallback}) {
  final parsed = switch (value) {
    final num number => number.toInt(),
    final String text => int.tryParse(text.trim()),
    _ => null,
  };
  return parsed != null && parsed > 0 ? parsed : fallback;
}

/// `payments.kind`. Every payment was a job payment before kinds existed.
PaymentKind paymentKindFromWire(Object? value) => switch (value) {
  'tip' => PaymentKind.tip,
  'float_top_up' => PaymentKind.floatTopUp,
  _ => PaymentKind.job,
};

/// `float_top_ups.status`. An unknown value reads as cancelled, the state
/// that offers nobody an action.
FloatTopUpStatus floatTopUpStatusFromWire(Object? value) => switch (value) {
  'requested' => FloatTopUpStatus.requested,
  'approved' => FloatTopUpStatus.approved,
  'paid' => FloatTopUpStatus.paid,
  'declined' => FloatTopUpStatus.declined,
  'expired' => FloatTopUpStatus.expired,
  'refunded' => FloatTopUpStatus.refunded,
  _ => FloatTopUpStatus.cancelled,
};

DateTime? _timestampOrNull(Object? value) =>
    value == null ? null : SupabaseGateway.asTimestamp(value);

/// A `float_top_ups` row. `amount_minor` is the server's generated
/// difference, never worked out here.
FloatTopUp floatTopUpFromRow(Map<String, dynamic> row) {
  final currency = _currencyOf(row);
  Money m(String column) =>
      Money(SupabaseGateway.asMinorUnits(row[column]), currency);
  return FloatTopUp(
    id: SupabaseGateway.asId(row['id']),
    jobId: SupabaseGateway.asId(row['request_id']),
    float: m('float_minor'),
    spent: m('spent_minor'),
    amount: m('amount_minor'),
    status: floatTopUpStatusFromWire(row['status']),
    respondBy: SupabaseGateway.asTimestamp(row['respond_by']),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    receiptPath: row['receipt_path'] as String?,
    paymentId: row['payment_id'] == null
        ? null
        : SupabaseGateway.asId(row['payment_id']),
    respondedAt: _timestampOrNull(row['responded_at']),
    paidAt: _timestampOrNull(row['paid_at']),
  );
}

/// The goods money from the request's float, its `jobs` row and its top-up.
/// Null when the request carries no float.
ItemFloat? itemFloatFromRows({
  required String jobId,
  required Map<String, dynamic>? request,
  required Map<String, dynamic>? job,
  required Map<String, dynamic>? topUp,
}) {
  final floatMinor = request?['item_float_minor'];
  if (floatMinor == null) return null;
  final minor = SupabaseGateway.asMinorUnits(floatMinor);
  if (minor <= 0) return null;
  final currency =
      job?['currency'] as String? ?? request?['currency'] as String? ?? 'NGN';
  return ItemFloat(
    jobId: jobId,
    float: Money(minor, currency),
    spent: moneyOrNull(job?['item_float_spent_minor'], currency),
    receiptPath: job?['item_float_receipt_path'] as String?,
    approvedAt: _timestampOrNull(job?['item_float_approved_at']),
    reimbursed: moneyOrNull(job?['item_float_released_minor'], currency),
    completedAt: _timestampOrNull(job?['completed_at']),
    submittedAt: _timestampOrNull(job?['item_float_submitted_at']),
    topUp: topUp == null ? null : floatTopUpFromRow(topUp),
  );
}

String paymentMethodToWire(PaymentMethod method) => switch (method) {
  PaymentMethod.card => 'card',
  PaymentMethod.bankTransfer => 'bank_transfer',
  PaymentMethod.mobileMoney => 'mobile_money',
  PaymentMethod.ussd => 'ussd',
};

ProofKind proofKindFromWire(Object? value) => switch (value) {
  'receipt' => ProofKind.receipt,
  'signature' => ProofKind.signature,
  _ => ProofKind.photo,
};

/// The wire `sos_status` enum is richer than the domain's (open, acknowledged,
/// dispatched, resolved, false_alarm): the three in-flight values all render
/// as "active" in the app; false_alarm reads as resolved.
SosStatus sosStatusFromWire(Object? value) => switch (value) {
  'resolved' || 'false_alarm' => SosStatus.resolved,
  _ => SosStatus.active,
};

/// A `payments` row. Column grants deliberately exclude `checkout_url` (it
/// comes from `get_payment_checkout`), so the entity never carries it.
/// `method` is nullable on the wire until start_payment fills it in; the safe
/// default renders as card.
Payment paymentFromRow(Map<String, dynamic> row) => Payment(
  id: SupabaseGateway.asId(row['id']),
  jobId: SupabaseGateway.asId(row['request_id']),
  amount: Money(
    SupabaseGateway.asMinorUnits(row['amount_minor']),
    row['currency'] as String? ?? 'NGN',
  ),
  method: paymentMethodFromWire(row['method']),
  status: paymentStatusFromWire(row['status']),
  createdAt: SupabaseGateway.asTimestamp(row['created_at']),
  gatewayReference: row['gateway_reference'] as String?,
  paidAt: row['confirmed_at'] == null
      ? null
      : SupabaseGateway.asTimestamp(row['confirmed_at']),
  expiresAt: row['expires_at'] == null
      ? null
      : SupabaseGateway.asTimestamp(row['expires_at']),
  failureReasonKey: row['failed_reason_key'] as String?,
  jobAmount: moneyOrNull(row['job_amount_minor'], _currencyOf(row)),
  discount: moneyOrNull(row['discount_minor'], _currencyOf(row)),
  itemFloat: moneyOrNull(row['float_minor'], _currencyOf(row)),
  floatSurcharge: moneyOrNull(row['float_surcharge_minor'], _currencyOf(row)),
  serviceCharge: moneyOrNull(row['service_charge_minor'], _currencyOf(row)),
  serviceChargeBps: (row['service_charge_bps'] as num?)?.toInt(),
  kind: paymentKindFromWire(row['kind']),
);

String _currencyOf(Map<String, dynamic> row) =>
    row['currency'] as String? ?? 'NGN';

/// A `get_payment_quote` row: every line the customer is shown before paying.
PaymentQuote paymentQuoteFromRow(Map<String, dynamic> row) {
  final currency = row['currency'] as String? ?? 'NGN';
  Money m(String column) =>
      Money(SupabaseGateway.asMinorUnits(row[column] ?? 0), currency);
  return PaymentQuote(
    price: m('price_minor'),
    discount: m('discount_minor'),
    serviceChargeBps: (row['service_charge_bps'] as num?)?.toInt() ?? 0,
    serviceCharge: m('service_charge_minor'),
    itemFloat: m('float_minor'),
    floatSurcharge: m('float_surcharge_minor'),
    total: m('total_minor'),
  );
}

/// A `proofs` row. `device_point` is the same GeoJSON shape as the request
/// points; the domain keeps lat/lng as plain doubles.
Proof proofFromRow(Map<String, dynamic> row) {
  final point = geoPointFromWire(row['device_point']);
  return Proof(
    id: SupabaseGateway.asId(row['id']),
    jobId: SupabaseGateway.asId(row['request_id']),
    providerId: SupabaseGateway.asId(row['uploaded_by']),
    kind: proofKindFromWire(row['kind']),
    storagePath: row['storage_path'] as String? ?? '',
    createdAt: SupabaseGateway.asTimestamp(row['server_received_at']),
    capturedAt: row['device_captured_at'] == null
        ? null
        : SupabaseGateway.asTimestamp(row['device_captured_at']),
    lat: point?.latitude,
    lng: point?.longitude,
  );
}

/// A `ratings` row (RLS scopes visibility to rater/ratee). `tags` are the
/// localization keys the rater picked.
Rating ratingFromRow(Map<String, dynamic> row) => Rating(
  id: SupabaseGateway.asId(row['id']),
  jobId: SupabaseGateway.asId(row['request_id']),
  raterId: SupabaseGateway.asId(row['rater_id']),
  rateeId: SupabaseGateway.asId(row['ratee_id']),
  stars: (row['stars'] as num?)?.toInt() ?? 0,
  tagKeys: (row['tags'] as List<dynamic>? ?? const <dynamic>[]).cast<String>(),
  comment: row['comment'] as String?,
  createdAt: SupabaseGateway.asTimestamp(row['created_at']),
);

/// An `sos_incidents` row. `request_id` is nullable on the wire (SOS can be
/// raised outside a job); the domain requires a job id, so a jobless alert
/// carries an empty one — the SOS UI only exists inside a job today.
SosAlert sosAlertFromRow(Map<String, dynamic> row) => SosAlert(
  id: SupabaseGateway.asId(row['id']),
  jobId: row['request_id'] as String? ?? '',
  triggeredBy: SupabaseGateway.asId(row['raised_by']),
  status: sosStatusFromWire(row['status']),
  createdAt: SupabaseGateway.asTimestamp(row['created_at']),
  location: geoPointFromWire(row['point']),
  trustedContactsNotified:
      (row['trusted_contacts_notified'] as num?)?.toInt() ?? 0,
);

/// The `verify_pin` jsonb result: `{verified, status, attempts_remaining}` —
/// a wrong PIN is a result, not an error (the attempt counter would roll back
/// with the exception otherwise). ERR_PIN_ATTEMPTS_EXCEEDED still raises.
PinVerificationResult pinVerificationFromWire(Object? value) {
  final map = value as Map<String, dynamic>;
  return PinVerificationResult(
    verified: map['verified'] as bool? ?? false,
    status: jobStatusFromWire(map['status']),
    attemptsRemaining: (map['attempts_remaining'] as num?)?.toInt() ?? 0,
  );
}

// ---------------------------------------------------------------------------
// M9.4: wallet, referrals, disputes.
// ---------------------------------------------------------------------------

DisputeStatus disputeStatusFromWire(Object? value) => switch (value) {
  'under_review' => DisputeStatus.inReview,
  'resolved' => DisputeStatus.resolved,
  'withdrawn' => DisputeStatus.withdrawn,
  // Unknown values render as open (still active) rather than closing a
  // dispute the user may still need to act on.
  _ => DisputeStatus.open,
};

/// The dispute reasons the app offers, as the codes `open_dispute` accepts
/// (`^[a-z0-9_]{3,60}$`). The web app sends the same four codes, so a dispute
/// reads the same whichever app opened it.
const Map<String, String> _disputeReasonWire = <String, String>{
  'disputeReasonNotDelivered': 'not_delivered',
  'disputeReasonDamaged': 'damaged',
  'disputeReasonLate': 'late',
  'disputeReasonOther': 'other',
  // Support's review of a paid job that stopped moving; no party can pick it.
  'disputeReasonStalledJob': 'stalled_job',
};

/// The wire code for an app reason key; a key that is already a code passes through.
String disputeReasonToWire(String reasonKey) =>
    _disputeReasonWire[reasonKey] ?? reasonKey;

/// `resolve_dispute`'s resolution keys (sent by the admin console) as the app's
/// l10n keys.
const Map<String, String> _disputeResolutionKeys = <String, String>{
  'full_refund': 'disputeResolvedFullRefund',
  'partial_refund': 'disputeResolvedPartialRefund',
  'released_to_provider': 'disputeResolvedReleased',
  'dispute_rejected': 'disputeResolvedRejected',
  'charged_back': 'disputeResolvedChargedBack',
};

/// The app's l10n key for a resolution wire key; an unknown key passes through.
String disputeResolutionNoteKey(String resolutionKey) =>
    _disputeResolutionKeys[resolutionKey] ?? resolutionKey;

/// The app's reason key for a wire code, so the label lookup finds it.
String disputeReasonFromWire(String code) {
  for (final entry in _disputeReasonWire.entries) {
    if (entry.value == code) return entry.key;
  }
  return code;
}

/// A `disputes` row with the `requests(currency)` embed (the table itself
/// carries no currency, so the refund money needs the request's). Evidence
/// paths come from `dispute_evidence`, loaded separately.
Dispute disputeFromRow(
  Map<String, dynamic> row, {
  List<String> evidencePaths = const <String>[],
}) {
  final request = row['requests'];
  final currency = request is Map<String, dynamic>
      ? request['currency'] as String? ?? 'NGN'
      : 'NGN';
  return Dispute(
    id: SupabaseGateway.asId(row['id']),
    jobId: SupabaseGateway.asId(row['request_id']),
    openedBy: SupabaseGateway.asId(row['opened_by']),
    reasonKey: disputeReasonFromWire(row['reason_code'] as String? ?? ''),
    status: disputeStatusFromWire(row['status']),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    details: row['description'] as String?,
    evidencePaths: evidencePaths.isEmpty ? null : evidencePaths,
    slaDeadline: row['sla_due_at'] == null
        ? null
        : SupabaseGateway.asTimestamp(row['sla_due_at']),
    resolutionNoteKey: row['resolution_key'] == null
        ? null
        : _disputeResolutionKeys[row['resolution_key']] ??
              row['resolution_key'] as String,
    refundAmount: moneyOrNull(row['refund_minor'], currency),
  );
}

DisputeRole? disputeRoleFromWire(Object? value) => switch (value) {
  'customer' => DisputeRole.customer,
  'provider' => DisputeRole.provider,
  _ => null,
};

DisputeFault? disputeFaultFromWire(Object? value) => switch (value) {
  'customer' => DisputeFault.customer,
  'provider' => DisputeFault.provider,
  'platform' => DisputeFault.platform,
  'none' => DisputeFault.none,
  _ => null,
};

List<Map<String, dynamic>> _jsonList(Object? value) => value is List
    ? value
          .whereType<Map<dynamic, dynamic>>()
          .map(Map<String, dynamic>.from)
          .toList()
    : const <Map<String, dynamic>>[];

/// A decision as one side sees it (`outcome` in `my_disputes` and
/// `get_my_dispute`). The server sends only the amounts that side may see; a
/// null amount is one it could not state, never zero.
DisputeOutcome disputeOutcomeFromJson(
  Map<String, dynamic> json,
  String currency,
) {
  final reason = (json['party_reason'] as String?)?.trim();
  return DisputeOutcome(
    resolutionKey: json['resolution_key'] as String? ?? '',
    partyReason: reason == null || reason.isEmpty ? null : reason,
    fault: disputeFaultFromWire(json['fault']),
    resolvedAt: _timestampOrNull(json['resolved_at']),
    refundOnJob: moneyOrNull(json['refund_on_job_minor'], currency),
    serviceChargeReturned: moneyOrNull(
      json['service_charge_returned_minor'],
      currency,
    ),
    customerReturned: moneyOrNull(json['customer_returned_minor'], currency),
    providerReceived: moneyOrNull(json['provider_received_minor'], currency),
  );
}

/// One dispute from `my_disputes` (the summary) or `get_my_dispute` (the
/// summary plus this person's evidence, questions and what they may do).
Dispute disputeFromPartyJson(Map<String, dynamic> json) {
  final currency = json['currency'] as String? ?? 'NGN';
  final outcomeJson = json['outcome'];
  final outcome = outcomeJson is Map
      ? disputeOutcomeFromJson(Map<String, dynamic>.from(outcomeJson), currency)
      : null;
  final evidence = _jsonList(json['my_evidence'])
      .map(
        (item) => DisputeEvidence(
          id: SupabaseGateway.asId(item['id']),
          kind: item['kind'] as String? ?? 'note',
          storagePath: item['storage_path'] as String?,
          note: item['note'] as String?,
          createdAt: SupabaseGateway.asTimestamp(item['created_at']),
        ),
      )
      .toList(growable: false);
  final paths = evidence
      .map((DisputeEvidence e) => e.storagePath)
      .whereType<String>()
      .toList(growable: false);
  return Dispute(
    id: SupabaseGateway.asId(json['id']),
    jobId: SupabaseGateway.asId(json['request_id']),
    reasonKey: disputeReasonFromWire(json['reason_code'] as String? ?? ''),
    status: disputeStatusFromWire(json['status']),
    createdAt: SupabaseGateway.asTimestamp(json['created_at']),
    details: json['description'] as String?,
    evidencePaths: paths.isEmpty ? null : paths,
    slaDeadline: _timestampOrNull(json['sla_due_at']),
    resolutionNoteKey: outcome == null
        ? null
        : disputeResolutionNoteKey(outcome.resolutionKey),
    refundAmount: outcome?.refundOnJob,
    myRole: disputeRoleFromWire(json['my_role']),
    openedByMe: json['opened_by_me'] == true,
    openedByStaff: json['opened_by_staff'] == true,
    outcome: outcome,
    myEvidence: evidence,
    otherSideEvidenceCount:
        (json['other_side_evidence_count'] as num?)?.toInt() ?? 0,
    infoRequests: _jsonList(json['info_requests'])
        .map(
          (item) => DisputeInfoRequest(
            id: SupabaseGateway.asId(item['id']),
            message: item['message'] as String? ?? '',
            dueAt: _timestampOrNull(item['due_at']),
            createdAt: SupabaseGateway.asTimestamp(item['created_at']),
          ),
        )
        .toList(growable: false),
    evidenceDueAt: _timestampOrNull(json['evidence_due_at']),
    canSubmitEvidence: json['can_submit_evidence'] == true,
    canWithdraw: json['can_withdraw'] == true,
    photoSlotsLeft: (json['photo_slots_left'] as num?)?.toInt() ?? 0,
    evidencePurgedAt: _timestampOrNull(json['evidence_purged_at']),
  );
}

/// The object name a dispute photo is uploaded to: the dispute, then the
/// uploader, then a name the client chose once for this photo. The bucket's
/// policy and `submit_dispute_evidence` both require exactly this shape.
String disputeEvidencePath(
  String disputeId,
  String userId,
  String clientUuid,
  String contentType,
) {
  final extension = switch (contentType) {
    'image/jpeg' => 'jpg',
    'image/png' => 'png',
    'image/webp' => 'webp',
    _ => throw const AppError(ErrorCodes.invalidArgument),
  };
  return '$disputeId/$userId/$clientUuid.$extension';
}

/// The idempotency key for filing one photo: the same photo, retried, is the
/// same filing (contract: `dispute.evidence:<dispute_id>:<client_uuid>`).
String disputeEvidenceKey(String disputeId, String clientUuid) =>
    'dispute.evidence:$disputeId:$clientUuid';

/// A `withdrawals` row rendered as a wallet transaction. PROVISIONAL until
/// CR-20260923-03 lands a client-readable ledger: the private double-entry
/// ledger is deliberately not exposed, so withdrawals are the only real
/// wallet-history rows the contract offers today.
WalletTransaction withdrawalTransactionFromRow(
  Map<String, dynamic> row, {
  required WalletTransactionKind kind,
}) {
  final status = row['status'] as String? ?? 'requested';
  return WalletTransaction(
    id: SupabaseGateway.asId(row['id']),
    kind: kind,
    status: switch (status) {
      'paid' => WalletTransactionStatus.completed,
      'failed' || 'rejected' => WalletTransactionStatus.failed,
      _ => WalletTransactionStatus.pending,
    },
    // A withdrawal is money going out: negative, as the screens draw it and
    // as `my_wallet_transactions` returns it.
    amount: Money(
      -SupabaseGateway.asMinorUnits(row['amount_minor']),
      row['currency'] as String? ?? 'NGN',
    ),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    descriptionKey: status == 'awaiting_approval'
        ? 'txnWithdrawalAwaitingApproval'
        : 'txnWithdrawal',
  );
}

/// Aggregates `my_referral_summary` rows (currency, status, commissions,
/// amount_minor) into the domain's totals: `available` is the withdrawable
/// balance, `holding` is everything not yet withdrawable (pending/earned/
/// holding), `earnedTotal` is the lifetime total excluding reversed
/// commissions. Statuses the client doesn't know yet count toward holding
/// rather than vanishing.
({Money earnedTotal, Money holding, Money available}) referralTotalsFromRows(
  List<Map<String, dynamic>> rows,
  String currency,
) {
  var available = 0;
  var holding = 0;
  for (final row in rows) {
    final amount = SupabaseGateway.asMinorUnits(row['amount_minor']);
    switch (row['status']) {
      case 'available':
        available += amount;
      case 'reversed':
        break;
      default:
        holding += amount;
    }
  }
  return (
    earnedTotal: Money(available + holding, currency),
    holding: Money(holding, currency),
    available: Money(available, currency),
  );
}

// ---------------------------------------------------------------------------
// M9.5: provider feed.
// ---------------------------------------------------------------------------

/// A `provider_feed` row. The feed deliberately exposes only approximate
/// coordinates and an area label (provider privacy of the customer's exact
/// pickup until assignment); the customer id is never in the payload.
JobRequest jobRequestFromFeedRow(Map<String, dynamic> row) {
  final currency = row['currency'] as String? ?? 'NGN';
  final isCustom = row['is_custom_category'] as bool? ?? false;
  final hasDestination = row['has_destination'] as bool? ?? false;
  return JobRequest(
    id: SupabaseGateway.asId(row['request_id']),
    customerId: '',
    categoryId: isCustom
        ? 'custom'
        : (row['category_key'] as String? ?? 'custom'),
    isCustomCategory: isCustom,
    description: row['description'] as String? ?? '',
    mediaPaths: (row['media_paths'] as List<dynamic>? ?? const <dynamic>[])
        .cast<String>(),
    pickup: PlaceRef(
      label: row['pickup_area'] as String? ?? '',
      point: _approxPoint(row['pickup_approx_lat'], row['pickup_approx_lng']),
    ),
    destination: hasDestination
        ? PlaceRef(
            label: '',
            point: _approxPoint(
              row['destination_approx_lat'],
              row['destination_approx_lng'],
            ),
          )
        : null,
    urgency: urgencyFromWire(row['urgency']),
    status: JobStatus.published,
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    scheduledAt: row['scheduled_at'] == null
        ? null
        : SupabaseGateway.asTimestamp(row['scheduled_at']),
    preferredPrice: moneyOrNull(row['preferred_price_minor'], currency),
    itemFloat: moneyOrNull(row['item_float_minor'], currency),
    expiresAt: row['expires_at'] == null
        ? null
        : SupabaseGateway.asTimestamp(row['expires_at']),
  );
}

GeoPoint? _approxPoint(Object? lat, Object? lng) {
  if (lat is! num || lng is! num) return null;
  return GeoPoint(latitude: lat.toDouble(), longitude: lng.toDouble());
}

/// A `my_offer_requests` row.
OfferRequest offerRequestFromRow(Map<String, dynamic> row) {
  final isCustom = row['is_custom_category'] as bool? ?? false;
  return OfferRequest(
    threadId: SupabaseGateway.asId(row['thread_id']),
    requestId: SupabaseGateway.asId(row['request_id']),
    categoryId: isCustom
        ? 'custom'
        : (row['category_key'] as String? ?? 'custom'),
    isCustomCategory: isCustom,
    customCategoryLabel: row['custom_category_label'] as String?,
    description: row['description'] as String?,
    urgency: urgencyFromWire(row['urgency']),
    status: jobStatusFromWire(row['request_status']),
    hasDestination: row['has_destination'] as bool? ?? false,
    area: _approxPoint(row['pickup_approx_lat'], row['pickup_approx_lng']),
    scheduledAt: row['scheduled_at'] == null
        ? null
        : SupabaseGateway.asTimestamp(row['scheduled_at']),
    itemFloat: moneyOrNull(
      row['item_float_minor'],
      row['currency'] as String? ?? 'NGN',
    ),
  );
}

// ---------------------------------------------------------------------------
// M9.6: chat + tracking.
// ---------------------------------------------------------------------------

ChatMessageType chatMessageTypeFromWire(Object? value) => switch (value) {
  'image' => ChatMessageType.image,
  'voice_note' => ChatMessageType.voiceNote,
  'location' => ChatMessageType.location,
  'offer_card' => ChatMessageType.offerCard,
  'system' => ChatMessageType.system,
  _ => ChatMessageType.text,
};

String chatMessageTypeToWire(ChatMessageType type) => switch (type) {
  ChatMessageType.text => 'text',
  ChatMessageType.image => 'image',
  ChatMessageType.voiceNote => 'voice_note',
  ChatMessageType.location => 'location',
  ChatMessageType.offerCard => 'offer_card',
  ChatMessageType.system => 'system',
};

/// A `messages` row. The job id comes from the `conversations(request_id)`
/// embed (messages key on conversation, not request). [readAt] is derived
/// from the OTHER participant's `message_reads` pointer — the wire has no
/// per-message read timestamp.
ChatMessage chatMessageFromRow(
  Map<String, dynamic> row, {
  String? jobId,
  DateTime? readAt,
}) {
  final conversation = row['conversations'];
  final embeddedJobId = conversation is Map<String, dynamic>
      ? conversation['request_id'] as String?
      : null;
  return ChatMessage(
    id: SupabaseGateway.asId(row['id']),
    jobId: embeddedJobId ?? jobId ?? '',
    senderId: SupabaseGateway.asId(row['sender_id']),
    type: chatMessageTypeFromWire(row['type']),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    text: row['body'] as String?,
    mediaPath: row['media_path'] as String?,
    offerId: row['offer_id'] as String?,
    location: geoPointFromWire(row['location']),
    readAt: readAt,
  );
}

// ---------------------------------------------------------------------------
// M9.7: support + settings.
// ---------------------------------------------------------------------------

SupportTicketStatus supportTicketStatusFromWire(Object? value) =>
    switch (value) {
      'waiting_on_user' => SupportTicketStatus.awaitingUser,
      'waiting_on_support' => SupportTicketStatus.awaitingSupport,
      'resolved' => SupportTicketStatus.resolved,
      'closed' => SupportTicketStatus.closed,
      _ => SupportTicketStatus.open,
    };

/// A `support_tickets` row. The wire has no subject field — the category
/// plays that role in the domain model. Messages are assembled by the
/// repository (batch-fetched from `ticket_messages` and grouped client-side).
SupportTicket supportTicketFromRow(
  Map<String, dynamic> row, {
  List<SupportMessage> messages = const <SupportMessage>[],
}) => SupportTicket(
  id: SupabaseGateway.asId(row['id']),
  subject: (row['category'] as String?) ?? '',
  status: supportTicketStatusFromWire(row['status']),
  createdAt: SupabaseGateway.asTimestamp(row['created_at']),
  messages: messages,
  jobId: row['request_id'] as String?,
);

/// A `ticket_messages` row. `fromUser` is derived by comparing `author_id`
/// with the signed-in user's auth id. The wire marks AI triage on the ticket
/// (`ai_triage` jsonb), not per message, so [SupportMessage.aiTriage] is
/// always false here — see HANDOFF M9.7.
SupportMessage supportMessageFromRow(
  Map<String, dynamic> row, {
  required String myId,
}) => SupportMessage(
  id: SupabaseGateway.asId(row['id']),
  body: (row['body'] as String?) ?? '',
  fromUser: row['author_id'] == myId,
  createdAt: SupabaseGateway.asTimestamp(row['created_at']),
);

/// A `trusted_contacts` row. The phone number is stored encrypted
/// (`phone_ciphertext` + blind index) and never returned in plaintext, so the
/// domain `phoneE164` cannot be populated — tracked as CR-20260923-06.
/// The number arrives masked (`+234••••••4567`): the server seals it and no
/// client reads it back, so `phoneE164` carries the display form here.
TrustedContact trustedContactFromRow(Map<String, dynamic> row) =>
    TrustedContact(
      id: SupabaseGateway.asId(row['id']),
      name: (row['name'] as String?) ?? '',
      phoneE164: (row['phone_masked'] as String?) ?? '',
    );

/// Postgres `time` column → minutes since midnight ('HH:MM:SS').
int? quietMinutesFromWire(Object? value) {
  if (value is! String) return null;
  final parts = value.split(':');
  if (parts.length < 2) return null;
  final hour = int.tryParse(parts[0]);
  final minute = int.tryParse(parts[1]);
  if (hour == null || minute == null) return null;
  return hour * 60 + minute;
}

/// Minutes since midnight → Postgres `time` literal ('HH:MM:SS').
String? quietMinutesToWire(int? minutes) {
  if (minutes == null) return null;
  final hour = (minutes ~/ 60).toString().padLeft(2, '0');
  final minute = (minutes % 60).toString().padLeft(2, '0');
  return '$hour:$minute:00';
}

/// Composes the flat domain preferences from `notification_preferences`
/// rows: push/sms/email read the (channel, 'transactional') rows, marketing
/// reads the ('push', 'marketing') row. Without a row the server sends pushes
/// and nothing else, and nobody has agreed to offers: only push reads "on".
/// Whatever reads "on" here is stored with the first change to any switch, so
/// it must be true before anybody chose. Quiet hours come from any row that
/// has them.
NotificationPreferences notificationPreferencesFromRows(
  List<Map<String, dynamic>> rows,
) {
  bool enabledFor(String channel, String category) {
    for (final row in rows) {
      if (row['channel'] == channel && row['category'] == category) {
        return row['enabled'] as bool? ?? true;
      }
    }
    return channel == 'push' && category != 'marketing';
  }

  int? quietStart;
  int? quietEnd;
  for (final row in rows) {
    quietStart ??= quietMinutesFromWire(row['quiet_start']);
    quietEnd ??= quietMinutesFromWire(row['quiet_end']);
  }

  bool? setFor(String channel, String category) {
    for (final row in rows) {
      if (row['channel'] == channel && row['category'] == category) {
        return row['enabled'] as bool? ?? true;
      }
    }
    return null;
  }

  return NotificationPreferences(
    push: enabledFor('push', 'transactional'),
    sms: enabledFor('sms', 'transactional'),
    email: enabledFor('email', 'transactional'),
    marketing: enabledFor('push', 'marketing'),
    quietStartMinutes: quietStart,
    quietEndMinutes: quietEnd,
    meetSocial: setFor('push', 'social'),
    meetNudges: setFor('push', 'social_nudges'),
  );
}

/// Explodes the flat domain preferences into `notification_preferences`
/// rows for upsert (PK: user_id, channel, category). The quiet window is
/// applied to every row.
List<Map<String, Object?>> notificationPreferenceRows(
  String userId,
  NotificationPreferences prefs,
) {
  final quietStart = quietMinutesToWire(prefs.quietStartMinutes);
  final quietEnd = quietMinutesToWire(prefs.quietEndMinutes);
  Map<String, Object?> row(String channel, String category, bool enabled) =>
      <String, Object?>{
        'user_id': userId,
        'channel': channel,
        'category': category,
        'enabled': enabled,
        'quiet_start': quietStart,
        'quiet_end': quietEnd,
      };
  return <Map<String, Object?>>[
    row('push', 'transactional', prefs.push),
    row('sms', 'transactional', prefs.sms),
    row('email', 'transactional', prefs.email),
    row('push', 'marketing', prefs.marketing),
    // Meet's categories only once somebody has set them, so saving errands
    // settings writes exactly the rows it always wrote.
    if (prefs.meetSocial != null) row('push', 'social', prefs.meetSocial!),
    if (prefs.meetNudges != null)
      row('push', 'social_nudges', prefs.meetNudges!),
  ];
}

// ---------------------------------------------------------------------------
// M9.8: KYC / verification.
// ---------------------------------------------------------------------------

KycStepKind kycStepKindFromWire(Object? value) => switch (value) {
  'customer_facial' => KycStepKind.customerFacial,
  'government_id' => KycStepKind.governmentId,
  'provider_facial' => KycStepKind.providerFacial,
  'id_document_capture' => KycStepKind.idDocumentCapture,
  'police_clearance' => KycStepKind.policeClearance,
  'address' => KycStepKind.address,
  'guarantor' => KycStepKind.guarantor,
  'payout_account' => KycStepKind.payoutAccount,
  'vehicle_documents' => KycStepKind.vehicleDocuments,
  'credentials' => KycStepKind.credentials,
  _ => KycStepKind.credentials,
};

String kycStepKindToWire(KycStepKind kind) => switch (kind) {
  KycStepKind.customerFacial => 'customer_facial',
  KycStepKind.governmentId => 'government_id',
  KycStepKind.providerFacial => 'provider_facial',
  KycStepKind.idDocumentCapture => 'id_document_capture',
  KycStepKind.policeClearance => 'police_clearance',
  KycStepKind.address => 'address',
  KycStepKind.guarantor => 'guarantor',
  KycStepKind.payoutAccount => 'payout_account',
  KycStepKind.vehicleDocuments => 'vehicle_documents',
  KycStepKind.credentials => 'credentials',
};

KycStepStatus kycStepStatusFromWire(Object? value) => switch (value) {
  'consent_pending' => KycStepStatus.consentPending,
  'in_progress' => KycStepStatus.inProgress,
  'in_review' => KycStepStatus.inReview,
  'verified' => KycStepStatus.verified,
  'rejected' => KycStepStatus.rejected,
  'expired' => KycStepStatus.expired,
  _ => KycStepStatus.notStarted,
};

VehicleType vehicleTypeFromWire(Object? value) => switch (value) {
  'bicycle' => VehicleType.bicycle,
  'motorcycle' => VehicleType.motorcycle,
  'tricycle' => VehicleType.tricycle,
  'car' => VehicleType.car,
  'van' => VehicleType.van,
  'truck' => VehicleType.truck,
  _ => VehicleType.walking,
};

String vehicleTypeToWire(VehicleType type) => switch (type) {
  VehicleType.walking => 'walking',
  VehicleType.bicycle => 'bicycle',
  VehicleType.motorcycle => 'motorcycle',
  VehicleType.tricycle => 'tricycle',
  VehicleType.car => 'car',
  VehicleType.van => 'van',
  VehicleType.truck => 'truck',
};

ProviderKind providerKindFromWire(Object? value) =>
    value == 'business' ? ProviderKind.business : ProviderKind.individual;

/// One row of `get_my_kyc_profile`. The wire carries no `submitted_at` /
/// `reviewed_at` (CR-20260923-10), so those stay null.
KycStep kycStepFromProfileRow(Map<String, dynamic> row) => KycStep(
  kind: kycStepKindFromWire(row['kind']),
  status: kycStepStatusFromWire(row['status']),
  attemptCount: (row['attempt_count'] as num?)?.toInt() ?? 0,
  submittedAt: row['submitted_at'] == null
      ? null
      : SupabaseGateway.asTimestamp(row['submitted_at']),
  reviewedAt: row['reviewed_at'] == null
      ? null
      : SupabaseGateway.asTimestamp(row['reviewed_at']),
  rejectionReasonKey: row['rejection_reason_key'] as String?,
  isRequired: row['required'] != false,
  idType: switch (row['id_type']) {
    final String kind when kind.trim().isNotEmpty => kind.trim(),
    _ => null,
  },
);

/// The profile's overall status as the server states it (`overall_status`,
/// a `verification_status`, contracts 2.0.0), in the domain's step vocabulary.
/// `pending` means some steps are in and the person has not asked for review
/// yet; once they have, it reads as in review. Rows from an older server
/// without the column fall back to [kycOverallRollup].
KycStepStatus kycOverallFromProfileRows(
  List<Map<String, dynamic>> rows,
  List<KycStep> steps,
) {
  final first = rows.isEmpty ? null : rows.first;
  final overall = first?['overall_status'] as String?;
  final submitted = first?['submitted_for_review_at'];
  if (overall == null) return kycOverallRollup(steps);
  return switch (overall) {
    'verified' => KycStepStatus.verified,
    'rejected' => KycStepStatus.rejected,
    'expired' => KycStepStatus.expired,
    'in_review' => KycStepStatus.inReview,
    'pending' =>
      submitted != null ? KycStepStatus.inReview : KycStepStatus.inProgress,
    _ =>
      steps.every((s) => s.status == KycStepStatus.notStarted)
          ? KycStepStatus.notStarted
          : KycStepStatus.inProgress,
  };
}

/// A `my_wallet_transactions` row (contracts 2.0.0). Amounts arrive signed:
/// money in is positive.
WalletTransaction walletTransactionFromFeedRow(Map<String, dynamic> row) =>
    WalletTransaction(
      id: row['id'] as String,
      kind: switch (row['kind'] as String?) {
        'debit' => WalletTransactionKind.debit,
        'hold' => WalletTransactionKind.hold,
        'release' => WalletTransactionKind.release,
        'refund' => WalletTransactionKind.refund,
        'payout' => WalletTransactionKind.payout,
        'referral' => WalletTransactionKind.referral,
        'tip' => WalletTransactionKind.tip,
        'item_float' => WalletTransactionKind.itemFloat,
        _ => WalletTransactionKind.credit,
      },
      status: switch (row['status'] as String?) {
        'pending' => WalletTransactionStatus.pending,
        'failed' => WalletTransactionStatus.failed,
        'reversed' => WalletTransactionStatus.reversed,
        _ => WalletTransactionStatus.completed,
      },
      amount: Money(
        SupabaseGateway.asMinorUnits(row['amount_minor']),
        row['currency'] as String? ?? 'NGN',
      ),
      createdAt: SupabaseGateway.asTimestamp(row['created_at']),
      referenceId: row['reference_id'] as String?,
      descriptionKey: row['description_key'] as String?,
      rejectionReasonKey: row['rejection_reason_key'] as String?,
    );

/// A `provider_home_summary` row (contracts 2.0.0).
ProviderHomeSummary providerHomeSummaryFromRow(Map<String, dynamic> row) {
  final currency = row['currency'] as String? ?? 'NGN';
  final warnings = row['document_warnings'];
  return ProviderHomeSummary(
    online: row['online'] as bool? ?? false,
    verificationStatus: verificationFromWire(row['verification_status']),
    todayEarnings: Money(
      SupabaseGateway.asMinorUnits(row['today_earnings_minor'] ?? 0),
      currency,
    ),
    completedToday: (row['completed_today'] as num?)?.toInt() ?? 0,
    nearbyOpenRequests: (row['nearby_open_requests'] as num?)?.toInt() ?? 0,
    documentWarnings: <DocumentExpiryWarning>[
      if (warnings is List)
        for (final w in warnings.whereType<Map<dynamic, dynamic>>())
          DocumentExpiryWarning(
            documentTypeKey: w['document_type_key'] as String? ?? '',
            daysRemaining: (w['days_remaining'] as num?)?.toInt() ?? 0,
          ),
    ],
  );
}

/// When the person last asked for review, from any profile row.
DateTime? kycSubmittedForReviewAt(List<Map<String, dynamic>> rows) {
  final value = rows.isEmpty ? null : rows.first['submitted_for_review_at'];
  return value == null ? null : SupabaseGateway.asTimestamp(value);
}

/// `YYYY-MM-DD` for a Postgres `date` argument.
String dateToWire(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

/// Display-only rollup replicating the mock's priority (rejected →
/// submitted → all-not-started → any-in-review → all-verified → in-progress).
/// The domain contract says this is server-computed; the wire has no rollup
/// yet (CR-20260923-10), and computing an authoritative status client-side
/// is forbidden — this only feeds the UI badge.
KycStepStatus kycOverallRollup(
  List<KycStep> steps, {
  DateTime? submittedForReviewAt,
}) {
  if (steps.any((s) => s.status == KycStepStatus.rejected)) {
    return KycStepStatus.rejected;
  }
  if (submittedForReviewAt != null) return KycStepStatus.inReview;
  if (steps.every((s) => s.status == KycStepStatus.notStarted)) {
    return KycStepStatus.notStarted;
  }
  if (steps.any((s) => s.status == KycStepStatus.inReview)) {
    return KycStepStatus.inReview;
  }
  if (steps.every((s) => s.status == KycStepStatus.verified)) {
    return KycStepStatus.verified;
  }
  return KycStepStatus.inProgress;
}

/// An `ai_messages` row (Ask Suskii). `structured_draft` is the concierge's
/// slot state as snake_case jsonb (contracts/v1 `/concierge`), never money.
ConciergeMessage conciergeMessageFromRow(Map<String, dynamic> row) =>
    ConciergeMessage(
      id: SupabaseGateway.asId(row['id']),
      conversationId: SupabaseGateway.asId(row['conversation_id']),
      role: row['role'] == 'assistant'
          ? ConciergeRole.assistant
          : ConciergeRole.user,
      text: row['body'] as String? ?? '',
      createdAt: SupabaseGateway.asTimestamp(row['created_at']),
      structuredDraft: conciergeDraftFromWire(row['structured_draft']),
      proposedAction: conciergeActionFromWire(row['proposed_action']),
      actionTarget:
          conciergePageFromWire(row['proposed_action']) ??
          (row['action_target'] == null
              ? null
              : SupabaseGateway.asId(row['action_target'])),
    );

/// The page key of an `open_page:<key>` action, or null.
String? conciergePageFromWire(Object? value) {
  if (value is! String || !value.startsWith('open_page:')) return null;
  final key = value.substring('open_page:'.length);
  return RegExp(r'^[a-z_]{2,40}$').hasMatch(key) ? key : null;
}

ConciergeProposedAction conciergeActionFromWire(Object? value) =>
    switch (value) {
      'show_publish_card' => ConciergeProposedAction.showPublishCard,
      'show_offer_comparison' => ConciergeProposedAction.showOfferComparison,
      'show_sos_card' => ConciergeProposedAction.showSosCard,
      'handoff_to_form' => ConciergeProposedAction.handoffToForm,
      'open_requests' => ConciergeProposedAction.openRequests,
      'open_request' => ConciergeProposedAction.openRequest,
      'open_support' => ConciergeProposedAction.openSupport,
      'open_settings' => ConciergeProposedAction.openSettings,
      _ when conciergePageFromWire(value) != null =>
        ConciergeProposedAction.openPage,
      _ => ConciergeProposedAction.none,
    };

ConciergeDraft? conciergeDraftFromWire(Object? value) {
  if (value is! Map) return null;
  final draft = Map<String, dynamic>.from(value);
  String? text(String key) {
    final v = draft[key];
    return v is String && v.isNotEmpty ? v : null;
  }

  final pickup = text('pickup_label');
  final destination = text('destination_label');
  final scheduledAt = text('scheduled_at');
  final missing = draft['missing_slots'];
  return ConciergeDraft(
    isCustomCategory: draft['is_custom_category'] == true,
    missingSlots: <String>[
      if (missing is List)
        for (final slot in missing) slot.toString(),
    ],
    // The app names a service by its key (serviceCategoryFromRow), as the
    // form and create_request do; `category_id` is the row's uuid, which
    // matched nothing in the app, so a handoff opened the form with no
    // service chosen and the draft card called every errand custom.
    categoryId: text('category_key') ?? text('category_id'),
    customCategoryLabel: text('custom_category_label'),
    description: text('description'),
    pickup: pickup == null
        ? null
        : PlaceRef(label: pickup, landmarkNote: text('pickup_landmark_note')),
    destination: destination == null
        ? null
        : PlaceRef(
            label: destination,
            landmarkNote: text('destination_landmark_note'),
          ),
    urgency: text('urgency') == null ? null : urgencyFromWire(draft['urgency']),
    scheduledAt: scheduledAt == null
        ? null
        : DateTime.tryParse(scheduledAt)?.toUtc(),
  );
}

// ---------------------------------------------------------------------------
// Payout accounts and the `payments-client` Edge Function.
// ---------------------------------------------------------------------------

PayoutRail payoutRailFromWire(Object? value) =>
    value == 'mobile_money' ? PayoutRail.mobileMoney : PayoutRail.bank;

String payoutRailToWire(PayoutRail rail) => switch (rail) {
  PayoutRail.bank => 'bank',
  PayoutRail.mobileMoney => 'mobile_money',
};

/// Null for anything unrecognized: an account whose check the client cannot
/// read is shown as still being checked rather than as verified.
PayoutNameCheck? payoutNameCheckFromWire(Object? value) => switch (value) {
  'matched' => PayoutNameCheck.matched,
  'not_available' => PayoutNameCheck.notAvailable,
  'failed' => PayoutNameCheck.failed,
  _ => null,
};

/// The `payout_accounts` columns the owner may select. The ciphertext and
/// blind index are granted to nobody, so they are never named.
const String payoutAccountColumns =
    'id, country_code, rail, institution_code, institution_name, '
    'holder_name, account_masked, is_default, verified_at, name_check, '
    'archived_at, created_at';

PayoutAccount payoutAccountFromRow(Map<String, dynamic> row) => PayoutAccount(
  id: SupabaseGateway.asId(row['id']),
  countryCode: (row['country_code'] as String? ?? '').trim(),
  rail: payoutRailFromWire(row['rail']),
  institutionCode: row['institution_code'] as String? ?? '',
  institutionName: row['institution_name'] as String?,
  holderName: row['holder_name'] as String? ?? '',
  accountMasked: row['account_masked'] as String?,
  isDefault: row['is_default'] as bool? ?? false,
  verifiedAt: row['verified_at'] == null
      ? null
      : SupabaseGateway.asTimestamp(row['verified_at']),
  nameCheck: payoutNameCheckFromWire(row['name_check']),
  archivedAt: row['archived_at'] == null
      ? null
      : SupabaseGateway.asTimestamp(row['archived_at']),
  createdAt: SupabaseGateway.asTimestamp(row['created_at']),
);

/// Default first, then newest: the order the screen lists them in.
int comparePayoutAccounts(PayoutAccount a, PayoutAccount b) {
  if (a.isDefault != b.isDefault) return a.isDefault ? -1 : 1;
  return b.createdAt.compareTo(a.createdAt);
}

/// `payments-client` `institutions`: `{institutions: [{code, name, rail}]}`,
/// mobile money operators first. Entries missing a code or name are dropped.
List<PayoutInstitution> payoutInstitutionsFromJson(Map<String, dynamic> body) {
  final list = body['institutions'];
  if (list is! List) return const <PayoutInstitution>[];
  return <PayoutInstitution>[
    for (final item in list)
      if (item is Map &&
          item['code'] is String &&
          (item['code'] as String).isNotEmpty &&
          item['name'] is String &&
          (item['name'] as String).isNotEmpty)
        PayoutInstitution(
          code: item['code'] as String,
          name: item['name'] as String,
          rail: payoutRailFromWire(item['rail']),
        ),
  ];
}

/// `payments-client` `verify`: `{status, under_review?}`.
PaymentVerification paymentVerificationFromJson(Map<String, dynamic> body) =>
    PaymentVerification(
      status: paymentStatusFromWire(body['status']),
      underReview: body['under_review'] == true,
    );

/// The live (not archived) accounts, default first, then newest.
List<PayoutAccount> liveFirstPayoutAccounts(Iterable<PayoutAccount> all) =>
    all.where((PayoutAccount a) => a.archivedAt == null).toList()
      ..sort(comparePayoutAccounts);

String _cardName(Map<String, dynamic>? card) {
  final business = (card?['business_name'] as String?)?.trim() ?? '';
  return business.isNotEmpty
      ? business
      : card?['display_name'] as String? ?? '';
}
