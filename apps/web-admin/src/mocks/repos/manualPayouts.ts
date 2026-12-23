// Paying providers by hand on the demo data (ADR-0066): one of each case finance meets, in both
// launch countries. Mirrors staff_manual_payouts, staff_take_manual_payout,
// staff_record_manual_payout and the two functions that check an account's name.

import { cleanReference, NAME_SEEN_MIN, NOTE_MIN, referenceOk } from '../../lib/manualPayouts';
import { AppError, ErrorCodes } from '../errors';
import type {
  ManualPayout,
  ManualPayoutOutcome,
  ManualPayoutTotals,
  PayoutAccountNumber,
  UncheckedPayoutAccount,
} from '../types';
import { MockRepo } from './base';

const hoursAgo = (hours: number) => new Date(Date.now() - hours * 3_600_000);
const naira = (amountMinor: number) => ({ amountMinor, currency: 'NGN' });
const francs = (amountMinor: number) => ({ amountMinor, currency: 'RWF' });

const NUMBERS: Record<string, string> = {
  'hand-1': '0123456789',
  'hand-2': '250780000002',
  'hand-3': '0987654321',
  'hand-4': '0555666777',
  'hand-acc-1': '0222333444',
  'hand-acc-2': '0666777888',
  'hand-acc-3': '00012345678901',
};

export class MockManualPayoutsRepository extends MockRepo {
  private payouts: ManualPayout[] = [
    {
      payoutId: 'hand-3', createdAt: hoursAgo(20), kind: 'withdrawal', amount: naira(1_250_000),
      country: 'NG', providerName: 'Emeka Obi', holderName: 'EMEKA CHUKWU OBI', rail: 'bank',
      institutionName: 'Zenith Bank', accountMasked: '******4321', nameCheck: 'matched',
      // A finance officer who has gone home: a super admin can finish it for them.
      status: 'submitted', takenById: 'admin-tomi', takenByName: 'Tomi Balogun',
      takenAt: hoursAgo(1), narration: 'SUSKII HAND3',
    },
    {
      payoutId: 'hand-1', createdAt: hoursAgo(9), kind: 'job', requestId: 'req-hand-1',
      amount: naira(495_000), country: 'NG', providerName: 'Chidi Okafor',
      holderName: 'CHIDI OKAFOR', rail: 'bank', institutionName: 'Access Bank',
      accountMasked: '******6789', nameCheck: 'matched', status: 'requested',
      narration: 'SUSKII HAND1',
    },
    {
      payoutId: 'hand-2', createdAt: hoursAgo(5), kind: 'job', requestId: 'req-hand-2',
      amount: francs(4_500), country: 'RW', providerName: 'Aline Uwase', holderName: 'Aline Uwase',
      rail: 'mobile_money', institutionName: 'MTN MoMo', accountMasked: '********0002',
      nameCheck: 'not_available', status: 'requested', narration: 'SUSKII HAND2',
    },
    {
      payoutId: 'hand-4', createdAt: hoursAgo(3), kind: 'job', requestId: 'req-hand-4',
      amount: naira(270_000), country: 'NG', providerName: 'Blessing Adeyemi',
      holderName: 'BLESSING ADEYEMI', rail: 'bank', institutionName: 'GTBank',
      accountMasked: '******6777', nameCheck: 'staff', status: 'requested',
      blockedReason: 'chargeback_review', narration: 'SUSKII HAND4',
    },
    {
      payoutId: 'hand-0', createdAt: hoursAgo(50), kind: 'job', requestId: 'req-hand-0',
      amount: naira(360_000), country: 'NG', providerName: 'Chidi Okafor',
      holderName: 'CHIDI OKAFOR', rail: 'bank', institutionName: 'Access Bank',
      accountMasked: '******6789', nameCheck: 'matched', status: 'succeeded',
      takenById: 'admin-amina', takenByName: 'Amina Yusuf', takenAt: hoursAgo(45),
      narration: 'SUSKII HAND0', bankReference: 'FT26356001', fee: naira(2_688),
      finishedAt: hoursAgo(45), finishedByName: 'Amina Yusuf',
    },
  ];

