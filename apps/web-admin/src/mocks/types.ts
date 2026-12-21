// Admin-scope types for the M8 internal console mock layer. Shapes mirror the
// official contracts style from packages/suskii_domain / apps/web-customer:
// Money is always integer minor units + ISO 4217, derived amounts arrive as
// server-style quote objects, and the client never computes them.

import type { MoneyLike } from '../lib/money';

export type Money = MoneyLike;

export interface GeoPoint {
  latitude: number;
  longitude: number;
}

// ---------------------------------------------------------------------------
// Session & staff
// ---------------------------------------------------------------------------

export type AdminRole =
  | 'super_admin'
  | 'verification_officer'
  | 'support_agent'
  | 'finance_officer'
  | 'dispute_officer'
  // Suskii Meet's moderators (20261126120000); the console shows them the Meet selfie queue.
  | 'meet_moderator'
  // One country's (or a few countries') administrator (20261210170000): verification and
  // support inside its country_scope, plus onboarding people and businesses.
  | 'country_admin';

export interface AdminUser {
  id: string;
  name: string;
  email: string;
  /** The role the console shows; with several, super_admin wins, else the first. */
  role: AdminRole;
  /** Every role the staff member holds (the backend allows several). */
  roles?: AdminRole[];
  /** ISO country codes the staff member is confined to; null or absent means every country. */
  countryScope?: string[] | null;
  mfaEnrolled: boolean;
  active: boolean;
  createdAt: Date;
  lastSignInAt?: Date;
}

/**
 * A payout the gateway has not answered for a day (`staff_stuck_payouts`, ADR-0057). Finance looks
 * the transfer up in the gateway's dashboard and records what it showed; nobody marks it paid or
 * failed by hand, because only the gateway decides that.
 */
export interface StuckPayout {
  payoutId: string;
  /** `requested`, `submitted` or `pending`: the gateway has not given a final answer. */
  status: string;
  amount: Money;
  country: string;
  gateway: string;
  /** What finance searches the gateway's dashboard by. */
  transferId?: string;
  reference?: string;
  stuckSince: Date;
  hoursStuck: number;
  lastCheckedAt?: Date;
}

/**
 * A paid job with no progress for two days (`staff_stalled_jobs`, ADR-0056). Support asks both
 * sides, then either records that it is moving or puts it under review.
 */
export interface StalledJob {
  requestId: string;
  /** One of `paid_held`, `assigned`, `en_route`, `arrived`, `in_progress`. */
  status: JobStatus;
  country: string;
  stalledSince: Date;
  hoursStalled: number;
  lastCheckedAt?: Date;
}

export interface AdminSession {
  adminId: string;
  /** 30-minute sliding expiry, checked on every call (ERR_SESSION_EXPIRED). */
  expiresAt: Date;
  /** Set by reauth(); sensitive mutations require this to be < 5 min old. */
  reauthenticatedAt?: Date;
}

// ---------------------------------------------------------------------------
// Overview metrics
// ---------------------------------------------------------------------------

export interface CountryMetrics {
  country: string;
  currency: string;
  dau: number;
  activeJobs: number;
  offersPerRequest: number;
  /** Absent for a role that may not read money (the KPIs draw the same line). */
  gmv?: Money;
  holdBalance?: Money;
  openDisputes: number;
  openSos: number;
}

// ---------------------------------------------------------------------------
// Directory (users / providers / businesses / workers / vehicles)
// ---------------------------------------------------------------------------

export type ManagedStatus = 'active' | 'suspended';
export type TrustLevel =
  | 'new'
  | 'established'
  | 'trusted'
  | 'flagged'
  | 'verified'
  | 'elite';
export type VerificationStatus =
  | 'unverified'
  | 'pending'
  | 'in_review'
  | 'verified'
  | 'rejected'
  | 'suspended'
  | 'expired';

export interface SuspensionRecord {
  reason: string;
  byAdminId?: string;
  at: Date;
  /** Suspensions end; the backend refuses one without an end date. */
  until?: Date;
}

