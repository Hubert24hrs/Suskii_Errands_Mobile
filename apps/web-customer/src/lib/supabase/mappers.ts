// Row/jsonb → domain mappings for the web Supabase repositories, mirroring
// packages/suskii_data/lib/src/supabase/supabase_mappers.dart. Wire values
// come from contracts/v1; anything unrecognized maps to the safest default
// rather than throwing, because a new enum value on the server must not
// break an old build.

import type {
  AiUsage,
  AppNotification,
  AppUser,
  ConciergeDraft,
  ConciergeMessage,
  ConciergeProposedAction,
  ChatMessage,
  ChatMessageType,
  ContactPhone,
  CountryPack,
  CountryStatus,
  CustomerCharge,
  Dispute,
  DisputeEvidence,
  DisputeFault,
  DisputeOutcome,
  DisputeRole,
  DisputeStatus,
  FloatReceipt,
  FloatTopUp,
  FloatTopUpStatus,
  GeoPoint,
  JobEarnings,
  JobRequest,
  JobStatus,
  KycStepKind,
  KycStepStatus,
  Money,
  NotificationPreferences,
  Offer,
  OfferStatus,
  Payment,
  PaymentMethod,
  PaymentQuote,
  PaymentStatus,
  PaymentVerification,
  PayoutAccount,
  PayoutInstitution,
  PayoutNameCheck,
  PayoutRail,
  PlaceRef,
  PriceBand,
  NearbyProviders,
  RankedOffer,
  Rating,
  ServiceArea,
  ServiceCategory,
  SosAlert,
  SosStatus,
  SupportMessage,
  SupportTicket,
  SupportTicketStatus,
  TrustLevel,
  TrustedContact,
  Urgency,
  UserMode,
  VerificationSession,
  VerificationStatus,
  WalletTransaction,
  WalletTransactionKind,
  WalletTransactionStatus,
  ProviderStatus,
} from '@/mocks/types';

import { idTypeDetailsFromWire } from '@/lib/idTypes';
import { AppError, ErrorCodes } from '@/mocks/errors';

import { SupabaseGateway, type Row } from './gateway';

/// Column list for the caller's own `profiles` row (explicit lists — a `*`
/// naming an ungranted column fails the whole query).
export const profileRowColumns =
  'user_id, display_name, country_code, language, avatar_path, ' +
  'active_mode, customer_verification, provider_verification, ' +
  'trust_level, created_at, role_selected_at, signup_role, ' +
  'contact_phone_set_at';

const VERIFICATION_STATUSES: readonly VerificationStatus[] = [
  'unverified',
  'pending',
  'in_review',
  'verified',
  'rejected',
  'suspended',
  'expired',
];

export function userModeFromWire(value: unknown): UserMode {
  return value === 'provider' ? 'provider' : 'customer';
}

export function verificationFromWire(value: unknown): VerificationStatus {
  return VERIFICATION_STATUSES.includes(value as VerificationStatus)
    ? (value as VerificationStatus)
    : 'unverified';
}

export function trustLevelFromWire(value: unknown): TrustLevel {
  switch (value) {
    case 'verified':
    case 'trusted':
    case 'elite':
      return value;
    default:
      return 'new';
  }
}

/** A `profiles` row (own row, RLS-scoped) merged with the GoTrue identity
 * for phone/email, which the table deliberately does not carry. */
export function appUserFromProfileRow(
  row: Row,
  identity: { phoneE164?: string; email?: string } = {},
): AppUser {
  // profiles rows key the id as user_id; get_bootstrap's user object as id.
  const createdAt = row['created_at'];
  return {
    id: SupabaseGateway.asId(row['user_id'] ?? row['id']),
    displayName: (row['display_name'] as string | null) ?? '',
    // Nullable on a fresh signup before onboarding completes.
    countryCode: (row['country_code'] as string | null) ?? '',
    preferredLanguage: (row['language'] as string | null) ?? 'en',
    activeMode: userModeFromWire(row['active_mode']),
    customerVerification: verificationFromWire(row['customer_verification']),
    providerVerification: verificationFromWire(row['provider_verification']),
    trustLevel: trustLevelFromWire(row['trust_level']),
    createdAt:
      createdAt == null ? new Date(0) : SupabaseGateway.asTimestamp(createdAt),
    phoneE164: identity.phoneE164,
    email: identity.email,
    // avatar_path is a storage path, not a URL — signed URLs are a later
    // slice (storage gateway), so photoUrl stays undefined for now.
    // get_bootstrap says `role_selected`; a profiles row has the timestamp. Neither means the
    // source predates the role screen, which counts as answered.
    roleSelected:
      'role_selected' in row
        ? row['role_selected'] !== false
        : !('role_selected_at' in row) || row['role_selected_at'] != null,
    signupRole: row['signup_role'] == null ? undefined : userModeFromWire(row['signup_role']),
    // The same reading for the phone number (OD-79): get_bootstrap says `has_contact_phone`, a
    // profiles row has the time it was saved, and a source with neither predates the question.
    hasContactPhone:
      'has_contact_phone' in row
        ? row['has_contact_phone'] !== false
        : !('contact_phone_set_at' in row) || row['contact_phone_set_at'] != null,
    providerStatus: providerStatusFromWire(row['provider_status']),
  };
}

/** `set_contact_phone` and `my_contact_phone`: the caller's own number, masked by the server. */
export function contactPhoneFromWire(json: Row): ContactPhone {
  return {
    masked: (json['masked'] as string | null) ?? '',
    verified: json['verified'] === true,
    setAt: SupabaseGateway.asTimestamp(json['set_at']),
  };
}

const PROVIDER_STATUSES: readonly ProviderStatus[] = [
  'not_registered',
  'pending_verification',
  'pending_approval',
  'approved',
  'rejected',
  'suspended',
];

export function providerStatusFromWire(value: unknown): ProviderStatus | undefined {
  return PROVIDER_STATUSES.find((s) => s === value);
}

/** `my_ai_usage()`. */
const CONCIERGE_ACTIONS: ConciergeProposedAction[] = [
  'none',
  'show_publish_card',
  'show_offer_comparison',
  'show_sos_card',
  'handoff_to_form',
  'open_requests',
  'open_request',
  'open_support',
  'open_settings',
];

/** The draft the concierge function stores (snake_case slots, never money). */
export function conciergeDraftFromWire(value: unknown): ConciergeDraft | undefined {
  if (value === null || typeof value !== 'object') return undefined;
  const d = value as Row;
  const text = (key: string): string | undefined => {
    const v = d[key];
    return typeof v === 'string' && v !== '' ? v : undefined;
  };
  const pickup = text('pickup_label');
  const destination = text('destination_label');
  const scheduledAt = text('scheduled_at');
  return {
    isCustomCategory: d.is_custom_category === true,
    missingSlots: Array.isArray(d.missing_slots) ? d.missing_slots.map(String) : [],
    // The key, as the catalogue and create_request name a service.
    categoryId: text('category_key') ?? text('category_id'),
    customCategoryLabel: text('custom_category_label'),
    description: text('description'),
    pickup: pickup === undefined ? undefined : { label: pickup, landmarkNote: text('pickup_landmark_note') },
    destination:
      destination === undefined
        ? undefined
        : { label: destination, landmarkNote: text('destination_landmark_note') },
    urgency: text('urgency') === undefined ? undefined : urgencyFromWire(d.urgency),
    scheduledAt: scheduledAt === undefined ? undefined : new Date(scheduledAt),
  };
}

