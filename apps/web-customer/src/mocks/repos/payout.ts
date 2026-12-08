// Payout accounts (ADR-0034), mirroring MockPayoutAccountRepository in
// packages/suskii_data/lib/src/mock/mock_repositories.dart. The server
// validates and seals the number; the gateway's name enquiry verifies the
// account a moment later, which the mock simulates with a timer.

import {
  canonicalPayoutAccountNumber,
  isUsablePayoutAccount,
  isValidPayoutHolderName,
  isValidPayoutInstitutionCode,
  liveFirstPayoutAccounts,
} from '../../lib/payoutAccounts';
import { AppError, ErrorCodes } from '../errors';
import type { MockDatabase } from '../fixtures';
import type { MockBehavior } from '../behavior';
import type { NewPayoutAccount, PayoutAccount, PayoutInstitution } from '../types';
import { MockRepo } from './base';

const DAY_MS = 24 * 60 * 60_000;

export const MOCK_PAYOUT_INSTITUTIONS: Record<string, PayoutInstitution[]> = {
  NG: [
    { code: '044', name: 'Access Bank', rail: 'bank' },
    { code: '011', name: 'First Bank', rail: 'bank' },
    { code: '058', name: 'GTBank', rail: 'bank' },
    { code: '033', name: 'UBA', rail: 'bank' },
    { code: '057', name: 'Zenith Bank', rail: 'bank' },
  ],
  RW: [
    { code: 'MTN', name: 'MTN MoMo', rail: 'mobile_money' },
    { code: 'MPS', name: 'Airtel Money', rail: 'mobile_money' },
    { code: '040', name: 'Bank of Kigali', rail: 'bank' },
    { code: '070', name: 'Equity Bank', rail: 'bank' },
  ],
};

let nextId = 0;

export class MockPayoutAccountRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private mine(): PayoutAccount[] {
    const id = this.currentUser.id;
    this.db.payoutAccounts[id] ??= [];
    return this.db.payoutAccounts[id];
  }

  private replace(account: PayoutAccount): void {
    const list = this.mine();
    const index = list.findIndex((a) => a.id === account.id);
    if (index >= 0) list[index] = account;
  }

  private setDefault(id: string): void {
    const list = this.mine();
    for (let i = 0; i < list.length; i++) {
      list[i] = { ...list[i], isDefault: list[i].id === id };
    }
  }

  /** The caller's live (not archived) accounts, default first. */
  async getMyAccounts(): Promise<PayoutAccount[]> {
    await this.gate();
    return liveFirstPayoutAccounts(this.mine());
  }

  /** The banks and mobile money operators `countryCode` pays out to. */
  async getInstitutions(countryCode: string): Promise<PayoutInstitution[]> {
    await this.gate();
    return MOCK_PAYOUT_INSTITUTIONS[countryCode.toUpperCase()] ?? [];
  }

  /**
   * Throws ERR_INVALID_ARGUMENT for a number, holder name or operator the
   * server refuses or an account already registered, ERR_RATE_LIMITED past
   * five live accounts or three new ones a day.
   */
  async addAccount(input: NewPayoutAccount, idempotencyKey: string): Promise<string> {
    await this.gate();
    return this.idempotent(
      'addPayoutAccount',
      idempotencyKey,
      `${input.rail} ${input.institutionCode}`,
      () => {
        const country = this.currentUser.countryCode.toUpperCase();
        const number = canonicalPayoutAccountNumber({
          countryCode: country,
          rail: input.rail,
          input: input.accountNumber,
        });
        const code = input.institutionCode.toUpperCase();
        if (
          number === null ||
          !isValidPayoutInstitutionCode(code) ||
          !isValidPayoutHolderName(input.holderName)
        ) {
          throw new AppError(ErrorCodes.invalidArgument);
        }
        if (
          input.rail === 'mobile_money' &&
          !(MOCK_PAYOUT_INSTITUTIONS[country] ?? []).some(
            (i) => i.rail === 'mobile_money' && i.code === code,
          )
        ) {
          throw new AppError(ErrorCodes.invalidArgument);
        }
        const now = this.now();
        const mine = this.mine();
        const liveCount = mine.filter((a) => a.archivedAt === undefined).length;
        const today = mine.filter((a) => a.createdAt.getTime() > now.getTime() - DAY_MS).length;
        if (liveCount >= 5 || today >= 3) throw new AppError(ErrorCodes.rateLimited);
        const same = mine.find(
          (a) =>
            a.countryCode === country &&
            a.institutionCode === code &&
            this.db.payoutAccountNumbers[a.id] === number,
        );
        if (same && same.archivedAt === undefined) {
          throw new AppError(ErrorCodes.invalidArgument);
        }
        nextId += 1;
        const institutionName = input.institutionName.trim();
        const account: PayoutAccount = {
          id: same?.id ?? `pa-${Date.now()}-${nextId}`,
          countryCode: country,
          rail: input.rail,
          institutionCode: code,
          institutionName: institutionName === '' ? undefined : institutionName,
          holderName: input.holderName.trim(),
          accountMasked: `${'•'.repeat(number.length - 4)}${number.slice(number.length - 4)}`,
          isDefault: false,
          createdAt: same?.createdAt ?? now,
        };
        if (same) mine.splice(mine.indexOf(same), 1);
        mine.push(account);
        this.db.payoutAccountNumbers[account.id] = number;
        if ((input.makeDefault ?? true) || !mine.some((a) => a.isDefault)) {
          this.setDefault(account.id);
        }
        // The gateway's name enquiry answers a moment later.
        setTimeout(() => {
          const current = this.mine().find((a) => a.id === account.id);
          if (!current || current.archivedAt !== undefined) return;
          this.replace({
            ...current,
            verifiedAt: this.now(),
            nameCheck: country === 'RW' ? 'not_available' : 'matched',
          });
        }, this.behavior.paymentConfirmDelayMs);
        return account.id;
      },
    );
  }

  /** Throws ERR_PAYOUT_ACCOUNT_NOT_FOUND. Archived, never deleted. */
  async archiveAccount(accountId: string): Promise<void> {
    await this.gate();
    const account = this.mine().find((a) => a.id === accountId && a.archivedAt === undefined);
    if (!account) throw new AppError(ErrorCodes.payoutAccountNotFound);
    this.replace({ ...account, isDefault: false, verifiedAt: undefined, archivedAt: this.now() });
    if (!this.mine().some((a) => a.isDefault)) {
      // The server promotes the newest verified account, else the newest.
      const live = this.mine()
        .filter((a) => a.archivedAt === undefined)
        .sort((a, b) => {
          const av = isUsablePayoutAccount(a);
          if (av !== isUsablePayoutAccount(b)) return av ? -1 : 1;
          return b.createdAt.getTime() - a.createdAt.getTime();
        });
      if (live.length > 0) this.setDefault(live[0].id);
    }
  }

  /** Throws ERR_PAYOUT_ACCOUNT_NOT_FOUND. */
  async setDefaultAccount(accountId: string): Promise<void> {
    await this.gate();
    const exists = this.mine().some((a) => a.id === accountId && a.archivedAt === undefined);
    if (!exists) throw new AppError(ErrorCodes.payoutAccountNotFound);
    this.setDefault(accountId);
  }
}
