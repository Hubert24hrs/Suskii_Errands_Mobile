// Paying providers by hand (ADR-0066): super admins and finance officers, each in their own
// countries. The server decides what may be paid and hands an account number to one person at a
// time, on the audit log; the number is never kept here, not even in a query cache.

import type {
  ManualPayout,
  ManualPayoutOutcome,
  ManualPayoutTotals,
  PayoutAccountNumber,
  UncheckedPayoutAccount,
} from '@/mocks/types';

import { SupabaseAdminRepo } from './base';
import {
  mapAccountNumber,
  mapManualPayout,
  mapManualPayoutTotals,
  mapUncheckedAccount,
} from './financeMappers';
import type { Row } from './gateway';

export interface ManualPayoutRecord {
  payoutId: string;
  outcome: ManualPayoutOutcome;
  bankReference?: string;
  feeMinor?: number;
  note?: string;
}

export interface AccountNameCheck {
  accountId: string;
  matches: boolean;
  nameSeen: string;
  note?: string;
}

export class SupabaseManualPayoutsRepository extends SupabaseAdminRepo {
  /** Empty where payouts were never made by hand: the page then shows nothing about it. */
  async totals(): Promise<ManualPayoutTotals[]> {
    return (await this.gw.rpcRows('staff_manual_payout_totals')).map(mapManualPayoutTotals);
  }

  async listOpen(): Promise<ManualPayout[]> {
    return this.list(false, 100);
  }

  /** Paid, refused and returned ones, newest first. The server may stop at fewer. */
  async listDone(limit: number): Promise<ManualPayout[]> {
    return this.list(true, limit);
  }

  /** One person at a time; the same person may ask for the number again. */
  async take(payoutId: string, idempotencyKey: string): Promise<PayoutAccountNumber> {
    await this.requireRecentMfa('payments.approve');
    return mapAccountNumber(
      (await this.gw.rpc('staff_take_manual_payout', {
        p_idempotency_key: idempotencyKey,
        p_payout_id: payoutId,
      })) as Row,
    );
  }

  /** Where the payout stands now. One that was not sent ends if its job or its account is gone. */
  async record(input: ManualPayoutRecord, idempotencyKey: string): Promise<ManualPayout['status']> {
    await this.requireRecentMfa('payments.approve');
    const answer = (await this.gw.rpc('staff_record_manual_payout', {
      p_idempotency_key: idempotencyKey,
      p_payout_id: input.payoutId,
      p_outcome: input.outcome,
      p_bank_reference: input.bankReference,
      p_fee_minor: input.feeMinor,
      p_note: input.note,
    })) as Row;
    return answer['status'] as ManualPayout['status'];
  }

  async listUncheckedAccounts(): Promise<UncheckedPayoutAccount[]> {
    return (await this.gw.rpcRows('staff_unchecked_payout_accounts', { p_limit: 100 })).map(
      mapUncheckedAccount,
    );
  }

  async openAccount(accountId: string, idempotencyKey: string): Promise<PayoutAccountNumber> {
    await this.requireRecentMfa('payments.approve');
    return mapAccountNumber(
      (await this.gw.rpc('staff_open_payout_account', {
        p_idempotency_key: idempotencyKey,
        p_account_id: accountId,
      })) as Row,
    );
  }

  /** What the bank's own app showed as the account's name, and whether it is the same person. */
  async checkAccountName(input: AccountNameCheck, idempotencyKey: string): Promise<void> {
    await this.requireRecentMfa('payments.approve');
    await this.gw.rpc('staff_confirm_payout_account', {
      p_idempotency_key: idempotencyKey,
      p_account_id: input.accountId,
      p_matches: input.matches,
      p_name_seen: input.nameSeen,
      p_note: input.note,
    });
  }

  private async list(done: boolean, limit: number): Promise<ManualPayout[]> {
    return (await this.gw.rpcRows('staff_manual_payouts', { p_limit: limit, p_done: done })).map(
      mapManualPayout,
    );
  }
}
