// The account's own phone number (OD-79, owner 2026-12-21): how a number somebody typed becomes
// E.164, and the calling codes offered beside the field. Mirrors mobileNumberToE164 in
// packages/suskii_domain/lib/src/entities/contact_phone.dart rule for rule, so the app and the
// website accept the same numbers. Import-free at runtime, so `node --test` can load it.

const IGNORED_IN_NUMBER = /[\s.()-]/g;
const CALLING_CODE = /^[1-9][0-9]{0,3}$/;

/** What `private.normalise_phone` accepts, less the `+`. */
const E164_DIGITS = /^[1-9][0-9]{6,14}$/;

/** Digits after the calling code where the number has a fixed length. */
const NATIONAL_LENGTHS: Readonly<Record<string, number>> = { '234': 10, '250': 9 };

/** Calling codes of the countries with a country pack, as `countries.calling_code` stores them. */
export const CALLING_CODES: Readonly<Record<string, string>> = {
  NG: '234',
  KE: '254',
  GH: '233',
  ZA: '27',
  UG: '256',
  RW: '250',
  CI: '225',
};

/** The countries open today, whose calling codes the field always offers. */
export const CONTACT_PHONE_COUNTRIES: readonly string[] = ['NG', 'RW'];

export interface DialCode {
  countryCode: string;
  /** With its `+`, as the picker shows it: `+234`. */
  dialCode: string;
}

/**
 * The E.164 form (`+2348031234567`) of a mobile number as somebody typed it, or null when it is
 * not one. `dialCode` is the calling code chosen beside the field, with or without its `+`.
 *
 * Spaces, dots, dashes and brackets are ignored. A number that starts with `+` is already
 * international, and a leading `00` stands for `+`. Anything else is a national number: it loses
 * one trunk `0` and takes `dialCode`.
 *
 * After the calling code come exactly 10 digits for Nigeria (+234) and 9 for Rwanda (+250), and 6
 * to 12 for any other code chosen beside the field. A number typed with `+` or `00` is recognised
 * as Nigerian or Rwandan by its first digits; with any other code it is held to what the server
 * itself accepts, 7 to 15 digits in all, because where its calling code ends cannot be told
 * without a table of every country's. The server stays authoritative; this only spares a round
 * trip.
 */
export function mobileNumberToE164(input: string, dialCode: string): string | null {
  const typed = input.replace(IGNORED_IN_NUMBER, '');
  let digits: string;
  let code: string | undefined;
  if (typed.startsWith('+')) {
    digits = typed.slice(1);
  } else if (typed.startsWith('00')) {
    digits = typed.slice(2);
  } else {
    const chosen = dialCode.trim().replace('+', '');
    if (!CALLING_CODE.test(chosen)) return null;
    code = chosen;
    digits = chosen + (typed.startsWith('0') ? typed.slice(1) : typed);
  }
  if (!E164_DIGITS.test(digits)) return null;
  code ??= Object.keys(NATIONAL_LENGTHS).find((c) => digits.startsWith(c));
  if (code === undefined) return `+${digits}`;
  const national = digits.length - code.length;
  const fixed: number | undefined = NATIONAL_LENGTHS[code];
  const valid = fixed === undefined ? national >= 6 && national <= 12 : national === fixed;
  return valid ? `+${digits}` : null;
}

/**
 * The calling codes offered beside the field: the countries open today, and the account's own
 * country when it is another one with a pack. `selected` is the account's own, else the first.
 */
export function dialCodeOptions(accountCountry: string): { options: DialCode[]; selected: DialCode } {
  const country = accountCountry.trim().toUpperCase();
  const options: DialCode[] = [];
  for (const code of new Set([...CONTACT_PHONE_COUNTRIES, country])) {
    const dial = CALLING_CODES[code];
    if (dial !== undefined) options.push({ countryCode: code, dialCode: `+${dial}` });
  }
  return { options, selected: options.find((o) => o.countryCode === country) ?? options[0] };
}