export interface ManagedUser {
  id: string;
  name: string;
  /** Absent on the real backend: staff confirm a number they have, they do not read one. */
  phone?: string;
  country: string;
  status: ManagedStatus;
  trustLevel?: TrustLevel;
  verificationStatus: VerificationStatus;
  jobsCount?: number;
  totalSpend?: Money;
  joinedAt: Date;
  suspension?: SuspensionRecord;
}

export interface ManagedProvider {
  id: string;
  name: string;
  phone?: string;
  country: string;
  status: ManagedStatus;
  trustLevel?: TrustLevel;
  verificationStatus: VerificationStatus;
  rating?: number;
  completedJobs?: number;
  businessId?: string;
  joinedAt: Date;
  suspension?: SuspensionRecord;
}

export interface ManagedBusiness {
  id: string;
  name: string;
  registrationNumber: string;
  country: string;
  status: ManagedStatus;
  verificationStatus: VerificationStatus;
  providerIds: string[];
  joinedAt: Date;
  suspension?: SuspensionRecord;
}

export interface ManagedWorker {
  id: string;
  name: string;
  businessId: string;
  role: string;
  status: ManagedStatus;
  verificationStatus: VerificationStatus;
  suspension?: SuspensionRecord;
}

export interface ManagedVehicle {
  id: string;
  plate: string;
  make?: string;
  model?: string;
  /** Vehicle type key (motorcycle, car, van, …) where make and model are not recorded. */
  type?: string;
  ownerProviderId: string;
  status: ManagedStatus;
  verificationStatus: VerificationStatus;
  suspension?: SuspensionRecord;
}

// ---------------------------------------------------------------------------
// Verification queues
// ---------------------------------------------------------------------------

export type VerificationKind =
  | 'id_document'
  | 'facial'
  | 'police_clearance'
  | 'vehicle_document'
  | 'provider_details'
  | 'business_document';

export type VerificationQueueStatus = 'queued' | 'in_review' | 'approved' | 'rejected';

export interface VerificationQueueItem {
  id: string;
  kind: VerificationKind;
  /** Who/what is being verified. */
  subjectType: 'user' | 'provider' | 'business' | 'worker' | 'vehicle';
  subjectId: string;
  subjectName: string;
  country: string;
  submittedAt: Date;
  status: VerificationQueueStatus;
  priority: 'normal' | 'high';
  claimedByAdminId?: string;
  reviewedAt?: Date;
  /** Rejection reason key (localization key, never raw text). */
  decisionReasonKey?: string;
  /** The backend's own step kind (government_id, address, …) when it is finer than `kind`. */
  stepKind?: string;
  /** Documents in `kyc-docs`, each viewable through a 60-second grant. */
  uploadRefs?: string[];
}

/** One thing a person typed for a step (`id_number`, `line1`, …), as an officer reads it. */
export interface StepDetailField {
  /** The server's key; the console labels the ones it knows. */
  key: string;
  value: string;
}

/** Short-lived (60s) document viewing grant. Every issue is audit-logged. */
export interface DocumentViewGrant {
  itemId: string;
  viewToken: string;
  /** Opaque URL — no stable deep link to the document bytes. */
  url: string;
  expiresAt: Date;
}

// ---------------------------------------------------------------------------
// Meet photo verification (20261126120800_meet_v5_verification.sql)
// ---------------------------------------------------------------------------

/** The poses `meet_verification_pose` hands out (the CHECK on meet_verifications.pose_key). */
export type MeetPoseKey =
  | 'two_fingers_left'
  | 'thumb_up'
  | 'hand_on_chin'
  | 'touch_ear'
  | 'wave_right'
  | 'point_up';

/** The reasons `admin_meet_decide_verification` accepts for a rejection, and no others. */
export const MEET_VERIFICATION_REJECT_REASONS = [
  'pose_mismatch',
  'not_same_person',
  'not_clear',
  'no_face',
  'underage_appearance',
  'other',
] as const;

export type MeetVerificationRejectReason = (typeof MEET_VERIFICATION_REJECT_REASONS)[number];

/** One of the profile's photos, as the queue names it: a path in `meet-media`, never a URL. */
export interface MeetVerificationPhoto {
  photoId: string;
  position: number;
  status: 'pending_review' | 'approved';
  mediaPath: string;
  thumbPath?: string;
}

