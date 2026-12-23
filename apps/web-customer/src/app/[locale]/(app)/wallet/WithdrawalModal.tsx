'use client';

import { useRef, useState } from 'react';
import Link from 'next/link';
import { useParams } from 'next/navigation';
import { useMutation, useQuery, useQueryClient, type UseMutationResult } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { isUsablePayoutAccount } from '@/lib/payoutAccounts';
import { isAppError, payoutAccountRepository } from '@/lib/repositories';
import { forgetWithdrawalKey, withdrawalKey } from '@/lib/withdrawalKeys';
import { Modal } from '@/components/Modal';
import { MoneyField } from '@/components/MoneyField';
import { PAYOUT_ACCOUNTS_KEY, errorText } from './_shared';

/**
 * Withdrawal sheet shared by the wallet and referrals routes. What was sent is
 * kept here, above the sheet, because closing that does not stop a withdrawal:
 * opened again, it says that one is still on its way, or how it ended. Payouts
 * go to the default account, which the gateway must have verified; without one
 * the server refuses, so the sheet says so before the attempt and points to the
 * payout accounts page.
 */
export function WithdrawalModal({
  open,
  onClose,
  dict,
  source,
  currency,
  title,
  confirmCta,
  doneNote,
  onSubmit,
  onSettled,
}: {
  open: boolean;
  onClose: () => void;
  dict: Dictionary;
  /** The balance it is taken from. */
  source: 'wallet' | 'referrals';
  currency: string;
  title: string;
  confirmCta: string;
  doneNote: string;
  onSubmit: (amountMinor: number, idempotencyKey: string) => Promise<unknown>;
  /** Reads the balance again, after a failure too: it may have gone through with its answer lost. */
  onSettled: () => void;
}) {
  const queryClient = useQueryClient();
  const [amountMinor, setAmountMinor] = useState<number | null>(null);
  // Another amount is another withdrawal, and the server refuses it under a used key.
  const named = (minor: number) => `${source}:${minor}:${currency}`;
  // From the moment one is sent. `isPending` is what the page was last drawn with: a sheet closed
  // before it was drawn again took nothing to be on its way, and forgot it.
  const sending = useRef(false);

  const mutation = useMutation({
    mutationFn: (minor: number) => onSubmit(minor, withdrawalKey(named(minor))),
    onSuccess: (_, minor) => forgetWithdrawalKey(named(minor)),
    onError: (error, minor) => {
      if (isAppError(error, 'ERR_PAYOUT_ACCOUNT_NOT_FOUND')) {
        void queryClient.invalidateQueries({ queryKey: PAYOUT_ACCOUNTS_KEY });
      }
      // The first one went to another payout account. This is said once, and the next try is a new
      // withdrawal.
      if (isAppError(error, 'ERR_IDEMPOTENCY_KEY_REUSED')) forgetWithdrawalKey(named(minor));
    },
    onSettled: () => {
      sending.current = false;
      onSettled();
    },
  });

  const change = (minor: number | null) => {
    if (sending.current || mutation.isPending) return;
    setAmountMinor(minor);
    mutation.reset();
  };
  const close = () => {
    change(null);
    onClose();
  };
  const send = (minor: number) => {
    if (sending.current) return;
    sending.current = true;
    mutation.mutate(minor);
  };

  return (
    <Modal open={open} onClose={close} title={title} closeLabel={dict.common.close}>
      {open ? (
        <WithdrawalForm
          dict={dict}
          currency={currency}
          confirmCta={confirmCta}
          doneNote={doneNote}
          amountMinor={amountMinor}
          onAmountChange={change}
          mutation={mutation}
          onSend={send}
          onClose={close}
        />
      ) : null}
    </Modal>
  );
}

function WithdrawalForm({
  dict,
  currency,
  confirmCta,
  doneNote,
  amountMinor,
  onAmountChange,
  mutation,
  onSend,
  onClose,
}: {
  dict: Dictionary;
  currency: string;
  confirmCta: string;
  doneNote: string;
  amountMinor: number | null;
  onAmountChange: (minor: number | null) => void;
  mutation: UseMutationResult<unknown, Error, number>;
  onSend: (minor: number) => void;
  onClose: () => void;
}) {
  const { locale } = useParams<{ locale: string }>();

  const accounts = useQuery({
    queryKey: PAYOUT_ACCOUNTS_KEY,
    queryFn: () => payoutAccountRepository.getMyAccounts(),
  });
  // The default account is the one the withdrawal names. A verified account
  // that is not the default does not help: adding a second account makes the
  // new, unchecked one the default.
  const defaultAccount = accounts.data?.find((a) => a.isDefault);
  const accountWarning =
    accounts.data === undefined || (defaultAccount && isUsablePayoutAccount(defaultAccount))
      ? null
      : defaultAccount
        ? dict.payout.defaultNotReady
        : dict.payout.noUsableAccount;

  if (mutation.isSuccess) {
    return (
      <div className="flex flex-col gap-lg">
        <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">{doneNote}</p>
        <div className="flex justify-end">
          <button
            type="button"
            onClick={onClose}
            className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
          >
            {dict.common.close}
          </button>
        </div>
      </div>
    );
  }

  return (
    <form
      onSubmit={(e) => {
        e.preventDefault();
        if (amountMinor !== null) onSend(amountMinor);
      }}
      className="flex flex-col gap-lg"
    >
      {accountWarning ? (
        <div className="rounded-md border border-warning bg-warning/10 p-md dark:border-warning-dark dark:bg-warning-dark/20">
          <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {accountWarning}
          </p>
          <Link
            href={`/${locale}/wallet/payout-accounts`}
            onClick={onClose}
            className="mt-sm inline-block rounded-md border border-brand-primary px-lg py-xs text-label-large text-brand-primary hover:bg-brand-primary/10 dark:border-brand-secondary dark:text-brand-secondary"
            data-testid="withdraw-payout-accounts"
          >
            {dict.payout.manage}
          </Link>
        </div>
      ) : null}
      <fieldset disabled={mutation.isPending} className="min-w-0">
        <MoneyField
          label={dict.wallet.withdrawal.amountLabel}
          currency={currency}
          valueMinor={amountMinor}
          onChange={onAmountChange}
        />
      </fieldset>
      {mutation.isError ? (
        <p className="text-body-small text-error dark:text-error-dark" role="alert">
          {errorText(dict, mutation.error)}
        </p>
      ) : null}
      <div className="flex justify-end gap-md">
        <button
          type="button"
          onClick={onClose}
          className="rounded-md border border-outline px-xl py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
        >
          {mutation.isPending ? dict.common.close : dict.common.cancel}
        </button>
        <button
          type="submit"
          disabled={amountMinor === null || amountMinor <= 0 || mutation.isPending}
          className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
        >
          {mutation.isPending ? dict.common.loading : confirmCta}
        </button>
      </div>
    </form>
  );
}
