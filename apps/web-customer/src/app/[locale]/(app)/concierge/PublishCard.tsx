'use client';

// The errand Ask Suskii gathered, ready to post (proposedAction =
// show_publish_card). Ask Suskii never posts: this card's button is the
// customer's own tap, and it makes the same calls the request form makes,
// RequestRepository.createRequest then publishRequest, each under one key held
// for this draft so a retry replays rather than posting twice. The pin is set
// on the same map as the form. Mirrors _PublishCard in
// apps/mobile/lib/features/customer/concierge_page.dart.

import { useRef, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { isAppError, placesRepository, requestRepository } from '@/lib/repositories';
import { scheduleProblem } from '@/lib/schedule';
import { serverNow } from '@/lib/serverClock';
import type { ConciergeDraft, CreateRequestInput, GeoPoint } from '@/mocks/types';
import { PickupMap } from '@/components/PickupMap';
import { errorText, formatDateTime, urgencyLabel } from '../requests/_shared';

const rowLabelClasses = 'text-label-small text-ink-secondary dark:text-ink-dark-secondary';
const rowValueClasses = 'text-body-medium text-ink-primary dark:text-ink-dark-primary';

function SummaryRow({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex flex-col gap-xxs">
      <dt className={rowLabelClasses}>{label}</dt>
      <dd className={rowValueClasses}>{value}</dd>
    </div>
  );
}

/** What the card posts: the draft's slots and the pin. Never money (A.2). */
export function conciergeRequestInput(draft: ConciergeDraft, point: GeoPoint): CreateRequestInput {
  return {
    categoryId: draft.isCustomCategory ? 'custom' : (draft.categoryId ?? 'custom'),
    isCustomCategory: draft.isCustomCategory,
    customCategoryLabel: draft.isCustomCategory ? draft.customCategoryLabel : undefined,
    description: draft.description ?? '',
    pickup: {
      label: draft.pickup?.label ?? '',
      point,
      landmarkNote: draft.pickup?.landmarkNote,
    },
    destination: draft.destination,
    urgency: draft.urgency ?? 'standard',
    scheduledAt: draft.scheduledAt,
    mediaPaths: [],
    viaAskSuskii: true,
  };
}

export function PublishCard({
  locale,
  dict,
  draft,
  categoryName,
  formHref,
}: {
  locale: Locale;
  dict: Dictionary;
  draft: ConciergeDraft;
  categoryName: string;
  formHref: string;
}) {
  const router = useRouter();
  // One key per step, held for this draft: a retried tap replays the same
  // create and the same publish. A moved pin before anything is created is a
  // new request and gets a new create key.
  const keys = useRef<{ create: string; publish: string } | null>(null);
  if (keys.current === null) {
    keys.current = { create: newIdempotencyKey(), publish: newIdempotencyKey() };
  }
  const createdId = useRef<string | null>(draft.requestId ?? null);

  const homeQuery = useQuery({ queryKey: ['homePlace'], queryFn: () => placesRepository.getHomePlace() });
  const home = homeQuery.data;
  // The pin starts on the saved home address, whatever the pickup is called.
  // It used to start there only when the labels matched, and otherwise on the
  // map's default centre, which the map then reported as the pin (B2). Without
  // a home the map starts from the browser's position (when location is
  // already allowed) or waits for the customer.
  const [pin, setPin] = useState<GeoPoint | undefined>(undefined);
  const point = pin ?? home?.point ?? undefined;
  // The address found where the pin is, shown so the customer can see when it
  // is not the pickup they named. The home address names itself until the pin moves.
  const [foundAddress, setPinAddress] = useState<string | undefined>(undefined);
  const pinAddress = foundAddress ?? (pin === undefined ? (home?.label ?? undefined) : undefined);

  // Until it is known where the pin is going, a tap would post the errand from the spot before.
  const [pinWaiting, setPinWaiting] = useState(false);
  const [pending, setPending] = useState(false);
  const [publishedId, setPublishedId] = useState<string | null>(null);
  const [verificationRequired, setVerificationRequired] = useState(false);
  const [pinNeeded, setPinNeeded] = useState(false);
  const [scheduleError, setScheduleError] = useState<string | null>(null);
  const [error, setError] = useState<unknown>(null);
  // A custom service is only posted with its label (the server refuses one
  // without); the form asks for it. The function already sends these to the
  // form, so this is a second guard.
  const canPost =
    publishedId !== null ||
    draft.requestId !== undefined ||
    !draft.isCustomCategory ||
    (draft.customCategoryLabel ?? '').trim() !== '';
  // Never the map's default centre: Post request waits for a real pin.
  const pinMissing = publishedId === null && createdId.current === null && draft.requestId === undefined && point === undefined;

  const movePin = (p: GeoPoint) => {
    setPin(p);
    setPinNeeded(false);
    if (createdId.current === null && keys.current) keys.current.create = newIdempotencyKey();
  };

  const post = async () => {
    if (publishedId !== null) {
      router.push(`/${locale}/requests/${publishedId}`);
      return;
    }
    if (pending || keys.current === null) return;
    if (createdId.current === null && point === undefined) {
      setPinNeeded(true);
      return;
    }
    // The time was ahead when Ask Suskii took it down, and may have passed on the open card.
    const problem =
      createdId.current === null && draft.scheduledAt
        ? scheduleProblem(draft.scheduledAt, serverNow())
        : null;
    setScheduleError(problem && dict.newRequest.scheduleProblems[problem]);
    if (problem) return;
    setPending(true);
    setError(null);
    setVerificationRequired(false);
    try {
      if (createdId.current === null) {
        const created = await requestRepository.createRequest(
          conciergeRequestInput(draft, point as GeoPoint),
          keys.current.create,
        );
        createdId.current = created.id;
      }
      const published = await requestRepository.publishRequest(createdId.current, keys.current.publish);
      setPublishedId(published.id);
      router.push(`/${locale}/requests/${published.id}`);
    } catch (e) {
      if (isAppError(e, 'ERR_VERIFICATION_REQUIRED')) setVerificationRequired(true);
      else setError(e);
    } finally {
      setPending(false);
    }
  };

  return (
    <div
      data-testid="concierge-publish-card"
      className="mt-sm w-full max-w-md rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised"
    >
      <h3 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
        {dict.concierge.publishCard.title}
      </h3>
      <p className="mt-xs text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
        {dict.concierge.publishCard.body}
      </p>

      <dl className="mt-md flex flex-col gap-sm">
        {draft.categoryId !== undefined ? (
          <SummaryRow label={dict.concierge.slotChips.category} value={categoryName} />
        ) : null}
        {draft.description !== undefined && draft.description !== '' ? (
          <SummaryRow label={dict.requests.detail.description} value={draft.description} />
        ) : null}
        {draft.pickup !== undefined && draft.pickup.label !== '' ? (
          <SummaryRow label={dict.requests.detail.pickup} value={draft.pickup.label} />
        ) : null}
        {draft.destination !== undefined && draft.destination.label !== '' ? (
          <SummaryRow label={dict.requests.detail.destination} value={draft.destination.label} />
        ) : null}
        {draft.urgency !== undefined ? (
          <SummaryRow label={dict.requests.detail.urgency} value={urgencyLabel(dict, draft.urgency)} />
        ) : null}
        {draft.scheduledAt !== undefined ? (
          <SummaryRow label={dict.requests.detail.schedule} value={formatDateTime(draft.scheduledAt)} />
        ) : null}
      </dl>

      {draft.requestId === undefined && publishedId === null ? (
        <div className="mt-md">
          <PickupMap
            dict={dict}
            showSearch
            point={point}
            onChange={movePin}
            onAddress={setPinAddress}
            onWaiting={setPinWaiting}
            onNoAddress={(left) => {
              if (left) setPinAddress(undefined);
            }}
            startFromLastKnown={homeQuery.isSuccess && homeQuery.data == null}
          />
          {pinAddress !== undefined ? (
            <p data-testid="concierge-pin-address" className="mt-xs text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {dict.concierge.publishCard.pinAt.replace('{address}', pinAddress)}
            </p>
          ) : null}
        </div>
      ) : null}

      {canPost && pinMissing ? (
        <p data-testid="concierge-pin-choose" className="mt-md text-body-small text-brand-primary">
          {dict.concierge.publishCard.pinChoose}
        </p>
      ) : null}

      <div className="mt-md flex flex-wrap items-center gap-md">
        {canPost ? (
          <button
            type="button"
            data-testid="concierge-publish"
            disabled={pending || pinMissing || pinWaiting}
            onClick={() => void post()}
            className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
          >
            {publishedId !== null ? dict.concierge.publishCard.viewRequest : dict.concierge.publishCard.confirm}
          </button>
        ) : null}
        {publishedId === null ? (
          <Link
            href={formHref}
            data-testid="concierge-open-form"
            className="text-label-large text-brand-primary underline-offset-2 hover:underline"
          >
            {dict.concierge.publishCard.openForm}
          </Link>
        ) : null}
      </div>

      {pinNeeded ? (
        <p role="alert" className="mt-md text-body-medium text-error dark:text-error-dark">
          {dict.concierge.publishCard.pinNeeded}
        </p>
      ) : null}

      {scheduleError ? (
        <p role="alert" data-testid="concierge-schedule-error" className="mt-md text-body-medium text-error dark:text-error-dark">
          {scheduleError}
        </p>
      ) : null}

      {verificationRequired ? (
        <div className="mt-md rounded-md border border-warning bg-warning/10 p-md dark:border-warning-dark dark:bg-warning-dark/20">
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
      ) : null}

      {error !== null && !verificationRequired ? (
        <p role="alert" className="mt-md text-body-medium text-error dark:text-error-dark">
          {errorText(dict, error)}
        </p>
      ) : null}
    </div>
  );
}
