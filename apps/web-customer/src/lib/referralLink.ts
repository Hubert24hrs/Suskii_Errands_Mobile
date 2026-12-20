// The invitation link a person shares: the public website's referrals page, with their code in
// the query. It has to be the link the mobile app builds (`referralShareLink` in
// packages/suskii_core/lib/src/config.dart), so the same code gives the same link wherever it
// is copied from.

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
