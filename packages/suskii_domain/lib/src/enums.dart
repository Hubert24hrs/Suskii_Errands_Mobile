/// Status and type enums shared across every Suskii surface.
/// Names mirror the master spec; JSON wire format is lower snake_case via
/// `@JsonValue` — the same values Postgres and the Supabase-generated types
/// use (contracts v1, review item N.6).
library;

import 'package:json_annotation/json_annotation.dart';

enum UserMode {
  @JsonValue('customer')
  customer,
  @JsonValue('provider')
  provider,
}

enum CountryStatus {
  @JsonValue('disabled')
  disabled,
  @JsonValue('beta')
  beta,
  @JsonValue('live')
  live,
}

enum Urgency {
  @JsonValue('flexible')
  flexible,
  @JsonValue('standard')
  standard,
  @JsonValue('urgent')
  urgent,
  @JsonValue('emergency')
  emergency,
}

/// The provider side of an account as the app shows it, from
/// `get_bootstrap().user.provider_status` (20261103120000). Derived on the
/// server from the verification standing and any suspension, never stored.
enum ProviderStatus {
  @JsonValue('not_registered')
  notRegistered,
  @JsonValue('pending_verification')
  pendingVerification,
  @JsonValue('pending_approval')
  pendingApproval,
  @JsonValue('approved')
  approved,
  @JsonValue('rejected')
  rejected,
  @JsonValue('suspended')
  suspended,
}

enum TrustLevel {
  @JsonValue('new')
  new_,
  @JsonValue('verified')
  verified,
  @JsonValue('trusted')
  trusted,
  @JsonValue('elite')
  elite,
}

enum VehicleType {
  @JsonValue('walking')
  walking,
  @JsonValue('bicycle')
  bicycle,
  @JsonValue('motorcycle')
  motorcycle,
  @JsonValue('tricycle')
  tricycle,
  @JsonValue('car')
  car,
  @JsonValue('van')
  van,
  @JsonValue('truck')
  truck,
}

enum VerificationStatus {
  @JsonValue('unverified')
  unverified,
  @JsonValue('pending')
  pending,
  @JsonValue('in_review')
  inReview,
  @JsonValue('verified')
  verified,
  @JsonValue('rejected')
  rejected,
  @JsonValue('suspended')
  suspended,
  @JsonValue('expired')
  expired,
}

/// The 20 job lifecycle states from the master spec, in canonical order.
enum JobStatus {
  @JsonValue('draft')
  draft,
  @JsonValue('published')
  published,
  @JsonValue('offers_received')
  offersReceived,
  @JsonValue('negotiating')
  negotiating,
  @JsonValue('agreed')
  agreed,
  @JsonValue('payment_pending')
  paymentPending,
  @JsonValue('paid_held')
  paidHeld,
  @JsonValue('assigned')
  assigned,
  @JsonValue('en_route')
  enRoute,
  @JsonValue('arrived')
  arrived,
  @JsonValue('in_progress')
  inProgress,
  @JsonValue('completed_by_provider')
  completedByProvider,
  @JsonValue('confirmed')
  confirmed,
  @JsonValue('settlement_pending')
  settlementPending,
  @JsonValue('settled')
  settled,
  @JsonValue('closed')
  closed,
  @JsonValue('cancelled')
  cancelled,
  @JsonValue('expired')
  expired,
  @JsonValue('disputed')
  disputed,
  @JsonValue('refunded')
  refunded;

  bool get isTerminal =>
      this == JobStatus.closed ||
      this == JobStatus.cancelled ||
      this == JobStatus.expired ||
      this == JobStatus.refunded;

  /// An offer is accepted and the customer has not paid. Until they have,
  /// the request is closed to its provider.
  bool get awaitsPayment =>
      this == JobStatus.agreed || this == JobStatus.paymentPending;

  /// The customer has confirmed the work (or it was confirmed for them).
  /// What follows is settlement between Suskii and the provider.
  bool get isFinished =>
      this == JobStatus.confirmed ||
      this == JobStatus.settlementPending ||
      this == JobStatus.settled ||
      this == JobStatus.closed;

  /// States where the job banner must stay visible across both app modes.
  bool get needsAttention =>
      this == JobStatus.agreed ||
      this == JobStatus.paymentPending ||
      this == JobStatus.paidHeld ||
      this == JobStatus.assigned ||
      this == JobStatus.enRoute ||
      this == JobStatus.arrived ||
      this == JobStatus.inProgress ||
      this == JobStatus.completedByProvider ||
      this == JobStatus.disputed;
}

enum OfferStatus {
  @JsonValue('pending')
  pending,
  @JsonValue('countered')
  countered,
  @JsonValue('accepted')
  accepted,
  @JsonValue('declined')
  declined,
  @JsonValue('expired')
  expired,
  @JsonValue('withdrawn')
  withdrawn,
}

