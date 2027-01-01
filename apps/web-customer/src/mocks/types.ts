// Customer-scope entity and enum types mirroring packages/suskii_domain.
// Enum wire values are lower snake_case, matching the Dart @JsonValue
// annotations and the Postgres/Supabase contracts. Dates are `Date`
// (the Dart side uses DateTime). Money is integer minor units + ISO 4217.

import type { MoneyLike } from '../lib/money';

export type Money = MoneyLike;

export interface GeoPoint {
  latitude: number;
  longitude: number;
}

/** Where a typed address is, and what the map calls it (`placesRepository.searchAddress`). */
export interface FoundAddress {
  label: string;
  point: GeoPoint;
}

/** Where the provider of a running job was last seen, and when, on this device's clock. */
export interface LivePosition {
  point: GeoPoint;
  at: Date;
}

/** The customer's home address (`my_home_place`), the default pickup. */
export interface HomePlace {
  id: string;
  label: string;
  point: GeoPoint;
}

// ---------------------------------------------------------------------------
// Enums (wire values)
// ---------------------------------------------------------------------------

export type UserMode = 'customer' | 'provider';

export type CountryStatus = 'disabled' | 'beta' | 'live';

export type Urgency = 'flexible' | 'standard' | 'urgent' | 'emergency';

export type TrustLevel = 'new' | 'verified' | 'trusted' | 'elite';

export type VehicleType =
  | 'walking'
  | 'bicycle'
  | 'motorcycle'
  | 'tricycle'
  | 'car'
  | 'van'
  | 'truck';

export type VerificationStatus =
  | 'unverified'
  | 'pending'
  | 'in_review'
  | 'verified'
  | 'rejected'
  | 'suspended'
  | 'expired';

/** The 20 job lifecycle states from the master spec, in canonical order. */
export type JobStatus =
  | 'draft'
  | 'published'
  | 'offers_received'
  | 'negotiating'
  | 'agreed'
  | 'payment_pending'
  | 'paid_held'
  | 'assigned'
  | 'en_route'
  | 'arrived'
  | 'in_progress'
  | 'completed_by_provider'
  | 'confirmed'
  | 'settlement_pending'
  | 'settled'
  | 'closed'
  | 'cancelled'
  | 'expired'
  | 'disputed'
  | 'refunded';

export const TERMINAL_JOB_STATUSES: ReadonlySet<JobStatus> = new Set([
  'closed',
  'cancelled',
  'expired',
  'refunded',
]);

/** States where the job banner must stay visible across both app modes. */
export const ATTENTION_JOB_STATUSES: ReadonlySet<JobStatus> = new Set([
  'agreed',
  'payment_pending',
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
  'disputed',
]);

export function isTerminalJobStatus(status: JobStatus): boolean {
  return TERMINAL_JOB_STATUSES.has(status);
}

export function jobNeedsAttention(status: JobStatus): boolean {
  return ATTENTION_JOB_STATUSES.has(status);
}

export type OfferStatus =
  | 'pending'
  | 'countered'
  | 'accepted'
  | 'declined'
  | 'expired'
  | 'withdrawn';

export type PaymentStatus =
  | 'unpaid'
  | 'pending'
  | 'held'
  | 'failed'
  | 'refunded'
  | 'partially_refunded';

/** Customer-facing payment rails; per-country availability from the pack. */
export type PaymentMethod = 'card' | 'bank_transfer' | 'mobile_money' | 'ussd';

export type SosStatus = 'active' | 'resolved';

export type DisputeStatus = 'open' | 'in_review' | 'resolved' | 'rejected' | 'withdrawn';

export type SupportTicketStatus =
  | 'open'
  | 'awaiting_user'
  | 'awaiting_support'
  | 'resolved'
  | 'closed';

export type ReferralCommissionStatus =
  | 'pending'
  | 'earned'
  | 'holding'
  | 'available'
  | 'reversed';

export type ChatMessageType =
  | 'text'
  | 'image'
  | 'voice_note'
  | 'location'
  | 'offer_card'
  | 'system';

export type WalletTransactionKind =
  | 'credit'
  | 'debit'
  | 'hold'
  | 'release'
  | 'refund'
  | 'payout'
  | 'referral'
  | 'tip'
  | 'item_float';

export type WalletTransactionStatus =
  | 'pending'
  | 'awaiting_approval'
  | 'completed'
  | 'failed'
  | 'reversed';

export type ProviderKind = 'individual' | 'business';

export type KycStepKind =
  | 'customer_facial'
  | 'government_id'
  | 'provider_facial'
  | 'id_document_capture'
  | 'police_clearance'
  | 'address'
  | 'guarantor'
  | 'payout_account'
  | 'vehicle_documents'
  | 'credentials';

export type KycStepStatus =
  | 'not_started'
  | 'consent_pending'
  | 'in_progress'
  | 'in_review'
  | 'verified'
  | 'rejected'
  | 'expired';

/** Server-style outcome of an identity-verification vendor call. */
export type IdentityCheckOutcome = 'success' | 'retry' | 'failed';

export type PriceBandConfidence = 'low' | 'medium' | 'high';

/** `rules` = rough guide until enough completed jobs exist for `history`. */
export type PriceBandBasis = 'rules' | 'history';

export type ConciergeRole = 'user' | 'assistant' | 'system';

/**
 * What Ask Suskii proposes the UI do next. It holds no publish, accept or pay
 * capability: each is a card the customer taps (20261202140000).
 */
export type ConciergeProposedAction =
  | 'none'
  | 'show_publish_card'
  | 'show_offer_comparison'
  | 'show_sos_card'
  | 'handoff_to_form'
  | 'open_requests'
  | 'open_request'
  | 'open_support'
  | 'open_settings'
  | 'open_page';

// ---------------------------------------------------------------------------
// User / provider
// ---------------------------------------------------------------------------

