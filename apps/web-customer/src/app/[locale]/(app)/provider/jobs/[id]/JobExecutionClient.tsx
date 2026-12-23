'use client';

import Link from 'next/link';
import { useEffect, useRef, useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import {
  ErrorCodes,
  bootstrapRepository,
  catalogRepository,
  isAppError,
  mediaUploadRepository,
  providerJobRepository,
  providerRepository,
  requestRepository,
  userRepository,
} from '@/lib/repositories';
import { newIdempotencyKey } from '@/lib/idempotency';
import { bucketAccepts, prepareDocumentForUpload } from '@/lib/imageUpload';
import { wasGivenJob } from '@/lib/jobPeople';
import { mapDirectionsUrl } from '@/lib/mapLinks';
import type { GeoPoint, HandoverPinKind, JobRequest, JobStatus, ProofKind } from '@/mocks/types';
import { formatBpsPercent } from '@/lib/money';
import { HelpWithErrand } from '@/components/HelpWithErrand';
import { MapLink } from '@/components/MapLink';
import { Modal } from '@/components/Modal';
import { MoneyText } from '@/components/MoneyText';
import { ReportOrBlock } from '@/components/ReportOrBlock';
import { RequestPhotos } from '@/components/RequestPhotos';
import { SosButton } from '@/components/SosButton';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import {
  Notice,
  ProviderPage,
  btnPrimary,
  btnSecondary,
  card,
  categoryLabel,
  errorText,
  fill,
  formatDateTime,
  inputClass,
  mutedText,
  pageTitle,
  sectionTitle,
  statusLabel,
  statusTone,
  urgencyLabel,
} from '../../_shared';
import { DisputeSection } from '../../../requests/[id]/DisputeSection';
import { UnpaidJobPage } from '../UnpaidJob';
import {
  FLOAT_STATES,
  ProviderFloatSection,
  canDisputeGoods,
  floatReceiptOutstanding,
} from './ProviderFloatSection';

/** Why arrival is marked without a position at the pickup. A dispute reads the reason, so each of the
 * two cases offers only what can be true in it. */
const NO_POSITION_REASONS = ['gps_unavailable', 'customer_moved', 'building_access'] as const;
const TOO_FAR_REASONS = ['outside_geofence', 'customer_moved', 'building_access'] as const;
type ArrivalReason = (typeof NO_POSITION_REASONS | typeof TOO_FAR_REASONS)[number];

/** When the customer can follow whoever does the job, as `get_shared_trip` and the app have it. */
const LIVE_STATUSES: ReadonlySet<string> = new Set(['en_route', 'arrived', 'in_progress']);

/** What `requests_require_proofs` still counts as missing before the job can be marked complete. */
function missingProofs(required: [ProofKind, number][], proofs: { kind: ProofKind }[]): [ProofKind, number][] {
  return required
    .map(([kind, count]): [ProofKind, number] => [kind, count - proofs.filter((p) => p.kind === kind).length])
    .filter(([, count]) => count > 0);
}

function currentPosition(): Promise<{ point: GeoPoint; accuracy?: number } | undefined> {
  return new Promise((resolve) => {
    if (typeof navigator === 'undefined' || !navigator.geolocation) return resolve(undefined);
    navigator.geolocation.getCurrentPosition(
      (p) => resolve({ point: { latitude: p.coords.latitude, longitude: p.coords.longitude }, accuracy: p.coords.accuracy }),
      () => resolve(undefined),
      { enableHighAccuracy: true, timeout: 10_000, maximumAge: 30_000 },
    );
  });
}

export function JobExecutionClient({ locale, jobId, dict }: { locale: Locale; jobId: string; dict: Dictionary }) {
  const t = dict.provider.execution;
  const queryClient = useQueryClient();
  const [job, setJob] = useState<JobRequest | undefined>(undefined);
  const [unreadable, setUnreadable] = useState(false);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ text: string; tone: 'success' | 'error' }>();
  // Asked while there is no position at the pickup: none at all, or the one the server refused.
  const [unmatched, setUnmatched] = useState<{ location?: GeoPoint }>();
  const [reason, setReason] = useState<ArrivalReason>();
  // One key per intent, kept across retries of that intent.
  const keys = useRef<Record<string, string>>({});
  const keyFor = (intent: string) => (keys.current[intent] ??= newIdempotencyKey());

  useEffect(() => requestRepository.watchJob(jobId, setJob, () => setUnreadable(true)), [jobId]);
  const categories = useQuery({ queryKey: ['catalog', 'categories'], queryFn: () => catalogRepository.getCategories() });
  const executing = job?.status === 'in_progress' || job?.status === 'completed_by_provider';
  const proofs = useQuery({
    queryKey: ['provider', 'proofs', jobId],
    queryFn: () => providerJobRepository.getProofs(jobId),
    enabled: executing,
  });

  const category = categories.data?.find((c) => c.id === job?.categoryId);
  const requiredProofs = Object.entries(category?.proofRequirements ?? {}) as [ProofKind, number][];
  // A service staff switched off is not in the list, while the server still asks for its proofs on
  // the errands that carry on: every kind can be added then.
  const proofKinds: ProofKind[] =
    requiredProofs.length > 0
      ? requiredProofs.map(([kind]) => kind)
      : categories.data && !category
        ? ['photo', 'receipt', 'signature']
        : ['photo'];
  // Not until both lists are here: a proof already added would read as missing.
  const missing = categories.data && proofs.data ? missingProofs(requiredProofs, proofs.data) : undefined;

  const me = useQuery({ queryKey: ['user', 'me'], queryFn: () => userRepository.getProfile() }).data?.id;
  // A worker is told whose money it is instead: "You receive" would be untrue (V4).
  const given = job !== undefined && wasGivenJob(job, me);

  // The provider's side of the job's money: the price, the commission and
  // what they receive. The customer's service charge is never part of it.
  const earnings = useQuery({
    queryKey: ['provider', 'earnings', jobId],
    queryFn: async () => (await providerRepository.getJobEarnings([jobId]))[0] ?? null,
    enabled: job !== undefined && me !== undefined && !given,
  });

  const sharing = useLiveLocation(job, me, t);
  // When an unanswered goods receipt is approved for the customer.
  const bootstrap = useQuery({ queryKey: ['bootstrap'], queryFn: () => bootstrapRepository.getBootstrap() });

  async function transition(target: JobStatus, extra: { location?: GeoPoint; reasonCode?: string } = {}) {
    const intent = `status:${target}:${extra.reasonCode ?? ''}`;
    setBusy(true);
    setNotice(undefined);
    try {
      const updated = await providerJobRepository.requestStatusChange(jobId, target, {
        idempotencyKey: keyFor(intent),
        ...extra,
      });
      delete keys.current[intent];
      setJob(updated);
      setUnmatched(undefined);
      await queryClient.invalidateQueries({ queryKey: ['provider'] });
    } catch (error) {
      if (target === 'arrived' && isAppError(error, ErrorCodes.notAtPickup)) {
        askForReason(extra.location);
      } else if (isAppError(error, ErrorCodes.proofRequired) && error.details === 'float_receipt') {
        // requests_require_float_receipt: the goods receipt comes before completion.
        setNotice({ text: t.float.completeFirst, tone: 'error' });
      } else if (
        isAppError(error, ErrorCodes.proofRequired) &&
        error.details === undefined &&
        job?.destination &&
        missing?.length === 0
      ) {
        // The PIN of the delivery is the one refusal the server sends without saying what it misses.
        setNotice({ text: t.deliveryPinFirst, tone: 'error' });
      } else {
        setNotice({ text: errorText(dict, error), tone: 'error' });
      }
    } finally {
      setBusy(false);
    }
  }

  function askForReason(location?: GeoPoint) {
    setReason(location ? undefined : 'gps_unavailable');
    setUnmatched({ location });
  }

  async function arrive() {
    // Finding the position can take ten seconds, and the button shows that it was pressed.
    setBusy(true);
    const fix = await currentPosition();
    if (!fix) {
      setBusy(false);
      askForReason();
      return;
    }
    await transition('arrived', { location: fix.point });
  }

  if (job === undefined) {
    return (
      <ProviderPage locale={locale} dict={dict}>
        {unreadable ? <UnpaidJobPage jobId={jobId} locale={locale} dict={dict} /> : <StateBlock variant="loading" />}
      </ProviderPage>
    );
  }

  // Shown only once the server has set the commission, which it does when
  // the customer starts paying. No row, no block.
  const earned = earnings.data;
  const take =
    earned?.commission && earned.net && earned.commissionRateBps !== undefined
      ? {
          price: earned.price,
          commission: earned.commission,
          net: earned.net,
          rateBps: earned.commissionRateBps,
          disputeAdjustment: earned.disputeAdjustment,
        }
      : undefined;

  // The goods money, while the job runs and afterwards until the receipt is settled. Not before the
  // page knows who reads it: what it says depends on whose money it is.
  const float = job.itemFloat && job.itemFloat.amountMinor > 0 ? job.itemFloat : undefined;
  const floatSection =
    float && me !== undefined && FLOAT_STATES.has(job.status) ? (
      <ProviderFloatSection
        job={job}
        float={float}
        dict={dict}
        given={given}
        autoApproveHours={bootstrap.data?.floatAutoApproveHours}
        topUpMaxBps={bootstrap.data?.floatTopUpMaxBps}
        onUpdated={(updated) => {
          setNotice(undefined);
          setJob(updated);
        }}
      />
    ) : null;

  return (
    <ProviderPage locale={locale} dict={dict}>
      <div className="flex flex-wrap items-center justify-between gap-md">
        <h1 className={pageTitle}>{categoryLabel(dict, categories.data ?? [], job.categoryId)}</h1>
        <StatusChip label={statusLabel(dict, job.status)} tone={statusTone(job.status)} />
      </div>
      <Link href={`/${locale}/provider/jobs`} className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary">
        {t.back}
      </Link>

      <section className={`${card} flex flex-col gap-md`}>
        <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">{job.description}</p>
        <dl className="grid grid-cols-[auto_1fr] gap-x-lg gap-y-xs text-body-medium">
          <dt className={mutedText}>{dict.requests.detail.pickup}</dt>
          <dd className="flex flex-col text-ink-primary dark:text-ink-dark-primary">
            {job.pickup.label}
            {job.pickup.point ? (
              <MapLink
                href={mapDirectionsUrl(job.pickup.point)}
                label={t.openInGoogleMaps}
                place={dict.requests.detail.pickup}
              />
            ) : null}
          </dd>
          {job.pickup.landmarkNote ? (
            <>
              <dt className={mutedText}>{dict.requests.detail.landmark}</dt>
              <dd className="text-ink-primary dark:text-ink-dark-primary">{job.pickup.landmarkNote}</dd>
            </>
          ) : null}
          {job.destination ? (
            <>
              <dt className={mutedText}>{dict.requests.detail.destination}</dt>
              <dd className="flex flex-col text-ink-primary dark:text-ink-dark-primary">
                {job.destination.label}
                {job.destination.point ? (
                  <MapLink
                    href={mapDirectionsUrl(job.destination.point)}
                    label={t.openInGoogleMaps}
                    place={dict.requests.detail.destination}
                  />
                ) : null}
              </dd>
            </>
          ) : null}
          <BusinessRows jobId={job.id} dict={dict} />
          <dt className={mutedText}>{dict.requests.detail.urgency}</dt>
          <dd className="text-ink-primary dark:text-ink-dark-primary">{urgencyLabel(dict, job.urgency)}</dd>
          {job.scheduledAt ? (
            <>
              <dt className={mutedText}>{dict.requests.detail.schedule}</dt>
              <dd className="text-ink-primary dark:text-ink-dark-primary">{formatDateTime(job.scheduledAt)}</dd>
            </>
          ) : null}
          {job.itemFloat ? (
            <>
              <dt className={mutedText}>{dict.requests.detail.itemFloat}</dt>
              <dd>
                <MoneyText amountMinor={job.itemFloat.amountMinor} currency={job.itemFloat.currency} />
              </dd>
            </>
          ) : null}
          {take ? (
            <>
              <dt className={mutedText}>{t.earningsPrice}</dt>
              <dd data-testid="job-earnings-price">
                <MoneyText amountMinor={take.price.amountMinor} currency={take.price.currency} />
              </dd>
              {take.disputeAdjustment ? (
                <>
                  {/* After a split the commission is on the part kept, so this line is what
                      makes price, commission and net add up. */}
                  <dt className={mutedText}>{t.disputeRefund}</dt>
                  <dd data-testid="job-earnings-dispute-refund">
                    <MoneyText
                      amountMinor={-take.disputeAdjustment.amountMinor}
                      currency={take.disputeAdjustment.currency}
                    />
                  </dd>
                </>
              ) : null}
              <dt className={mutedText}>{fill(t.commission, { percent: formatBpsPercent(take.rateBps) })}</dt>
              <dd data-testid="job-earnings-commission">
                <MoneyText amountMinor={-take.commission.amountMinor} currency={take.commission.currency} />
              </dd>
              <dt className={mutedText}>{t.youReceive}</dt>
              <dd data-testid="job-earnings-net">
                <MoneyText
                  amountMinor={take.net.amountMinor}
                  currency={take.net.currency}
                  className="font-semibold text-ink-primary dark:text-ink-dark-primary"
                />
              </dd>
            </>
          ) : job.agreedPrice && me !== undefined && !given ? (
            <>
              <dt className={mutedText}>{t.agreedPrice}</dt>
              <dd>
                <MoneyText amountMinor={job.agreedPrice.amountMinor} currency={job.agreedPrice.currency} />
              </dd>
            </>
          ) : null}
        </dl>
        {given ? (
          <p data-testid="job-given" className={mutedText}>
            {t.givenToYou}
          </p>
        ) : null}
        <RequestPhotos paths={job.mediaPaths} dict={dict} />
        <div className="flex flex-wrap items-center gap-md">
          <Link href={`/${locale}/provider/jobs/${job.id}/chat`} className={btnSecondary}>
            {t.chat}
          </Link>
          <SosButton job={job} dict={dict} />
        </div>
      </section>

      <section className="flex flex-col gap-md" data-testid="job-actions">
        {sharing ? (
          <p data-testid="job-sharing" className={mutedText}>
            {sharing}
          </p>
        ) : null}
        {job.status === 'paid_held' || job.status === 'assigned' ? (
          <button type="button" data-testid="job-start" disabled={busy} onClick={() => void transition('en_route')} className={btnPrimary}>
            {t.startJourney}
          </button>
        ) : null}

        {job.status === 'en_route' ? (
          <div className="flex flex-col gap-sm">
            <button type="button" data-testid="job-arrived" disabled={busy} onClick={() => void arrive()} className={btnPrimary}>
              {t.arrived}
            </button>
            <p className={mutedText}>{t.arrivalNote}</p>
          </div>
        ) : null}

        {job.status === 'arrived' ? (
          <PinForm jobId={job.id} kind="pickup" dict={dict} />
        ) : null}

        {executing ? (
          <div className="flex flex-col gap-lg">
            <ProofSection
              jobId={job.id}
              kinds={proofKinds}
              missing={missing ?? []}
              goodsMoney={float !== undefined}
              dict={dict}
              proofs={proofs.data ?? []}
              onAdded={() => {
                setNotice(undefined);
                void proofs.refetch();
              }}
              editable={job.status === 'in_progress'}
            />
            {job.status === 'in_progress' && job.destination ? (
              <PinForm jobId={job.id} kind="delivery" dict={dict} onVerified={() => setNotice(undefined)} />
            ) : null}
            {floatSection}
            {job.status === 'in_progress' ? (
              <div className="flex flex-col gap-sm">
                {floatReceiptOutstanding(job) ? <p className={mutedText}>{t.float.completeFirst}</p> : null}
                <button
                  type="button"
                  data-testid="job-complete"
                  disabled={busy}
                  onClick={() => void transition('completed_by_provider')}
                  className={btnPrimary}
                >
                  {t.markComplete}
                </button>
              </div>
            ) : (
              <p className={`${card} text-body-medium`}>{t.waitingConfirm}</p>
            )}
          </div>
        ) : null}

        {['confirmed', 'settlement_pending', 'settled', 'closed'].includes(job.status) ? (
          <p className={`${card} text-body-medium`}>{t.done}</p>
        ) : null}
        {executing ? null : floatSection}

        {unmatched ? null : <Notice text={notice?.text} tone={notice?.tone} />}
      </section>

      <DisputeSection
        jobId={job.id}
        locale={locale}
        dict={dict}
        canOpen={canDisputeGoods(job)}
        className=""
      />

      <Modal
        open={unmatched !== undefined}
        onClose={() => setUnmatched(undefined)}
        title={unmatched?.location ? t.tooFarTitle : t.manualTitle}
        closeLabel={dict.common.close}
      >
        <div className="flex flex-col gap-md">
          <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {unmatched?.location ? t.tooFarBody : t.manualBody}
          </p>
          <fieldset
            aria-label={unmatched?.location ? t.tooFarTitle : t.manualTitle}
            className="flex flex-col gap-sm"
          >
            {(unmatched?.location ? TOO_FAR_REASONS : NO_POSITION_REASONS).map((code) => (
              <label key={code} className="flex items-center gap-sm text-body-medium">
                <input type="radio" name="arrival-reason" checked={reason === code} onChange={() => setReason(code)} />
                {t.reasons[code]}
              </label>
            ))}
          </fieldset>
          <button
            type="button"
            data-testid="job-arrived-manual"
            disabled={busy || reason === undefined}
            onClick={() => void transition('arrived', { location: unmatched?.location, reasonCode: reason })}
            className={btnPrimary}
          >
            {t.confirmArrival}
          </button>
          <Notice text={notice?.text} tone={notice?.tone} />
        </div>
      </Modal>

      <HelpWithErrand
        job={job}
        service={categoryLabel(dict, categories.data ?? [], job.categoryId)}
        locale={locale}
        dict={dict}
      />
      <ReportOrBlock job={job} dict={dict} />
    </ProviderPage>
  );
}

