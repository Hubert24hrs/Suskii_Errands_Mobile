'use client';

// Payouts the gateway has not answered for a day (ADR-0057). They turn the money alarm red, and
// this is where finance records having looked one up: the payout then leaves the list for a day.
// There is deliberately no "mark paid" or "mark failed": the outcome only ever comes from the
// gateway (ADR-0057, decision 5; RB-04).

import { useEffect, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { isAppError, paymentsRepository } from '@/lib/repositories';
import type { StuckPayout } from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import { MoneyText } from '@/components/MoneyText';
import { StateBlock } from '@/components/StateBlock';
import {
  adminRoles,
  can,
  errorText,
  formatDateTime,
  isSessionError,
  useAdminSession,
} from '../_shared';

const NOTE_MAX = 500;

const cardClass =
  'rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised';
const inputClass =
  'w-full rounded-md border border-outline bg-surface px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark dark:text-ink-dark-primary';
const mutedClass = 'text-body-small text-ink-secondary dark:text-ink-dark-secondary';

function Fact({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <div className="flex flex-wrap items-center gap-sm">
      <span className={mutedClass}>{label}</span>
      <span className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
        {children}
      </span>
    </div>
  );
}

function StuckPayoutCard({
  payout,
  onGone,
}: {
  payout: StuckPayout;
  /** The payout is no longer one to check; the list refreshes and the card goes with it. */
  onGone: (message: string) => void;
}) {
  const router = useRouter();
  const queryClient = useQueryClient();
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // One key per payout, kept across a failed attempt so a retry is the same check, and dropped
  // after success so a check a day later is a new one.
  const key = useRef<string | null>(null);
  const noteId = `stuck-note-${payout.payoutId}`;

  const check = async () => {
    setBusy(true);
    setError(null);
    try {
      key.current ??= newIdempotencyKey();
      await paymentsRepository.checkStuckPayout(payout.payoutId, note.trim(), key.current);
      key.current = null;
      setNote('');
      void queryClient.invalidateQueries({ queryKey: ['payments', 'stuck'] });
    } catch (e) {
      if (isSessionError(e)) {
        router.replace('/sign-in');
      } else if (isAppError(e, 'ERR_ILLEGAL_TRANSITION') || isAppError(e, 'ERR_PAYOUT_NOT_FOUND')) {
        // The gateway answered meanwhile, or the payout is gone: nothing is left to check.
        onGone(errorText(e));
        void queryClient.invalidateQueries({ queryKey: ['payments', 'stuck'] });
      } else {
        setError(errorText(e));
      }
    } finally {
      setBusy(false);
    }
  };

  return (
    <li className={`${cardClass} flex flex-col gap-md`}>
      <div className="flex flex-wrap items-center gap-md">
        <span className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
          <MoneyText amountMinor={payout.amount.amountMinor} currency={payout.amount.currency} />
        </span>
        <span className={mutedClass}>
          {payout.gateway} · {payout.country}
        </span>
      </div>
      <div className="flex flex-col gap-xs">
        <Fact label={dict.payments.stuck.transferId}>
          {payout.transferId ?? '—'}
          {payout.transferId ? (
            <CopyButton
              text={payout.transferId}
              label={dict.common.copy}
              copiedLabel={dict.common.copied}
            />
          ) : null}
        </Fact>
        <Fact label={dict.payments.stuck.reference}>
          {payout.reference ?? '—'}
          {payout.reference ? (
            <CopyButton
              text={payout.reference}
              label={dict.common.copy}
              copiedLabel={dict.common.copied}
            />
          ) : null}
        </Fact>
        <Fact label={dict.payments.stuck.status}>{payout.status}</Fact>
        <Fact label={dict.payments.stuck.waitingSince}>
          {formatDateTime(payout.stuckSince)} ({payout.hoursStuck} {dict.payments.stuck.hours})
        </Fact>
        <Fact label={dict.payments.stuck.lastChecked}>
          {payout.lastCheckedAt
            ? formatDateTime(payout.lastCheckedAt)
            : dict.payments.stuck.neverChecked}
        </Fact>
      </div>
      <div className="flex flex-col gap-xs">
        <label
          htmlFor={noteId}
          className="text-label-large text-ink-primary dark:text-ink-dark-primary"
        >
          {dict.payments.stuck.noteLabel}
        </label>
        <textarea
          id={noteId}
          rows={2}
          maxLength={NOTE_MAX}
          value={note}
          onChange={(e) => setNote(e.target.value)}
          placeholder={dict.payments.stuck.noteHint}
          className={inputClass}
        />
      </div>
      {error ? (
        <p role="alert" className="text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}
      <div>
        <button
          type="button"
          disabled={busy || note.trim() === ''}
          onClick={() => void check()}
          className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
        >
          {dict.payments.stuck.checkCta}
        </button>
      </div>
    </li>
  );
}

export function StuckPayouts() {
  const router = useRouter();
  const sessionQuery = useAdminSession();
  const role = adminRoles(sessionQuery.data);
  // The same roles staff_stuck_payouts and staff_check_stuck_payout allow.
  const mayCheck = role !== undefined && can(role, 'payments.approve');
  const [notice, setNotice] = useState<string | null>(null);

  const stuckQuery = useQuery({
    queryKey: ['payments', 'stuck'],
    queryFn: () => paymentsRepository.listStuckPayouts(),
    enabled: mayCheck,
  });

  useEffect(() => {
    if (stuckQuery.error && isSessionError(stuckQuery.error)) {
      router.replace('/sign-in');
    }
  }, [stuckQuery.error, router]);

  if (!mayCheck) return null;

  return (
    <section aria-labelledby="stuck-payouts-title" className="flex flex-col gap-md">
      <h2
        id="stuck-payouts-title"
        className="text-title-large text-ink-primary dark:text-ink-dark-primary"
      >
        {dict.payments.stuck.title}
      </h2>
      {notice ? (
        <p role="status" className={mutedClass}>
          {notice}
        </p>
      ) : null}
      {stuckQuery.isPending ? (
        <StateBlock variant="loading" />
      ) : stuckQuery.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(stuckQuery.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void stuckQuery.refetch()}
        />
      ) : stuckQuery.data.length === 0 ? (
        <p className={mutedClass}>{dict.payments.stuck.empty}</p>
      ) : (
        <>
          <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
            {dict.payments.stuck.intro}
          </p>
          <ul className="flex flex-col gap-md">
            {stuckQuery.data.map((payout) => (
              <StuckPayoutCard key={payout.payoutId} payout={payout} onGone={setNotice} />
            ))}
          </ul>
        </>
      )}
    </section>
  );
}