export interface AppUser {
  id: string;
  displayName: string;
  countryCode: string;
  preferredLanguage: string;
  activeMode: UserMode;
  customerVerification: VerificationStatus;
  providerVerification: VerificationStatus;
  trustLevel: TrustLevel;
  createdAt: Date;
  phoneE164?: string;
  email?: string;
  photoUrl?: string;
  referralCode?: string;
  /**
   * False only for an account that has not answered "How would you like to use Suskii
   * Errands?" (20261103120000). Absent means answered: accounts that predate the question.
   */
  roleSelected?: boolean;
  /** What was chosen on that screen. */
  signupRole?: UserMode;
  /**
   * False only when the server says the account has no phone number on file for Suskii's safety
   * and support team (OD-79), which the site then asks for. Absent means it has one: sources that
   * predate the question.
   */
  hasContactPhone?: boolean;
  /** The provider side as `get_bootstrap` reports it; absent on a plain profile row. */
  providerStatus?: ProviderStatus;
}

/**
 * The account's own phone number (OD-79) as the server shows it back: masked, never whole
 * (`set_contact_phone`, `my_contact_phone`). Suskii's safety and support team uses it to reach
 * the person; providers, customers and Meet members never see it. Nobody signs in with it.
 */
export interface ContactPhone {
  /** The calling code and the last four digits, e.g. `+234••••••4567`. */
  masked: string;
  /** Confirmed with a texted code. A changed number starts unconfirmed. */
  verified: boolean;
  /** When the current number was saved. */
  setAt: Date;
}

export type ProviderStatus =
  | 'not_registered'
  | 'pending_verification'
  | 'pending_approval'
  | 'approved'
  | 'rejected'
  | 'suspended';

/** The signed-in person's Ask Suskii allowance (`my_ai_usage`). The server enforces it. */
export interface AiUsage {
  dailyLimit: number;
  usedToday: number;
  remainingToday: number;
  monthlyLimit: number;
  usedThisMonth: number;
  remainingThisMonth: number;
  credits: number;
  dayResetsAt: Date;
  monthResetsAt: Date;
  suspendedUntil?: Date;
  /** False when Ask Suskii is off or the platform's AI budget is spent. */
  available: boolean;
}

export interface ProviderProfile {
  userId: string;
  kind: ProviderKind;
  serviceCategoryIds: string[];
  serviceAreaIds: string[];
  rating: number;
  completedJobs: number;
  cancellationRate: number;
  avgResponseTimeSeconds: number;
  online: boolean;
  verificationStatus: VerificationStatus;
  displayName?: string;
  photoUrl?: string;
  businessName?: string;
  organizationId?: string;
  vehicleType?: VehicleType;
}

export type AuthStatus = 'unknown' | 'signed_out' | 'signed_in';

export interface AuthState {
  status: AuthStatus;
  user?: AppUser;
}

// ---------------------------------------------------------------------------
// Requests / offers
// ---------------------------------------------------------------------------

/** Pickup/destination: free-text landmark label plus optional coordinates. */
export interface PlaceRef {
  label: string;
  point?: GeoPoint;
  landmarkNote?: string;
}

export interface JobRequest {
  id: string;
  customerId: string;
  categoryId: string;
  isCustomCategory: boolean;
  description: string;
  mediaPaths: string[];
  pickup: PlaceRef;
  urgency: Urgency;
  status: JobStatus;
  createdAt: Date;
  destination?: PlaceRef;
  scheduledAt?: Date;
  /** On a row of the feed: what an offer is made in, also when the errand has no amounts yet. */
  currency?: string;
  preferredPrice?: Money;
  itemFloat?: Money;
  declaredValue?: Money;
  agreedPrice?: Money;
  /** The tip on the job, once one is paid. The job's own economics
   * (commission, net) are the provider's alone, from `get_job_earnings`, and
   * what the customer pays is the payment's own snapshot (ADR-0040). */
  tip?: Money;
  providerId?: string;
  /** Who does the work: the worker a business gave the job to, the provider again for anybody
   * else, and nobody before the payment. */
  workerId?: string;
  expiresAt?: Date;
  /** The offer thread the customer picked by countering it (2026-12-10).
   * While set, every other provider's bid is on hold. */
  pickedThreadId?: string;
  /** The receipt for the goods bought with the item float, once the provider
   * has filed one (jobs.item_float_*). */
  floatReceipt?: FloatReceipt;
  /** The provider's request for what the goods cost beyond the float
   * (OD-04: never charged without the customer's tap). One per job. */
  floatTopUp?: FloatTopUp;
}

/**
 * What the provider spent of the item float, with the receipt behind it.
 * Approving it reimburses the provider what they spent and refunds the
 * customer the rest (money-flows 3b); until then the float stays held.
 */
export interface FloatReceipt {
  spent: Money;
  /** `<request id>/<file>` in the `receipts` bucket. Absent when nothing was
   * bought: a receipt of zero needs no photo. */
  receiptPath?: string;
  approvedAt?: Date;
}

export type FloatTopUpStatus =
  | 'requested'
  | 'approved'
  | 'paid'
  | 'declined'
  | 'expired'
  | 'cancelled'
  | 'refunded';

/** A `float_top_ups` row: the goods cost more than the float (money-flows 3d). */
export interface FloatTopUp {
  id: string;
  status: FloatTopUpStatus;
  /** The float as prepaid, the receipt as spent, and the difference asked for. */
  float: Money;
  spent: Money;
  amount: Money;
  receiptPath: string;
  /** After this, an unanswered request counts as declined. */
  respondBy: Date;
  /** The charge for the difference, created when the customer approves. */
  paymentId?: string;
  /** That charge as the server made it. Only the payer can read it, so the
   * provider never has it. */
  payment?: FloatTopUpPayment;
}

export interface FloatTopUpPayment {
  /** What the customer is charged: the difference plus `fee`. */
  total: Money;
  /** The gateway fee surcharge on goods money; zero while the platform bears the fees. */
  fee: Money;
  status: PaymentStatus;
  expiresAt?: Date;
}

/** Which handover PIN — jobs with a destination have both. PINs are never
 * stored on the entity; they come from `reveal_job_pin` on demand. */
export type HandoverPinKind = 'pickup' | 'delivery';