  private accounts: UncheckedPayoutAccount[] = [
    {
      accountId: 'hand-acc-1', createdAt: hoursAgo(6), country: 'NG', personId: 'mu-tunde',
      personName: 'Tunde Bakare', holderName: 'TUNDE BAKARE', rail: 'bank', institutionName: 'UBA',
      accountMasked: '******3444', nameCheck: 'not_available', waiting: naira(315_000),
    },
    {
      // Staff who also work as a provider: a colleague has to look at this one.
      accountId: 'hand-acc-2', createdAt: hoursAgo(4), country: 'NG', personId: 'admin-zainab',
      personName: 'Zainab Bello', holderName: 'ZAINAB BELLO', rail: 'bank',
      institutionName: 'Fidelity Bank', accountMasked: '******7888', nameCheck: 'not_available',
      waiting: naira(0),
    },
    {
      // The gateway saw another name, which can be its own mistake.
      accountId: 'hand-acc-3', createdAt: hoursAgo(2), country: 'RW', personId: 'mu-eric',
      personName: 'Eric Mugisha', holderName: 'Eric Mugisha', rail: 'bank',
      institutionName: 'Bank of Kigali', accountMasked: '**********8901', nameCheck: 'failed',
      waiting: francs(9_000),
    },
  ];

  async totals(): Promise<ManualPayoutTotals[]> {
    await this.gate();
    const rows = this.visible();
    return ['NGN', 'RWF'].flatMap((currency) => {
      const mine = rows.filter((p) => p.amount.currency === currency);
      if (mine.length === 0) return [];
      const waiting = mine.filter((p) => p.status === 'requested' || p.status === 'submitted');
      const paid = mine.filter((p) => p.status === 'succeeded');
      const sum = (values: number[]) => ({
        amountMinor: values.reduce((total, value) => total + value, 0),
        currency,
      });
      const sent = paid.map((p) => p.amount.amountMinor);
      // The bank keeps its charge when the money comes back.
      const fees = mine.flatMap((p) => (p.status === 'succeeded' || p.status === 'reversed' ? [p.fee?.amountMinor ?? 0] : []));
      return [
        {
          currency, byHandOn: true,
          waitingCount: waiting.length, waiting: sum(waiting.map((p) => p.amount.amountMinor)),
          paidCount: paid.length, paid: sum(sent), fees: sum(fees),
          advanced: sum([...sent, ...fees]),
        },
      ];
    });
  }

  async listOpen(): Promise<ManualPayout[]> {
    await this.gate();
    return this.visible()
      .filter((p) => p.status === 'requested' || p.status === 'submitted')
      .sort((a, b) => a.createdAt.getTime() - b.createdAt.getTime())
      .map((p) => ({ ...p }));
  }

  async listDone(limit: number): Promise<ManualPayout[]> {
    await this.gate();
    return this.visible()
      .filter((p) => p.status !== 'requested' && p.status !== 'submitted')
      .sort((a, b) => (b.finishedAt?.getTime() ?? 0) - (a.finishedAt?.getTime() ?? 0))
      .slice(0, limit)
      .map((p) => ({ ...p }));
  }

  async take(payoutId: string, idempotencyKey: string): Promise<PayoutAccountNumber> {
    await this.gate();
    const admin = this.requireSensitive('payments.approve');
    return this.idempotent('staff_take_manual_payout', idempotencyKey, payoutId, () => {
      const payout = this.find(payoutId);
      if (payout.status === 'submitted' && payout.takenById !== admin.id) {
        throw new AppError('ERR_PAYOUT_TAKEN');
      }
      if (payout.status !== 'requested' && payout.status !== 'submitted') {
        throw new AppError('ERR_ILLEGAL_TRANSITION');
      }
      if (payout.blockedReason) throw new AppError('ERR_PAYOUT_BLOCKED');
      if (payout.status === 'requested') {
        Object.assign(payout, {
          status: 'submitted', takenById: admin.id, takenByName: admin.name, takenAt: this.now(),
        });
      }
      this.audit('payout_account.opened', `payout/${payoutId}`);
      return { ...this.number(payoutId, payout), takenAt: payout.takenAt };
    });
  }