/** The page key of an `open_page:<key>` action. */
function conciergePageFromWire(value: unknown): string | undefined {
  return typeof value === 'string' ? /^open_page:([a-z_]{2,40})$/.exec(value)?.[1] : undefined;
}

export function conciergeMessageFromRow(row: Row): ConciergeMessage {
  const page = conciergePageFromWire(row.proposed_action);
  const action = CONCIERGE_ACTIONS.includes(row.proposed_action as ConciergeProposedAction)
    ? (row.proposed_action as ConciergeProposedAction)
    : 'none';
  return {
    id: String(row.id),
    conversationId: String(row.conversation_id),
    role: row.role === 'assistant' ? 'assistant' : 'user',
    text: typeof row.body === 'string' ? row.body : '',
    createdAt: new Date(String(row.created_at)),
    structuredDraft: conciergeDraftFromWire(row.structured_draft),
    proposedAction: page === undefined ? action : 'open_page',
    actionTarget: page ?? (typeof row.action_target === 'string' ? row.action_target : undefined),
  };
}

export function aiUsageFromJson(json: Row): AiUsage {
  return {
    dailyLimit: intOr(json['daily_limit'], 0),
    usedToday: intOr(json['used_today'], 0),
    remainingToday: intOr(json['remaining_today'], 0),
    monthlyLimit: intOr(json['monthly_limit'], 0),
    usedThisMonth: intOr(json['used_this_month'], 0),
    remainingThisMonth: intOr(json['remaining_this_month'], 0),
    credits: intOr(json['credits'], 0),
    dayResetsAt: SupabaseGateway.asTimestamp(json['day_resets_at']),
    monthResetsAt: SupabaseGateway.asTimestamp(json['month_resets_at']),
    suspendedUntil:
      json['suspended_until'] == null ? undefined : SupabaseGateway.asTimestamp(json['suspended_until']),
    available: json['available'] !== false,
  };
}