export interface CreateRequestInput {
  categoryId: string;
  description: string;
  pickup: PlaceRef;
  destination?: PlaceRef;
  isCustomCategory?: boolean;
  /** The customer's own label for a custom category — sent separately
   * (`p_custom_category_label`), never baked into the description. */
  customCategoryLabel?: string;
  mediaPaths?: string[];
  urgency?: Urgency;
  scheduledAt?: Date;
  preferredPrice?: Money;
  itemFloat?: Money;
  declaredValue?: Money;
  /** Posted from Ask Suskii's publish card: `created_via` `concierge`
   * rather than `web`, so the errands Ask Suskii secured can be counted. */
  viaAskSuskii?: boolean;
}

/** Editable fields while a request is still a draft. */
export interface UpdateRequestInput {
  categoryId?: string;
  isCustomCategory?: boolean;
  description?: string;
  mediaPaths?: string[];
  pickup?: PlaceRef;
  destination?: PlaceRef;
  urgency?: Urgency;
  scheduledAt?: Date;
  preferredPrice?: Money;
  itemFloat?: Money;
  declaredValue?: Money;
}

export interface Offer {
  id: string;
  requestId: string;
  providerId: string;
  providerName: string;
  providerRating: number;
  /** Undefined when their card could not be read, which is not the same as none. */
  providerRatingCount?: number;
  /** Jobs that customers confirmed. Undefined when their card could not be read. */
  providerJobsCompleted?: number;
  providerTrustLevel: TrustLevel;
  /** Staff have approved this person's ID. True only when the server says so. */
  providerVerified?: boolean;
  amount: Money;
  status: OfferStatus;
  /** Negotiation round (1-based). Server enforces max rounds per category. */
  round: number;
  createdAt: Date;
  /**
   * Which side wrote this row (undefined reads as the provider). A counter
   * does not edit the offer it answers: the server marks that row
   * `countered` and inserts a NEW pending row authored by the countering
   * side, one round higher. Only the side that did not author a pending row
   * may accept, counter or decline it; the author may only withdraw it.
   */
  authorSide?: OfferSide;
  message?: string;
  /** Distance in meters at offer time (server-computed). */
  distanceMeters?: number;
  /** Estimated minutes for the provider to reach pickup (server-computed). */
  etaMinutes?: number;
  expiresAt?: Date;
  /** The negotiation thread (one per provider per request). */
  threadId?: string;
}

/** What one of a provider's own offers is about, as the feed showed it to them
 * (`my_offer_requests`). The request itself is closed to them until the customer has paid. */
export interface OfferRequest {
  threadId: string;
  requestId: string;
  categoryId: string;
  isCustomCategory: boolean;
  customCategoryLabel?: string;
  /** Undefined when staff took the words down. */
  description?: string;
  urgency: Urgency;
  /** Where the errand stands: agreed, waiting for the payment, cancelled. */
  status: JobStatus;
  hasDestination: boolean;
  /** The pickup, rounded to about a kilometre. */
  area?: GeoPoint;
  scheduledAt?: Date;
  itemFloat?: Money;
}

/** A job the customer has not paid for: its provider may read what was agreed, not the errand. */
export interface UnpaidJob {
  requestId: string;
  agreedPrice: Money;
}

export type OfferSide = 'customer' | 'provider';

export function offerAuthor(offer: Offer): OfferSide {
  return offer.authorSide ?? 'provider';
}

/** Pending and written by the other side, so `side` may accept, counter or decline it. */
export function awaitsAnswerFrom(offer: Offer, side: OfferSide): boolean {
  return offer.status === 'pending' && offerAuthor(offer) !== side;
}

/** Pending and written by `side`, so `side` waits and may only withdraw. */
export function isOwnPending(offer: Offer, side: OfferSide): boolean {
  return offer.status === 'pending' && offerAuthor(offer) === side;
}

/**
 * The current row of every negotiation thread, in the given order. A
 * `countered` row always has a newer row in its thread that answered it, so
 * it is history and never actionable.
 */
export function currentOffers(offers: readonly Offer[]): Offer[] {
  return offers.filter((offer) => offer.status !== 'countered');
}

/**
 * One `rank_offers` row — the server-side comparison of the live offers on
 * the caller's own request. It is NOT a price sort: half the weight is price
 * relative to the other offers on the table, the rest is reputation. The
 * repository's row order IS the ranking — never re-sort client-side.
 */
export interface RankedOffer {
  offerId: string;
  providerId: string;
  displayName: string;
  amount: Money;
  /** Server ranking score (wire numeric parsed as decimal) — display only. */
  score: number;
  /** Star rating from `rating_avg_milli` (4730 → 4.73). */
  ratingAvg: number;
  /** Always rendered beside the average — a 5.0 from one job is not a 5.0
   * from two hundred. Unrated providers score a neutral 0.6 server-side. */
  ratingCount: number;
  /** Completion rate from basis points (9850 → 0.985). */
  completionRate: number;
  factors: OfferRankFactors;
  /** How far the provider is from the pickup, in half-kilometre steps (never
   * below 0.5); undefined when unknown. ADR-0022. */
  distanceKm?: number;
}

/** Why an offer ranked where it did — render these, a bare ranking with no
 * explanation is the thing people distrust. */
export interface OfferRankFactors {
  cheapest: boolean;
  newProvider: boolean;
  offersCompared: number;
}

// ---------------------------------------------------------------------------
// Payments
// ---------------------------------------------------------------------------

/**
 * A payment for one job. Server-initialized only — the client never marks a
 * payment successful; status flips when the gateway webhook + server-side
 * verify confirm it.
 */
export interface Payment {
  id: string;
  jobId: string;
  /** The total charged: the sum of `charge`'s lines. */
  amount: Money;
  method: PaymentMethod;
  status: PaymentStatus;
  createdAt: Date;
  gatewayReference?: string;
  paidAt?: Date;
  /** Payment TTL window. Server timestamp — render against the clock offset. */
  expiresAt?: Date;
  /** Localizable reason key when status is failed. */
  failureReasonKey?: string;
  /** What the charge was made of, snapshotted when the payment started. */
  charge?: CustomerCharge;
}

/**
 * What the customer is charged for a job, line by line, as the server worked
 * it out: `get_payment_quote` before a payment exists, the payment's own
 * snapshot after. The site shows these lines and never adds them up itself.
 * The provider is never shown any of it (ADR-0040).
 */