/** Who to ask for on site, and what a business wants quoted: the server lets the provider read
 * them once the job is paid for. Nothing for what was left out, or could not be read. */
function BusinessRows({ jobId, dict }: { jobId: string; dict: Dictionary }) {
  const details = useQuery({
    queryKey: ['requests', jobId, 'business'],
    queryFn: () => requestRepository.getRequestBusinessDetails(jobId),
  }).data;
  if (!details) return null;
  const d = dict.requests.detail;
  const { onsiteContactName: name, onsiteContactPhone: phone, poReference, costCenter } = details;
  const value = 'text-ink-primary dark:text-ink-dark-primary';
  return (
    <>
      {name || phone ? (
        <>
          <dt className={mutedText}>{d.onsiteContact}</dt>
          <dd className={`flex flex-col ${value}`}>
            {name ? fill(dict.provider.execution.askFor, { name }) : null}
            {phone ? (
              <a
                href={`tel:${phone}`}
                className="w-fit text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
              >
                {fill(dict.provider.execution.callNumber, { number: phone })}
              </a>
            ) : null}
          </dd>
        </>
      ) : null}
      {poReference ? (
        <>
          <dt className={mutedText}>{d.poNumber}</dt>
          <dd className={value}>{poReference}</dd>
        </>
      ) : null}
      {costCenter ? (
        <>
          <dt className={mutedText}>{d.costCenter}</dt>
          <dd className={value}>{costCenter}</dd>
        </>
      ) : null}
    </>
  );
}