/** A selfie waiting for a person (`admin_meet_verification_queue`). */
export interface MeetVerificationItem {
  id: string;
  profileId: string;
  firstName: string;
  country: string;
  poseKey: MeetPoseKey | string;
  submittedAt: Date;
  /** The profile already carries the tick from an earlier attempt. */
  alreadyVerified: boolean;
  /** Attempts submitted or decided in the last 30 days, this one included. */
  attempts30d: number;
  photos: MeetVerificationPhoto[];
}

/** A signed image the console may show until `expiresAt`. Held in screen state only. */
export interface MeetSignedImage {
  url: string;
  expiresAt: Date;
}

/** What the reviewer looks at: the selfie and the profile photos, each signed for 300 s. */
export interface MeetVerificationImages {
  verificationId: string;
  selfie: MeetSignedImage;
  photos: Array<MeetVerificationPhoto & { image: MeetSignedImage | null }>;
}

export interface MeetVerificationDecision {
  verificationId: string;
  status: 'approved' | 'rejected';
}

// ---------------------------------------------------------------------------
// Jobs (requests / offers / timeline / map)
// ---------------------------------------------------------------------------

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
  | 'expired'
  | 'disputed'
  | 'refunded'
  | 'cancelled';

export interface JobTimelineEvent {
  status: JobStatus | 'created';
  at: Date;
  actor: 'customer' | 'provider' | 'system' | 'admin';
  note?: string;
}

export interface JobAdminView {
  id: string;
  title: string;
  categoryId: string;
  country: string;
  customerId: string;
  customerName: string;
  providerId?: string;
  providerName?: string;
  status: JobStatus;
  agreedPrice?: Money;
  offersCount: number;
  createdAt: Date;
  timeline: JobTimelineEvent[];
  /** Approximate route polyline for the live map (origin → destination). */
  routePoints: GeoPoint[];
  /** Latest known courier position while in_progress. */
  livePosition?: GeoPoint;
}

// ---------------------------------------------------------------------------
// Payments (holds / settlements / payouts / withdrawals)
// ---------------------------------------------------------------------------

export type PaymentAdminKind = 'hold' | 'settlement' | 'payout' | 'withdrawal';

export type PaymentAdminStatus =
  | 'held'
  | 'pending'
  | 'processing'
  | 'completed'
  | 'failed'
  | 'refunded';

export type ApprovalState =
  | 'none'
  | 'single_pending'
  | 'awaiting_second'
  | 'approved'
  | 'rejected';

export interface ApprovalRecord {
  state: ApprovalState;
  /** Admins who have approved so far, in order. */
  approverIds: string[];
  rejectedByAdminId?: string;
  requestedAt?: Date;
  decidedAt?: Date;
}

/** What a customer payment was for (`payments.kind`). */
export type CustomerPaymentPurpose = 'job' | 'tip' | 'float_top_up';

/**
 * The amounts the server recorded for one money movement, displayed as they are and never
 * derived from one another. Which lines exist depends on the kind.
 *
 * The platform bears every gateway and transfer fee (ADR-0034), so no line is an amount "less
 * the fee": a payout reaches the provider whole, and the fee on a customer payment is the
 * platform's cost. The customer's service charge and the provider's commission are the
 * platform's two halves of its revenue (ADR-0040); each side only ever sees its own.
 */
