// The rules of the ID form as the server has them, for the mock. Mirrors
// packages/suskii_data/lib/src/mock/server_sim.dart.

import { cleanIdNumber } from '../lib/idTypes';
import type { CountryPack } from './types';

/** An ID number on file (`kyc.identity_documents`), which only the mock's server side reads. */
export interface MockIdentityDocument {
  idType: string;
  number: string;
  issuingCountry: string;
  /** Whether the person named the country. */
  issuingCountryGiven: boolean;
  /** The one the account was in when it was sent. */
  accountCountry: string;
  /** The name and the birth date as printed on the ID, all three or none. */
  details?: { firstName: string; lastName: string; dateOfBirth: string };
}

/** The pack's own word for a kind of ID, or undefined for one the country does not take
 * (`private.canonical_id_type`). Only the letters count. */
export function simulateIdType(pack: CountryPack | undefined, typed: string): string | undefined {
  const lettersOf = (kind: string) => kind.toLowerCase().replace(/[^a-z]/g, '');
  const aliases: Record<string, string | undefined> = {
    driverslicense: 'driverslicence',
    intlpassport: 'passport',
    internationalpassport: 'passport',
  };
  const asked = aliases[lettersOf(typed)] ?? lettersOf(typed);
  const wanted = [asked, ...(asked === 'nin' ? ['nationalid'] : asked === 'nationalid' ? ['nin'] : [])];
  return wanted
    .map((name) => pack?.acceptedIdTypes?.find((kind) => lettersOf(kind) === name))
    .find((kind) => kind !== undefined);
}

/** The number as `private.check_id_number` keeps it, or undefined where it refuses it: the letters A to
 * Z and digits, four to forty of them, eleven digits for a NIN or a BVN from Nigeria, and any length up
 * to 200 for a number from Rwanda. `country` is the one that issued it. */
export function simulateIdNumber(country: string, idType: string, typed: string): string | undefined {
  const number = cleanIdNumber(typed).toUpperCase();
  const fits =
    country === 'RW'
      ? number.length <= 200
      : country === 'NG' && (idType === 'nin' || idType === 'bvn')
        ? /^[0-9]{11}$/.test(number)
        : number.length >= 4 && number.length <= 40;
  return fits && /^[A-Z0-9]+$/.test(number) ? number : undefined;
}

/** The register a number is from (`private.id_register`): Rwanda numbers the cards of its citizens, of
 * foreign residents and of refugees in one. */
export function simulateIdRegister(country: string, idType: string): string {
  return country === 'RW' && (idType === 'resident_id' || idType === 'refugee_id') ? 'national_id' : idType;
}

/** A name as `private.legal_name` keeps it, or undefined when it is none: one to eighty letters of any
 * language, with spaces, hyphens and apostrophes. */
export function simulateLegalName(typed: string | undefined): string | undefined {
  const name = (typed ?? '')
    .replace(/[\u00AD\u200B-\u200F\u2060-\u206F\uFEFF]/g, '')
    .replace(/[\u2018\u2019\u02BC\uFF07]/g, "'")
    .replace(/[\u2010\u2011]/g, '-')
    .trim()
    .replace(/\s+/g, ' ');
  // Made here and not written out: a browser that does not know these signs could not read the file.
  const letter = new RegExp('\\p{L}', 'u');
  const allowed = new RegExp("^[\\p{L}\\p{M} '-]{1,80}$", 'u');
  return letter.test(name) && allowed.test(name) ? name : undefined;
}

/** Whether somebody born on `birth` may be a provider on the day `today`, both `YYYY-MM-DD`: 18 to 100
 * years old (`private.check_id_details`). */
export function simulateIsProviderAge(birth: string, today: string): boolean {
  const hadBirthday = today.slice(5) >= birth.slice(5);
  const age = Number(today.slice(0, 4)) - Number(birth.slice(0, 4)) - (hadBirthday ? 0 : 1);
  return age >= 18 && age <= 100;
}
