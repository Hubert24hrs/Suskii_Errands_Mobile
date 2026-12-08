'use client';

// Shared helpers for the payments module (list + approval drawer).

import { dict } from '@/lib/i18n';
import { formatBps } from '@/lib/money';
import { serverNow } from '@/lib/serverClock';
import type { Money, PaymentAdminKind, PaymentAdminStatus, PaymentAdminView } from '@/mocks/types';
import { StatusChip } from '@/components/StatusChip';

export type PaymentTab = keyof typeof dict.payments.tabs;

export const TAB_KIND: Record<PaymentTab, PaymentAdminKind> = {
  holds: 'hold',
  settlements: 'settlement',
  payouts: 'payout',
  withdrawals: 'withdrawal',
};

export function paymentStatusChip(status: PaymentAdminStatus) {
  const label = (dict.payments.statuses as Record<string, string>)[status] ?? status;
  const tone =
    status === 'completed'
      ? 'success'
      : status === 'failed'
        ? 'error'
        : status === 'pending'
          ? 'warning'
          : status === 'held' || status === 'processing'
            ? 'info'
            : 'neutral';
  return <StatusChip label={label} tone={tone} />;
}

export function kindLabel(kind: PaymentAdminKind): string {
  const tab = (Object.keys(TAB_KIND) as PaymentTab[]).find((t) => TAB_KIND[t] === kind);
  return tab ? dict.payments.tabs[tab] : kind;
}

export interface AmountLine {
  key: string;
  label: string;
  /** A recorded amount, or a sentence when there is no amount to show yet. */
  value: Money | string;
  strong?: boolean;
}

function positive(money: Money | undefined): money is Money {
  return money !== undefined && money.amountMinor > 0;
}

function purposeLabel(purpose: string): string {
  return (dict.payments.detail.purposes as Record<string, string>)[purpose] ?? purpose;
}

/**
 * One payment's recorded amounts as labelled lines, and the note that goes under them. Every
 * amount is one the server recorded; nothing here is added up or taken away. Rates come from
 * the record in basis points, so no copy names a rate.
 */
export function amountLines(p: PaymentAdminView): { lines: AmountLine[]; note?: string } {
  const d = dict.payments.detail;
  const a = p.amounts;
  const lines: AmountLine[] = [];

  switch (p.kind) {
    case 'hold': {
      const purpose = a.purpose ?? 'job';
      const isJob = purpose === 'job';
      const promo = positive(a.promoDiscount);
      // A rate snapshot means the payment was taken under the service charge terms
      // (ADR-0040), when the platform already bore every fee.
      const charged = a.serviceChargeBps !== undefined;
      lines.push({ key: 'purpose', label: d.purpose, value: purposeLabel(purpose) });
      lines.push({ key: 'total', label: d.customerPaid, value: a.total, strong: true });
      if (isJob && a.job) {
        lines.push({ key: 'job', label: promo ? d.jobPriceAfterPromo : d.jobPrice, value: a.job });
      }
      if (promo && a.promoDiscount) {
        lines.push({ key: 'promo', label: d.promoDiscount, value: a.promoDiscount });
      }
      if (a.serviceCharge && (charged || a.serviceCharge.amountMinor > 0)) {
        const label =
          a.serviceChargeBps === undefined
            ? d.serviceCharge
            : (promo ? d.serviceChargeAtBeforePromo : d.serviceChargeAt).replace(
                '{rate}',
                formatBps(a.serviceChargeBps),
              );
        lines.push({ key: 'serviceCharge', label, value: a.serviceCharge });
      }
      if (positive(a.goodsMoney)) {
        lines.push({ key: 'goodsMoney', label: d.goodsMoney, value: a.goodsMoney });
      }
      if (positive(a.goodsMoneyFee)) {
        lines.push({ key: 'goodsMoneyFee', label: d.goodsMoneyFee, value: a.goodsMoneyFee });
      }
      const feeLabel = charged ? d.gatewayFeePlatformCost : d.gatewayFee;
      if (a.processingFee) {
        lines.push({ key: 'gatewayFee', label: feeLabel, value: a.processingFee });
      } else if (p.status === 'pending' || p.status === 'processing') {
        lines.push({ key: 'gatewayFee', label: feeLabel, value: d.gatewayFeePending });
      } else if (p.status !== 'failed') {
        lines.push({ key: 'gatewayFee', label: feeLabel, value: d.gatewayFeeNotRecorded });
      }
      return {
        lines,
        note: !isJob ? undefined : charged ? d.holdNote : d.holdNoteBeforeServiceCharge,
      };
    }
    case 'settlement': {
      lines.push({ key: 'price', label: d.settlementPrice, value: a.total });
      if (a.commission) {
        lines.push({
          key: 'commission',
          label:
            a.commissionBps === undefined
              ? d.commission
              : d.commissionAt.replace('{rate}', formatBps(a.commissionBps)),
          value: a.commission,
        });
      }
      if (a.providerEarnings) {
        lines.push({
          key: 'providerEarnings',
          label: d.providerEarnings,
          value: a.providerEarnings,
          strong: true,
        });
      }
      return { lines };
    }
    case 'payout': {
      lines.push({ key: 'sent', label: d.payoutAmount, value: a.total, strong: true });
      if (a.processingFee) {
        lines.push({ key: 'transferFee', label: d.transferFee, value: a.processingFee });
      } else if (p.status !== 'failed') {
        lines.push({ key: 'transferFee', label: d.transferFee, value: d.transferFeePending });
      }
      return { lines, note: d.payoutNote };
    }
    case 'withdrawal':
      lines.push({ key: 'requested', label: d.withdrawalAmount, value: a.total, strong: true });
      return { lines };
  }
}

/** Whole days since creation, against the simulated server clock. */
export function ageDays(createdAt: Date): string {
  const days = Math.max(
    0,
    Math.floor((serverNow().getTime() - createdAt.getTime()) / 86_400_000),
  );
  return `${days}d`;
}