export interface CustomerCharge {
  /** The agreed price, before any promo. */
  price: Money;
  /** The promo discount. Zero when none applies. */
  discount: Money;
  /** The service charge rate in basis points (500 = 5%). Undefined on a
   * payment made before the service charge existed. */
  serviceChargeBps?: number;
  /** On the price before the promo. */
  serviceCharge: Money;
  /** The goods money collected with the job (the item float). Zero when none. */
  goodsMoney: Money;
  /** The fee on the goods money. Zero while the platform bears the fees. */
  goodsMoneyFee: Money;
  /** What the customer pays. */
  total: Money;
}

/** `get_payment_quote`: what starting a payment would charge right now. */
export type PaymentQuote = CustomerCharge;

/**
 * One `get_job_earnings` row: the provider's side of a job's money, which
 * the customer is never shown. Commission and net are snapshotted when the
 * payment starts, so they are undefined before then.
 */
export interface JobEarnings {
  jobId: string;
  /** The agreed price. */
  price: Money;
  /** Commission rate snapshot in basis points (1000 = 10%). */
  commissionRateBps?: number;
  commission?: Money;
  /** What the provider receives: the price less the commission. */
  net?: Money;
  estimatedGatewayFee?: Money;
  actualGatewayFee?: Money;
  tip?: Money;
  /** What a dispute took off the price (`dispute_adjustment_minor`); after a
   * split, commission and net are on the kept part, so price − this −
   * commission = net. Undefined when there was none. */
  disputeAdjustment?: Money;
}

export interface PaymentSession {
  payment: Payment;
  /** Gateway checkout page for card/mobile-money (from get_payment_checkout —
   * the payments table's column grants exclude it). */
  checkoutUrl?: string;
  /** USSD code to dial (method = ussd). */
  ussdCode?: string;
  /** Reference to quote on a bank transfer (method = bank_transfer). */
  reference?: string;
}

/**
 * What `payments-client` `verify` answered when the customer came back from
 * the gateway's page. The server asks the gateway and moves the money; this
 * only tells the screen what to show while the payment stream catches up.
 */
export interface PaymentVerification {
  status: PaymentStatus;
  /** The gateway took the money but it did not match what was asked (short,
   * wrong currency): finance reviews it. The customer has nothing to redo. */
  underReview: boolean;
}

/** How money reaches a payout account (`payout_rail`). */
export type PayoutRail = 'bank' | 'mobile_money';

/** What the gateway's name enquiry said (`payout_accounts.name_check`).
 * `not_available` is the honest answer where the gateway has no enquiry for
 * the rail (Rwanda): the account is usable, but nobody confirmed the name. */
export type PayoutNameCheck = 'matched' | 'not_available' | 'failed' | 'staff';

/** The state a screen shows for an account, derived from the server's
 * `verified_at` and `name_check` (never decided by the client). */
export type PayoutAccountStatus = 'checking' | 'verified' | 'verified_name_unchecked' | 'failed';

/**
 * Where a provider's earnings (and anybody's referral earnings) are paid.
 * The account number is sealed server-side and never read back; the client
 * sees the masked tail only.
 */
export interface PayoutAccount {
  id: string;
  countryCode: string;
  rail: PayoutRail;
  institutionCode: string;
  institutionName?: string;
  holderName: string;
  /** The account number's last four digits behind a mask, e.g. `******6789`. */
  accountMasked?: string;
  isDefault: boolean;
  verifiedAt?: Date;
  nameCheck?: PayoutNameCheck;
  archivedAt?: Date;
  createdAt: Date;
}

/** A bank or mobile money operator a country pays out to (`payments-client`
 * action `institutions`). */
export interface PayoutInstitution {
  code: string;
  name: string;
  rail: PayoutRail;
}

/** What the add-account form sends. `accountNumber` is as typed; the server
 * normalizes it (and so does canonicalPayoutAccountNumber for the form). */
export interface NewPayoutAccount {
  rail: PayoutRail;
  institutionCode: string;
  institutionName: string;
  accountNumber: string;
  holderName: string;
  /** Defaults to true, as in the app. */
  makeDefault?: boolean;
}

// ---------------------------------------------------------------------------
// Wallet / referrals / promos
// ---------------------------------------------------------------------------

/** Balances are derived server-side from the double-entry ledger. */
export interface WalletSummary {
  available: Money;
  pending: Money;
  lifetimeEarned?: Money;
}

export interface WalletTransaction {
  id: string;
  kind: WalletTransactionKind;
  status: WalletTransactionStatus;
  amount: Money;
  createdAt: Date;
  referenceId?: string;
  /** Localization key for the human-readable description. */
  descriptionKey?: string;
  /** Why staff refused a withdrawal: a key, never their words. */
  rejectionReasonKey?: string;
}

export interface ReferralSummary {
  code: string;
  shareLink: string;
  invitedCount: number;
  activeReferrals: number;
  earnedTotal: Money;
  holding: Money;
  available: Money;
  /** Somebody invited this person: they cannot add another code. */
  hasReferrer: boolean;
}

/**
 * Promo/coupon campaign. All discount math is server-side; the client renders
 * the server-computed percent/cap.
 */
export interface Promo {
  code: string;
  titleKey: string;
  descriptionKey: string;
  percentOff: number;
  expiresAt: Date;
  maxDiscount?: Money;
  redeemed: boolean;
}

// ---------------------------------------------------------------------------
// Disputes / support
// ---------------------------------------------------------------------------

/** Which side of the disputed job the signed-in person is on. */
export type DisputeRole = 'customer' | 'provider';

/** Who the dispute officer found at fault. */
export type DisputeFault = 'customer' | 'provider' | 'platform' | 'none';

/**
 * The decision as one side sees it. The server sends only that side's
 * amounts; an amount it could not state is undefined, never zero.
 */
export interface DisputeOutcome {
  /** full_refund | partial_refund | released_to_provider | dispute_rejected | charged_back */
  resolutionKey: string;
  /** The officer's words for both sides; undefined on older decisions. */
  partyReason?: string;
  fault?: DisputeFault;
  resolvedAt?: Date;
  /** The decision on the job price, before the service charge. */
  refundOnJob?: Money;
  /** Customer view only. */
  serviceChargeReturned?: Money;
  customerReturned?: Money;
  /** Provider view only. */
  providerReceived?: Money;
}