/// Proof-of-execution attachment kinds (spec: job_lifecycle.proof). The
/// backend's `service_categories.proof_requirements` counts required proofs
/// per kind; the wire values below are the keys of that map.
enum ProofKind {
  @JsonValue('photo')
  photo,
  @JsonValue('receipt')
  receipt,
  @JsonValue('signature')
  signature,
}

/// Which handover PIN is being verified (the backend's `verify_pin`
/// `p_kind`). The pickup PIN starts the work (arrived → in_progress); the
/// delivery PIN clears completion on jobs with a destination.
enum HandoverPinKind {
  @JsonValue('pickup')
  pickup,
  @JsonValue('delivery')
  delivery,
}

enum PaymentStatus {
  @JsonValue('unpaid')
  unpaid,
  @JsonValue('pending')
  pending,
  @JsonValue('held')
  held,
  @JsonValue('failed')
  failed,
  @JsonValue('refunded')
  refunded,
  @JsonValue('partially_refunded')
  partiallyRefunded,
}

/// What a payment is for (`payments.kind`): the job itself, a tip after
/// it, or a goods-money top-up the customer approved.
enum PaymentKind {
  @JsonValue('job')
  job,
  @JsonValue('tip')
  tip,
  @JsonValue('float_top_up')
  floatTopUp,
}

/// Where a goods-money top-up stands (`float_top_ups.status`).
enum FloatTopUpStatus {
  @JsonValue('requested')
  requested,
  @JsonValue('approved')
  approved,
  @JsonValue('paid')
  paid,
  @JsonValue('declined')
  declined,
  @JsonValue('expired')
  expired,
  @JsonValue('cancelled')
  cancelled,
  @JsonValue('refunded')
  refunded,
}

/// Customer-facing payment rails; per-country availability comes from the
/// country pack (Flutterwave primary in wave-1 markets).
enum PaymentMethod {
  @JsonValue('card')
  card,
  @JsonValue('bank_transfer')
  bankTransfer,
  @JsonValue('mobile_money')
  mobileMoney,
  @JsonValue('ussd')
  ussd,
}

/// Lifecycle of a masked in-app call (LiveKit behind a vendor-neutral
/// adapter). Calls exist only between the two participants of a job.
enum CallState {
  @JsonValue('connecting')
  connecting,
  @JsonValue('ringing')
  ringing,
  @JsonValue('active')
  active,
  @JsonValue('ended')
  ended,
  @JsonValue('failed')
  failed,
}

enum SosStatus {
  @JsonValue('active')
  active,
  @JsonValue('resolved')
  resolved,
}

/// Dispute-center lifecycle (M5). Payouts are frozen while a dispute is open
/// or in review.
enum DisputeStatus {
  @JsonValue('open')
  open,
  @JsonValue('in_review')
  inReview,
  @JsonValue('resolved')
  resolved,
  @JsonValue('rejected')
  rejected,

  /// The opener pulled the dispute themselves (wire: `withdrawn`).
  @JsonValue('withdrawn')
  withdrawn,
}

/// Which side of a disputed job the signed-in person is on (wire: `my_role`).
/// A worker sent by a business counts as the provider.
enum DisputeRole {
  @JsonValue('customer')
  customer,
  @JsonValue('provider')
  provider,
}

/// Who the dispute officer found at fault (wire: `fault`). It decides
/// whether the customer's service charge goes back with a refund.
enum DisputeFault {
  @JsonValue('customer')
  customer,
  @JsonValue('provider')
  provider,
  @JsonValue('platform')
  platform,
  @JsonValue('none')
  none,
}

/// Help-center ticket lifecycle (M5). `awaitingUser` is set when support (or
/// the AI triage) has replied and the ball is with the user.
enum SupportTicketStatus {
  @JsonValue('open')
  open,
  @JsonValue('awaiting_user')
  awaitingUser,
  @JsonValue('awaiting_support')
  awaitingSupport,
  @JsonValue('resolved')
  resolved,
  @JsonValue('closed')
  closed,
}

enum ReferralCommissionStatus {
  @JsonValue('pending')
  pending,
  @JsonValue('earned')
  earned,
  @JsonValue('holding')
  holding,
  @JsonValue('available')
  available,
  @JsonValue('reversed')
  reversed,
}

/// Earnings-goal period (M6 provider tools).
enum GoalPeriod {
  @JsonValue('weekly')
  weekly,
  @JsonValue('monthly')
  monthly,
}

enum ChatMessageType {
  @JsonValue('text')
  text,
  @JsonValue('image')
  image,
  @JsonValue('voice_note')
  voiceNote,
  @JsonValue('location')
  location,
  @JsonValue('offer_card')
  offerCard,
  @JsonValue('system')
  system,
}

enum WalletTransactionKind {
  @JsonValue('credit')
  credit,
  @JsonValue('debit')
  debit,
  @JsonValue('hold')
  hold,
  @JsonValue('release')
  release,
  @JsonValue('refund')
  refund,
  @JsonValue('payout')
  payout,
  @JsonValue('referral')
  referral,
  @JsonValue('tip')
  tip,
  @JsonValue('item_float')
  itemFloat,
}

