// The country somebody is in, for a visitor's pages and a new account. The browser names it
// (owner, 2026-10-24): the time zone, which the operating system sets from the network, or the
// language region. Where it names none, or one that is not open, the person is asked (owner,
// 2026-12-22, OD-90), and what they answer goes first in this tab. Mirrors
// apps/mobile/lib/app/device_country.dart. Import-free, so `node --test` can load it.

/** The countries with a country pack. Whether one is open is the server's answer. */
export const SERVED_COUNTRIES = ['NG', 'KE', 'GH', 'ZA', 'UG', 'RW', 'CI'] as const;

/** The launch country, used when nothing names a served one. */
export const FALLBACK_COUNTRY = 'NG';

/** Africa/Johannesburg is left out: a Windows computer reports it all over the south and the middle
 * of Africa, Rwanda included, so there only the language can name South Africa. */
const ZONE_COUNTRIES: Record<string, string> = {
  'Africa/Lagos': 'NG',
  'Africa/Nairobi': 'KE',
  'Africa/Accra': 'GH',
  'Africa/Kampala': 'UG',
  'Africa/Kigali': 'RW',
  'Africa/Abidjan': 'CI',
};

function served(code: string | null | undefined): string | null {
  const upper = code?.trim().toUpperCase();
  return upper && (SERVED_COUNTRIES as readonly string[]).includes(upper) ? upper : null;
}

/** Time zone first, then the first language tag whose region is served. */
export function countryFromSignals(timeZone: string | undefined, languages: readonly string[]): string | null {
  const byZone = served(timeZone ? ZONE_COUNTRIES[timeZone] : null);
  if (byZone) return byZone;
  for (const tag of languages) {
    const region = served(tag.split('-')[1]);
    if (region) return region;
  }
  return null;
}

const PICKED_KEY = 'suskii.country';

/** The country somebody said they use Suskii in. */
export function pickCountry(code: string): void {
  try {
    window.sessionStorage.setItem(PICKED_KEY, code);
  } catch {
    // Storage refused: they are asked again on the next page that needs it.
  }
}

/** The country somebody picked in this tab, else the one the browser names. */
export function visitorCountry(): string | null {
  if (typeof window === 'undefined') return null;
  try {
    const picked = window.sessionStorage.getItem(PICKED_KEY);
    if (picked) return picked;
  } catch {
    // Storage refused: nothing was picked.
  }
  return browserCountry();
}

/** The country the browser names, whatever somebody picked. */
export function browserCountry(): string | null {
  if (typeof window === 'undefined') return null;
  let timeZone: string | undefined;
  try {
    timeZone = Intl.DateTimeFormat().resolvedOptions().timeZone;
  } catch {
    timeZone = undefined;
  }
  return countryFromSignals(timeZone, navigator.languages ?? [navigator.language]);
}

/**
 * The country a new account starts in, or undefined when that is for the person to say: they are
 * somewhere Suskii is not open, or nothing says where they are and more than one country is open.
 */
export function signUpCountry(
  here: string | null,
  start: { openCountries: readonly string[]; closedCountry?: string; user?: { countryCode?: string } },
): string | undefined {
  if (here !== null && start.openCountries.includes(here)) return here;
  if (start.user?.countryCode) return start.user.countryCode;
  return start.closedCountry === undefined && start.openCountries.length === 1 ? start.openCountries[0] : undefined;
}

/**
 * The country whose calling code a new account's phone number starts on: the account's own, except
 * for somebody whose country is not open. Their account is in one that is, and their number is not.
 */
export function phoneCountry(
  account: string,
  here: string | null,
  openCountries: readonly string[] | undefined,
): string {
  return here === null || openCountries === undefined || openCountries.includes(here) ? account : here;
}

export function countryName(code: string, locale: string): string {
  return new Intl.DisplayNames([locale], { type: 'region' }).of(code) ?? code;
}