export interface PaymentAmounts {
  /**
   * What moved. A hold: everything the customer paid. A settlement: the job's price. A payout:
   * what was sent to the provider. A withdrawal: what was asked for.
   */
  total: Money;
  /** Holds: what the customer paid for. A kind this console does not know arrives as-is. */
  purpose?: CustomerPaymentPurpose | (string & {});
  /** Holds: the job's part of the payment, the agreed price less any promo. */
  job?: Money;
  /** Holds: the promo taken off the price, which the platform funds. */
  promoDiscount?: Money;
  /** Holds: charged to the customer on top of the price. The provider never sees it. */
  serviceCharge?: Money;
  /** The service charge's rate as charged, in basis points (500 = 5%). Absent before ADR-0040. */
  serviceChargeBps?: number;
  /** Holds: money for goods bought on the customer's behalf. */
  goodsMoney?: Money;
  /** Holds: the customer's share of the gateway fee on the goods money, where one applies. */
  goodsMoneyFee?: Money;
  /** Settlements: the platform's commission, taken from the provider's earnings. */
  commission?: Money;
  /** The commission's rate in basis points (1000 = 10%). */
  commissionBps?: number;
  /** Settlements: what the provider earns, the price less the commission. */
  providerEarnings?: Money;
  /** Holds and payouts: what the gateway charged to collect or send it. The platform's cost. */
  processingFee?: Money;
}

export interface PaymentAdminView {
  id: string;
  kind: PaymentAdminKind;
  country: string;
  /** Counterparty: job id for holds/settlements, provider id for payouts,
   *  provider/business id for withdrawals. */
  referenceId: string;
  counterpartyName: string;
  /** Server-recorded amounts: the admin console displays them, never derives them. */
  amounts: PaymentAmounts;
  status: PaymentAdminStatus;
  approval: ApprovalRecord;
  /** Signatures this withdrawal needs (the country pack's threshold decides one or two). */
  approvalsRequired?: number;
  createdAt: Date;
}

// ---------------------------------------------------------------------------
// Referrals
// ---------------------------------------------------------------------------

export interface ReferralAttribution {
  id: string;
  referrerId: string;
  referrerName: string;
  refereeId: string;
  refereeName: string;
  country: string;
  attributedAt: Date;
  qualifyingJobs: number;
  /** Total commission earned by the referrer from this referee (server-set). */
  commissionEarned: Money;
}

export type ReferralFlagReason =
  | 'self_referral_suspected'
  | 'device_cluster'
  | 'velocity_abuse'
  | 'payment_reuse';

export interface ReferralFlaggedCase {
  id: string;
  attributionId: string;
  reason: ReferralFlagReason;
  signals: string[];
  flaggedAt: Date;
  status: 'open' | 'dismissed' | 'confirmed_abuse';
  reviewedByAdminId?: string;
}

export interface ReferralCampaign {
  id: string;
  name: string;
  country: string;
  /**
   * The referrer's share of the platform's commission, in basis points (OD-01: a referral
   * is a commission rate, not a fixed reward).
   */
  rateBps: number;
  /** What the campaign may pay out in total; absent means no cap. */
  budget?: Money;
  /** `pending_approval`: proposed, waiting for a second signature (four eyes). */
  status: 'active' | 'paused' | 'ended' | 'pending_approval';
  startsAt: Date;
  endsAt?: Date;
}

// ---------------------------------------------------------------------------
// Promos
// ---------------------------------------------------------------------------

export interface PromoCampaign {
  id: string;
  code: string;
  country: string;
  /** Percentage off (0–100); caps and budgets are server-set Money. */
  discountPercent: number;
  /** A fixed amount off instead of a percentage. */
  discountFixed?: Money;
  maxDiscount?: Money;
  /** Absent means no cap. */
  budget?: Money;
  spent: Money;
  /** Absent means unlimited. */
  maxRedemptions?: number;
  redemptions: number;
  /** `pending_approval`: proposed, waiting for a second signature (four eyes). */
  status: 'draft' | 'active' | 'paused' | 'expired' | 'pending_approval';
  startsAt: Date;
  endsAt?: Date;
}

// ---------------------------------------------------------------------------
// Disputes
// ---------------------------------------------------------------------------

export interface DisputeEvidenceRef {
  id: string;
  kind: 'photo' | 'chat_excerpt' | 'location_log' | 'payment_record' | 'note';
  label: string;
  uploadedBy: 'customer' | 'provider' | 'system';
  uploadedAt: Date;
}

export type DisputeResolutionAction =
  | 'refund_full'
  | 'refund_partial'
  | 'release_to_provider'
  | 'reject';

export type DisputeCaseStatus = 'open' | 'in_review' | 'resolved' | 'rejected' | 'withdrawn';

