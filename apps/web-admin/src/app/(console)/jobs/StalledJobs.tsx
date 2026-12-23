'use client';

// Paid jobs with no progress for two days (ADR-0056). Any one of them turns the money alarm red,
// and this is where support acts on it: after asking both sides, either record that the job is
// moving (it leaves the list for two days) or put it under review, which opens a dispute that
// another officer decides (OD-77). The two notes are kept apart because they have different
// readers: the first is for staff, the second is the dispute's description for both sides.

import Link from 'next/link';
import { useEffect, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { isAppError, jobsRepository } from '@/lib/repositories';
import type { StalledJob } from '@/mocks/types';
import { StateBlock } from '@/components/StateBlock';
import {
  adminRoles,
  can,
  countryName,
  errorText,
  formatDateTime,
  isSessionError,
  useAdminSession,
} from '../_shared';
import { jobStatusChip } from './_shared';
import { PartyContacts } from './PartyContacts';

const CHECK_NOTE_MAX = 500;
const REVIEW_NOTE_MAX = 2000;

const cardClass =
  'rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised';
const inputClass =
  'w-full rounded-md border border-outline bg-surface px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark dark:text-ink-dark-primary';
const mutedClass = 'text-body-small text-ink-secondary dark:text-ink-dark-secondary';
const labelClass = 'text-label-large text-ink-primary dark:text-ink-dark-primary';
const primaryButton =
  'rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50';
const secondaryButton =
  'rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted';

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

function NoteField({
  id,
  label,
  hint,
  max,
  rows,
  value,
  onChange,
}: {
  id: string;
  label: string;
  hint: string;
  max: number;
  rows: number;
  value: string;
  onChange: (value: string) => void;
}) {
  return (
    <div className="flex flex-col gap-xs">
      <label htmlFor={id} className={labelClass}>
        {label}
      </label>
      <p id={`${id}-hint`} className={mutedClass}>
        {hint}
      </p>
      <textarea
        id={id}
        rows={rows}
        maxLength={max}
        value={value}
        aria-describedby={`${id}-hint`}
        onChange={(e) => onChange(e.target.value)}
        className={inputClass}
      />
    </div>
  );
}

function StalledJobCard({
  job,
  mayReadDisputes,
  onNotice,
}: {
  job: StalledJob;
  /** A support agent cannot read disputes, so after opening one they stay here. */
  mayReadDisputes: boolean;
  onNotice: (message: string) => void;
}) {
  const router = useRouter();
  const queryClient = useQueryClient();
  const [checkNote, setCheckNote] = useState('');
  const [reviewNote, setReviewNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // One key per job and action, kept across a failed attempt so a retry is the same request,
  // and dropped after success so a later check is a new one.
  const checkKey = useRef<string | null>(null);
  const reviewKey = useRef<string | null>(null);

  const run = async (action: () => Promise<void>) => {
    setBusy(true);
    setError(null);
    try {
      await action();
      void queryClient.invalidateQueries({ queryKey: ['jobs'] });
    } catch (e) {
      if (isSessionError(e)) {
        router.replace('/sign-in');
      } else if (
        isAppError(e, 'ERR_ILLEGAL_TRANSITION') ||
        isAppError(e, 'ERR_JOB_NOT_FOUND') ||
        isAppError(e, 'ERR_DISPUTE_ALREADY_OPEN')
      ) {
        // The job moved, left the caller's countries, or is already under review: it no
        // longer belongs on this list.
        onNotice(errorText(e));
        void queryClient.invalidateQueries({ queryKey: ['jobs'] });
      } else if (isAppError(e, 'ERR_PERMISSION_DENIED')) {
        setError(dict.jobs.stalled.denied);
      } else {
        setError(errorText(e));
      }
    } finally {
      setBusy(false);
    }
  };

  const check = () =>
    run(async () => {
      checkKey.current ??= newIdempotencyKey();
      await jobsRepository.checkStalledJob(job.requestId, checkNote.trim(), checkKey.current);
      checkKey.current = null;
      setCheckNote('');
      onNotice(dict.jobs.stalled.checked);
    });

  const openReview = () =>
    run(async () => {
      reviewKey.current ??= newIdempotencyKey();
      const disputeId = await jobsRepository.openStalledJobReview(
        job.requestId,
        reviewNote.trim(),
        reviewKey.current,
      );
      reviewKey.current = null;
      setReviewNote('');
      if (mayReadDisputes) {
        router.push(`/disputes/${disputeId}`);
      } else {
        onNotice(dict.jobs.stalled.reviewOpened);
      }
    });

  return (
    <li className={`${cardClass} flex flex-col gap-md`}>
      <div className="flex flex-wrap items-center gap-md">
        <Link
          href={`/jobs/${job.requestId}`}
          className="text-title-medium text-brand-primary underline-offset-2 transition-colors duration-normal ease-standard hover:underline dark:text-brand-secondary"
        >
          {job.requestId}
        </Link>
        <span className={mutedClass}>{countryName(job.country)}</span>
      </div>
      <div className="flex flex-col gap-xs">
        <Fact label={dict.jobs.stalled.status}>{jobStatusChip(job.status)}</Fact>
        <Fact label={dict.jobs.stalled.stalledSince}>
          {formatDateTime(job.stalledSince)} ({job.hoursStalled} {dict.jobs.stalled.hours})
        </Fact>
        <Fact label={dict.jobs.stalled.lastChecked}>
          {job.lastCheckedAt
            ? formatDateTime(job.lastCheckedAt)
            : dict.jobs.stalled.neverChecked}
        </Fact>
      </div>
      <PartyContacts
        requestId={job.requestId}
        onStale={() => {
          onNotice(dict.jobs.contact.closed);
          void queryClient.invalidateQueries({ queryKey: ['jobs'] });
        }}
      />
      <div className="flex flex-col gap-sm">
        <NoteField
          id={`stalled-check-${job.requestId}`}
          label={dict.jobs.stalled.checkNoteLabel}
          hint={dict.jobs.stalled.checkNoteHint}
          max={CHECK_NOTE_MAX}
          rows={2}
          value={checkNote}
          onChange={setCheckNote}
        />
        <div>
          <button
            type="button"
            disabled={busy || checkNote.trim() === ''}
            onClick={() => void check()}
            className={secondaryButton}
          >
            {dict.jobs.stalled.checkCta}
          </button>
        </div>
      </div>
      <div className="flex flex-col gap-sm">
        <NoteField
          id={`stalled-review-${job.requestId}`}
          label={dict.jobs.stalled.reviewNoteLabel}
          hint={dict.jobs.stalled.reviewNoteHint}
          max={REVIEW_NOTE_MAX}
          rows={3}
          value={reviewNote}
          onChange={setReviewNote}
        />
        <div>
          <button
            type="button"
            disabled={busy || reviewNote.trim() === ''}
            onClick={() => void openReview()}
            className={primaryButton}
          >
            {dict.jobs.stalled.reviewCta}
          </button>
        </div>
      </div>
      {error ? (
        <p role="alert" className="text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}
    </li>
  );
}

export function StalledJobs() {
  const router = useRouter();
  const sessionQuery = useAdminSession();
  const role = adminRoles(sessionQuery.data);
  // The roles staff_stalled_jobs, staff_check_stalled_job and staff_open_dispute allow.
  const mayAct = role !== undefined && can(role, 'jobs.stalled');
  const mayReadDisputes = role !== undefined && can(role, 'disputes.read');
  const [notice, setNotice] = useState<string | null>(null);

  const stalledQuery = useQuery({
    queryKey: ['jobs', 'stalled'],
    queryFn: () => jobsRepository.listStalledJobs(),
    enabled: mayAct,
  });

  useEffect(() => {
    if (stalledQuery.error && isSessionError(stalledQuery.error)) {
      router.replace('/sign-in');
    }
  }, [stalledQuery.error, router]);

  if (!mayAct) return null;

  return (
    <section aria-labelledby="stalled-jobs-title" className="flex flex-col gap-md">
      <h2
        id="stalled-jobs-title"
        className="text-title-large text-ink-primary dark:text-ink-dark-primary"
      >
        {dict.jobs.stalled.title}
      </h2>
      {notice ? (
        <p role="status" className={mutedClass}>
          {notice}
        </p>
      ) : null}
      {stalledQuery.isPending ? (
        <StateBlock variant="loading" />
      ) : stalledQuery.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(stalledQuery.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void stalledQuery.refetch()}
        />
      ) : stalledQuery.data.length === 0 ? (
        <p className={mutedClass}>{dict.jobs.stalled.empty}</p>
      ) : (
        <>
          <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
            {dict.jobs.stalled.intro}
          </p>
          <ul className="flex flex-col gap-md">
            {stalledQuery.data.map((job) => (
              <StalledJobCard
                key={job.requestId}
                job={job}
                mayReadDisputes={mayReadDisputes}
                onNotice={setNotice}
              />
            ))}
          </ul>
        </>
      )}
    </section>
  );
}