/**
 * From setting off until the work is done, the provider's position goes to the customer's map
 * (ADR-0009). Only of the person who does the job: a business owner may look at one they handed to a
 * worker.
 */
function useLiveLocation(
  job: JobRequest | undefined,
  me: string | undefined,
  t: Dictionary['provider']['execution'],
): string | undefined {
  const [state, setState] = useState<'idle' | 'sharing' | 'off'>('idle');
  const live =
    job !== undefined &&
    LIVE_STATUSES.has(job.status) &&
    me !== undefined &&
    (job.workerId ?? job.providerId) === me;
  const jobId = job?.id;
  useEffect(() => {
    if (!live || !jobId || typeof navigator === 'undefined' || !navigator.geolocation) return;
    let last = 0;
    const watch = navigator.geolocation.watchPosition(
      (p) => {
        setState('sharing');
        const now = Date.now();
        if (now - last < 5_000) return;
        last = now;
        void providerJobRepository
          .publishProviderLocation(jobId, { latitude: p.coords.latitude, longitude: p.coords.longitude }, p.coords.accuracy)
          .catch(() => undefined);
      },
      () => setState('off'),
      { enableHighAccuracy: true, maximumAge: 5_000 },
    );
    return () => navigator.geolocation.clearWatch(watch);
  }, [live, jobId]);
  if (!live) return undefined;
  return state === 'sharing' ? t.sharingLocation : state === 'off' ? t.locationOff : undefined;
}