export interface DisputeCase {
  id: string;
  jobId: string;
  country: string;
  customerId: string;
  customerName: string;
  providerId: string;
  providerName: string;
  reasonKey: string;
  status: DisputeCaseStatus;
  openedAt: Date;
  /** Who opened it: a stalled job's review is opened by staff, who may not decide it (OD-77). */
  openedById?: string;
  assignedToAdminId?: string;
  evidence: DisputeEvidenceRef[];
  /**
   * The job's part of the payment that is held (never "escrow", ADR-0002): the price less any
   * promo, without the customer's service charge. Input to the resolution quote.
   */
  heldAmount: Money;
  resolution?: DisputeResolutionRecord;
  /** What the opener wrote. */
  description?: string;
  /** When the dispute team owes an answer. */
  slaDueAt?: Date;
  /** Each side's evidence window; an officer's question reopens one side's. */
  customerEvidenceDueAt?: Date;
  providerEvidenceDueAt?: Date;
}

/** Who a dispute officer found at fault; it decides how much service charge goes back. */
export type DisputeFault = 'customer' | 'provider' | 'platform' | 'none';

/** One evidence item as an officer sees it (`dispute_evidence_list`): both sides and staff. */
export interface DisputeEvidenceItem {
  id: string;
  party: 'customer' | 'provider' | 'staff';
  /** photo | receipt | message_range | location_range | call_record | pin_log | note */
  kind: string;
  note?: string;
  createdAt: Date;
  /** A short-lived signed link for a file; undefined for notes and files the policy refused. */
  url?: string;
}

/** A photo the provider took on the job (`proofs`), signed for a short while. */
export interface DisputeProofPhoto {
  id: string;
  kind: string;
  capturedAt?: Date;
  url?: string;
}

/** A question an officer asked one side. */
export interface DisputeInfoRequestAdmin {
  id: string;
  party: 'customer' | 'provider';
  message: string;
  dueAt?: Date;
  createdAt: Date;
}

/** A staff-only note on the case: never shown to either side. */
export interface DisputeStaffNote {
  kind: string;
  note: string;
  authorId?: string;
  createdAt: Date;
}

/**
 * `dispute_case_facts`: what the platform itself recorded about the job, for the officer. The
 * shape grows with the backend, so the sections stay loosely typed and the screen renders the
 * keys it knows and skips the rest.
 */
export interface DisputeCaseFacts {
  sections: Record<string, Record<string, unknown> | unknown[]>;
  infoRequests: DisputeInfoRequestAdmin[];
  staffNotes: DisputeStaffNote[];
}

/** One side's record across their OTHER disputes (`dispute_party_history`). */
export interface DisputePartyRecord {
  jobsCompleted: number;
  disputesOpened: number;
  /** Disputes the other side opened against them. */
  disputesAgainst: number;
  /** Disputes staff opened on their jobs; undefined before the backend sends it. */
  disputesOpenedByStaff?: number;
  faultsFound: number;
  refundsTotal: Money;
  /** Resolution key → count. */
  outcomes: Record<string, number>;
}

export interface DisputePartyHistory {
  customer: DisputePartyRecord;
  provider: DisputePartyRecord;
}

/**
 * Server-computed resolution quote (`dispute_resolution_quote`): the admin picks an action (and
 * for partial refunds a percentage), the server returns exact amounts.
 *
 * The decision is in the job's terms and the customer's refund is not. The customer paid the
 * price (less any promo) plus a service charge, and a refund of part of the job's payment takes
 * the same share of the charge back with it (ADR-0040). So there are two refund figures, and
 * they must never be swapped:
 *  - `jobRefund` is the decision: what `resolve_dispute` takes as `p_refund_minor`, and what
 *    the provider is told.
 *  - `customerRefund` is what the customer is paid back: `jobRefund` plus
 *    `serviceChargeRefund`, as the server added them.
 */
