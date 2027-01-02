// Stable error codes for the admin console mock layer — the core set from
// apps/web-customer (mirroring packages/suskii_core/lib/src/errors.dart)
// plus admin-session and approval-flow codes. The UI maps code →
// localization key, never raw text.

export const ErrorCodes = {
  network: 'ERR_NETWORK',
  unknown: 'ERR_UNKNOWN',
  internal: 'ERR_INTERNAL',
  unauthenticated: 'ERR_UNAUTHENTICATED',
  permissionDenied: 'ERR_PERMISSION_DENIED',
  idempotencyKeyReused: 'ERR_IDEMPOTENCY_KEY_REUSED',
  invalidState: 'ERR_INVALID_STATE',
  notFound: 'ERR_NOT_FOUND',
  featureUnavailable: 'ERR_FEATURE_UNAVAILABLE',
  invalidArgument: 'ERR_INVALID_ARGUMENT',

  // Admin session
  invalidCredentials: 'ERR_INVALID_CREDENTIALS',
  sessionExpired: 'ERR_SESSION_EXPIRED',
  reauthRequired: 'ERR_REAUTH_REQUIRED',
  mfaRequired: 'ERR_MFA_REQUIRED',
  mfaInvalid: 'ERR_MFA_INVALID',

  // Approval flows
  approvalRequired: 'ERR_APPROVAL_REQUIRED',
  alreadyReviewed: 'ERR_ALREADY_REVIEWED',
  /** Made here, not by the server: the officer's screen was older than the queue. */
  sentAgain: 'ERR_SENT_AGAIN',
  /** Made here: the approval somebody wanted to take back is not the one that stands any more. */
  decidedAgain: 'ERR_DECIDED_AGAIN',
  /** Made here out of a refusal that says `suspended`: while a provider is suspended, only a super
   * admin takes back the approval of their ID number. `details` is the Date it ends, where known. */
  numberKept: 'ERR_NUMBER_KEPT',
  /** Made here: the link was given, but the document behind it did not arrive. */
  fileNotOpened: 'ERR_FILE_NOT_OPENED',

  // Onboarding (admin-onboard)
  accountExists: 'ERR_ACCOUNT_EXISTS',
  countryNotSupported: 'ERR_COUNTRY_NOT_SUPPORTED',
  organizationAlreadyRegistered: 'ERR_ORGANIZATION_ALREADY_REGISTERED',
  alreadyInOrganization: 'ERR_ALREADY_IN_ORGANIZATION',
} as const;

/** A known code, or any backend wire code (contracts/v1/error-codes/codes.json). */
export type ErrorCode = (typeof ErrorCodes)[keyof typeof ErrorCodes] | `ERR_${string}`;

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
