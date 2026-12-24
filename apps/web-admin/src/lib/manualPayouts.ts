// Paying providers by hand (ADR-0066): what the page works out for itself. Pure and import-free at
// runtime (type imports only), so `node --test` can load it. Whether a payout may be paid, and by
// whom, is the server's decision; this only says what the page offers.

import type { ManualPayout, PayoutRail } from '../mocks/types';

/** How long an account number stays on the screen after somebody asked for it. */
export const NUMBER_SHOWN_MS = 5 * 60_000;
export const NOTE_MIN = 3;
export const NOTE_MAX = 500;
/** The name a bank's app shows. */
export const NAME_SEEN_MIN = 2;
export const NAME_SEEN_MAX = 120;
const REFERENCE_MIN = 4;
const REFERENCE_MAX = 100;

/**
 * What the page offers for an open payout: held back by the server, free to take, taken by the
 * person looking at it, or taken by somebody else.
 */
export function payState(
  payout: Pick<ManualPayout, 'status' | 'blockedReason' | 'takenById'>,
  selfId: string,
): 'blocked' | 'free' | 'mine' | 'taken' {
  if (payout.status === 'submitted') return payout.takenById === selfId ? 'mine' : 'taken';
  return payout.blockedReason ? 'blocked' : 'free';
}

/** The bank's reference as the server keeps it: no outer spaces, single inner ones, upper case. */
export function cleanReference(text: string): string {
  return text.trim().replace(/\s+/g, ' ').toUpperCase();
}

export function referenceOk(text: string): boolean {
  const { length } = cleanReference(text);
  return length >= REFERENCE_MIN && length <= REFERENCE_MAX;
}

/**
 * Whether what was typed is words, not a reference. The first payout ever recorded had none of the
 * bank's number in it, because the money had not been sent (24 December 2026). Only a reason to
 * warn, like the account number below: every receipt we know has five digits or more, but a payment
 * that has been sent must always be recordable.
 */
export function looksLikeWords(text: string): boolean {
  return referenceOk(text) && (text.match(/\d/g) ?? []).length < 5;
}

/**
 * Whether the reference typed in is really the account number, still on the clipboard from the copy
 * button. Only a reason to warn: a reference can look like this by chance, and a payment that has
 * been sent must always be recordable.
 */
export function looksLikeAccountNumber(
  text: string,
  payout: Pick<ManualPayout, 'accountMasked' | 'rail'>,
): boolean {
  const digits = text.replace(/\s/g, '');
  const tail = payout.accountMasked.slice(-4);
  return (
    /^\d+$/.test(digits) &&
    /^\d{4}$/.test(tail) &&
    digits.endsWith(tail) &&
    (digits.length === payout.accountMasked.length ||
      (payout.rail === 'mobile_money' && digits.length === 10))
  );
}

/**
 * The bank's charge as typed, in minor units: "26.88" is 2688 naira kobo, "1,500" is 1500 Rwandan
 * francs. Empty is no charge. Null when it is not an amount in that currency; a comma counts only
 * between thousands, so "26,88" is asked for again and never read as 2,688.
 */
export function chargeMinor(text: string, exponent: number): number | null {
  const plain = text.replace(/\s/g, '');
  if (plain === '') return 0;
  const match = /^(\d{1,3}(?:,\d{3})+|\d{1,9})(?:\.(\d*))?$/.exec(plain);
  if (!match) return null;
  const whole = match[1]!.replaceAll(',', '');
  const fraction = match[2] ?? '';
  if (whole.length > 9 || fraction.length > exponent) return null;
  return Number(`${whole}${fraction.padEnd(exponent, '0')}`);
}

/**
 * The number as somebody types it at home. A Rwandan mobile money number is kept as Flutterwave
 * wants it (2507 and eight digits); the menus of MTN and Airtel there take 07 and the same eight.
 */
export function numberAtHome(rail: PayoutRail, country: string, number: string): string {
  return rail === 'mobile_money' && country === 'RW' && /^2507\d{8}$/.test(number)
    ? `0${number.slice(3)}`
    : number;
}

/** The amount to paste into a bank's app: digits only, decimals only when there are any. */
export function plainAmount(amountMinor: number, exponent: number): string {
  const digits = String(amountMinor).padStart(exponent + 1, '0');
  const whole = digits.slice(0, digits.length - exponent);
  const fraction = exponent === 0 ? '' : digits.slice(-exponent);
  return /[1-9]/.test(fraction) ? `${whole}.${fraction}` : whole;
}