export interface DisputeResolutionQuote {
  action: DisputeResolutionAction;
  /** The job's part of the payment that is held: the price less any promo, no service charge. */
  heldForJob: Money;
  /** The decision in the job's terms, passed to resolve_dispute. Not what the customer receives. */
  jobRefund: Money;
  /** The share of the customer's service charge that goes back with `jobRefund`. */
  serviceChargeRefund: Money;
  /** What the customer receives: `jobRefund` plus `serviceChargeRefund`. */
  customerRefund: Money;
  /** What the provider is owed on what is kept, after commission and any fee they bear. */
  releaseToProvider: Money;
  /** The platform's commission on what is kept, taken from the provider's side. */
  commission: Money;
  /** The customer's service charge the platform keeps. */
  serviceChargeKept: Money;
  /** The promo the platform funds on what is kept. */
  promoFunded: Money;
  /** A collection fee the provider bears under the legacy terms; zero when the platform bears fees. */
  providerGatewayFee: Money;
}

/** A decided dispute as the server recorded it. The split itself is in the ledger. */
export interface DisputeResolutionRecord {
  action: DisputeResolutionAction;
  /** The decision in the job's terms (`disputes.refund_minor`). Not what the customer received. */
  jobRefund: Money;
  /**
   * The refund the resolution created for the customer, service charge share included, and how
   * far it has got at the gateway. Absent when nothing was refunded.
   */
  customerRefund?: { amount: Money; status: 'pending' | 'succeeded' | 'failed' };
  /** Who was found at fault; undefined on decisions made before fault was recorded. */
  fault?: DisputeFault;
  /** The reason both sides read. */
  partyReason?: string;
  byAdminId: string;
  at: Date;
}

// ---------------------------------------------------------------------------
// Support tickets
// ---------------------------------------------------------------------------

export interface SupportTicketMessage {
  id: string;
  author: 'customer' | 'agent' | 'ai';
  body: string;
  at: Date;
}

export interface SupportTicketAdmin {
  id: string;
  userId: string;
  userName: string;
  country: string;
  subject: string;
  status: 'open' | 'assigned' | 'closed';
  priority: 'low' | 'normal' | 'high';
  assignedToAdminId?: string;
  createdAt: Date;
  messages: SupportTicketMessage[];
}

// ---------------------------------------------------------------------------
// SOS operations
// ---------------------------------------------------------------------------

/** `sos_status` one to one, except that `open` reads as active. */
export type SosStatus = 'active' | 'acknowledged' | 'dispatched' | 'resolved' | 'false_alarm';

/** A live feed's subscription: `live` once joined; `offline` after a refusal, a timeout or a drop. */
export type FeedState = 'live' | 'offline';

/** The server records no time or accuracy for the point, so neither is shown or guessed. */
export interface SosLocationPing {
  point: GeoPoint;
}

/** One entry of a country pack's `client.emergency_numbers`. */
export interface SosEmergencyNumber {
  /** The pack's label key, for example `emergencyGeneral`. */
  labelKey: string;
  number: string;
}

/**
 * An alert as the queue shows it. It never carries the raiser's phone number: staff fetch that
 * on demand with sos_contact_phone, which records each look.
 */
export interface SosAlertAdmin {
  id: string;
  jobId: string;
  country: string;
  /** Which side of the job raised it; absent when the alert names no job. */
  triggeredBy?: 'customer' | 'provider';
  userName: string;
  status: SosStatus;
  triggeredAt: Date;
  acknowledgedByAdminId?: string;
  acknowledgedAt?: Date;
  /** Set when nobody acknowledged it in time. */
  escalatedAt?: Date;
  resolvedAt?: Date;
  /** Every note staff added, oldest first, one after another. The raiser can read them. */
  resolutionNote?: string;
  /** The one point sent with the alert, if any. Nothing updates it afterwards. */
  location?: SosLocationPing;
}

// ---------------------------------------------------------------------------
// Risk & fraud
// ---------------------------------------------------------------------------

export type RiskCaseKind =
  | 'payment_fraud'
  | 'account_takeover'
  | 'collusion'
  | 'incentive_abuse'
  | 'identity_mismatch'
  // The backend's rule keys (supabase/migrations/*_risk.sql).
  | 'cancellation_abuse'
  | 'device_integrity_failed'
  | 'mock_location'
  | 'offer_velocity'
  | 'payment_chargeback'
  | 'payout_account_reuse'
  | 'request_velocity'
  | 'self_dealing_device'
  | 'referral_shared_device'
  | 'referral_velocity';