/** One item this person filed: a photo in `dispute-evidence`, or a note. */
export interface DisputeEvidence {
  id: string;
  kind: string;
  storagePath?: string;
  note?: string;
  createdAt: Date;
}

/** A dispute officer's question to this person. */
export interface DisputeInfoRequest {
  id: string;
  message: string;
  dueAt?: Date;
  createdAt: Date;
}

export interface Dispute {
  id: string;
  jobId: string;
  /** The opener's user id, where the read carries it. */
  openedBy?: string;
  /** Localization key, never free text for the category itself. */
  reasonKey: string;
  status: DisputeStatus;
  createdAt: Date;
  details?: string;
  evidencePaths?: string[];
  /** Response SLA (server timestamp). */
  slaDeadline?: Date;
  /** Localizable resolution summary key, set when resolved. */
  resolutionNoteKey?: string;
  /** Refund decided on the job price (partial or full). Null = no refund. */
  refundAmount?: Money;
  /** The party view (`get_my_dispute`, `my_disputes`). */
  myRole?: DisputeRole;
  openedByMe?: boolean;
  /** Suskii support opened it (a review of a paid job that stopped moving), not either side. */
  openedByStaff?: boolean;
  outcome?: DisputeOutcome;
  myEvidence?: DisputeEvidence[];
  otherSideEvidenceCount?: number;
  infoRequests?: DisputeInfoRequest[];
  /** When this person's evidence window closes; undefined when it is not open. */
  evidenceDueAt?: Date;
  canSubmitEvidence?: boolean;
  canWithdraw?: boolean;
  photoSlotsLeft?: number;
  /** Set once the evidence was erased (180 days after the end). */
  evidencePurgedAt?: Date;
}

export interface SupportMessage {
  id: string;
  body: string;
  fromUser: boolean;
  createdAt: Date;
  /** AI first-line triage replies are labelled honestly in the UI. */
  aiTriage: boolean;
}

export interface SupportTicket {
  id: string;
  subject: string;
  /** The errand it is about, when it was opened from one. */
  jobId?: string;
  status: SupportTicketStatus;
  createdAt: Date;
  messages: SupportMessage[];
}

// ---------------------------------------------------------------------------
// Settings
// ---------------------------------------------------------------------------

export interface NotificationPreferences {
  push: boolean;
  sms: boolean;
  email: boolean;
  /** Marketing messages only; transactional alerts always go through. */
  marketing: boolean;
  /** Quiet hours as minutes since midnight, local time. Undefined = off. */
  quietStartMinutes?: number;
  quietEndMinutes?: number;
  /**
   * Suskii Meet pushes (`social`) and reminders (`social_nudges`). Undefined
   * until set, which the server reads as following the push setting.
   */
  meetSocial?: boolean;
  meetNudges?: boolean;
}

/** A trusted contact (up to 5 per user) — notified on SOS. */
export interface TrustedContact {
  id: string;
  name: string;
  phoneE164: string;
}

// ---------------------------------------------------------------------------
// Chat / tracking / safety / ratings
// ---------------------------------------------------------------------------

export interface ChatMessage {
  id: string;
  jobId: string;
  senderId: string;
  type: ChatMessageType;
  createdAt: Date;
  text?: string;
  mediaPath?: string;
  offerId?: string;
  location?: GeoPoint;
  readAt?: Date;
}

export interface SosAlert {
  id: string;
  jobId: string;
  triggeredBy: string;
  status: SosStatus;
  createdAt: Date;
  location?: GeoPoint;
  /**
   * `trusted_contacts_notified`: how many trusted contacts the user had when the alert was
   * raised. Despite the name, nothing messages them yet (`raise_sos` only counts them).
   */
  trustedContactsNotified: number;
}

/** Shareable, expiring live-tracking link for trusted contacts. */
export interface TripShare {
  id: string;
  url: string;
  /** Server timestamp — render countdowns against the clock offset. */
  expiresAt: Date;
}

/** What a trip link shows whoever holds it: no names, no address in words, nothing once the errand ends. */
export interface SharedTrip {
  status: JobStatus;
  /** The provider's last position on this errand, while they are on the way or at work. */
  provider?: GeoPoint;
  providerAt?: Date;
  destination?: GeoPoint;
  expiresAt: Date;
}

/** One rating per party per job; aggregates are server-computed. */
export interface Rating {
  id: string;
  jobId: string;
  raterId: string;
  rateeId: string;
  /** 1–5. */
  stars: number;
  /** Localization keys of the selected quick tags. */
  tagKeys: string[];
  comment?: string;
  createdAt: Date;
}

// ---------------------------------------------------------------------------
// Catalog / bootstrap
// ---------------------------------------------------------------------------

export interface ServiceCategory {
  id: string;
  /** Localization key, not display text. */
  labelKey: string;
  iconKey: string;
  allowsCustom: boolean;
  /** Offer TTL for this category (spec default: 600 = 10 minutes). */
  offerTtlSeconds: number;
  /** Max counter rounds per negotiation thread (spec default: 5). */
  maxCounterRounds: number;
  /** Server-owned proof counts per kind (service_categories.proof_requirements). */
  proofRequirements?: Record<string, number>;
  /** Stored names by language (20261103120100); an admin-added service has only these. */
  displayNames?: Record<string, string>;
  /** Short descriptions for the service picker, by language. */
  descriptions?: Record<string, string>;
}

/**
 * Server-computed P25/P50/P75 price band. Advisory only — the spec forbids
 * AI setting prices. `basis` tells the UI whether to label it a rough guide.
 */
export interface PriceBand {
  p25: Money;
  p50: Money;
  p75: Money;
  sampleSize: number;
  confidence: PriceBandConfidence;
  basis: PriceBandBasis;
}

export interface EmergencyNumber {
  labelKey: string;
  number: string;
}

