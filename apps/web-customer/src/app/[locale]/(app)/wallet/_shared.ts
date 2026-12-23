// Shared helpers for the wallet / referrals / promos routes. Pure functions
// only — safe to import from server or client components.

import type { Dictionary } from '@/lib/i18n/en';
import type {
  WalletTransaction,
  WalletTransactionKind,
  WalletTransactionStatus,
} from '@/mocks/types';

export { errorText } from '@/lib/errorText';

/** The payout accounts query, read by the payout accounts page and the withdrawal sheet. */
export const PAYOUT_ACCOUNTS_KEY = ['payoutAccounts'] as const;

type ChipTone = 'neutral' | 'info' | 'success' | 'warning' | 'error';

/** What a line is, in the app's words; by its kind when the server names something newer. */
export function walletLineLabel(dict: Dictionary, txn: WalletTransaction): string {
  const names = dict.wallet.transactionDescriptions as Record<string, string>;
  const kinds = dict.wallet.transactionKinds as Record<string, string>;
  return (txn.descriptionKey ? names[txn.descriptionKey] : undefined) ?? kinds[txn.kind] ?? txn.kind;
}

/** No money moved in the end, so the amount is not drawn as money in or out. */
export function isUndone(txn: WalletTransaction): boolean {
  return txn.status === 'failed' || txn.status === 'reversed';
}

/**
 * Why money on its way to the person did not arrive, and that it is back: a withdrawal staff
 * refused (with the reason they chose), or a payment their bank turned away (V11, B18). Undefined
 * for every other line. The balance counts both kinds again at once (`private.available_minor`).
 */
export function notSentText(dict: Dictionary, txn: WalletTransaction): string | undefined {
  if (txn.status !== 'failed' || txn.kind !== 'payout') return undefined;
  const t = dict.wallet.notSent;
  const reasons = t.reasons as Record<string, string>;
  const why = txn.rejectionReasonKey === undefined ? t.failed : (reasons[txn.rejectionReasonKey] ?? t.other);
  return `${why} ${t.moneyBack}`;
}

/**
 * Localized transaction-status label from dict.wallet.transactionStatuses.
 */
export function walletTxnStatusLabel(
  dict: Dictionary,
  status: WalletTransactionStatus,
): string {
  const table = (dict.wallet as { transactionStatuses?: Record<string, string> })
    .transactionStatuses;
  return table?.[status] ?? status;
}

export function walletTxnStatusTone(status: WalletTransactionStatus): ChipTone {
  switch (status) {
    case 'completed':
      return 'success';
    case 'pending':
    case 'awaiting_approval':
      return 'warning';
    case 'failed':
    case 'reversed':
      return 'error';
    default:
      return 'neutral';
  }
}

/** Kinds that move money INTO the wallet — rendered with a positive sign. */
const CREDIT_KINDS: ReadonlySet<WalletTransactionKind> = new Set([
  'credit',
  'refund',
  'release',
  'referral',
  'tip',
  'item_float',
]);

/** Display sign only — the amount itself always comes from the server. */
export function signedAmountMinor(txn: WalletTransaction): number {
  return CREDIT_KINDS.has(txn.kind) || isUndone(txn) ? txn.amount.amountMinor : -txn.amount.amountMinor;
}

/** Dates in en-NG, the same format on every screen. */
export function formatDate(date: Date): string {
  return new Intl.DateTimeFormat('en-NG', { dateStyle: 'medium' }).format(date);
}

export function formatDateTime(date: Date): string {
  return new Intl.DateTimeFormat('en-NG', {
    dateStyle: 'medium',
    timeStyle: 'short',
  }).format(date);
}