export interface RiskCase {
  id: string;
  kind: RiskCaseKind;
  country: string;
  subjectUserId: string;
  subjectName: string;
  signals: string[];
  status: 'open' | 'reviewed' | 'escalated';
  openedAt: Date;
  reviewedByAdminId?: string;
}

// ---------------------------------------------------------------------------
// Config (feature flags / country packs / commissions) with approval flow
// ---------------------------------------------------------------------------

export interface FeatureFlag {
  key: string;
  description: string;
  enabled: boolean;
  /** Countries where enabled (empty = global). */
  countries: string[];
}

export interface CountryPackConfig {
  country: string;
  currency: string;
  live: boolean;
  categories: string[];
  supportPhone: string;
}

export interface CommissionConfig {
  country: string;
  /** Basis points (1250 = 12.5%). */
  rateBps: number;
  effectiveFrom: Date;
}

export type ConfigChangeStatus = 'proposed' | 'approved' | 'rejected';

export interface ConfigChange {
  id: string;
  target:
    | 'feature_flag'
    | 'country_pack'
    | 'commission'
    | 'remote_config'
    | 'referral_campaign'
    | 'admin_user'
    | 'promo_code';
  targetKey: string;
  /** Human-readable summary of the proposed value(s). */
  summary: string;
  proposedValue: Record<string, unknown>;
  proposedByAdminId: string;
  proposedAt: Date;
  status: ConfigChangeStatus;
  decidedByAdminId?: string;
  decidedAt?: Date;
  /** Signatures the change needs besides the proposer's, and how many it has. */
  approvalsRequired?: number;
  approvalsGiven?: number;
}

// ---------------------------------------------------------------------------
// Analytics
// ---------------------------------------------------------------------------

export type AnalyticsMetric =
  | 'gmv'
  | 'jobs_completed'
  | 'dau'
  | 'dispute_rate'
  | 'offer_acceptance_rate';

export interface AnalyticsPoint {
  date: string; // ISO yyyy-mm-dd
  value: number;
}

export interface AnalyticsSeries {
  metric: AnalyticsMetric;
  country: string;
  currency: string;
  points: AnalyticsPoint[];
}

// ---------------------------------------------------------------------------
// Audit log
// ---------------------------------------------------------------------------

export interface AuditLogEntry {
  id: string;
  actorAdminId: string;
  actorName: string;
  action: string;
  target: string;
  reason?: string;
  at: Date;
}

// ---------------------------------------------------------------------------
// AI Admin Assistant (read-only)
// ---------------------------------------------------------------------------

export interface AiProposedAction {
  /** Deep-link target inside the console, e.g. '/disputes/disp-1'. */
  module: string;
  targetId?: string;
  label: string;
  rationale: string;
}

export interface AiAdminMessage {
  id: string;
  role: 'admin' | 'assistant';
  body: string;
  at: Date;
  /** Assistant-only: cards linking to modules. Never mutates anything. */
  proposedActions?: AiProposedAction[];
}

// ---------------------------------------------------------------------------
// Service catalogue and Ask Suskii usage (2026-11-03)
// ---------------------------------------------------------------------------

/** One service in `admin_service_catalogue()`, active or not, with what points at it. */
export interface CatalogueService {
  id: string;
  key: string;
  active: boolean;
  /** Language code -> name. English is always present. */
  displayNames: Record<string, string>;
  descriptions: Record<string, string>;
  iconKey: string;
  requiresVehicle: boolean;
  allowsCustom: boolean;
  sortOrder: number;
  requestCount: number;
  openRequestCount: number;
  providerCount: number;
  updatedAt: Date;
}

export interface ServiceInput {
  key: string;
  displayNames: Record<string, string>;
  descriptions: Record<string, string>;
  iconKey?: string;
  requiresVehicle?: boolean;
}

export interface AiUsageTotals {
  requests: number;
  completed: number;
  failed: number;
  released: number;
  tokensIn: number;
  tokensOut: number;
  tokensThought: number;
  /** Estimated, in millionths of a US dollar. */
  costMicros: number;
  users: number;
  avgCostPerUserMicros: number;
}