  async record(
    input: {
      payoutId: string;
      outcome: ManualPayoutOutcome;
      bankReference?: string;
      feeMinor?: number;
      note?: string;
    },
    idempotencyKey: string,
  ): Promise<ManualPayout['status']> {
    await this.gate();
    const admin = this.requireSensitive('payments.approve');
    const { payoutId, outcome, note } = input;
    return this.idempotent('staff_record_manual_payout', idempotencyKey, JSON.stringify(input), () => {
      const payout = this.find(payoutId);
      if (payout.status !== (outcome === 'returned' ? 'succeeded' : 'submitted')) {
        throw new AppError('ERR_ILLEGAL_TRANSITION');
      }
      if (payout.takenById !== admin.id && admin.role !== 'super_admin') {
        throw new AppError('ERR_PAYOUT_TAKEN');
      }
      if (outcome !== 'paid' && (note ?? '').trim().length < NOTE_MIN) {
        throw new AppError(ErrorCodes.invalidArgument);
      }
      const finished = { finishedAt: this.now(), finishedByName: admin.name, note };
      switch (outcome) {
        case 'paid': {
          const reference = cleanReference(input.bankReference ?? '');
          if (!referenceOk(reference)) throw new AppError(ErrorCodes.invalidArgument);
          if (this.payouts.some((p) => p.bankReference === reference)) {
            throw new AppError('ERR_BANK_REFERENCE_USED');
          }
          Object.assign(payout, finished, {
            status: 'succeeded', bankReference: reference,
            fee: { amountMinor: input.feeMinor ?? 0, currency: payout.amount.currency },
          });
          break;
        }
        case 'not_sent':
          Object.assign(payout, {
            status: 'requested', takenById: undefined, takenByName: undefined, takenAt: undefined,
            note,
          });
          break;
        case 'refused':
          Object.assign(payout, finished, { status: 'failed' });
          break;
        case 'returned':
          Object.assign(payout, finished, { status: 'reversed' });
          break;
      }
      this.audit(`manual_payout.${outcome}`, `payout/${payoutId}`, note);
      return payout.status;
    });
  }

  async listUncheckedAccounts(): Promise<UncheckedPayoutAccount[]> {
    await this.gate();
    const admin = this.requirePermission('payments.approve');
    return this.accounts.filter((a) => this.inScope(admin, a.country)).map((a) => ({ ...a }));
  }

  async openAccount(accountId: string, idempotencyKey: string): Promise<PayoutAccountNumber> {
    await this.gate();
    const admin = this.requireSensitive('payments.approve');
    return this.idempotent('staff_open_payout_account', idempotencyKey, accountId, () => {
      const account = this.accounts.find((a) => a.accountId === accountId);
      if (!account) throw new AppError('ERR_PAYOUT_ACCOUNT_NOT_FOUND');
      if (account.personId === admin.id) throw new AppError(ErrorCodes.permissionDenied);
      this.audit('payout_account.opened', `payout_account/${accountId}`);
      return this.number(accountId, account);
    });
  }

  async checkAccountName(
    input: { accountId: string; matches: boolean; nameSeen: string; note?: string },
    idempotencyKey: string,
  ): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('payments.approve');
    return this.idempotent('staff_confirm_payout_account', idempotencyKey, JSON.stringify(input), () => {
      if (input.nameSeen.trim().length < NAME_SEEN_MIN) throw new AppError(ErrorCodes.invalidArgument);
      const account = this.accounts.find((a) => a.accountId === input.accountId);
      if (!account) throw new AppError('ERR_PAYOUT_ACCOUNT_NOT_FOUND');
      if (account.personId === admin.id) throw new AppError(ErrorCodes.permissionDenied);
      // Either way it is answered. A refused one is the person's to put right.
      this.accounts = this.accounts.filter((a) => a !== account);
      this.audit(
        input.matches ? 'payout_account.confirmed' : 'payout_account.refused',
        `payout_account/${input.accountId}`,
      );
    });
  }

  private visible(): ManualPayout[] {
    const admin = this.requirePermission('payments.approve');
    return this.payouts.filter((p) => this.inScope(admin, p.country));
  }

  private find(payoutId: string): ManualPayout {
    const payout = this.visible().find((p) => p.payoutId === payoutId);
    if (!payout) throw new AppError('ERR_PAYOUT_NOT_FOUND');
    return payout;
  }

  private number(
    id: string,
    account: Pick<ManualPayout, 'holderName' | 'institutionName' | 'rail'>,
  ): PayoutAccountNumber {
    return {
      accountNumber: NUMBERS[id] ?? '0000000000',
      holderName: account.holderName,
      institutionName: account.institutionName,
      rail: account.rail,
    };
  }
}
