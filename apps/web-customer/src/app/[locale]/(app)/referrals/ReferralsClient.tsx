'use client';

// The person's own code and link, how many friends joined with them, and a friend's code for
// somebody who has not added one. What referrals earn shows only once there is something: no
// reward is paid at launch, and nothing here may promise one. Mirrors
// apps/mobile/lib/features/customer/referrals_page.dart.

import { useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { keptReferralCode } from '@/lib/referralLink';
import { referralRepository } from '@/lib/repositories';
import type { ReferralSummary } from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import { FriendCodeField, claimFriendCode } from '@/components/FriendCodeField';
import { MoneyText } from '@/components/MoneyText';
import { StateBlock } from '@/components/StateBlock';
import { WithdrawalModal } from '../wallet/WithdrawalModal';
import { errorText } from '../wallet/_shared';

const card =
  'rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised';
const label = 'text-label-large text-ink-secondary dark:text-ink-dark-secondary';

export function ReferralsClient({ dict }: { dict: Dictionary }) {
  const t = dict.referrals;
  const queryClient = useQueryClient();
  const [withdrawOpen, setWithdrawOpen] = useState(false);
  const [added, setAdded] = useState(false);

  const summaryQuery = useQuery({
    queryKey: ['referrals', 'summary'],
    queryFn: () => referralRepository.getSummary(),
  });
  const summary = summaryQuery.data;
  const earns =
    summary !== undefined &&
    [summary.earnedTotal, summary.holding, summary.available].some((m) => m.amountMinor !== 0);

  return (
    <div className="mx-auto w-full max-w-5xl px-lg py-xxxl">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">{t.title}</h1>
      <p
        data-testid="referrals-intro"
        className="mt-md text-body-medium text-ink-secondary dark:text-ink-dark-secondary"
      >
        {t.body}
      </p>

      <div className="mt-xxl flex flex-col gap-xl">
        {summaryQuery.isPending ? (
          <StateBlock variant="loading" />
        ) : summaryQuery.isLoadingError ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(dict, summaryQuery.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void summaryQuery.refetch()}
          />
        ) : summary ? (
          <>
            <MyCode summary={summary} dict={dict} />
            {added ? (
              <p role="status" className="text-body-medium text-success dark:text-success-dark">
                {t.friendAdded}
              </p>
            ) : summary.hasReferrer ? null : (
              <FriendCode
                dict={dict}
                onAdded={() => {
                  setAdded(true);
                  void queryClient.invalidateQueries({ queryKey: ['referrals'] });
                }}
              />
            )}

            {earns || summary.invitedCount > 0 ? (
              <div className="grid gap-lg sm:grid-cols-3">
                <div className={card}>
                  <p className={label}>{t.joined}</p>
                  <p className="mt-sm text-headline-medium text-ink-primary dark:text-ink-dark-primary">
                    {summary.invitedCount}
                  </p>
                </div>
                {earns ? (
                  <div className={card}>
                    <p className={label}>{t.earned}</p>
                    <MoneyText
                      amountMinor={summary.earnedTotal.amountMinor}
                      currency={summary.earnedTotal.currency}
                      className="mt-sm block text-headline-medium text-ink-primary dark:text-ink-dark-primary"
                    />
                  </div>
                ) : null}
              </div>
            ) : (
              <StateBlock variant="empty" emptyTitle={t.empty} />
            )}

            {earns ? (
              <div className={`${card} flex flex-wrap items-center justify-between gap-md`}>
                <div>
                  <p className={label}>{dict.wallet.availableBalance}</p>
                  <MoneyText
                    amountMinor={summary.available.amountMinor}
                    currency={summary.available.currency}
                    className="mt-sm block text-title-large text-ink-primary dark:text-ink-dark-primary"
                  />
                  <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                    {dict.wallet.pendingBalance}{' '}
                    <MoneyText
                      amountMinor={summary.holding.amountMinor}
                      currency={summary.holding.currency}
                    />
                  </p>
                </div>
                <button
                  type="button"
                  onClick={() => setWithdrawOpen(true)}
                  disabled={summary.available.amountMinor <= 0}
                  className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
                >
                  {t.withdrawCta}
                </button>
              </div>
            ) : null}

            <WithdrawalModal
              open={withdrawOpen}
              onClose={() => setWithdrawOpen(false)}
              dict={dict}
              source="referrals"
              currency={summary.available.currency}
              title={t.withdrawCta}
              confirmCta={dict.wallet.withdrawal.confirmCta}
              doneNote={dict.wallet.withdrawal.doneNote}
              onSubmit={(amountMinor, idempotencyKey) =>
                referralRepository.requestWithdrawal(
                  { amountMinor, currency: summary.available.currency },
                  idempotencyKey,
                )
              }
              onSettled={() => void queryClient.invalidateQueries({ queryKey: ['referrals'] })}
            />
          </>
        ) : null}
      </div>
    </div>
  );
}