export interface AiUsageDay {
  day: string;
  requests: number;
  failed: number;
  tokensIn: number;
  tokensOut: number;
  costMicros: number;
  users: number;
}

export interface AiUsageModel {
  modelId: string;
  location: string | null;
  requests: number;
  tokensIn: number;
  tokensOut: number;
  costMicros: number;
}

export interface AiBudget {
  dailyMicros: number;
  monthlyMicros: number;
  spentTodayMicros: number;
  spentThisMonthMicros: number;
  dayExceeded: boolean;
  monthExceeded: boolean;
  dayResetsAt: Date;
  monthResetsAt: Date;
}

export interface AiUsageSummary {
  from: string;
  to: string;
  totals: AiUsageTotals;
  byDay: AiUsageDay[];
  byModel: AiUsageModel[];
  budget: AiBudget;
  /** The `concierge.text` switch, platform-wide. */
  enabled: boolean;
  /** Allowance per tier; `free` is everybody without an override. */
  tiers: Record<string, { daily: number; monthly: number }>;
  pricingVerifiedAt?: string;
}

export interface AiUserUsage {
  userId: string;
  displayName: string;
  countryCode: string;
  requests: number;
  failed: number;
  tokens: number;
  costMicros: number;
  usedToday: number;
  dailyLimit: number;
  usedThisMonth: number;
  monthlyLimit: number;
  credits: number;
  suspendedUntil?: Date;
  overrideExpiresAt?: Date;
}


// ---------------------------------------------------------------------------
// Onboarding (admin-onboard Edge Function, 20261210170100)
// ---------------------------------------------------------------------------

/** public.business_type; the ordered list for forms is BUSINESS_TYPES in src/lib/onboarding.ts. */
export type BusinessType =
  | 'limited_company'
  | 'public_company'
  | 'sole_proprietorship'
  | 'partnership'
  | 'ngo'
  | 'government'
  | 'other';
export type OnboardingAccountKind = 'individual' | 'business';
export type OnboardingPurpose = 'customer' | 'provider';

/** A country an admin may open accounts in: beta or live only. */
export interface OnboardingCountry {
  code: string;
  name: string;
  status: 'beta' | 'live';
}

/** The admin-onboard request body, already validated (see src/lib/onboarding.ts). */
export interface OnboardingPayload {
  account_kind: OnboardingAccountKind;
  purpose: OnboardingPurpose;
  country_code: string;
  full_name: string;
  email?: string;
  phone?: string;
  legal_name?: string;
  registration_number?: string;
  business_type?: BusinessType;
  tax_id?: string;
  industry?: string;
  address_line?: string;
  city?: string;
  state_region?: string;
  contact_email?: string;
  contact_phone?: string;
}

export interface OnboardingResult {
  userId: string;
  organizationId: string | null;
}

/** A row of admin_onboardings_list. */
export interface OnboardingRecord {
  id: string;
  userId: string;
  displayName: string;
  email?: string;
  /**
   * Masked as admin_onboardings_list returns it (OD-79): the calling code and the last four
   * digits, `+234••••••6543`. The whole number is for the SOS desk alone.
   */
  phone?: string;
  accountKind: OnboardingAccountKind;
  purpose: OnboardingPurpose;
  organizationId?: string;
  legalName?: string;
  country: string;
  onboardedByName: string;
  createdAt: Date;
}

/** admin_business_profile: what an officer reads before deciding a business. */
export interface BusinessProfile {
  organizationId: string;
  legalName: string;
  country: string;
  businessType?: BusinessType;
  registrationMasked?: string;
  taxIdMasked?: string;
  industry?: string;
  addressLine?: string;
  city?: string;
  stateRegion?: string;
  contactEmail?: string;
  contactPhone?: string;
  isCustomer: boolean;
  isProvider: boolean;
  verificationStatus: string;
  suspendedUntil?: Date;
  createdAt: Date;
  onboardedByAdmin: boolean;
  ownerName?: string;
  memberCount: number;
}