enum WalletTransactionStatus {
  @JsonValue('pending')
  pending,
  @JsonValue('completed')
  completed,
  @JsonValue('failed')
  failed,
  @JsonValue('reversed')
  reversed,
}

enum ProviderKind {
  @JsonValue('individual')
  individual,
  @JsonValue('business')
  business,
}

/// `public.business_type`: the legal form of a registered business.
enum BusinessType {
  @JsonValue('limited_company')
  limitedCompany,
  @JsonValue('public_company')
  publicCompany,
  @JsonValue('sole_proprietorship')
  soleProprietorship,
  @JsonValue('partnership')
  partnership,
  @JsonValue('ngo')
  ngo,
  @JsonValue('government')
  government,
  @JsonValue('other')
  other,
}

/// Why a business is registered: to order errands, or to run them. One
/// business can be both; registering it again adds the other purpose.
enum BusinessPurpose {
  @JsonValue('customer')
  customer,
  @JsonValue('provider')
  provider,
}

enum BusinessRole {
  @JsonValue('owner')
  owner,
  @JsonValue('dispatcher')
  dispatcher,
  @JsonValue('worker')
  worker,
}

/// Individual KYC/verification steps from the master spec. `customerFacial`
/// is the customer flow; the rest belong to provider onboarding.
enum KycStepKind {
  @JsonValue('customer_facial')
  customerFacial,
  @JsonValue('government_id')
  governmentId,
  @JsonValue('provider_facial')
  providerFacial,
  @JsonValue('id_document_capture')
  idDocumentCapture,
  @JsonValue('police_clearance')
  policeClearance,
  @JsonValue('address')
  address,
  @JsonValue('guarantor')
  guarantor,
  @JsonValue('payout_account')
  payoutAccount,
  @JsonValue('vehicle_documents')
  vehicleDocuments,
  @JsonValue('credentials')
  credentials,
}

enum KycStepStatus {
  @JsonValue('not_started')
  notStarted,
  @JsonValue('consent_pending')
  consentPending,
  @JsonValue('in_progress')
  inProgress,
  @JsonValue('in_review')
  inReview,
  @JsonValue('verified')
  verified,
  @JsonValue('rejected')
  rejected,
  @JsonValue('expired')
  expired,
}

/// Server-style outcome of an identity-verification vendor call
/// (liveness capture). `retry` means the user may try again; `failed`
/// carries a localizable reason key.
enum IdentityCheckOutcome {
  @JsonValue('success')
  success,
  @JsonValue('retry')
  retry,
  @JsonValue('failed')
  failed,
}

/// Confidence of a server-computed [PriceBand] — depends on sample size.
enum PriceBandConfidence {
  @JsonValue('low')
  low,
  @JsonValue('medium')
  medium,
  @JsonValue('high')
  high,
}

/// What a [PriceBand] is derived from (ai-design §9): a `rules` band is a
/// rough guide until enough completed jobs exist for a `history` band.
enum PriceBandBasis {
  @JsonValue('rules')
  rules,
  @JsonValue('history')
  history,
}

enum ConciergeRole {
  @JsonValue('user')
  user,
  @JsonValue('assistant')
  assistant,
  @JsonValue('system')
  system,
}

/// What the concierge assistant proposes the UI do next, carried on assistant
/// messages: the publish card (the customer's tap creates and publishes the
/// request), the offers board, the SOS card, a handoff to the prefilled
/// request form, or a card that opens a page (20261202140000). Every one is a
/// card the customer taps; none acts on its own.
enum ConciergeProposedAction {
  @JsonValue('none')
  none,
  @JsonValue('show_publish_card')
  showPublishCard,
  @JsonValue('show_offer_comparison')
  showOfferComparison,
  @JsonValue('show_sos_card')
  showSosCard,
  @JsonValue('handoff_to_form')
  handoffToForm,
  @JsonValue('open_requests')
  openRequests,

  /// One of the customer's requests: [ConciergeMessage.actionTarget].
  @JsonValue('open_request')
  openRequest,
  @JsonValue('open_support')
  openSupport,
  @JsonValue('open_settings')
  openSettings,

  /// A page from a fixed list (concierge v3, 20261208120800): the page's key
  /// is in [ConciergeMessage.actionTarget]. On the wire it is
  /// `open_page:<key>`.
  @JsonValue('open_page')
  openPage,
}

enum VoiceEventKind {
  @JsonValue('session_state')
  sessionState,
  @JsonValue('transcript')
  transcript,
  @JsonValue('assistant_audio')
  assistantAudio,
}

enum VoiceSessionState {
  @JsonValue('connecting')
  connecting,
  @JsonValue('listening')
  listening,
  @JsonValue('thinking')
  thinking,
  @JsonValue('speaking')
  speaking,
  @JsonValue('ended')
  ended,
}
