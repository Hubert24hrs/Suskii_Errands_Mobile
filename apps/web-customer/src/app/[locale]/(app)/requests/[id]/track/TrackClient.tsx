'use client';

import { useEffect, useState } from 'react';
import Link from 'next/link';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { requestRepository, safetyRepository, trackingRepository } from '@/lib/repositories';
import { TRIP_SHARE_STATUSES } from '@/lib/sharedTrip';
import type { JobRequest, JobStatus, LivePosition, TripShare } from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import { WhenSwitchedOn } from '@/components/FeatureSwitch';
import { PositionAge } from '@/components/PositionAge';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { SosButton } from '@/components/SosButton';
import { TripMap, TripPlot, type TripPlaces } from '@/components/TripMap';
import { errorText, customerStatusLabel, formatDateTime, statusTone } from '../../_shared';

/** States in which a job is in contact and live tracking makes sense. */
const TRACKABLE: ReadonlySet<JobStatus> = new Set([
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
]);

/** When the server gives the provider's position to the people on the job. */
const ON_THE_MOVE: ReadonlySet<JobStatus> = new Set(['en_route', 'arrived', 'in_progress']);

/** Baseline fetch (resolves unknown ids) + live updates via watchJob. */
function useJob(jobId: string) {
  const query = useQuery({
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
  return { query, job: live ?? query.data?.find((r) => r.id === jobId) };
}

/**
 * Share live trip, behind the `trip_share` switch (lib/featureSwitches.ts). The link opens
 * app/[locale]/trip for anybody who has it, without an account, so it can also be stopped: one
 * made before stays here when `canShare` has ended.
 */
function TripShareSection({ jobId, canShare, dict }: { jobId: string; canShare: boolean; dict: Dictionary }) {
  // One idempotency key per trip-share intent; regenerated after success.
  const [shareKey, setShareKey] = useState(() => newIdempotencyKey());
  const [share, setShare] = useState<TripShare | undefined>(undefined);
  const [shareBusy, setShareBusy] = useState(false);
  const [shareError, setShareError] = useState<string | null>(null);
  const [stopped, setStopped] = useState(false);

  const stopShare = async (id: string) => {
    setShareBusy(true);
    setShareError(null);
    try {
      await safetyRepository.stopTripShare(id);
      setShare(undefined);
      setStopped(true);
    } catch (e) {
      setShareError(errorText(dict, e));
    } finally {
      setShareBusy(false);
    }
  };

  const createShare = async () => {
    setShareBusy(true);
    setShareError(null);
    setStopped(false);
    try {
      const result = await safetyRepository.createTripShareLink(jobId, shareKey);
      setShare(result);
      setShareKey(newIdempotencyKey());
    } catch (e) {
      setShareError(errorText(dict, e));
    } finally {
      setShareBusy(false);
    }
  };

  if (!share && !canShare && !stopped && shareError === null) return null;
  return (
    <section className="mt-xxl rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised">
      {share ? (
        <>
          <div className="flex flex-wrap items-center gap-md">
            <span className="min-w-0 flex-1 truncate text-body-medium text-ink-primary dark:text-ink-dark-primary">
              {share.url}
            </span>
            <CopyButton
              text={share.url}
              label={dict.tracking.copyLink}
              copiedLabel={dict.tracking.linkCopied}
            />
            <button
              type="button"
              disabled={shareBusy}
              onClick={() => void stopShare(share.id)}
              className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
            >
              {dict.tracking.stopSharing}
            </button>
          </div>
          {/* The lifetime is the server's (remote config, 5 to 240 minutes), so it is read from
              the link rather than written into the text. */}
          {Number.isNaN(share.expiresAt.getTime()) ? null : (
            <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {dict.tracking.linkExpires.replace('{time}', formatDateTime(share.expiresAt))}
            </p>
          )}
        </>
      ) : canShare ? (
        <button
          type="button"
          disabled={shareBusy}
          onClick={() => void createShare()}
          className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
        >
          {dict.tracking.shareTrip}
        </button>
      ) : null}
      {stopped ? (
        <p role="status" className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {dict.tracking.sharingStopped}
        </p>
      ) : share || canShare ? (
        <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {dict.tracking.shareHint}
        </p>
      ) : null}
      {shareError ? (
        <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
          {shareError}
        </p>
      ) : null}
    </section>
  );
}

function ErrandMap({ job, position, dict }: { job: JobRequest; position?: LivePosition; dict: Dictionary }) {
  const places: TripPlaces = {
    pickup: job.pickup.point,
    destination: job.destination?.point,
    provider: position?.point,
  };
  if (!places.pickup && !places.destination && !places.provider) return null;
  return (
    <TripMap
      places={places}
      dict={dict}
      fallback={
        <>
          <TripPlot places={places} dict={dict} />
          <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
            {dict.tracking.noMapNote}
          </p>
        </>
      }
    />
  );
}

export function TrackClient({
  locale,
  jobId,
  dict,
}: {
  locale: Locale;
  jobId: string;
  dict: Dictionary;
}) {
  const { query, job } = useJob(jobId);

  const active = job !== undefined && TRACKABLE.has(job.status);

  const onTheMove = job !== undefined && ON_THE_MOVE.has(job.status);

  const [position, setPosition] = useState<LivePosition | undefined>(undefined);
  useEffect(() => {
    setPosition(undefined);
    if (!onTheMove) return;
    return trackingRepository.watchProviderLocation(jobId, setPosition);
  }, [onTheMove, jobId]);

  if (query.isPending && job === undefined) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock variant="loading" />
      </div>
    );
  }
  if (query.isError && job === undefined) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock
          variant="error"
          errorMessage={errorText(dict, query.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void query.refetch()}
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

  return (
    <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
      <div className="flex flex-wrap items-center justify-between gap-md">
        <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
          {dict.tracking.title}
        </h1>
        <div className="flex items-center gap-md">
          <StatusChip label={customerStatusLabel(dict, job.status)} tone={statusTone(job.status)} />
          <SosButton job={job} dict={dict} />
        </div>
      </div>

      {active ? (
        <>
          <p className="mt-md text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
            {dict.tracking.liveHint}
          </p>
          <div className="mt-xxl">
            <ErrandMap job={job} position={position} dict={dict} />
          </div>
          <p className="mt-md text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {position ? (
              <PositionAge at={position.at} dict={dict} />
            ) : onTheMove ? (
              dict.tracking.waiting
            ) : job.status === 'completed_by_provider' ? (
              dict.tracking.done
            ) : (
              dict.tracking.notYet
            )}
          </p>
          <WhenSwitchedOn feature="trip_share">
            <TripShareSection jobId={jobId} canShare={TRIP_SHARE_STATUSES.has(job.status)} dict={dict} />
          </WhenSwitchedOn>
        </>
      ) : (
        <div className="mt-xxl">
          <StateBlock
            variant="empty"
            emptyTitle={dict.tracking.title}
            emptyBody={dict.tracking.notLiveBody}
          />
          <div className="flex justify-center">
            <Link
              href={`/${locale}/requests/${job.id}`}
              className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
            >
              {dict.common.back}
            </Link>
          </div>
        </div>
      )}
    </div>
  );
}