/** A verified pickup PIN moves the job to in progress; the job watch picks that up. */
function PinForm({
  jobId,
  kind,
  dict,
  onVerified,
}: {
  jobId: string;
  kind: HandoverPinKind;
  dict: Dictionary;
  onVerified?: () => void;
}) {
  const t = dict.provider.execution;
  const [pin, setPin] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ text: string; tone: 'success' | 'error' }>();
  // A retry of the same PIN replays the earlier answer without spending an attempt.
  const keys = useRef<Record<string, string>>({});

  async function verify() {
    setBusy(true);
    setNotice(undefined);
    const key = (keys.current[pin] ??= newIdempotencyKey());
    try {
      const result = await providerJobRepository.verifyHandoverPin(jobId, pin, kind, key);
      if (result.verified) {
        setNotice({ text: t.pinVerified, tone: 'success' });
        onVerified?.();
      } else {
        const left = result.attemptsRemaining;
        const text =
          left === 0
            ? dict.errors.ERR_PIN_ATTEMPTS_EXCEEDED
            : left === 1
              ? t.pinWrongLast
              : fill(t.pinWrong, { count: left });
        setNotice({ text, tone: 'error' });
      }
    } catch (error) {
      setNotice({ text: errorText(dict, error), tone: 'error' });
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className={`${card} flex flex-col gap-sm`} data-testid={`pin-${kind}`}>
      <span className={sectionTitle}>{kind === 'pickup' ? t.pickupPin : t.deliveryPin}</span>
      <p className={mutedText}>{t.pinHint}</p>
      <div className="flex flex-wrap gap-sm">
        <input
          aria-label={kind === 'pickup' ? t.pickupPin : t.deliveryPin}
          data-testid={`pin-input-${kind}`}
          inputMode="numeric"
          maxLength={6}
          value={pin}
          onChange={(e) => setPin(e.target.value.replace(/\D/g, ''))}
          className={`${inputClass} max-w-[10rem] tracking-[0.5em]`}
        />
        <button type="button" data-testid={`pin-verify-${kind}`} disabled={busy || pin.length !== 6} onClick={() => void verify()} className={btnPrimary}>
          {t.verifyPin}
        </button>
      </div>
      <Notice text={notice?.text} tone={notice?.tone} />
    </div>
  );
}

