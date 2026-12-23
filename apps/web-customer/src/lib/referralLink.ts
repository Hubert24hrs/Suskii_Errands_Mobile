// The invitation link a person shares: the public website's referrals page, with their code in
// the query. It has to be the link the mobile app builds (`referralShareLink` in
// packages/suskii_core/lib/src/config.dart), so the same code gives the same link wherever it
// is copied from. And the way back: the code of whoever invited this person, out of what they
// typed or the link they came through. Import-free, so `node --test` can load it.

/** The public website (ADR-0023). The same default as the app's `defaultPublicSiteOrigin`. */
export const PUBLIC_SITE_ORIGIN = 'https://suskiierrand.com';

/**
 * Encodes one query value the way Dart's `Uri.encodeQueryComponent` does, which is what the
 * app's link uses: letters, digits and `-._~` stay, a space becomes `+`, and everything else is
 * percent-encoded. `encodeURIComponent` alone leaves `!'()*` as they are and writes a space as
 * `%20`.
 */
function encodeQueryComponent(value: string): string {
  return encodeURIComponent(value)
    .replace(/[!'()*]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`)
    .replace(/%20/g, '+');
}

export function referralShareLink(code: string): string {
  return `${PUBLIC_SITE_ORIGIN}/en/referrals?code=${encodeQueryComponent(code)}`;
}

const CODE_IN_LINK = /[?&]code=([a-z0-9]+)/i;
const REFERRAL_CODE = /^[A-HJ-NP-Z2-9]{8}$/;

/**
 * The referral code in what somebody typed or pasted, as the server keeps it: capitals, no
 * spaces, taken out of a whole invitation link or message. Null when it holds none. Codes never
 * have an I, O, 0 or 1, which are easily taken for each other. The same rule as the app's
 * `referralCodeFrom`.
 */
export function referralCodeFrom(typed: string): string | null {
  const text = CODE_IN_LINK.exec(typed)?.[1] ?? typed;
  const code = text.replace(/\s/g, '').toUpperCase();
  return REFERRAL_CODE.test(code) ? code : null;
}

/**
 * The referral code in this page's own address (`?code=`). Google sends somebody back with a
 * `code` too: that one is a long id with dashes, and is not taken for a referral.
 */
export function referralCodeInQuery(search: string): string | null {
  return referralCodeFrom(new URLSearchParams(search).get('code') ?? '');
}

/** Kept while somebody signs up, which takes several pages and can go by way of Google. */
const KEY = 'suskii.referralCode';

/** Keeps the code of the link this page was opened with, if it has one. */
export function keepReferralCode(search: string): void {
  const code = referralCodeInQuery(search);
  if (code === null) return;
  try {
    globalThis.sessionStorage?.setItem(KEY, code);
  } catch {
    // Storage refused: they can still type it.
  }
}

/** The code somebody came with, until it is added or left out. */
export function keptReferralCode(): string {
  try {
    return referralCodeFrom(globalThis.sessionStorage?.getItem(KEY) ?? '') ?? '';
  } catch {
    return '';
  }
}

export function forgetReferralCode(): void {
  try {
    globalThis.sessionStorage?.removeItem(KEY);
  } catch {
    // Nothing was kept either.
  }
}
