// Payout account rules shared by the screens, the mock layer and the
// Supabase mappers. Mirrors packages/suskii_domain/lib/src/entities/
// payout_account.dart: the server stays authoritative, these only spare a
// round trip and derive what a screen shows.

import type {
  PayoutAccount,
  PayoutAccountStatus,
  PayoutRail,
} from '@/mocks/types';

export function payoutAccountStatus(account: PayoutAccount): PayoutAccountStatus {
  if (account.verifiedAt === undefined) {
    return account.nameCheck === undefined ? 'checking' : 'failed';
  }
  return account.nameCheck === 'not_available' ? 'verified_name_unchecked' : 'verified';
}

/** A payout can be sent to it (the server makes the same check). */
export function isUsablePayoutAccount(account: PayoutAccount): boolean {
  return account.verifiedAt !== undefined && account.archivedAt === undefined;
}

/** Default first, then newest: the order the screen lists them in. */
export function comparePayoutAccounts(a: PayoutAccount, b: PayoutAccount): number {
  if (a.isDefault !== b.isDefault) return a.isDefault ? -1 : 1;
  return b.createdAt.getTime() - a.createdAt.getTime();
}

/** The live (not archived) accounts, default first, then newest. */
export function liveFirstPayoutAccounts(all: readonly PayoutAccount[]): PayoutAccount[] {
  return all.filter((a) => a.archivedAt === undefined).sort(comparePayoutAccounts);
}

/**
 * The account number in the form the server stores, or null when the server
 * would refuse it. Mirrors `add_payout_account`: spaces, `+` and `-` are
 * dropped; a Nigerian bank account is a ten digit NUBAN; a Rwandan mobile
 * money number is `2507xxxxxxxx`, and its local form `07xxxxxxxx` is accepted;
 * a Kenyan M-Pesa number is `2547…` or `2541…`, and `07…` and `01…` are accepted.
 */
export function canonicalPayoutAccountNumber(options: {
  countryCode: string;
  rail: PayoutRail;
  input: string;
}): string | null {
  let number = options.input.replace(/[\s+-]/g, '');
  const country = options.countryCode.toUpperCase();
  const mobile = options.rail === 'mobile_money';
  if (mobile && country === 'RW' && /^0?7\d{8}$/.test(number)) {
    number = `250${number.slice(number.length - 9)}`;
  }
  if (mobile && country === 'KE' && /^0?[17]\d{8}$/.test(number)) {
    number = `254${number.slice(number.length - 9)}`;
  }
  if (!/^\d{6,20}$/.test(number)) return null;
  if (!mobile && country === 'NG' && !/^\d{10}$/.test(number)) return null;
  if (mobile && country === 'RW' && !/^2507\d{8}$/.test(number)) return null;
  if (mobile && country === 'KE' && !/^254[17]\d{8}$/.test(number)) return null;
  if (mobile && !/^[1-9]\d{8,14}$/.test(number)) return null;
  return number;
}

/** The holder name the server accepts: 2 to 120 characters once trimmed. */
export function isValidPayoutHolderName(input: string): boolean {
  const length = input.trim().length;
  return length >= 2 && length <= 120;
}

/** An institution code the server accepts. */
export function isValidPayoutInstitutionCode(code: string): boolean {
  return /^[A-Za-z0-9]{2,20}$/.test(code);
}
