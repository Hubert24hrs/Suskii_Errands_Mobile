// Maps Supabase transport/auth failures to AppError with the stable wire
// codes the UI localizes — raw exception text never reaches a screen.
// Mirrors packages/suskii_data/lib/src/supabase/supabase_error_mapping.dart.
//
// Backend functions raise `ERR_*` codes with `raise exception`, which
// PostgREST surfaces as the exception *message* (the Postgres code, e.g.
// P0001, is in `code`). The wire code is therefore recovered from the
// message text. `AppError.details` carries PostgREST's `details`, which some
// codes use for a machine-readable payload; on ERR_UNKNOWN it is the code the
// failure came with, such as the database's own (SQLSTATE), when it had one.

import { AppError, ErrorCodes, type ErrorCode } from '@/mocks/errors';

const WIRE_CODE = /ERR_[A-Z0-9_]+/;

interface SupabaseErrorLike {
  message?: unknown;
  code?: unknown;
  details?: unknown;
  /** Storage errors: the HTTP status, and the service's own status code. */
  __isStorageError?: unknown;
  status?: unknown;
  statusCode?: unknown;
}

/** A storage policy said no. Storage answers 400 or 403 for it, with
 * `statusCode` "403" in the body either way. */
function isStorageRefusal(e: SupabaseErrorLike): boolean {
  if (e.__isStorageError !== true) return false;
  return (
    e.statusCode === '403' ||
    e.status === 403 ||
    (typeof e.message === 'string' && /row-level security/i.test(e.message))
  );
}

/**
 * The request never got an answer. Each Supabase library reports that in its own shape, and only
 * the browser's own fetch throws the TypeError itself.
 */
function isLostConnection(error: unknown): boolean {
  if (error instanceof TypeError) return true;
  const e = (error ?? {}) as {
    name?: unknown;
    status?: unknown;
    message?: unknown;
    originalError?: unknown;
  };
  switch (e.name) {
    // auth-js uses this class for a 5xx answer too, with the status the server gave.
    case 'AuthRetryableFetchError':
      return e.status === 0;
    case 'FunctionsFetchError':
      return true;
    case 'StorageUnknownError':
      return e.originalError instanceof TypeError;
  }
  // postgrest-js returns a plain object whose message starts with the thrown error's name.
  return typeof e.message === 'string' && e.message.startsWith('TypeError: ');
}

/**
 * What a bucket policy's refusal maps to: ERR_PERMISSION_DENIED to a caller that only needs that.
 * Storage never says which rule refused, so a caller that knows the bucket's rules asks the server.
 */
export class StorageRefusedError extends AppError {
  constructor() {
    super(ErrorCodes.permissionDenied);
  }
}

export function mapSupabaseError(error: unknown): AppError {
  if (error instanceof AppError) return error;
  const e = (error ?? {}) as SupabaseErrorLike;
  const message = typeof e.message === 'string' ? e.message : '';
  const wire = message.match(WIRE_CODE)?.[0] as ErrorCode | undefined;
  if (wire) {
    return new AppError(wire, {
      details: typeof e.details === 'string' ? e.details : undefined,
    });
  }
  // Supabase Auth, for a new account, a password reset and a code alike, when the mail service refuses
  // an email: a plain 500 with no code of its own, which auth-js hands over as a failed fetch.
  if (/Error sending [a-z ]*email/.test(message)) return new AppError(ErrorCodes.emailNotSent);
  switch (typeof e.code === 'string' ? e.code : '') {
    // Insufficient privilege (RLS/grant denial) — no wire code was raised.
    case '42501':
      return new AppError(ErrorCodes.permissionDenied);
    // JWT expired/invalid.
    case 'PGRST301':
    case 'PGRST302':
    case 'PGRST303':
      return new AppError(ErrorCodes.unauthenticated);
    // Supabase Auth's codes, as contracts/v1/error-codes/auth-mapping.json has them.
    case 'otp_expired':
    case 'otp_disabled':
    case 'mfa_verification_failed':
      return new AppError(ErrorCodes.otpInvalid);
    case 'invalid_credentials':
      return new AppError(ErrorCodes.invalidCredentials);
    case 'email_not_confirmed':
      return new AppError(ErrorCodes.emailNotConfirmed);
    case 'insufficient_aal':
      return new AppError(ErrorCodes.secondFactorRequired);
    case 'weak_password':
      return new AppError(ErrorCodes.weakPassword);
    case 'same_password':
      return new AppError(ErrorCodes.samePassword);
    case 'over_sms_send_rate_limit':
    case 'over_email_send_rate_limit':
    case 'over_request_rate_limit':
    case 'request_timeout':
      return new AppError(ErrorCodes.otpRateLimited);
    case 'user_not_found':
    case 'session_not_found':
    case 'session_expired':
      return new AppError(ErrorCodes.unauthenticated);
    case 'user_banned':
    case 'mfa_verification_rejected':
      return new AppError(ErrorCodes.permissionDenied);
    case 'signup_disabled':
    case 'phone_provider_disabled':
      return new AppError(ErrorCodes.featureUnavailable);
    case 'hook_timeout':
    case 'hook_timeout_after_retry':
    case 'sms_send_failed':
      return new AppError(ErrorCodes.network);
    // Cloudflare Turnstile, when the project has captcha protection on.
    case 'captcha_failed':
      return new AppError(ErrorCodes.captchaFailed);
  }
  if (isStorageRefusal(e)) return new StorageRefusedError();
  if (isLostConnection(error)) return new AppError(ErrorCodes.network);
  return new AppError(ErrorCodes.unknown, { details: typeof e.code === 'string' ? e.code : undefined });
}