/** Client-safe subset of a country pack. All country behaviour is data. */
export interface CountryPack {
  countryCode: string;
  status: CountryStatus;
  currencyCode: string;
  supportedLanguages: string[];
  defaultLanguage: string;
  launchCities: string[];
  emergencyNumbers: EmergencyNumber[];
  offerTtlSeconds: number;
  maxNegotiationRounds: number;
  minWithdrawal?: Money;
  /** Where a provider can work: Nigeria's 36 states and the FCT. The code
   * goes over the wire (`update_provider_service_areas`); the name is shown. */
  serviceAreas?: ServiceArea[];
  /** The ways this country signs people in (`phone`, `email`, `google`,
   * `apple`). Empty or absent means every way the site has. */
  signInMethods?: string[];
  /** How customers here pay, in the order to offer them. `start_payment`
   * refuses a method the pack does not list. See `paymentMethodsFor`. */
  paymentMethods?: PaymentMethod[];
  /** The networks shown under mobile money (Rwanda: MTN MoMo, Airtel Money). */
  mobileMoneyNetworks?: string[];
  /** The kinds of ID a person here may give, under the pack's own names and in its order
   * (`countries.config.client.accepted_id_types`): Nigeria `nin`, `passport`, `drivers_licence`.
   * The server refuses any other kind. See `offeredIdTypes` in lib/idTypes.ts. */
  acceptedIdTypes?: string[];
  /** What the server says about a kind of ID in place of the site's own words, by kind
   * (`countries.config.client.id_type_details`). Mostly empty. */
  idTypeDetails?: Record<string, IdTypeDetails>;
}

/** The keyboard a number is typed with. */
export type IdKeyboard = 'digits' | 'text';

/** What the server says about one kind of ID. What it does not say is missing here. */
export interface IdTypeDetails {
  label?: string;
  numberLabel?: string;
  numberHint?: string;
  keyboard?: IdKeyboard;
  /** Whether a picture belongs to this kind. Without one no path is sent. */
  needsPhoto: boolean;
  /** What to photograph. */
  photoHint?: string;
}

/** The methods a pay screen offers: the pack's list, else card alone. */
export function paymentMethodsFor(pack: CountryPack | undefined | null): PaymentMethod[] {
  const methods = pack?.paymentMethods ?? [];
  return methods.length > 0 ? methods : ['card'];
}

export function offersSignIn(pack: CountryPack | undefined | null, method: string): boolean {
  const methods = pack?.signInMethods ?? [];
  return methods.length === 0 || methods.includes(method);
}

export interface ServiceArea {
  code: string;
  name: string;
}

/** Compact summary of an in-flight job, shown as a banner. */
export interface ActiveJobBanner {
  jobId: string;
  status: JobStatus;
  otherPartyName: string;
  categoryLabelKey: string;
  agreedPrice?: Money;
}

/** Everything the app shell needs on cold start. */
export interface AppBootstrap {
  countryPack: CountryPack;
  /** Where Suskii is open, by country code. */
  openCountries: string[];
  /** Where this visitor is, when Suskii is not open there: `countryPack` is then the first open
   * country's. Never set for an account that has a country. */
  closedCountry?: string;
  featureFlags: Record<string, boolean>;
  /**
   * Per-language voice-concierge availability (OD-17). Absent/false means
   * voice is not offered for that language.
   */
  voiceLanguages: Record<string, boolean>;
  minSupportedAppVersion: string;
  unreadNotifications: number;
  /** How long after the job is marked done an unanswered float receipt is
   * approved for the customer (remote config `float_auto_approve_hours`). */
  floatAutoApproveHours?: number;
  /** The most a float top-up may ask for, in basis points of the float
   * (remote config `float_top_up_max_bps`). The server enforces it; the app
   * reads it only to say so before the provider sends. */
  floatTopUpMaxBps?: number;
  /** Server clock at response time — feed to syncServerClock(). */
  serverTime: Date;
  user?: AppUser;
  activeJobBanner?: ActiveJobBanner;
  /** Set while the account is scheduled for erasure: signing back in offers to keep it. */
  accountDeletionScheduledFor?: Date;
}

export interface AppNotification {
  id: string;
  kind: string;
  title: string;
  body: string;
  read: boolean;
  createdAt: Date;
  deeplink?: string;
}

// ---------------------------------------------------------------------------
// Concierge
// ---------------------------------------------------------------------------

export interface ConciergeConversation {
  id: string;
  createdAt: Date;
  language?: string;
}

export interface ConciergeMessage {
  id: string;
  conversationId: string;
  role: ConciergeRole;
  text: string;
  createdAt: Date;
  /** The slot-filled request as the assistant currently understands it. */
  structuredDraft?: ConciergeDraft;
  proposedAction: ConciergeProposedAction;
  /**
   * With `open_request`: the request to open, one the customer owns. With `open_page`: the page's
   * key (lib/conciergePages.ts).
   */
  actionTarget?: string;
}

/**
 * The request the concierge has structured so far. Money fields are NEVER
 * auto-filled by the concierge — the user sets the price on the publish
 * card / request form. The concierge holds no publish capability; the
 * publish card calls RequestRepository.publishRequest like any other draft.
 */
export interface ConciergeDraft {
  isCustomCategory: boolean;
  missingSlots: string[];
  /** A draft request already backing this draft, where one exists. */
  requestId?: string;
  /** The service key (`custom` with customCategoryLabel). */
  categoryId?: string;
  customCategoryLabel?: string;
  description?: string;
  pickup?: PlaceRef;
  destination?: PlaceRef;
  urgency?: Urgency;
  scheduledAt?: Date;
  preferredPrice?: Money;
  itemFloat?: Money;
  declaredValue?: Money;
}

// ---------------------------------------------------------------------------
// Customer verification
// ---------------------------------------------------------------------------

export interface VerificationSession {
  id: string;
  kind: KycStepKind;
  status: KycStepStatus;
  updatedAt: Date;
  rejectionReasonKey?: string;
  expiresAt?: Date;
}

export interface LivenessSession {
  sessionId: string;
  expiresAt: Date;
}

export interface LivenessResult {
  outcome: IdentityCheckOutcome;
  reasonKey?: string;
}

