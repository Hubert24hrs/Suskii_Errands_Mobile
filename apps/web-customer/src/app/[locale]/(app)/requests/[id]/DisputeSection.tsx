'use client';

import { useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { disputeRepository } from '@/lib/repositories';
import type { Dispute } from '@/mocks/types';
import { Modal } from '@/components/Modal';
import { StatusChip } from '@/components/StatusChip';
import { errorText, formatDateTime } from '../_shared';
import {
  fill,
  isActive,
  moneyLine,
  outcomeLabel,
  reasonLabel,
  statusLabel,
  statusTone,
} from '../../disputes/_view';

const REASON_KEYS = ['not_delivered', 'damaged', 'late', 'other'] as const;

function DisputeCard({
  dispute,
  locale,
  dict,
  showMoney,
}: {
  dispute: Dispute;
  locale: Locale;
  dict: Dictionary;
  showMoney: boolean;
}) {
  const line = showMoney ? moneyLine(dict, dispute) : undefined;
  return (
    <Link
      href={`/${locale}/disputes/${dispute.id}`}
      data-testid="request-dispute-card"
      className="block rounded-lg border border-outline bg-surface-raised p-xl transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:bg-surface-dark-raised dark:hover:bg-surface-dark-muted"
    >
      <div className="flex flex-wrap items-center justify-between gap-md">
        <p className="text-title-large text-ink-primary dark:text-ink-dark-primary">
          {reasonLabel(dict, dispute.reasonKey)}
        </p>
        <StatusChip
          label={
            dispute.outcome
              ? outcomeLabel(dict, dispute.outcome.resolutionKey)
              : statusLabel(dict, dispute.status)
          }
          tone={statusTone(dispute.status)}
        />
      </div>
      <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
        {fill(dict.disputes.openedOn, { date: formatDateTime(dispute.createdAt) })}
      </p>
      {isActive(dispute) ? (
        <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {dict.disputes.jobCardInDispute}
        </p>
      ) : null}
      {dispute.canSubmitEvidence && dispute.evidenceDueAt ? (
        <p className="mt-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">
          {fill(dict.disputes.evidenceDue, { date: formatDateTime(dispute.evidenceDueAt) })}
        </p>
      ) : null}
      {line ? (
        <p className="mt-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">{line}</p>
      ) : null}
      <p className="mt-sm text-label-large text-brand-primary dark:text-brand-secondary">
        {dict.disputes.viewCta}
      </p>
    </Link>
  );
}

export function DisputeSection({
  jobId,
  locale,
  dict,
  canOpen,
  showMoney = true,
  className = 'mt-xxl',
}: {
  jobId: string;
  locale: Locale;
  dict: Dictionary;
  /** False once the job is past disputing: only an existing dispute is shown. */
  canOpen: boolean;
  /** Off for a worker: what a decision left is the money of the business that sent them. */
  showMoney?: boolean;
  className?: string;
}) {
  const router = useRouter();
  const [dispute, setDispute] = useState<Dispute | undefined>(undefined);
  useEffect(() => disputeRepository.watchDispute(jobId, setDispute), [jobId]);

  const [open, setOpen] = useState(false);
  const [reasonKey, setReasonKey] = useState<string>(REASON_KEYS[0]);
  const [details, setDetails] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // One key per dispute intent; reset when the modal (re)opens or inputs change.
  const [intent, setIntent] = useState<{ key: string; fingerprint: string } | null>(null);

  const submit = async () => {
    const fingerprint = `${reasonKey}|${details}`;
    const current =
      intent && intent.fingerprint === fingerprint
        ? intent
        : { key: newIdempotencyKey(), fingerprint };
    setIntent(current);
    setBusy(true);
    setError(null);
    try {
      const opened = await disputeRepository.openDispute({
        jobId,
        reasonKey,
        details: details.trim() === '' ? undefined : details.trim(),
        idempotencyKey: current.key,
      });
      setIntent(null);
      setOpen(false);
      // Straight to the dispute, where the evidence goes.
      router.push(`/${locale}/disputes/${opened.id}`);
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  };

  if (dispute) {
    return (
      <section className={className}>
        <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">
          {dict.disputes.title}
        </h2>
        <div className="mt-lg">
          <DisputeCard dispute={dispute} locale={locale} dict={dict} showMoney={showMoney} />
        </div>
      </section>
    );
  }

  if (!canOpen) return null;

  return (
    <section className={className}>
      <button
        type="button"
        onClick={() => {
          setError(null);
          setOpen(true);
        }}
        className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
      >
        {dict.disputes.openCta}
      </button>

      <Modal
        open={open}
        onClose={() => setOpen(false)}
        title={dict.disputes.sheet.title}
        closeLabel={dict.common.close}
      >
        <div className="flex flex-col gap-lg">
          <fieldset className="flex flex-col gap-xs">
            <legend className="text-label-large text-ink-primary dark:text-ink-dark-primary">
              {dict.disputes.sheet.reasonLabel}
            </legend>
            {REASON_KEYS.map((key) => (
              <label
                key={key}
                className="flex items-center gap-sm text-body-medium text-ink-primary dark:text-ink-dark-primary"
              >
                <input
                  type="radio"
                  name="dispute-reason"
                  value={key}
                  checked={reasonKey === key}
                  onChange={() => setReasonKey(key)}
                />
                {dict.disputes.sheet.reasons[key]}
              </label>
            ))}
          </fieldset>
          <div className="flex flex-col gap-xs">
            <label
              htmlFor="dispute-details"
              className="text-label-large text-ink-primary dark:text-ink-dark-primary"
            >
              {dict.disputes.sheet.detailsLabel}
            </label>
            <textarea
              id="dispute-details"
              rows={3}
              value={details}
              onChange={(e) => setDetails(e.target.value)}
              className="rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
            />
            <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {dict.disputes.sheet.evidenceHint}
            </p>
          </div>
          {error ? (
            <p role="alert" className="text-body-small text-error dark:text-error-dark">
              {error}
            </p>
          ) : null}
          <button
            type="button"
            disabled={busy}
            onClick={() => void submit()}
            className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
          >
            {dict.disputes.sheet.submitCta}
          </button>
        </div>
      </Modal>
    </section>
  );
}