function MyCode({ summary, dict }: { summary: ReferralSummary; dict: Dictionary }) {
  const t = dict.referrals;
  const canShare = typeof navigator !== 'undefined' && typeof navigator.share === 'function';

  async function share() {
    const text = t.shareMessage.replace('{code}', summary.code).replace('{link}', summary.shareLink);
    try {
      await navigator.share({ text });
    } catch {
      // Closed without sharing, or refused: the copy buttons are beside it.
    }
  }

  return (
    <div className="flex flex-col gap-lg">
      <div className="grid gap-lg sm:grid-cols-2">
        <div className={card}>
          <p className={label}>{t.codeLabel}</p>
          <div className="mt-md flex flex-wrap items-center justify-between gap-md">
            <span data-testid="referral-code" className="text-title-large text-ink-primary dark:text-ink-dark-primary">
              {summary.code}
            </span>
            <CopyButton text={summary.code} label={t.copyCode} copiedLabel={t.codeCopied} />
          </div>
        </div>
        <div className={card}>
          <p className={label}>{t.linkLabel}</p>
          <div className="mt-md flex flex-wrap items-center justify-between gap-md">
            <span className="break-all text-body-medium text-ink-primary dark:text-ink-dark-primary">
              {summary.shareLink}
            </span>
            <CopyButton text={summary.shareLink} label={t.copyLink} copiedLabel={t.linkCopied} />
          </div>
        </div>
      </div>
      {canShare ? (
        <button
          type="button"
          data-testid="referral-share"
          onClick={() => void share()}
          className="w-fit rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
        >
          {t.share}
        </button>
      ) : null}
    </div>
  );
}

/** For somebody who did not add a code at sign-up. */
function FriendCode({ dict, onAdded }: { dict: Dictionary; onAdded: () => void }) {
  const t = dict.referrals;
  const [code, setCode] = useState(keptReferralCode);
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);

  async function add() {
    if (busy) return;
    setBusy(true);
    setError(undefined);
    const problem = await claimFriendCode(dict, code);
    setBusy(false);
    if (problem === undefined) onAdded();
    else setError(problem);
  }

  return (
    <form
      noValidate
      data-testid="referral-friend"
      onSubmit={(e) => {
        e.preventDefault();
        void add();
      }}
      className={`${card} flex flex-col gap-md`}
    >
      <div>
        <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.friendTitle}</h2>
        <p className="mt-xs text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{t.friendBody}</p>
      </div>
      <FriendCodeField
        label={t.friendLabel}
        value={code}
        onChange={(value) => {
          setCode(value);
          setError(undefined);
        }}
        error={error}
        disabled={busy}
        testId="referral-friend-code"
      />
      <button
        type="submit"
        data-testid="referral-friend-add"
        disabled={busy}
        className="w-fit rounded-md border border-outline px-xl py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:border-brand-primary disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary"
      >
        {t.friendAdd}
      </button>
    </form>
  );
}