/** A `{language: text}` object from the catalogue; anything else is dropped. */
function texts(raw: unknown): Record<string, string> {
  const out: Record<string, string> = {};
  if (raw !== null && typeof raw === 'object' && !Array.isArray(raw)) {
    for (const [lang, value] of Object.entries(raw as Row)) {
      if (typeof value === 'string' && value !== '') out[lang] = value;
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// Bootstrap + catalog (W9.3)
// ---------------------------------------------------------------------------

export function countryStatusFromWire(value: unknown): CountryStatus {
  switch (value) {
    case 'beta':
    case 'live':
      return value;
    default:
      return 'disabled';
  }
}

function intOr(value: unknown, fallback: number): number {
  return typeof value === 'number' ? Math.trunc(value) : fallback;
}

/** The `country_pack` object inside `get_bootstrap`'s payload. Fields the
 * server pack does not carry yet (emergency numbers, per-country TTL
 * overrides) fall back to the spec defaults — tracked in HANDOFF (mobile
 * M9.1 follow-ups). Never invent values: read what is present, default the
 * rest. */
export function countryPackFromBootstrap(
  pack: Row,
  launchCities: string[] = [],
  serviceAreas: ServiceArea[] = [],
): CountryPack {
  const currency = (pack['currency'] as Row | null) ?? {};
  const client = (pack['client'] as Row | null) ?? {};
  const emergency = Array.isArray(client['emergency_numbers'])
    ? (client['emergency_numbers'] as unknown[])
    : [];
  const languages = pack['supported_languages'];
  return {
    countryCode: pack['code'] as string,
    status: countryStatusFromWire(pack['status']),
    currencyCode: (currency['code'] as string | null) ?? 'NGN',
    supportedLanguages: Array.isArray(languages)
      ? (languages as string[])
      : ['en'],
    defaultLanguage: (pack['default_language'] as string | null) ?? 'en',
    launchCities,
    emergencyNumbers: emergency
      .filter((e): e is Row => typeof e === 'object' && e !== null)
      .map((e) => ({
        labelKey: (e['label_key'] as string | null) ?? 'sosEmergencyGeneral',
        number: (e['number'] as string | null) ?? '',
      })),
    offerTtlSeconds: intOr(client['offer_ttl_seconds'], 600),
    maxNegotiationRounds: intOr(client['max_counter_rounds'], 5),
    serviceAreas,
    signInMethods: Array.isArray(client['sign_in_methods'])
      ? (client['sign_in_methods'] as unknown[]).filter(
          (m): m is string => typeof m === 'string',
        )
      : [],
    paymentMethods: paymentMethodsFromWire(client['payment_methods']),
    mobileMoneyNetworks: Array.isArray(client['mobile_money_networks'])
      ? (client['mobile_money_networks'] as unknown[]).filter(
          (n): n is string => typeof n === 'string' && n.trim() !== '',
        )
      : [],
    acceptedIdTypes: Array.isArray(client['accepted_id_types'])
      ? (client['accepted_id_types'] as unknown[])
          .filter((k): k is string => typeof k === 'string' && k.trim() !== '')
          .map((k) => k.trim())
      : [],
    idTypeDetails: idTypeDetailsFromWire(client['id_type_details']),
  };
}

/** `cities` rows (code, name) as the service areas a provider picks from, by name. */
export function serviceAreasFromRows(rows: Row[]): ServiceArea[] {
  return rows
    .map((row) => ({ code: row['code'] as string, name: row['name'] as string }))
    .sort((a, b) => a.name.localeCompare(b.name));
}

/** A `notifications` row. The wire carries title_key/body_key/params and
 * never text; the model still has pre-rendered title/body from the mock era,
 * so the keys map through verbatim until the notification-center slice
 * switches the model to keys + params and renders from the dictionary. */
export function appNotificationFromRow(row: Row): AppNotification {
  return {
    id: SupabaseGateway.asId(row['id']),
    kind: (row['kind'] as string | null) ?? '',
    title: (row['title_key'] as string | null) ?? '',
    body: (row['body_key'] as string | null) ?? '',
    read: row['read_at'] != null,
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    deeplink: (row['deep_link'] as string | null) ?? undefined,
  };
}

/** A `get_price_band` row. Confidence is a display bucketing derived from
 * the sample size (not money arithmetic). */
export function priceBandFromRow(row: Row): PriceBand {
  const currency = row['currency'] as string;
  const sampleSize = intOr(row['sample_size'], 0);
  return {
    p25: {
      amountMinor: SupabaseGateway.asMinorUnits(row['p25_minor']),
      currency,
    },
    p50: {
      amountMinor: SupabaseGateway.asMinorUnits(row['p50_minor']),
      currency,
    },
    p75: {
      amountMinor: SupabaseGateway.asMinorUnits(row['p75_minor']),
      currency,
    },
    sampleSize,
    confidence: sampleSize < 30 ? 'low' : sampleSize < 100 ? 'medium' : 'high',
    basis: row['basis'] === 'history' ? 'history' : 'rules',
  };
}

/** A `service_categories` row. The entity `id` stays the category KEY (the
 * seed guarantees keys match the app fixtures and `create_request` resolves
 * `category_key`); the uuid is kept only in the repository's key→uuid map
 * for the RPCs that take `category_id`. */
export function serviceCategoryFromRow(row: Row): ServiceCategory {
  const requirements: Record<string, number> = {};
  const raw = row['proof_requirements'];
  if (raw !== null && typeof raw === 'object' && !Array.isArray(raw)) {
    for (const [kind, count] of Object.entries(raw as Row)) {
      const n = typeof count === 'number' ? Math.trunc(count) : 0;
      if (n > 0) requirements[kind] = n;
    }
  }
  return {
    id: row['key'] as string,
    labelKey: (row['name_key'] as string | null) ?? 'catCustom',
    iconKey: (row['icon_key'] as string | null) ?? 'magic',
    allowsCustom: row['allows_custom'] === true,
    offerTtlSeconds: intOr(row['offer_ttl_seconds'], 600),
    maxCounterRounds: intOr(row['max_counter_rounds'], 5),
    proofRequirements: requirements,
    displayNames: texts(row['display_names']),
    descriptions: texts(row['descriptions']),
  };
}

// ---------------------------------------------------------------------------
// Requests + offers (W9.4)
// ---------------------------------------------------------------------------

const JOB_STATUS_WIRE: readonly JobStatus[] = [
  'draft',
  'published',
  'offers_received',
  'negotiating',
  'agreed',
  'payment_pending',
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
  'confirmed',
  'settlement_pending',
  'settled',
  'closed',
  'cancelled',
  'expired',
  'disputed',
  'refunded',
];

export function jobStatusFromWire(value: unknown): JobStatus {
  // Unknown values degrade to a terminal, non-actionable state.
  return JOB_STATUS_WIRE.includes(value as JobStatus)
    ? (value as JobStatus)
    : 'cancelled';
}

export function offerStatusFromWire(value: unknown): OfferStatus {
  switch (value) {
    case 'pending':
    case 'countered':
    case 'accepted':
    case 'declined':
    case 'withdrawn':
      return value;
    default:
      // Unknown values degrade to a terminal, non-actionable state.
      return 'expired';
  }
}

export function urgencyFromWire(value: unknown): Urgency {
  switch (value) {
    case 'flexible':
    case 'urgent':
    case 'emergency':
      return value;
    default:
      return 'standard';
  }
}

/**
 * A point as the server sends it. A `geography` column read through PostgREST arrives as hex
 * EWKB (`0101000020E6100000…`), because PostGIS gives `geography` no JSON cast, and every spatial
 * column in the schema is a `geography`. An RPC that builds GeoJSON sends
 * `{type: 'Point', coordinates: [lng, lat]}`. Both are read; anything else is no point (audit
 * 2026-12-19b, A.17).
 */
export function geoPointFromWire(value: unknown): GeoPoint | undefined {
  if (typeof value === 'string') return geoPointFromEwkbHex(value);
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    return undefined;
  }
  const coords = (value as Row)['coordinates'];
  if (!Array.isArray(coords) || coords.length < 2) return undefined;
  const lng = typeof coords[0] === 'number' ? coords[0] : undefined;
  const lat = typeof coords[1] === 'number' ? coords[1] : undefined;
  if (lat === undefined || lng === undefined) return undefined;
  return validPoint(lat, lng);
}

/**
 * (E)WKB: a byte-order byte, a uint32 geometry type (bit 0x20000000 says a 4-byte SRID follows),
 * then x (longitude) and y (latitude) as float64s.
 */
function geoPointFromEwkbHex(hex: string): GeoPoint | undefined {
  if (hex.length < 42 || hex.length % 2 !== 0 || !/^[0-9a-fA-F]+$/.test(hex)) return undefined;
  const bytes = new Uint8Array(hex.length / 2);
  for (let i = 0; i < bytes.length; i++) bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  if (bytes[0] !== 0 && bytes[0] !== 1) return undefined;
  const little = bytes[0] === 1;
  const view = new DataView(bytes.buffer);
  const type = view.getUint32(1, little);
  // 1 is a point; ISO WKB writes a point with Z or M as 1001, 2001 or 3001.
  if ((type & 0x0fffffff) % 1000 !== 1) return undefined;
  const at = (type & 0x20000000) !== 0 ? 9 : 5;
  if (bytes.length < at + 16) return undefined;
  return validPoint(view.getFloat64(at + 8, little), view.getFloat64(at, little));
}

function validPoint(lat: number, lng: number): GeoPoint | undefined {
  return Number.isFinite(lat) && Number.isFinite(lng) && Math.abs(lat) <= 90 && Math.abs(lng) <= 180
    ? { latitude: lat, longitude: lng }
    : undefined;
}

function moneyOrNull(value: unknown, currency: string): Money | undefined {
  return value == null
    ? undefined
    : { amountMinor: SupabaseGateway.asMinorUnits(value), currency };
}

/** A `get_job_earnings` row: the provider's side of a job's money. Commission
 * and net stay null until the payment starts. No row without a price, since
 * there is nothing to show for it. */
export function jobEarningsFromRow(row: Row): JobEarnings | undefined {
  if (row['agreed_amount_minor'] == null) return undefined;
  const currency = (row['currency'] as string | null) ?? 'NGN';
  return {
    jobId: SupabaseGateway.asId(row['request_id']),
    price: { amountMinor: SupabaseGateway.asMinorUnits(row['agreed_amount_minor']), currency },
    commissionRateBps:
      row['commission_rate_bps'] == null ? undefined : intOr(row['commission_rate_bps'], 0),
    commission: moneyOrNull(row['commission_minor'], currency),
    net: moneyOrNull(row['net_minor'], currency),
    estimatedGatewayFee: moneyOrNull(row['estimated_gateway_fee_minor'], currency),
    actualGatewayFee: moneyOrNull(row['actual_gateway_fee_minor'], currency),
    tip: moneyOrNull(row['tip_minor'], currency),
    // Zero is every job without a split; only a real one is a line.
    disputeAdjustment:
      row['dispute_adjustment_minor'] == null ||
      SupabaseGateway.asMinorUnits(row['dispute_adjustment_minor']) === 0
        ? undefined
        : moneyOrNull(row['dispute_adjustment_minor'], currency),
  };
}

function placeRef(
  label: string | null,
  point: unknown,
  landmarkNote: string | null,
): PlaceRef {
  return {
    label: label ?? '',
    point: geoPointFromWire(point),
    landmarkNote: landmarkNote ?? undefined,
  };
}

/** A to-one embed, which PostgREST returns as an object, or as an array when
 * it cannot tell the relationship is one-to-one. */
function embeddedRow(value: unknown): Row | null {
  if (Array.isArray(value)) return value.length > 0 ? (value[0] as Row) : null;
  return value !== null && typeof value === 'object' ? (value as Row) : null;
}

function floatTopUpStatusFromWire(value: unknown): FloatTopUpStatus {
  switch (value) {
    case 'approved':
    case 'paid':
    case 'declined':
    case 'expired':
    case 'cancelled':
    case 'refunded':
      return value;
    default:
      return 'requested';
  }
}

/** The job's float receipt, once the provider has filed one. */
function floatReceiptFromJobRow(jobRow: Row | null, currency: string): FloatReceipt | undefined {
  const spent = jobRow?.['item_float_spent_minor'];
  if (jobRow === null || spent == null) return undefined;
  const path = jobRow['item_float_receipt_path'];
  return {
    spent: { amountMinor: SupabaseGateway.asMinorUnits(spent), currency },
    receiptPath: typeof path === 'string' && path !== '' ? path : undefined,
    approvedAt:
      jobRow['item_float_approved_at'] == null
        ? undefined
        : SupabaseGateway.asTimestamp(jobRow['item_float_approved_at']),
  };
}

/** A `float_top_ups` row, with its payment when the caller is the payer. */
export function floatTopUpFromRow(row: Row): FloatTopUp {
  const currency = (row['currency'] as string | null) ?? 'NGN';
  const money = (value: unknown): Money => ({
    amountMinor: SupabaseGateway.asMinorUnits(value),
    currency,
  });
  const payment = embeddedRow(row['payments']);
  return {
    id: SupabaseGateway.asId(row['id']),
    status: floatTopUpStatusFromWire(row['status']),
    float: money(row['float_minor']),
    spent: money(row['spent_minor']),
    amount: money(row['amount_minor']),
    receiptPath: (row['receipt_path'] as string | null) ?? '',
    respondBy: SupabaseGateway.asTimestamp(row['respond_by']),
    paymentId: row['payment_id'] == null ? undefined : SupabaseGateway.asId(row['payment_id']),
    payment:
      payment === null
        ? undefined
        : {
            total: money(payment['amount_minor']),
            fee: { amountMinor: minorOrZero(payment['float_surcharge_minor']), currency },
            status: paymentStatusFromWire(payment['status']),
            expiresAt:
              payment['expires_at'] == null
                ? undefined
                : SupabaseGateway.asTimestamp(payment['expires_at']),
          },
  };
}

/** A `requests` row with the `service_categories(key)` embed and the to-one
 * `jobs` and `float_top_ups` embeds. PostgREST returns a reverse-FK to-one as
 * either an object or a single-element array depending on the uniqueness
 * metadata — both are accepted. [mediaPaths] come from `request_media`
 * (loaded separately to avoid an N+1 on list queries). */
export function jobRequestFromRow(row: Row, mediaPaths: string[] = []): JobRequest {
  const currency = (row['currency'] as string | null) ?? 'NGN';
  const isCustom = row['is_custom_category'] === true;
  const category = row['service_categories'];
  const categoryKey =
    category !== null && typeof category === 'object' && !Array.isArray(category)
      ? ((category as Row)['key'] as string | null)
      : null;
  const jobRow = embeddedRow(row['jobs']);
  const topUpRow = embeddedRow(row['float_top_ups']);
  const destinationLabel = row['destination_label'] as string | null;
  return {
    id: SupabaseGateway.asId(row['id']),
    customerId: SupabaseGateway.asId(row['customer_id']),
    categoryId: isCustom ? 'custom' : (categoryKey ?? 'custom'),
    isCustomCategory: isCustom,
    description: (row['description'] as string | null) ?? '',
    mediaPaths,
    pickup: placeRef(
      row['pickup_label'] as string | null,
      row['pickup_point'],
      row['pickup_landmark_note'] as string | null,
    ),
    destination:
      destinationLabel == null
        ? undefined
        : placeRef(
            destinationLabel,
            row['destination_point'],
            row['destination_landmark_note'] as string | null,
          ),
    urgency: urgencyFromWire(row['urgency']),
    status: jobStatusFromWire(row['status']),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    scheduledAt:
      row['scheduled_at'] == null
        ? undefined
        : SupabaseGateway.asTimestamp(row['scheduled_at']),
    preferredPrice: moneyOrNull(row['preferred_price_minor'], currency),
    itemFloat: moneyOrNull(row['item_float_minor'], currency),
    declaredValue: moneyOrNull(row['declared_value_minor'], currency),
    agreedPrice:
      jobRow === null
        ? undefined
        : moneyOrNull(jobRow['agreed_amount_minor'], currency),
    tip: jobRow === null ? undefined : moneyOrNull(jobRow['tip_minor'], currency),
    providerId: (jobRow?.['provider_id'] as string | null) ?? undefined,
    workerId: (jobRow?.['worker_id'] as string | null) ?? undefined,
    expiresAt:
      row['expires_at'] == null
        ? undefined
        : SupabaseGateway.asTimestamp(row['expires_at']),
    pickedThreadId:
      row['picked_thread_id'] == null ? undefined : SupabaseGateway.asId(row['picked_thread_id']),
    floatReceipt: floatReceiptFromJobRow(jobRow, currency),
    floatTopUp: topUpRow === null ? undefined : floatTopUpFromRow(topUpRow),
    // handoverPin deliberately stays undefined: the contract hands PINs out
    // on demand via `reveal_job_pin` (job-progress slice), never on the row.
  };
}

/** An `offers` row. Provider display fields (name/rating/trust) come from a
 * `get_provider_card` row — the offers table deliberately does not denormalize
 * them. [card] is a `get_provider_card` row or null (unknown provider). */
export function offerFromRow(row: Row, card?: Row | null): Offer {
  const currency = (row['currency'] as string | null) ?? 'NGN';
  const ratingMilli = card?.['rating_avg_milli'];
  return {
    id: SupabaseGateway.asId(row['id']),
    requestId: SupabaseGateway.asId(row['request_id']),
    providerId: SupabaseGateway.asId(row['provider_id']),
    threadId: row['thread_id'] == null ? undefined : SupabaseGateway.asId(row['thread_id']),
    // A business provider is shown by its business name, not its owner's (2026-12-10).
    providerName: ((card?.['business_name'] as string | null)?.trim() || (card?.['display_name'] as string | null)) ?? '',
    // rating_avg_milli is an integer milli-rating (4250 → 4.25 stars).
    providerRating:
      (typeof ratingMilli === 'number' ? Math.trunc(ratingMilli) : 0) / 1000,
    providerRatingCount: (card?.['rating_count'] as number | null | undefined) ?? undefined,
    providerJobsCompleted: (card?.['jobs_completed'] as number | null | undefined) ?? undefined,
    providerTrustLevel: trustLevelFromWire(card?.['trust_level']),
    providerVerified: card?.['verified'] === true,
    amount: {
      amountMinor: SupabaseGateway.asMinorUnits(row['amount_minor']),
      currency,
    },
    status: offerStatusFromWire(row['status']),
    round: intOr(row['round'], 1),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    // Who wrote the row decides whose turn it is (ERR_OFFER_NOT_YOUR_TURN).
    // Rounds alternate starting with the provider, so a row selected without
    // the column still lands on the right side.
    authorSide:
      row['author_side'] === 'customer' || row['author_side'] === 'provider'
        ? row['author_side']
        : intOr(row['round'], 1) % 2 === 1
          ? 'provider'
          : 'customer',
    message: (row['message'] as string | null) ?? undefined,
    expiresAt:
      row['expires_at'] == null
        ? undefined
        : SupabaseGateway.asTimestamp(row['expires_at']),
    // distanceMeters / etaMinutes stay undefined — W9.10 confirmed
    // rank_offers does not return them; nothing on the wire does.
  };
}

// ---------------------------------------------------------------------------
/** A `rank_offers` row. `score` arrives as a numeric string — parsed as a
 * decimal for display only; the RPC's row order IS the ranking, so callers
 * must not re-sort. The wire carries no distance/eta/payout fields. */
export function rankedOfferFromRow(row: Row): RankedOffer {
  const factors = ((row['factors'] as Row | null) ?? {}) as Row;
  return {
    offerId: SupabaseGateway.asId(row['offer_id']),
    providerId: SupabaseGateway.asId(row['provider_id']),
    displayName: (row['display_name'] as string | null) ?? '',
    amount: {
      amountMinor: SupabaseGateway.asMinorUnits(row['amount_minor']),
      currency: (row['currency'] as string | null) ?? 'NGN',
    },
    score: SupabaseGateway.asDecimal(row['score']),
    // rating_avg_milli is an integer milli-rating (4730 → 4.73 stars).
    ratingAvg: intOr(row['rating_avg_milli'], 0) / 1000,
    ratingCount: intOr(row['rating_count'], 0),
    // completion_rate_bps is basis points (9850 → 0.985).
    completionRate: intOr(row['completion_rate_bps'], 0) / 10000,
    factors: {
      cheapest: factors['cheapest'] === true,
      newProvider: factors['new_provider'] === true,
      offersCompared: intOr(factors['offers_compared'], 0),
    },
    distanceKm:
      row['distance_km'] === null || row['distance_km'] === undefined
        ? undefined
        : SupabaseGateway.asDecimal(row['distance_km']),
  };
}

/** The single `nearby_providers` row: a total and blurred grid cells. */
export function nearbyProvidersFromRow(row: Row): NearbyProviders {
  const areas = Array.isArray(row['areas']) ? (row['areas'] as Row[]) : [];
  return {
    total: intOr(row['total'], 0),
    radiusMeters: intOr(row['radius_m'], 5000),
    areas: areas.map((a) => ({
      center: { latitude: Number(a['lat']), longitude: Number(a['lng']) },
      providers: intOr(a['providers'], 0),
    })),
  };
}

// ---------------------------------------------------------------------------
// Payments, ratings, safety (W9.5)
// ---------------------------------------------------------------------------

export function paymentStatusFromWire(value: unknown): PaymentStatus {
  switch (value) {
    case 'pending':
    case 'held':
    case 'failed':
    case 'refunded':
    case 'partially_refunded':
      return value;
    default:
      return 'unpaid';
  }
}

export function paymentMethodFromWire(value: unknown): PaymentMethod {
  switch (value) {
    case 'bank_transfer':
    case 'mobile_money':
    case 'ussd':
      return value;
    default:
      return 'card';
  }
}

export function paymentMethodToWire(method: PaymentMethod): string {
  return method;
}

const PAYMENT_METHODS: readonly PaymentMethod[] = ['card', 'bank_transfer', 'mobile_money', 'ussd'];

/** A pack's `payment_methods`, in its order. A method this build does not
 * know is dropped, never read as card the way `paymentMethodFromWire` reads
 * one: a country only offers what it names. */
function paymentMethodsFromWire(value: unknown): PaymentMethod[] {
  if (!Array.isArray(value)) return [];
  const methods: PaymentMethod[] = [];
  for (const raw of value) {
    const method = PAYMENT_METHODS.find((m) => m === raw);
    if (method && !methods.includes(method)) methods.push(method);
  }
  return methods;
}

function minorOrZero(value: unknown): number {
  return value == null ? 0 : SupabaseGateway.asMinorUnits(value);
}

/** A `get_payment_quote` row: the customer's lines before anything is charged. */
export function paymentQuoteFromRow(row: Row): PaymentQuote {
  const currency = (row['currency'] as string | null) ?? 'NGN';
  const money = (key: string): Money => ({ amountMinor: minorOrZero(row[key]), currency });
  return {
    price: money('price_minor'),
    discount: money('discount_minor'),
    serviceChargeBps:
      row['service_charge_bps'] == null ? undefined : intOr(row['service_charge_bps'], 0),
    serviceCharge: money('service_charge_minor'),
    goodsMoney: money('float_minor'),
    goodsMoneyFee: money('float_surcharge_minor'),
    total: money('total_minor'),
  };
}

/**
 * The lines a job payment was charged in, from its own snapshot. The price is
 * the job amount plus the discount, because `job_amount_minor` is the price
 * less the promo; the total is `amount_minor`, as charged. A payment from
 * before the service charge has no rate and a zero charge.
 */
function chargeFromPaymentRow(row: Row, currency: string): CustomerCharge | undefined {
  if (row['job_amount_minor'] == null || (row['kind'] != null && row['kind'] !== 'job')) {
    return undefined;
  }
  const money = (amountMinor: number): Money => ({ amountMinor, currency });
  const discount = minorOrZero(row['discount_minor']);
  return {
    price: money(SupabaseGateway.asMinorUnits(row['job_amount_minor']) + discount),
    discount: money(discount),
    serviceChargeBps:
      row['service_charge_bps'] == null ? undefined : intOr(row['service_charge_bps'], 0),
    serviceCharge: money(minorOrZero(row['service_charge_minor'])),
    goodsMoney: money(minorOrZero(row['float_minor'])),
    goodsMoneyFee: money(minorOrZero(row['float_surcharge_minor'])),
    total: money(SupabaseGateway.asMinorUnits(row['amount_minor'])),
  };
}

/** A `payments` row. Column grants deliberately exclude `checkout_url` (it
 * comes from `get_payment_checkout`), so the entity never carries it.
 * `method` is nullable on the wire until start_payment fills it in; the safe
 * default renders as card. */
export function paymentFromRow(row: Row): Payment {
  const currency = (row['currency'] as string | null) ?? 'NGN';
  return {
    id: SupabaseGateway.asId(row['id']),
    jobId: SupabaseGateway.asId(row['request_id']),
    amount: {
      amountMinor: SupabaseGateway.asMinorUnits(row['amount_minor']),
      currency,
    },
    method: paymentMethodFromWire(row['method']),
    status: paymentStatusFromWire(row['status']),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    gatewayReference: (row['gateway_reference'] as string | null) ?? undefined,
    paidAt:
      row['confirmed_at'] == null
        ? undefined
        : SupabaseGateway.asTimestamp(row['confirmed_at']),
    expiresAt:
      row['expires_at'] == null
        ? undefined
        : SupabaseGateway.asTimestamp(row['expires_at']),
    failureReasonKey: (row['failed_reason_key'] as string | null) ?? undefined,
    charge: chargeFromPaymentRow(row, currency),
  };
}

/** `payments-client` `verify`: `{status, under_review?}`. */
export function paymentVerificationFromJson(body: Row): PaymentVerification {
  return {
    status: paymentStatusFromWire(body['status']),
    underReview: body['under_review'] === true,
  };
}

// ---------------------------------------------------------------------------
// Payout accounts (ADR-0034)
// ---------------------------------------------------------------------------

export function payoutRailFromWire(value: unknown): PayoutRail {
  return value === 'mobile_money' ? 'mobile_money' : 'bank';
}

export function payoutRailToWire(rail: PayoutRail): string {
  return rail;
}

/** Undefined for anything unrecognized: an account whose check the client
 * cannot read is shown as still being checked rather than as verified. */
export function payoutNameCheckFromWire(value: unknown): PayoutNameCheck | undefined {
  switch (value) {
    case 'matched':
    case 'not_available':
    case 'failed':
    // Checked by a person, where the gateway cannot look the name up: verified like any other.
    case 'staff':
      return value;
    default:
      return undefined;
  }
}

export function payoutAccountFromRow(row: Row): PayoutAccount {
  return {
    id: SupabaseGateway.asId(row['id']),
    countryCode: ((row['country_code'] as string | null) ?? '').trim(),
    rail: payoutRailFromWire(row['rail']),
    institutionCode: (row['institution_code'] as string | null) ?? '',
    institutionName: (row['institution_name'] as string | null) ?? undefined,
    holderName: (row['holder_name'] as string | null) ?? '',
    accountMasked: (row['account_masked'] as string | null) ?? undefined,
    isDefault: row['is_default'] === true,
    verifiedAt:
      row['verified_at'] == null ? undefined : SupabaseGateway.asTimestamp(row['verified_at']),
    nameCheck: payoutNameCheckFromWire(row['name_check']),
    archivedAt:
      row['archived_at'] == null ? undefined : SupabaseGateway.asTimestamp(row['archived_at']),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
  };
}

/** `payments-client` `institutions`: `{institutions: [{code, name, rail}]}`,
 * mobile money operators first. Entries missing a code or name are dropped. */
export function payoutInstitutionsFromJson(body: Row): PayoutInstitution[] {
  const list = body['institutions'];
  if (!Array.isArray(list)) return [];
  const out: PayoutInstitution[] = [];
  for (const item of list as unknown[]) {
    if (item === null || typeof item !== 'object') continue;
    const entry = item as Row;
    const code = entry['code'];
    const name = entry['name'];
    if (typeof code !== 'string' || code === '' || typeof name !== 'string' || name === '') continue;
    out.push({ code, name, rail: payoutRailFromWire(entry['rail']) });
  }
  return out;
}

/** A `ratings` row (RLS scopes visibility to rater/ratee). `tags` are the
 * localization keys the rater picked. */
export function ratingFromRow(row: Row): Rating {
  const tags = row['tags'];
  return {
    id: SupabaseGateway.asId(row['id']),
    jobId: SupabaseGateway.asId(row['request_id']),
    raterId: SupabaseGateway.asId(row['rater_id']),
    rateeId: SupabaseGateway.asId(row['ratee_id']),
    stars: intOr(row['stars'], 0),
    tagKeys: Array.isArray(tags) ? (tags as string[]) : [],
    comment: (row['comment'] as string | null) ?? undefined,
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
  };
}

/** The wire `sos_status` enum is richer than the entity's (open, acknowledged,
 * dispatched, resolved, false_alarm): the three in-flight values all render
 * as "active" in the app; false_alarm reads as resolved. */
export function sosStatusFromWire(value: unknown): SosStatus {
  return value === 'resolved' || value === 'false_alarm' ? 'resolved' : 'active';
}

/** An `sos_incidents` row. `request_id` is nullable on the wire (SOS can be
 * raised outside a job); the entity requires a job id, so a jobless alert
 * carries an empty one — the SOS UI only exists inside a job today. */
export function sosAlertFromRow(row: Row): SosAlert {
  return {
    id: SupabaseGateway.asId(row['id']),
    jobId: (row['request_id'] as string | null) ?? '',
    triggeredBy: SupabaseGateway.asId(row['raised_by']),
    status: sosStatusFromWire(row['status']),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    location: geoPointFromWire(row['point']),
    trustedContactsNotified: intOr(row['trusted_contacts_notified'], 0),
  };
}

// ---------------------------------------------------------------------------
// Wallet, referrals, disputes (W9.6)
// ---------------------------------------------------------------------------

export function disputeStatusFromWire(value: unknown): DisputeStatus {
  switch (value) {
    case 'under_review':
      return 'in_review';
    case 'resolved':
      return 'resolved';
    case 'rejected':
      return 'rejected';
    case 'withdrawn':
      return 'withdrawn';
    default:
      // Unknown values render as open (still active) rather than closing a
      // dispute the user may still need to act on.
      return 'open';
  }
}

function roleFromWire(value: unknown): DisputeRole | undefined {
  return value === 'customer' || value === 'provider' ? value : undefined;
}

function faultFromWire(value: unknown): DisputeFault | undefined {
  return value === 'customer' || value === 'provider' || value === 'platform' || value === 'none'
    ? value
    : undefined;
}

function timestampOrUndefined(value: unknown): Date | undefined {
  return value == null ? undefined : SupabaseGateway.asTimestamp(value);
}

function rowsOf(value: unknown): Row[] {
  return Array.isArray(value)
    ? value.filter((item): item is Row => item !== null && typeof item === 'object')
    : [];
}

/** A decision as one side sees it. An amount the server could not state stays
 * undefined: no amount is better than a wrong one. */
export function disputeOutcomeFromJson(json: Row, currency: string): DisputeOutcome {
  const reason = typeof json['party_reason'] === 'string' ? json['party_reason'].trim() : '';
  return {
    resolutionKey: (json['resolution_key'] as string | null) ?? '',
    partyReason: reason === '' ? undefined : reason,
    fault: faultFromWire(json['fault']),
    resolvedAt: timestampOrUndefined(json['resolved_at']),
    refundOnJob: moneyOrNull(json['refund_on_job_minor'], currency),
    serviceChargeReturned: moneyOrNull(json['service_charge_returned_minor'], currency),
    customerReturned: moneyOrNull(json['customer_returned_minor'], currency),
    providerReceived: moneyOrNull(json['provider_received_minor'], currency),
  };
}

/** One dispute from `my_disputes` (the summary) or `get_my_dispute` (the
 * summary plus this person's evidence, questions and what they may do).
 * Mirrors disputeFromPartyJson in packages/suskii_data. */
export function disputeFromPartyJson(json: Row): Dispute {
  const currency = (json['currency'] as string | null) ?? 'NGN';
  const outcomeJson = json['outcome'];
  const outcome =
    outcomeJson !== null && typeof outcomeJson === 'object' && !Array.isArray(outcomeJson)
      ? disputeOutcomeFromJson(outcomeJson as Row, currency)
      : undefined;
  const myEvidence: DisputeEvidence[] = rowsOf(json['my_evidence']).map((item) => ({
    id: SupabaseGateway.asId(item['id']),
    kind: (item['kind'] as string | null) ?? 'note',
    storagePath: (item['storage_path'] as string | null) ?? undefined,
    note: (item['note'] as string | null) ?? undefined,
    createdAt: SupabaseGateway.asTimestamp(item['created_at']),
  }));
  const paths = myEvidence
    .map((e) => e.storagePath)
    .filter((p): p is string => p !== undefined);
  return {
    id: SupabaseGateway.asId(json['id']),
    jobId: SupabaseGateway.asId(json['request_id']),
    reasonKey: (json['reason_code'] as string | null) ?? '',
    status: disputeStatusFromWire(json['status']),
    createdAt: SupabaseGateway.asTimestamp(json['created_at']),
    details: (json['description'] as string | null) ?? undefined,
    evidencePaths: paths.length === 0 ? undefined : paths,
    slaDeadline: timestampOrUndefined(json['sla_due_at']),
    resolutionNoteKey: outcome?.resolutionKey,
    refundAmount: outcome?.refundOnJob,
    myRole: roleFromWire(json['my_role']),
    openedByMe: json['opened_by_me'] === true,
    openedByStaff: json['opened_by_staff'] === true,
    outcome,
    myEvidence,
    otherSideEvidenceCount: intOr(json['other_side_evidence_count'], 0),
    infoRequests: rowsOf(json['info_requests']).map((item) => ({
      id: SupabaseGateway.asId(item['id']),
      message: (item['message'] as string | null) ?? '',
      dueAt: timestampOrUndefined(item['due_at']),
      createdAt: SupabaseGateway.asTimestamp(item['created_at']),
    })),
    evidenceDueAt: timestampOrUndefined(json['evidence_due_at']),
    canSubmitEvidence: json['can_submit_evidence'] === true,
    canWithdraw: json['can_withdraw'] === true,
    photoSlotsLeft: intOr(json['photo_slots_left'], 0),
    evidencePurgedAt: timestampOrUndefined(json['evidence_purged_at']),
  };
}

/** The object name a dispute photo goes to: the dispute, the uploader, then a
 * name chosen once for this photo. The bucket's policy and
 * `submit_dispute_evidence` both require exactly this shape. */
export function disputeEvidencePath(
  disputeId: string,
  userId: string,
  clientUuid: string,
  contentType: string,
): string {
  const extension =
    contentType === 'image/jpeg'
      ? 'jpg'
      : contentType === 'image/png'
        ? 'png'
        : contentType === 'image/webp'
          ? 'webp'
          : undefined;
  if (extension === undefined) throw new AppError(ErrorCodes.invalidArgument);
  return `${disputeId}/${userId}/${clientUuid}.${extension}`;
}

/** The key for filing one photo: retried, it is the same filing. */
export function disputeEvidenceKey(disputeId: string, clientUuid: string): string {
  return `dispute.evidence:${disputeId}:${clientUuid}`;
}

/** A `disputes` row with the `requests(currency)` embed (the table itself
 * carries no currency, so the refund money needs the request's). Evidence
 * paths come from `dispute_evidence`, loaded separately. */
export function disputeFromRow(row: Row, evidencePaths: string[] = []): Dispute {
  const request = row['requests'];
  const currency =
    request !== null && typeof request === 'object' && !Array.isArray(request)
      ? ((request as Row)['currency'] as string | null) ?? 'NGN'
      : 'NGN';
  return {
    id: SupabaseGateway.asId(row['id']),
    jobId: SupabaseGateway.asId(row['request_id']),
    openedBy: SupabaseGateway.asId(row['opened_by']),
    reasonKey: (row['reason_code'] as string | null) ?? '',
    status: disputeStatusFromWire(row['status']),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    details: (row['description'] as string | null) ?? undefined,
    evidencePaths: evidencePaths.length === 0 ? undefined : evidencePaths,
    slaDeadline:
      row['sla_due_at'] == null
        ? undefined
        : SupabaseGateway.asTimestamp(row['sla_due_at']),
    resolutionNoteKey: (row['resolution_key'] as string | null) ?? undefined,
    refundAmount: moneyOrNull(row['refund_minor'], currency),
  };
}

/** A `my_wallet_transactions` row (CR-20260923-03, contracts 2.0.0). The
 * server signs amounts (money in positive); this app draws direction from the
 * kind (`signedAmountMinor`), so the entity keeps the absolute amount. The
 * feed's kinds are chosen to read the same either way: earnings are `credit`,
 * withdrawals `payout`. */
export function walletTransactionFromFeedRow(row: Row): WalletTransaction {
  const kinds: readonly WalletTransactionKind[] = [
    'credit', 'debit', 'hold', 'release', 'refund', 'payout', 'referral', 'tip', 'item_float',
  ];
  const kind = (row['kind'] as string | null) ?? 'credit';
  const wireStatus = (row['status'] as string | null) ?? 'completed';
  const descriptionKey = (row['description_key'] as string | null) ?? undefined;
  return {
    id: String(row['id']),
    kind: kinds.includes(kind as WalletTransactionKind)
      ? (kind as WalletTransactionKind)
      : 'credit',
    status:
      descriptionKey === 'txnWithdrawalAwaitingApproval' && wireStatus === 'pending'
        ? 'awaiting_approval'
        : (['pending', 'completed', 'failed', 'reversed'] as const).includes(
              wireStatus as 'pending',
            )
          ? (wireStatus as WalletTransactionStatus)
          : 'completed',
    amount: {
      amountMinor: Math.abs(SupabaseGateway.asMinorUnits(row['amount_minor'])),
      currency: (row['currency'] as string | null) ?? 'NGN',
    },
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    referenceId: (row['reference_id'] as string | null) ?? undefined,
    descriptionKey,
    rejectionReasonKey: (row['rejection_reason_key'] as string | null) ?? undefined,
  };
}

/** A `withdrawals` row rendered as a wallet transaction: what
 * `requestWithdrawal` returns for the row it just created.
 * Divergence from Dart: the web enum has a native `awaiting_approval` status
 * (M8.6), so the wire value maps to it directly instead of folding to
 * pending + a description key. */
export function withdrawalTransactionFromRow(
  row: Row,
  kind: WalletTransactionKind,
): WalletTransaction {
  const status = (row['status'] as string | null) ?? 'requested';
  return {
    id: SupabaseGateway.asId(row['id']),
    kind,
    status: ((): WalletTransactionStatus => {
      switch (status) {
        case 'paid':
          return 'completed';
        case 'failed':
        case 'rejected':
          return 'failed';
        case 'awaiting_approval':
          return 'awaiting_approval';
        default:
          return 'pending';
      }
    })(),
    amount: {
      amountMinor: SupabaseGateway.asMinorUnits(row['amount_minor']),
      currency: (row['currency'] as string | null) ?? 'NGN',
    },
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    descriptionKey:
      status === 'awaiting_approval'
        ? 'txnWithdrawalAwaitingApproval'
        : 'txnWithdrawal',
  };
}

/** Aggregates `my_referral_summary` rows (currency, status, commissions,
 * amount_minor) into the entity's totals: `available` is the withdrawable
 * balance, `holding` is everything not yet withdrawable (pending/earned/
 * holding), `earnedTotal` is the lifetime total excluding reversed
 * commissions. Statuses the client doesn't know yet count toward holding
 * rather than vanishing. */
export function referralTotalsFromRows(
  rows: Row[],
  currency: string,
): { earnedTotal: Money; holding: Money; available: Money } {
  let available = 0;
  let holding = 0;
  for (const row of rows) {
    const amount = SupabaseGateway.asMinorUnits(row['amount_minor']);
    switch (row['status']) {
      case 'available':
        available += amount;
        break;
      case 'reversed':
        break;
      default:
        holding += amount;
    }
  }
  return {
    earnedTotal: { amountMinor: available + holding, currency },
    holding: { amountMinor: holding, currency },
    available: { amountMinor: available, currency },
  };
}

// ---------------------------------------------------------------------------
// Chat + tracking (W9.7)
// ---------------------------------------------------------------------------

export function chatMessageTypeFromWire(value: unknown): ChatMessageType {
  switch (value) {
    case 'image':
    case 'voice_note':
    case 'location':
    case 'offer_card':
    case 'system':
      return value;
    default:
      return 'text';
  }
}

/** Web enum values ARE the wire values — identity, kept for symmetry with
 * the other toWire mappers. */
export function chatMessageTypeToWire(type: ChatMessageType): string {
  return type;
}

/** A `messages` row. The job id comes from the `conversations(request_id)`
 * embed (messages key on conversation, not request); the embed is a
 * many-to-one object, with the single-element array tolerated as elsewhere.
 * `id` is a bigint — held as an opaque string, never a number. [readAt] is
 * derived from the OTHER participant's `message_reads` pointer — the wire
 * has no per-message read timestamp. */
export function chatMessageFromRow(
  row: Row,
  options: { jobId?: string; readAt?: Date } = {},
): ChatMessage {
  const conversation = row['conversations'];
  let embeddedJobId: string | null = null;
  if (
    conversation !== null &&
    typeof conversation === 'object' &&
    !Array.isArray(conversation)
  ) {
    embeddedJobId = ((conversation as Row)['request_id'] as string | null) ?? null;
  } else if (Array.isArray(conversation) && conversation.length > 0) {
    embeddedJobId = ((conversation[0] as Row)['request_id'] as string | null) ?? null;
  }
  return {
    id: SupabaseGateway.asId(row['id']),
    jobId: embeddedJobId ?? options.jobId ?? '',
    senderId: SupabaseGateway.asId(row['sender_id']),
    type: chatMessageTypeFromWire(row['type']),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    text: (row['body'] as string | null) ?? undefined,
    mediaPath: (row['media_path'] as string | null) ?? undefined,
    offerId: (row['offer_id'] as string | null) ?? undefined,
    location: geoPointFromWire(row['location']),
    readAt: options.readAt,
  };
}

/** bigint comparison without number precision: both sides are parsed from
 * their string form (message ids can in principle exceed 2^53). */
export function messageIdAtMost(a: unknown, b: unknown): boolean {
  return BigInt(String(a)) <= BigInt(String(b));
}

// ---------------------------------------------------------------------------
// Support + settings (W9.8)
// ---------------------------------------------------------------------------

export function supportTicketStatusFromWire(value: unknown): SupportTicketStatus {
  switch (value) {
    case 'waiting_on_user':
      return 'awaiting_user';
    case 'waiting_on_support':
      return 'awaiting_support';
    case 'resolved':
      return 'resolved';
    case 'closed':
      return 'closed';
    default:
      return 'open';
  }
}

/** A `support_tickets` row. The wire has no subject field — the category
 * plays that role in the entity. Messages are assembled by the repository
 * (batch-fetched from `ticket_messages` and grouped client-side). */
export function supportTicketFromRow(
  row: Row,
  messages: SupportMessage[] = [],
): SupportTicket {
  return {
    id: SupabaseGateway.asId(row['id']),
    subject: (row['category'] as string | null) ?? '',
    jobId: (row['request_id'] as string | null) ?? undefined,
    status: supportTicketStatusFromWire(row['status']),
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    messages,
  };
}

/** A `ticket_messages` row. `fromUser` is derived by comparing `author_id`
 * with the signed-in user's auth id. The wire marks AI triage on the ticket
 * (`ai_triage` jsonb), not per message, so `aiTriage` is always false
 * here — see HANDOFF M9.7. */
export function supportMessageFromRow(row: Row, myId: string): SupportMessage {
  return {
    id: SupabaseGateway.asId(row['id']),
    body: (row['body'] as string | null) ?? '',
    fromUser: row['author_id'] === myId,
    createdAt: SupabaseGateway.asTimestamp(row['created_at']),
    aiTriage: false,
  };
}

/** A `trusted_contacts` row. The number arrives masked (`+234••••••4567`):
 * the server seals it and no client reads it back, so `phoneE164` carries the
 * display form here. */
export function trustedContactFromRow(row: Row): TrustedContact {
  return {
    id: SupabaseGateway.asId(row['id']),
    name: (row['name'] as string | null) ?? '',
    phoneE164: (row['phone_masked'] as string | null) ?? '',
  };
}

/** Postgres `time` column → minutes since midnight ('HH:MM:SS'). */
export function quietMinutesFromWire(value: unknown): number | undefined {
  if (typeof value !== 'string') return undefined;
  const parts = value.split(':');
  if (parts.length < 2) return undefined;
  const hour = Number.parseInt(parts[0], 10);
  const minute = Number.parseInt(parts[1], 10);
  if (Number.isNaN(hour) || Number.isNaN(minute)) return undefined;
  return hour * 60 + minute;
}

/** Minutes since midnight → Postgres `time` literal ('HH:MM:SS'). */
export function quietMinutesToWire(minutes: number | undefined): string | null {
  if (minutes === undefined) return null;
  const hour = Math.floor(minutes / 60).toString().padStart(2, '0');
  const minute = (minutes % 60).toString().padStart(2, '0');
  return `${hour}:${minute}:00`;
}

/** Composes the flat preferences entity from `notification_preferences`
 * rows: push/sms/email read the (channel, 'transactional') rows, marketing
 * reads the ('push', 'marketing') row. Without a row the server sends pushes
 * and nothing else, and nobody has agreed to offers: only push reads "on".
 * Whatever reads "on" here is stored with the first change to any switch, so it
 * must be true before anybody chose. Quiet hours come from any row that has
 * them. */
export function notificationPreferencesFromRows(
  rows: Row[],
): NotificationPreferences {
  const enabledFor = (channel: string, category: string): boolean => {
    for (const row of rows) {
      if (row['channel'] === channel && row['category'] === category) {
        return (row['enabled'] as boolean | null) ?? true;
      }
    }
    return channel === 'push' && category !== 'marketing';
  };
  // Meet's categories have no row until somebody sets them (they then
  // follow the push setting on the server).
  const setFor = (channel: string, category: string): boolean | undefined => {
    for (const row of rows) {
      if (row['channel'] === channel && row['category'] === category) {
        return (row['enabled'] as boolean | null) ?? true;
      }
    }
    return undefined;
  };
  let quietStart: number | undefined;
  let quietEnd: number | undefined;
  for (const row of rows) {
    quietStart ??= quietMinutesFromWire(row['quiet_start']);
    quietEnd ??= quietMinutesFromWire(row['quiet_end']);
  }
  return {
    push: enabledFor('push', 'transactional'),
    sms: enabledFor('sms', 'transactional'),
    email: enabledFor('email', 'transactional'),
    marketing: enabledFor('push', 'marketing'),
    quietStartMinutes: quietStart,
    quietEndMinutes: quietEnd,
    meetSocial: setFor('push', 'social'),
    meetNudges: setFor('push', 'social_nudges'),
  };
}

/** Explodes the flat preferences entity into `notification_preferences`
 * rows for upsert (PK: user_id, channel, category). The quiet window is
 * applied to every row. */
export function notificationPreferenceRows(
  userId: string,
  prefs: NotificationPreferences,
): Row[] {
  const quietStart = quietMinutesToWire(prefs.quietStartMinutes);
  const quietEnd = quietMinutesToWire(prefs.quietEndMinutes);
  const row = (channel: string, category: string, enabled: boolean): Row => ({
    user_id: userId,
    channel,
    category,
    enabled,
    quiet_start: quietStart,
    quiet_end: quietEnd,
  });
  return [
    row('push', 'transactional', prefs.push),
    row('sms', 'transactional', prefs.sms),
    row('email', 'transactional', prefs.email),
    row('push', 'marketing', prefs.marketing),
    // Meet's categories only once set, so errands settings write what they
    // always wrote.
    ...(prefs.meetSocial === undefined ? [] : [row('push', 'social', prefs.meetSocial)]),
    ...(prefs.meetNudges === undefined
      ? []
      : [row('push', 'social_nudges', prefs.meetNudges)]),
  ];
}

// ---------------------------------------------------------------------------
// KYC / verification (W9.9)
// ---------------------------------------------------------------------------

const KYC_STEP_KINDS: readonly KycStepKind[] = [
  'customer_facial',
  'government_id',
  'provider_facial',
  'id_document_capture',
  'police_clearance',
  'address',
  'guarantor',
  'payout_account',
  'vehicle_documents',
  'credentials',
];

/** Web enum values ARE the wire values — unknown values fold to the same
 * safe default as the Dart mapper (`credentials`, a provider-only step the
 * customer UI never acts on). */
export function kycStepKindFromWire(value: unknown): KycStepKind {
  return KYC_STEP_KINDS.includes(value as KycStepKind)
    ? (value as KycStepKind)
    : 'credentials';
}

export function kycStepStatusFromWire(value: unknown): KycStepStatus {
  switch (value) {
    case 'consent_pending':
    case 'in_progress':
    case 'in_review':
    case 'verified':
    case 'rejected':
    case 'expired':
      return value;
    default:
      // Unknown values degrade to not_started (a non-terminal state the
      // screen renders as "needs consent") — never throw on a new enum value.
      return 'not_started';
  }
}

/** One `get_my_kyc_profile` row as a verification session. The wire carries
 * no session id (the step kind wire value stands in) and no `updated_at`
 * (`expires_at` stands in, epoch when absent) — the same stand-ins as the
 * Dart impl. `attempt_count`/`required` have no entity fields. */
export function verificationSessionFromProfileRow(row: Row): VerificationSession {
  const expiresAt =
    row['expires_at'] == null
      ? undefined
      : SupabaseGateway.asTimestamp(row['expires_at']);
  return {
    id: SupabaseGateway.asId(row['kind']),
    kind: kycStepKindFromWire(row['kind']),
    status: kycStepStatusFromWire(row['status']),
    updatedAt: expiresAt ?? new Date(0),
    rejectionReasonKey:
      (row['rejection_reason_key'] as string | null) ?? undefined,
    expiresAt,
  };
}
