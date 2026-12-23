// Stable error codes mirroring packages/suskii_core/lib/src/errors.dart,
// plus the marketplace/chat codes from the offer-negotiation and payment
// state machines (docs/plan/state-machines). The UI maps code →
// localization key, never raw text.

export const ErrorCodes = {
  network: 'ERR_NETWORK',
  unknown: 'ERR_UNKNOWN',
  internal: 'ERR_INTERNAL',
  forceUpdateRequired: 'ERR_FORCE_UPDATE_REQUIRED',
  countryDisabled: 'ERR_COUNTRY_DISABLED',
  countryNotSupported: 'ERR_COUNTRY_NOT_SUPPORTED',
  unauthenticated: 'ERR_UNAUTHENTICATED',
  permissionDenied: 'ERR_PERMISSION_DENIED',
  idempotencyKeyReused: 'ERR_IDEMPOTENCY_KEY_REUSED',

  // Mode / provider
  providerNotVerified: 'ERR_PROVIDER_NOT_VERIFIED',
  providerBusyAsCustomer: 'ERR_PROVIDER_BUSY_AS_CUSTOMER',
  kycExpired: 'ERR_KYC_EXPIRED',
  selfieCheckRequired: 'ERR_SELFIE_CHECK_REQUIRED',
  providerSuspended: 'ERR_PROVIDER_SUSPENDED',
  profileNotFound: 'ERR_PROFILE_NOT_FOUND',

  // Marketplace
  // A prohibited word (moderation), and somebody who blocked or was blocked.
  contentNotAllowed: 'ERR_CONTENT_NOT_ALLOWED',
  blocked: 'ERR_BLOCKED',
  categoryNotFound: 'ERR_CATEGORY_NOT_FOUND',
  offerNotFound: 'ERR_OFFER_NOT_FOUND',
  offerExpired: 'ERR_OFFER_EXPIRED',
  offerNotActive: 'ERR_OFFER_NOT_ACTIVE',
  offerNotYourTurn: 'ERR_OFFER_NOT_YOUR_TURN',
  pickActive: 'ERR_PICK_ACTIVE',
  requestOnHold: 'ERR_REQUEST_ON_HOLD',
  offerAlreadyPending: 'ERR_OFFER_ALREADY_PENDING',
  offerRoundsExhausted: 'ERR_OFFER_ROUNDS_EXHAUSTED',
  priceOutOfRange: 'ERR_PRICE_OUT_OF_RANGE',
  selfDealingBlocked: 'ERR_SELF_DEALING_BLOCKED',
  jobNotCancellable: 'ERR_JOB_NOT_CANCELLABLE',
  invalidState: 'ERR_INVALID_STATE',
  // Disputes (2026-12-19): the evidence window is per side, as is the cap.
  disputeNotFound: 'ERR_DISPUTE_NOT_FOUND',
  disputeAlreadyOpen: 'ERR_DISPUTE_ALREADY_OPEN',
  disputeWindowClosed: 'ERR_DISPUTE_WINDOW_CLOSED',
  evidenceWindowClosed: 'ERR_EVIDENCE_WINDOW_CLOSED',
  evidenceLimitReached: 'ERR_EVIDENCE_LIMIT_REACHED',
  evidenceNotUploaded: 'ERR_EVIDENCE_NOT_UPLOADED',
  callInProgress: 'ERR_CALL_IN_PROGRESS',
  chatClosed: 'ERR_CHAT_CLOSED',
  ratingWindowClosed: 'ERR_RATING_WINDOW_CLOSED',
  ticketClosed: 'ERR_TICKET_CLOSED',
  trustedContactLimit: 'ERR_TRUSTED_CONTACT_LIMIT',
  savedPlaceLimit: 'ERR_SAVED_PLACE_LIMIT',

  // Money
  paymentFailed: 'ERR_PAYMENT_FAILED',
  paymentTtlExpired: 'ERR_PAYMENT_TTL_EXPIRED',
  insufficientBalance: 'ERR_INSUFFICIENT_BALANCE',
  withdrawalBelowMinimum: 'ERR_WITHDRAWAL_BELOW_MINIMUM',
  payoutAccountNotFound: 'ERR_PAYOUT_ACCOUNT_NOT_FOUND',
  paymentNotFound: 'ERR_PAYMENT_NOT_FOUND',
  rateLimited: 'ERR_RATE_LIMITED',
  // Cloudflare Turnstile said no, or gave no token in time (sign-in forms).
  captchaFailed: 'ERR_CAPTCHA_FAILED',

  // Verification
  otpInvalid: 'ERR_OTP_INVALID',
  otpRateLimited: 'ERR_OTP_RATE_LIMITED',
  invalidCredentials: 'ERR_INVALID_CREDENTIALS',
  emailNotConfirmed: 'ERR_EMAIL_NOT_CONFIRMED',
  weakPassword: 'ERR_WEAK_PASSWORD',
  samePassword: 'ERR_SAME_PASSWORD',
  // The sign-in service could not hand an email to the mail service (the day's emails are used up).
  emailNotSent: 'ERR_EMAIL_NOT_SENT',
  // Supabase Auth's insufficient_aal: the account has an authenticator, and its code was not asked.
  secondFactorRequired: 'ERR_SECOND_FACTOR_REQUIRED',
  verificationFailed: 'ERR_VERIFICATION_FAILED',
  verificationRequired: 'ERR_VERIFICATION_REQUIRED',
  countryNotSet: 'ERR_COUNTRY_NOT_SET',
  countryAlreadySet: 'ERR_COUNTRY_ALREADY_SET',
  meetupNotFound: 'ERR_MEETUP_NOT_FOUND',
  meetupFull: 'ERR_MEETUP_FULL',
  meetupClosed: 'ERR_MEETUP_CLOSED',
  meetupLimitReached: 'ERR_MEETUP_LIMIT_REACHED',
  meetupTimeInvalid: 'ERR_MEETUP_TIME_INVALID',
  meetUnavailable: 'ERR_MEET_UNAVAILABLE',
  meetSuspended: 'ERR_MEET_SUSPENDED',
  meetEligibilityRequired: 'ERR_MEET_ELIGIBILITY_REQUIRED',
  meetGuidelinesOutdated: 'ERR_MEET_GUIDELINES_OUTDATED',
  meetAgeAlreadySet: 'ERR_MEET_AGE_ALREADY_SET',
  consentRequired: 'ERR_CONSENT_REQUIRED',
  verificationRejected: 'ERR_VERIFICATION_REJECTED',
  kycStepInvalid: 'ERR_KYC_STEP_INVALID',
  kycIncomplete: 'ERR_KYC_INCOMPLETE',

  // Provider mode: job execution, KYC, business console
  proofRequired: 'ERR_PROOF_REQUIRED',
  noItemFloat: 'ERR_NO_ITEM_FLOAT',
  // The item float receipt and its top-up (OD-04, money-flows 3d)
  floatTopUpExists: 'ERR_FLOAT_TOP_UP_EXISTS',
  floatTopUpTooLarge: 'ERR_FLOAT_TOP_UP_TOO_LARGE',
  floatTopUpNotFound: 'ERR_FLOAT_TOP_UP_NOT_FOUND',
  floatAmountInvalid: 'ERR_INVALID_AMOUNT',
  notAtPickup: 'ERR_NOT_AT_PICKUP',
  pinAttemptsExceeded: 'ERR_PIN_ATTEMPTS_EXCEEDED',
  illegalTransition: 'ERR_ILLEGAL_TRANSITION',
  invalidArgument: 'ERR_INVALID_ARGUMENT',
  requestNotFound: 'ERR_REQUEST_NOT_FOUND',
  jobNotFound: 'ERR_JOB_NOT_FOUND',
  uploadNotFound: 'ERR_UPLOAD_NOT_FOUND',
  cityNotFound: 'ERR_CITY_NOT_FOUND',
  identityAlreadyRegistered: 'ERR_IDENTITY_ALREADY_REGISTERED',
  organizationAlreadyRegistered: 'ERR_ORGANIZATION_ALREADY_REGISTERED',
  orgRoleRequired: 'ERR_ORG_ROLE_REQUIRED',
  // Business accounts (2026-12-10)
  organizationNotVerified: 'ERR_ORGANIZATION_NOT_VERIFIED',
  organizationNotFound: 'ERR_ORGANIZATION_NOT_FOUND',
  organizationSuspended: 'ERR_ORGANIZATION_SUSPENDED',
  alreadyInOrganization: 'ERR_ALREADY_IN_ORGANIZATION',
  workerNotEligible: 'ERR_WORKER_NOT_ELIGIBLE',
  locationUnavailable: 'ERR_LOCATION_UNAVAILABLE',
  // Features
  featureUnavailable: 'ERR_FEATURE_UNAVAILABLE',
  unsupportedLanguage: 'ERR_UNSUPPORTED_LANGUAGE',
  promoInvalid: 'ERR_PROMO_INVALID',
  // `claim_referral_code`: somebody has one referrer, for good, and only from before their first
  // errand or job.
  referralCodeNotFound: 'ERR_REFERRAL_CODE_NOT_FOUND',
  referralAlreadyAttributed: 'ERR_REFERRAL_ALREADY_ATTRIBUTED',
  referralSelf: 'ERR_REFERRAL_SELF',
  referralTooLate: 'ERR_REFERRAL_TOO_LATE',
} as const;

export type ErrorCode = (typeof ErrorCodes)[keyof typeof ErrorCodes];

/** Error type surfaced to the app. `messageKey` is a localization key. */
export class AppError extends Error {
  readonly code: ErrorCode;
  readonly messageKey?: string;
  readonly details?: unknown;

  constructor(code: ErrorCode, options?: { messageKey?: string; details?: unknown }) {
    super(code);
    this.name = 'AppError';
    this.code = code;
    this.messageKey = options?.messageKey;
    this.details = options?.details;
  }

  override toString(): string {
    return `AppError(${this.code})`;
  }
}

export function isAppError(error: unknown, code?: ErrorCode): error is AppError {
  return (
    error instanceof AppError && (code === undefined || error.code === code)
  );
}
