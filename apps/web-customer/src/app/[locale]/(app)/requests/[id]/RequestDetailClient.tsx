'use client';

import { useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { doesJob } from '@/lib/jobPeople';
import {
  bootstrapRepository,
  catalogRepository,
  isAppError,
  jobProgressRepository,
  offerRepository,
  requestRepository,
  userRepository,
} from '@/lib/repositories';
import type { JobRequest, JobStatus, Offer } from '@/mocks/types';
import { HelpWithErrand } from '@/components/HelpWithErrand';
import { MoneyText } from '@/components/MoneyText';
import { ReportOrBlock } from '@/components/ReportOrBlock';
import { RequestPhotos } from '@/components/RequestPhotos';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { Timeline } from '@/components/Timeline';
import { VerifiedBadge } from '@/components/VerifiedBadge';
import {
  categoryLabel,
  errorText,
  formatDateTime,
  openPins,
  customerStatusLabel,
  statusTone,
  urgencyLabel,
} from '../_shared';
import { OffersBoard } from './OffersBoard';
import { HandoverPinCard } from './HandoverPinCard';
import { SosButton } from '@/components/SosButton';
import { PROOF_STATES, ProofSection } from './ProofSection';
import { RatingSheet } from './RatingSheet';
import { DisputeSection } from './DisputeSection';
import { CancelRequestButton } from './CancelRequestButton';
import { FLOAT_CARD_STATES, FloatReceiptCard } from './FloatReceiptCard';

const COLLECTING: ReadonlySet<JobStatus> = new Set([
  'published',
  'offers_received',
  'negotiating',
]);

/**
 * The states `cancel_request` accepts, so the Cancel button shows only where it can work. Not
 * `payment_pending`: while a checkout is open the server refuses with ERR_JOB_NOT_CANCELLABLE,
 * and the request is back at `agreed` once that payment fails or its window closes.
 */
const CANCELLABLE: ReadonlySet<JobStatus> = new Set([
  'draft',
  'published',
  'offers_received',
  'negotiating',
  'agreed',
]);

const IN_CONTACT: ReadonlySet<JobStatus> = new Set([
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
  'disputed',
]);

const DISPUTABLE: ReadonlySet<JobStatus> = new Set([
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
  'confirmed',
]);

/** Where a dispute can have taken a job: still frozen, or decided and on to settlement or refund.
 * The card stays, with the outcome, and no second dispute can be opened from here. */
const AFTER_DISPUTE: ReadonlySet<JobStatus> = new Set([
  'disputed',
  'refunded',
  'settlement_pending',
  'settled',
  'closed',
]);

const RATEABLE: ReadonlySet<JobStatus> = new Set(['confirmed', 'settled', 'closed']);

const MILESTONE_LABELS = [
  'published',
  'offersReceived',
  'agreed',
  'paid',
  'inProgress',
  'completedByProvider',
  'confirmed',
] as const;

/** Furthest milestone reached for a progressing status; null when off-flow. */
function milestoneIndex(status: JobStatus): number | null {
  switch (status) {
    case 'published':
      return 0;
    case 'offers_received':
    case 'negotiating':
      return 1;
    case 'agreed':
    case 'payment_pending':
      return 2;
    case 'paid_held':
    case 'assigned':
    case 'en_route':
    case 'arrived':
      return 3;
    case 'in_progress':
      return 4;
    case 'completed_by_provider':
      return 5;
    case 'confirmed':
    case 'settlement_pending':
    case 'settled':
    case 'closed':
      return 6;
    default:
      return null;
  }
}

function SummaryRow({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex flex-wrap justify-between gap-md py-sm">
      <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
        {label}
      </span>
      <span className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
        {value}
      </span>
    </div>
  );
}

/** Who does it, for the customer whose errand it is. Their offer carries the name and whether Suskii has
 * checked their ID, and it is open to nobody else. It is read once: a new visit reads it again. */
function ProviderRow({ job, providerId, dict }: { job: JobRequest; providerId: string; dict: Dictionary }) {
  const [offer, setOffer] = useState<Offer>();
  useEffect(() => {
    let read = false;
    let stop = (): void => undefined;
    stop = offerRepository.watchOffers(job.id, (offers) => {
      if (read) return;
      const theirs = offers.filter((o) => o.providerId === providerId).pop();
      // Without a name their card could not be read, and the next reading asks for it again.
      if (theirs?.providerName === '') return;
      setOffer(theirs);
      read = true;
      stop();
    });
    // The first answer may come before there is anything to stop.
    if (read) stop();
    return () => {
      read = true;
      stop();
    };
  }, [job.id, providerId]);

  if (offer === undefined) return null;
  return (
    <div className="flex flex-wrap justify-between gap-md py-sm">
      <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
        {dict.requests.detail.provider}
      </span>
      <span data-testid="request-provider" className="flex flex-wrap items-center gap-x-sm gap-y-xs">
        <span className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
          {offer.providerName}
        </span>
        {offer.providerVerified ? <VerifiedBadge dict={dict} /> : null}
      </span>
    </div>
  );
}

function DraftPublishSection({
  job,
  locale,
  dict,
}: {
  job: JobRequest;
  locale: Locale;
  dict: Dictionary;
}) {
  // One key for the publish intent; reused on retry, regenerated on success.
  const [key, setKey] = useState(() => newIdempotencyKey());
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [verificationRequired, setVerificationRequired] = useState(false);

  const publish = async () => {
    setBusy(true);
    setError(null);
    try {
      await requestRepository.publishRequest(job.id, key);
      setKey(newIdempotencyKey());
    } catch (e) {
      if (isAppError(e, 'ERR_VERIFICATION_REQUIRED')) {
        setVerificationRequired(true);
      } else {
        setError(errorText(dict, e));
      }
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="mt-xxl">
      {verificationRequired ? (
        <div className="rounded-md border border-warning bg-warning/10 p-lg dark:border-warning-dark dark:bg-warning-dark/20">
          <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {dict.newRequest.verificationRequiredNotice}
          </p>
          <Link
            href={`/${locale}/verify`}
            className="mt-sm inline-block rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
          >
            {dict.verify.title}
          </Link>
        </div>
      ) : (
        <button
          type="button"
          disabled={busy}
          onClick={() => void publish()}
          className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
        >
          {dict.requests.publishCta}
        </button>
      )}
      {error ? (
        <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}
    </section>
  );
}

function ConfirmCompletionSection({ job, dict }: { job: JobRequest; dict: Dictionary }) {
  // One key for the confirm intent; reused on retry, regenerated on success.
  const [key, setKey] = useState(() => newIdempotencyKey());
  const [armed, setArmed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const confirm = async () => {
    setBusy(true);
    setError(null);
    try {
      await jobProgressRepository.confirmCompletion(job.id, key);
      setKey(newIdempotencyKey());
      setArmed(false);
      // Ask for the rating next: the form appears once the job reloads as confirmed (2026-12-10).
      window.setTimeout(() => {
        document.getElementById('rate-job')?.scrollIntoView({ behavior: 'smooth', block: 'center' });
      }, 800);
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="mt-xxl rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised">
      {armed ? (
        <>
          <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {dict.requests.confirmCompletion.warning}
          </p>
          <div className="mt-md flex flex-wrap gap-md">
            <button
              type="button"
              disabled={busy}
              onClick={() => void confirm()}
              className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
            >
              {dict.requests.confirmCompletion.confirm}
            </button>
            <button
              type="button"
              disabled={busy}
              onClick={() => setArmed(false)}
              className="rounded-md border border-outline px-xl py-md text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
            >
              {dict.common.cancel}
            </button>
          </div>
        </>
      ) : (
        <button
          type="button"
          onClick={() => setArmed(true)}
          className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
        >
          {dict.requests.confirmCompletion.cta}
        </button>
      )}
      {error ? (
        <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}
    </section>
  );
}

export function RequestDetailClient({
  locale,
  jobId,
  dict,
}: {
  locale: Locale;
  jobId: string;
  dict: Dictionary;
}) {
  // Baseline fetch (also resolves unknown ids), live updates via watchJob.
  const mineQuery = useQuery({
    queryKey: ['requests', 'mine'],
    queryFn: async () => {
      const [active, history] = await Promise.all([
        requestRepository.getMyActiveJobs(),
        requestRepository.getMyRequestHistory({ limit: 50 }),
      ]);
      return [...active, ...history];
    },
  });
  const [live, setLive] = useState<JobRequest | undefined>(undefined);
  useEffect(() => requestRepository.watchJob(jobId, setLive), [jobId]);
  // Which business the request was placed for, with its PO and on-site contact (2026-12-10).
  const businessQuery = useQuery({
    queryKey: ['requests', jobId, 'business'],
    queryFn: () => requestRepository.getRequestBusinessDetails(jobId),
  });
  const business = businessQuery.data ?? null;

  const categoriesQuery = useQuery({
    queryKey: ['catalog', 'categories'],
    queryFn: () => catalogRepository.getCategories(),
  });
  // When an unanswered goods receipt is approved for the customer.
  const bootstrapQuery = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
  });

  const meQuery = useQuery({
    queryKey: ['user', 'me'],
    queryFn: () => userRepository.getProfile(),
  });

  const job = live ?? mineQuery.data?.find((r) => r.id === jobId);

  // A job I do for somebody else, opened from an old link: the buttons here are the customer's.
  const router = useRouter();
  const forOthers = job !== undefined && doesJob(job, meQuery.data?.id);
  useEffect(() => {
    if (forOthers) router.replace(`/${locale}/provider/jobs/${jobId}`);
  }, [forOthers, router, locale, jobId]);

  if (forOthers || (mineQuery.isPending && live === undefined)) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock variant="loading" />
      </div>
    );
  }
  if (mineQuery.isError && job === undefined) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock
          variant="error"
          errorMessage={errorText(dict, mineQuery.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void mineQuery.refetch()}
        />
      </div>
    );
  }
  if (!job) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock
          variant="empty"
          emptyTitle={dict.notFound.title}
          emptyBody={dict.notFound.body}
        />
        <div className="flex justify-center">
          <Link
            href={`/${locale}/requests`}
            className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
          >
            {dict.common.back}
          </Link>
        </div>
      </div>
    );
  }

  const milestone = milestoneIndex(job.status);
  const allDone = job.status === 'settled' || job.status === 'closed';
  const categories = categoriesQuery.data ?? [];
  const float = job.itemFloat && job.itemFloat.amountMinor > 0 ? job.itemFloat : undefined;
  const pins = openPins(job);

  return (
    <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
      <div className="flex flex-wrap items-center justify-between gap-md">
        <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
          {dict.requests.detail.title}
        </h1>
        <StatusChip label={customerStatusLabel(dict, job.status)} tone={statusTone(job.status)} />
      </div>
      {job.status === 'refunded' ? (
        <p
          className="mt-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary"
          data-testid="request-refund-times"
        >
          {dict.disputes.refundTimes}
        </p>
      ) : null}

      {milestone !== null ? (
        <div className="mt-xxl">
          <Timeline
            steps={MILESTONE_LABELS.map((key, i) => ({
              label: dict.requests.timeline[key],
              state: allDone || i < milestone ? 'done' : i === milestone ? 'current' : 'pending',
            }))}
          />
        </div>
      ) : null}

      <section className="mt-xxl rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised">
        <div className="divide-y divide-outline dark:divide-outline-dark">
          {business?.organizationName ? (
            <SummaryRow label={dict.requests.detail.orderedFor} value={business.organizationName} />
          ) : null}
          {business?.poReference ? (
            <SummaryRow label={dict.requests.detail.poNumber} value={business.poReference} />
          ) : null}
          {business?.costCenter ? (
            <SummaryRow label={dict.requests.detail.costCenter} value={business.costCenter} />
          ) : null}
          {business && (business.onsiteContactName || business.onsiteContactPhone) ? (
            <SummaryRow
              label={dict.requests.detail.onsiteContact}
              value={[business.onsiteContactName, business.onsiteContactPhone].filter(Boolean).join(' · ')}
            />
          ) : null}
          <SummaryRow
            label={dict.newRequest.categoryLabel}
            value={categoryLabel(dict, categories, job.categoryId)}
          />
          {job.providerId !== undefined && meQuery.data?.id === job.customerId ? (
            <ProviderRow job={job} providerId={job.providerId} dict={dict} />
          ) : null}
          <SummaryRow label={dict.requests.detail.pickup} value={job.pickup.label} />
          {job.pickup.landmarkNote ? (
            <SummaryRow
              label={dict.requests.detail.landmark}
              value={job.pickup.landmarkNote}
            />
          ) : null}
          {job.destination ? (
            <SummaryRow
              label={dict.requests.detail.destination}
              value={job.destination.label}
            />
          ) : null}
          <SummaryRow
            label={dict.requests.detail.urgency}
            value={urgencyLabel(dict, job.urgency)}
          />
          {job.scheduledAt ? (
            <SummaryRow
              label={dict.requests.detail.schedule}
              value={formatDateTime(job.scheduledAt)}
            />
          ) : null}
          {job.preferredPrice ? (
            <div className="flex flex-wrap justify-between gap-md py-sm">
              <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
                {dict.requests.detail.preferredPrice}
              </span>
              <MoneyText
                amountMinor={job.preferredPrice.amountMinor}
                currency={job.preferredPrice.currency}
                className="text-body-medium text-ink-primary dark:text-ink-dark-primary"
              />
            </div>
          ) : null}
          {job.agreedPrice ? (
            <div className="flex flex-wrap justify-between gap-md py-sm">
              <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
                {dict.requests.detail.agreedPrice}
              </span>
              <MoneyText
                amountMinor={job.agreedPrice.amountMinor}
                currency={job.agreedPrice.currency}
                className="text-body-medium font-semibold text-ink-primary dark:text-ink-dark-primary"
              />
            </div>
          ) : null}
          {job.itemFloat ? (
            <div className="flex flex-wrap justify-between gap-md py-sm">
              <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
                {dict.requests.detail.itemFloat}
              </span>
              <MoneyText
                amountMinor={job.itemFloat.amountMinor}
                currency={job.itemFloat.currency}
                className="text-body-medium text-ink-primary dark:text-ink-dark-primary"
              />
            </div>
          ) : null}
          {job.declaredValue ? (
            <div className="flex flex-wrap justify-between gap-md py-sm">
              <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
                {dict.requests.detail.declaredValue}
              </span>
              <MoneyText
                amountMinor={job.declaredValue.amountMinor}
                currency={job.declaredValue.currency}
                className="text-body-medium text-ink-primary dark:text-ink-dark-primary"
              />
            </div>
          ) : null}
        </div>

        <div className="mt-lg">
          <p className="text-label-large text-ink-secondary dark:text-ink-dark-secondary">
            {dict.requests.detail.description}
          </p>
          <p className="mt-xs text-body-large text-ink-primary dark:text-ink-dark-primary">
            {job.description}
          </p>
        </div>

        <RequestPhotos paths={job.mediaPaths} dict={dict} className="mt-lg" />
      </section>

      {job.status === 'draft' ? (
        <DraftPublishSection job={job} locale={locale} dict={dict} />
      ) : null}

      {COLLECTING.has(job.status) ? <OffersBoard job={job} dict={dict} /> : null}

      {job.status === 'agreed' || job.status === 'payment_pending' ? (
        <section className="mt-xxl">
          <Link
            href={`/${locale}/requests/${job.id}/pay`}
            className="inline-block rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
          >
            {dict.payment.payCta}
          </Link>
          <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
            {dict.payment.heldNote}
          </p>
        </section>
      ) : null}

      <section className="mt-xxl flex flex-wrap gap-md empty:hidden">
        {IN_CONTACT.has(job.status) ? (
          <Link
            href={`/${locale}/requests/${job.id}/chat`}
            className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
          >
            {dict.chat.title}
          </Link>
        ) : null}
        {IN_CONTACT.has(job.status) && job.status !== 'disputed' ? (
          <Link
            href={`/${locale}/requests/${job.id}/track`}
            className="rounded-md border border-outline px-xl py-md text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
          >
            {dict.tracking.title}
          </Link>
        ) : null}
        <SosButton job={job} dict={dict} />
      </section>

      {pins.length > 0 ? (
        <div className="mt-xxl">
          <HandoverPinCard jobId={job.id} kinds={pins} dict={dict} />
        </div>
      ) : null}

      {PROOF_STATES.has(job.status) ? <ProofSection jobId={job.id} dict={dict} /> : null}

      {float && (FLOAT_CARD_STATES.has(job.status) || job.floatTopUp || job.floatReceipt) ? (
        <FloatReceiptCard
          job={job}
          float={float}
          locale={locale}
          dict={dict}
          autoApproveHours={bootstrapQuery.data?.floatAutoApproveHours}
          onUpdated={setLive}
        />
      ) : null}

      {job.status === 'completed_by_provider' ? (
        <ConfirmCompletionSection job={job} dict={dict} />
      ) : null}

      {RATEABLE.has(job.status) ? (
        <section id="rate-job" className="mt-xxl">
          <div className="mt-lg">
            <RatingSheet jobId={job.id} dict={dict} />
          </div>
        </section>
      ) : null}

      {DISPUTABLE.has(job.status) || AFTER_DISPUTE.has(job.status) ? (
        <DisputeSection
          jobId={job.id}
          locale={locale}
          dict={dict}
          canOpen={DISPUTABLE.has(job.status)}
        />
      ) : null}

      {CANCELLABLE.has(job.status) ? (
        <section className="mt-xxl">
          <CancelRequestButton jobId={job.id} dict={dict} />
        </section>
      ) : null}

      {job.status !== 'draft' ? (
        <HelpWithErrand
          job={job}
          service={categoryLabel(dict, categories, job.categoryId)}
          locale={locale}
          dict={dict}
          className="mt-xxl"
        />
      ) : null}
      <ReportOrBlock job={job} dict={dict} className="mt-xl" />
    </div>
  );
}