export type SocialProvider = 'google' | 'apple';

// ---------------------------------------------------------------------------
// Suskii Meet (public.meetup_topic / meetup_status; list_meetups row shape)
// ---------------------------------------------------------------------------

export type MeetupTopic =
  | 'social'
  | 'sports_fitness'
  | 'business_networking'
  | 'learning'
  | 'faith'
  | 'arts_culture'
  | 'food_drink'
  | 'outdoors'
  | 'other';

export const MEETUP_TOPICS: readonly MeetupTopic[] = [
  'social',
  'sports_fitness',
  'business_networking',
  'learning',
  'faith',
  'arts_culture',
  'food_drink',
  'outdoors',
  'other',
];

export type MeetupStatus = 'published' | 'cancelled';

export interface Meetup {
  id: string;
  title: string;
  description: string;
  topic: MeetupTopic;
  venueName: string;
  venue: GeoPoint;
  startsAt: string;
  endsAt: string;
  capacity: number;
  attendeeCount: number;
  status: MeetupStatus;
  /** First name only. */
  hostFirstName: string;
  isHost: boolean;
  isAttending: boolean;
  /** Only when the list was asked for near a point. */
  distanceKm?: number;
}

export interface MeetupAttendee {
  firstName: string;
  isHost: boolean;
  joinedAt: string;
}

/** `report_meetup`'s reasons, in the order the sheet lists them: child safety and money first. */
export const MEETUP_REPORT_REASONS = [
  'underage',
  'child_safety',
  'asking_for_gifts',
  'scam_or_money_request',
  'sexual_content',
  'harassment',
  'fake_or_impersonation',
  'contact_sharing',
  'hate',
  'threat_or_violence',
  'spam',
  'offline_safety',
  'other',
] as const;
export type MeetupReportReason = (typeof MEETUP_REPORT_REASONS)[number];

/** Why the other person on an errand is reported, in the order the sheet lists them: danger first.
 * The codes are the ones staff have words for. Mirrors `UserReportReason` in packages/suskii_domain. */
export const ERRAND_REPORT_REASONS = [
  'threat_or_violence',
  'offline_safety',
  'harassment',
  'sexual_content',
  'scam_or_money_request',
  'fake_or_impersonation',
  'hate',
  'underage',
  'child_safety',
  'other',
] as const;
export type ErrandReportReason = (typeof ERRAND_REPORT_REASONS)[number];

export interface UserReport {
  userId: string;
  requestId: string;
  reason: ErrandReportReason;
  details?: string;
}

export interface MeetupReport {
  reason: MeetupReportReason;
  details?: string;
  /** Blocks the host too, and gives up the reporter's places at everything they host. */
  block: boolean;
}

export interface MeetupDraft {
  title: string;
  description: string;
  topic: MeetupTopic;
  venueName: string;
  venue: GeoPoint;
  startsAt: string;
  endsAt: string;
  capacity: number;
}

// ---------------------------------------------------------------------------
// Providers near a point (nearby_providers; ADR-0022): a count and blurred
// grid cells, never a provider's position.
// ---------------------------------------------------------------------------

export interface NearbyArea {
  center: GeoPoint;
  providers: number;
}

export interface NearbyProviders {
  total: number;
  radiusMeters: number;
  areas: NearbyArea[];
}

// ---------------------------------------------------------------------------
// Provider mode: the same domain the mobile app's provider screens use
// (packages/suskii_domain), so both clients call the same contract functions.
// ---------------------------------------------------------------------------

export interface DocumentExpiryWarning {
  documentTypeKey: string;
  daysRemaining: number;
}

export interface ProviderHomeSummary {
  online: boolean;
  verificationStatus: VerificationStatus;
  todayEarnings: Money;
  completedToday: number;
  nearbyOpenRequests: number;
  documentWarnings: DocumentExpiryWarning[];
}

/** A wrong PIN is a result, not an error (`verify_pin` returns rather than raises). */
export interface PinVerificationResult {
  verified: boolean;
  status: JobStatus;
  attemptsRemaining: number;
}

export type ProofKind = 'photo' | 'receipt' | 'signature';

export interface Proof {
  id: string;
  jobId: string;
  providerId: string;
  kind: ProofKind;
  storagePath: string;
  createdAt: Date;
  capturedAt?: Date;
}

export type UploadBucket = 'job-proofs' | 'receipts' | 'kyc-docs' | 'request-media' | 'avatars';

export interface KycStep {
  kind: KycStepKind;
  status: KycStepStatus;
  /** Whether the person's country asks for it. One filed before the country stopped asking is still listed. */
  required: boolean;
  attemptCount: number;
  submittedAt?: Date;
  reviewedAt?: Date;
  rejectionReasonKey?: string;
  /** The kind of ID on file, in the pack's word for it. On `government_id` only. */
  idType?: string;
}

export interface ProviderKycProfile {
  userId: string;
  kind: ProviderKind;
  serviceCategoryIds: string[];
  serviceAreaIds: string[];
  steps: KycStep[];
  overallStatus: KycStepStatus;
  vehicleType?: VehicleType;
  submittedForReviewAt?: Date;
}

export interface ProviderOnboardingInput {
  kind: ProviderKind;
  serviceCategoryIds: string[];
  serviceAreaIds: string[];
  vehicleType?: VehicleType;
}

/** The ID in one form (`submit_identity`). What is not asked for is left out, never sent empty. */
export interface IdentityInput {
  idType: string;
  idNumber: string;
  /** `<user id>/<file>` in `kyc-docs`. Without one the photo on file stays. */
  photoPath?: string;
  /** Two letters, for a passport and a driver's licence. */
  issuingCountry?: string;
  /** As printed on the ID. Asked for only while the server's switch `kyc.id_details` is on. */
  firstName?: string;
  lastName?: string;
  /** `YYYY-MM-DD`, and text from the form to the server: a `Date` is a moment, and read in another
   * time zone it can be the day before. */
  dateOfBirth?: string;
}

