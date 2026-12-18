// Two limits on a staff session in this browser, both enforced by (console)/SessionGuard.tsx.
// Pure apart from the Storage passed in, so `node --test` can load it.
//
//  - Idle: 30 minutes without a pointer or a key and the console signs out here. The last activity
//    is kept in localStorage, so a tab in use keeps the console's other tabs signed in too.
//  - Second factor: the backend answers a staff call only while the session's newest authenticator
//    code (the `totp` entry of the token's `amr`) is under 12 hours old. The console asks for a new
//    code five minutes before that, so a request in flight does not meet the server's limit first,
//    and signs out at 12 hours if none was given: an unanswered prompt does not keep it open.
//    The `amr` timestamp is the server's clock and `Date.now()` is the browser's: the five minutes
//    also absorb ordinary clock drift.

export const IDLE_LIMIT_MS = 30 * 60 * 1000;
export const SECOND_FACTOR_MAX_AGE_MS = 12 * 60 * 60 * 1000;
export const SECOND_FACTOR_ASK_AT_MS = SECOND_FACTOR_MAX_AGE_MS - 5 * 60 * 1000;
/** How often the guard looks at both limits; focus and a tab coming back look at once. */
export const CHECK_INTERVAL_MS = 30 * 1000;
/** Activity is written at most this often: pointer moves arrive many times a second. */
export const ACTIVITY_WRITE_INTERVAL_MS = 15 * 1000;

export const LAST_ACTIVITY_KEY = 'suskii.admin.lastActivity';
export const SIGN_OUT_REASON_KEY = 'suskii.admin.signOutReason';

export type SignOutReason = 'idle' | 'secondFactor';

type Reader = Pick<Storage, 'getItem'>;
type Writer = Pick<Storage, 'setItem' | 'removeItem'>;

export function isIdle(lastActivityMs: number, nowMs: number): boolean {
  return nowMs - lastActivityMs >= IDLE_LIMIT_MS;
}

/** True when the console should ask for a new code. A session with no code at all is stale. */
export function secondFactorStale(lastTotpMs: number, nowMs: number): boolean {
  return lastTotpMs <= 0 || nowMs - lastTotpMs >= SECOND_FACTOR_ASK_AT_MS;
}

/**
 * True once the newest code is 12 hours old: the console signs out instead of asking. A session
 * with no code on record is asked for one (secondFactorStale), not signed out here.
 */
export function secondFactorExpired(lastTotpMs: number, nowMs: number): boolean {
  return lastTotpMs > 0 && nowMs - lastTotpMs >= SECOND_FACTOR_MAX_AGE_MS;
}

/** The last recorded activity, or null when none is recorded or storage is unavailable. */
export function readLastActivity(storage: Reader): number | null {
  try {
    const value = Number(storage.getItem(LAST_ACTIVITY_KEY));
    return Number.isFinite(value) && value > 0 ? value : null;
  } catch {
    return null;
  }
}

export function markActivity(storage: Writer, nowMs: number): void {
  try {
    storage.setItem(LAST_ACTIVITY_KEY, String(nowMs));
  } catch {
    // Storage full or blocked: the idle check then falls back to this tab's own clock.
  }
}

export function clearActivity(storage: Writer): void {
  try {
    storage.removeItem(LAST_ACTIVITY_KEY);
  } catch {
    // Nothing to clear.
  }
}

/** Remembers why the console signed out, for the sign-in page to say (sessionStorage). */
export function setSignOutReason(storage: Writer, reason: SignOutReason): void {
  try {
    storage.setItem(SIGN_OUT_REASON_KEY, reason);
  } catch {
    // The sign-in page then shows no notice.
  }
}

/** Reads the reason once and forgets it, so a reload of the sign-in page does not repeat it. */
export function takeSignOutReason(storage: Reader & Writer): SignOutReason | null {
  try {
    const reason = storage.getItem(SIGN_OUT_REASON_KEY);
    storage.removeItem(SIGN_OUT_REASON_KEY);
    return reason === 'idle' || reason === 'secondFactor' ? reason : null;
  } catch {
    return null;
  }
}