function ProofSection({
  jobId,
  kinds,
  missing,
  goodsMoney,
  dict,
  proofs,
  onAdded,
  editable,
}: {
  jobId: string;
  kinds: ProofKind[];
  missing: [ProofKind, number][];
  /** The customer prepaid the goods, so a receipt is also sent for that money, further down. */
  goodsMoney: boolean;
  dict: Dictionary;
  proofs: { id: string; kind: ProofKind; createdAt: Date }[];
  onAdded: () => void;
  editable: boolean;
}) {
  const t = dict.provider.execution;
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ text: string; tone: 'success' | 'error' }>();
  // A proof uploaded but not yet recorded keeps its path and key, so trying again records the same
  // file once instead of uploading it twice under a new key (audit 2026-12-17, W.3; mobile's
  // `_pendingProof` does the same).
  const pending = useRef<{ fileId: string; kind: ProofKind; storagePath: string; key: string } | null>(null);

  async function add(kind: ProofKind, file: File) {
    setBusy(true);
    setNotice(undefined);
    try {
      // Picking the file again gives a new File object, so it is matched on what it is.
      const fileId = `${file.name}:${file.size}:${file.lastModified}`;
      const held = pending.current;
      const reuse = held !== null && held.fileId === fileId && held.kind === kind;
      let storagePath: string;
      if (reuse) {
        storagePath = held.storagePath;
      } else {
        // A photo is re-encoded first, so the camera's location and the rest of its metadata
        // never reach storage.
        const prepared = await prepareDocumentForUpload(file);
        if (!bucketAccepts('job-proofs', prepared)) {
          setNotice({ text: dict.newRequest.photoType, tone: 'error' });
          return;
        }
        // Upload first, then record: the server refuses a path with nothing behind it.
        storagePath = await mediaUploadRepository.upload({ bucket: 'job-proofs', file: prepared, requestId: jobId });
      }
      const key = reuse ? held.key : newIdempotencyKey();
      pending.current = { fileId, kind, storagePath, key };
      await providerJobRepository.submitProof({
        jobId,
        kind,
        storagePath,
        idempotencyKey: key,
        capturedAt: new Date(file.lastModified || Date.now()),
      });
      pending.current = null;
      setNotice({ text: t.proofAdded, tone: 'success' });
      onAdded();
    } catch (error) {
      setNotice({ text: errorText(dict, error), tone: 'error' });
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className={`${card} flex flex-col gap-sm`} data-testid="job-proofs">
      <span className={sectionTitle}>{t.proofs}</span>
      <p className={mutedText}>{t.proofsNote}</p>
      {proofs.length === 0 ? (
        <p className={mutedText}>{t.proofsEmpty}</p>
      ) : (
        <ul className="flex flex-col gap-xs text-body-medium">
          {proofs.map((p) => (
            <li key={p.id} className="first-letter:uppercase">
              {t.proofKinds[p.kind]} · {formatDateTime(p.createdAt)}
            </li>
          ))}
        </ul>
      )}
      {editable && missing.length > 0 ? (
        <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary" data-testid="proof-missing">
          {fill(t.proofsMissing, {
            list: missing
              .map(([kind, count]) => fill((count === 1 ? t.proofCountOne : t.proofCount)[kind], { count }))
              .join(', '),
          })}
          {goodsMoney && missing.some(([kind]) => kind === 'receipt') ? ` ${t.proofReceiptToo}` : null}
        </p>
      ) : null}
      {editable ? (
        <div className="flex flex-wrap gap-sm">
          {kinds.map((kind) => (
            <label key={kind} className={`${btnSecondary} cursor-pointer`}>
              {fill(t.addProof, { kind: t.proofKinds[kind] })}
              <input
                type="file"
                accept="image/*"
                capture="environment"
                className="sr-only"
                data-testid={`proof-input-${kind}`}
                disabled={busy}
                onChange={(e) => {
                  const file = e.target.files?.[0];
                  e.target.value = '';
                  if (file) void add(kind, file);
                }}
              />
            </label>
          ))}
        </div>
      ) : null}
      <Notice text={notice?.text} tone={notice?.tone} />
    </div>
  );
}