/** Step input, typed per kind (the mobile `submitStep(kind, Object input)`). */
export type KycStepInput =
  | { kind: 'government_id'; idType: string; idNumber: string }
  | { kind: 'id_document_capture'; uploadRef: string }
  | { kind: 'provider_facial'; sessionId: string }
  | {
      kind: 'police_clearance';
      certificateNumber: string;
      issueDate: string;
      expiryDate: string;
      uploadRef: string;
    }
  | { kind: 'address'; line1: string; line2?: string; city: string; state: string; landmarkNote?: string }
  | { kind: 'guarantor'; fullName: string; phoneE164: string; relationship: string }
  | { kind: 'payout_account'; bankCode: string; accountNumber: string }
  | {
      kind: 'vehicle_documents';
      licenceUploadRef: string;
      registrationUploadRef: string;
      insuranceUploadRef?: string;
    }
  | { kind: 'credentials'; description: string; uploadRefs: string[] };

export interface PayoutAccountResult {
  bankCode: string;
  maskedAccountNumber: string;
  resolvedName: string;
  nameMatch: boolean;
}

export type GoalPeriod = 'weekly' | 'monthly';

export interface EarningsGoal {
  target: Money;
  period: GoalPeriod;
  progress: Money;
}

export interface DemandZone {
  id: string;
  label: string;
  center: GeoPoint;
  intensity: number;
  openRequests: number;
}

export interface ProviderInsights {
  acceptanceRate: number;
  completionRate: number;
  avgRating: number;
  /** Zero makes the two beside it numbers about nothing. */
  ratingCount: number;
  fiveStarShare: number;
  avgResponseTimeSeconds: number;
  periodDays: number;
}

export type BusinessRole = 'owner' | 'dispatcher' | 'worker';

export interface Organization {
  id: string;
  name: string;
  ownerId: string;
  verificationStatus: VerificationStatus;
  payoutAccountSet: boolean;
  memberCount: number;
  activeVehicleCount: number;
  myRole: BusinessRole;
}

export interface OrgInvitation {
  organizationId: string;
  organizationName: string;
  role: BusinessRole;
  invitedAt: Date;
}

/** public.business_type (2026-12-10 business accounts). */
export type BusinessType =
  | 'limited_company'
  | 'public_company'
  | 'sole_proprietorship'
  | 'partnership'
  | 'ngo'
  | 'government'
  | 'other';

export const BUSINESS_TYPES: BusinessType[] = [
  'limited_company',
  'public_company',
  'sole_proprietorship',
  'partnership',
  'ngo',
  'government',
  'other',
];

export type BusinessPurpose = 'customer' | 'provider';

/** A row of my_business_accounts(): a business the caller may order for or act for. */
export interface BusinessAccount {
  organizationId: string;
  legalName: string;
  role: 'owner' | 'dispatcher';
  verificationStatus: VerificationStatus;
  businessType?: BusinessType;
  isCustomer: boolean;
  isProvider: boolean;
  suspended: boolean;
  /** Sealed server-side: only ever shown masked. */
  registrationMasked?: string;
  taxIdMasked?: string;
  industry?: string;
  addressLine?: string;
  city?: string;
  stateRegion?: string;
  contactEmail?: string;
  contactPhone?: string;
}

export interface RegisterBusinessInput {
  purpose: BusinessPurpose;
  legalName: string;
  registrationNumber: string;
  businessType: BusinessType;
  taxId?: string;
  industry?: string;
  addressLine?: string;
  city?: string;
  stateRegion?: string;
  contactEmail?: string;
  contactPhone?: string;
}

/** set_request_business_details: between create_request and publish_request. */
export interface RequestBusinessDetailsInput {
  requestId: string;
  /** Null makes the request personal again. */
  organizationId: string | null;
  poReference?: string;
  costCenter?: string;
  onsiteContactName?: string;
  onsiteContactPhone?: string;
}

/** What a request page shows about the business it was placed for. */
export interface RequestBusinessDetails {
  organizationId: string;
  organizationName: string | null;
  poReference: string | null;
  costCenter: string | null;
  onsiteContactName: string | null;
  onsiteContactPhone: string | null;
}

export interface OrgMember {
  /** For an invitation that nobody has accepted yet, the invitation's own id. */
  userId: string;
  /** For an invitation, the address it went to, masked. */
  displayName: string;
  invited?: boolean;
  role: BusinessRole;
  verificationStatus: VerificationStatus;
  jobsCompleted: number;
  /** The owner only; undefined for everyone else. */
  earningsToDate?: Money;
}

export interface Vehicle {
  id: string;
  organizationId: string;
  type: VehicleType;
  plate: string;
  assignedWorkerId?: string;
  documentExpiry?: Date;
}

// ---------------------------------------------------------------------------
// Suskii Meet v5 account controls (design §7.1, OD-39). The website keeps
// these only: discovery, photos, chat, statuses and games are in the app.
// ---------------------------------------------------------------------------

export type MeetEligibility = 'none' | 'eligible' | 'refused' | 'unavailable';
export type MeetProfileStatus = 'draft' | 'pending_review' | 'active' | 'removed';

export interface MeetProfileSummary {
  id: string;
  status: MeetProfileStatus;
  discoverable: boolean;
  paused: boolean;
  verified: boolean;
}

/** The Meet terms and community guidelines somebody agrees to when they give their date of birth. */
export interface MeetGuidelines {
  requiredVersion: number;
  url?: string;
}

export interface MeetState {
  /** Meet v5 on for this account; false means today's meet-ups page. */
  v5: boolean;
  eligibility?: MeetEligibility;
  guidelines?: MeetGuidelines;
  profile?: MeetProfileSummary;
  suspended: boolean;
}

export interface MeetPrivacy {
  hideFromErrandContacts: boolean;
  showGender: boolean;
  readReceipts: boolean;
}

export interface MeetMyProfile {
  profile?: MeetProfileSummary & { firstName?: string };
  approvedPhotos: number;
  privacy: MeetPrivacy;
}

/** The part of `my_meet_entitlements` the website uses. Plans are bought and managed in the app. */
export interface MeetEntitlements {
  /** The plan a store goes on charging for: `play_store` or `app_store`. */
  renewing?: { store?: string };
}

export interface MeetBlockedProfile {
  profileId: string;
  firstName?: string;
  blockedAt: string;
}
