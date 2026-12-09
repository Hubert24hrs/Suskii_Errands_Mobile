'use client';

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { serverClockOffsetMs } from '@/lib/serverClock';
import {
  isAppError,
  meetVerificationRepository,
  sessionRepository,
} from '@/lib/repositories';
import {
  MEET_VERIFICATION_REJECT_REASONS,
  type MeetVerificationImages,
  type MeetVerificationItem,
  type MeetVerificationRejectReason,
} from '@/mocks/types';
import { CountdownTimer } from '@/components/CountdownTimer';
import { Drawer } from '@/components/Drawer';
import { ReauthModal } from '@/components/ReauthModal';
import { StatusChip } from '@/components/StatusChip';
import {
  adminRoles,
  can,
  errorText,
  formatDateTime,
  isSessionError,
  useAdminSession,
} from '../_shared';

/** The words the person saw in the app for their pose (packages/suskii_l10n, meetPose*). */
export function poseLabel(poseKey: string): string {
  return (dict.meetVerification.poses as Record<string, string>)[poseKey] ?? poseKey;
}

/** Errors that mean the attempt is no longer this person's to decide. */
const GONE = ['ERR_MEET_VERIFICATION_NOT_FOUND', 'ERR_ILLEGAL_TRANSITION'] as const;

type Pending =
  | { kind: 'open' }
  | { kind: 'decide'; approve: true }
  | { kind: 'decide'; approve: false; reason: MeetVerificationRejectReason };

const buttonOutline =
  'rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted';

export function MeetVerificationReview({
  item,
  onClose,
  onDecided,
  onGone,
}: {
  item: MeetVerificationItem;
  onClose: () => void;
  onDecided: (status: 'approved' | 'rejected') => void;
  onGone: (message: string) => void;
}) {
  const router = useRouter();
  const sessionQuery = useAdminSession();
  const roles = adminRoles(sessionQuery.data);
  const mayView = roles !== undefined && can(roles, 'meetVerification.view');
  const mayReview = roles !== undefined && can(roles, 'meetVerification.review');
  const clockOffsetMs = useMemo(() => serverClockOffsetMs(), []);

  // Signed URLs live here and nowhere else: not in the query cache, not in the repository.
  const [images, setImages] = useState<MeetVerificationImages | null>(null);
  const [expired, setExpired] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [rejecting, setRejecting] = useState(false);
  const [reason, setReason] = useState<MeetVerificationRejectReason>('pose_mismatch');
  const [pending, setPending] = useState<Pending | null>(null);
  const [reauthError, setReauthError] = useState<string | null>(null);

  // One idempotency key per decision intent, kept across a step-up retry, dropped on success.
  const intentKeys = useRef<Record<string, string>>({});
  const keyFor = (name: string) => (intentKeys.current[name] ??= newIdempotencyKey());

  // The pictures go when their links do; a stale <img> would only show a broken image.
  useEffect(() => {
    if (!images) return;
    const times = [images.selfie, ...images.photos.map((p) => p.image)]
      .filter((i): i is NonNullable<typeof i> => i !== null)
      .map((i) => i.expiresAt.getTime());
    const ms = Math.min(...times) - (Date.now() + clockOffsetMs);
    const timer = setTimeout(() => {
      setImages(null);
      setExpired(true);
    }, Math.max(0, ms));
    return () => clearTimeout(timer);
  }, [images, clockOffsetMs]);

  const run = async (action: Pending) => {
    setBusy(true);
    setError(null);
    const intent =
      action.kind === 'decide'
        ? action.approve
          ? `approve:${item.id}`
          : `reject:${item.id}:${action.reason}`
        : null;
    try {
      if (action.kind === 'open') {
        setImages(await meetVerificationRepository.openImages(item));
        setExpired(false);
      } else {
        const result = await meetVerificationRepository.decide(
          item.id,
          action.approve,
          action.approve ? null : action.reason,
          keyFor(intent!),
        );
        delete intentKeys.current[intent!];
        setImages(null);
        onDecided(result.status);
      }
    } catch (e) {
      if (isAppError(e, 'ERR_REAUTH_REQUIRED')) {
        // A fresh authenticator code first, then the same action with the same key.
        setPending(action);
        setReauthError(null);
      } else if (isSessionError(e)) {
        router.replace('/sign-in');
      } else if (GONE.some((code) => isAppError(e, code))) {
        setImages(null);
        onGone(errorText(e));
      } else {
        setError(errorText(e));
      }
    } finally {
      setBusy(false);
    }
  };

  const confirmReauth = async (code: string) => {
    const action = pending;
    try {
      await sessionRepository.reauth(
        action?.kind === 'decide' ? 'meetVerification.review' : 'meetVerification.view',
        code,
      );
      setPending(null);
      if (action) await run(action);
    } catch (e) {
      if (isSessionError(e)) router.replace('/sign-in');
      else setReauthError(errorText(e));
    }
  };

  const close = useCallback(() => {
    setImages(null);
    onClose();
  }, [onClose]);

  const canDecide = mayReview && images !== null && !busy;
  const reasonNote = (dict.meetVerification.rejectReasonNotes as Record<string, string>)[reason];

  return (
    <Drawer
      open
      wide
      onClose={close}
      title={item.firstName}
      closeLabel={dict.common.close}
    >
      <div className="flex flex-col gap-lg">
        <div className="flex flex-wrap items-center gap-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
          <span>
            {(dict.dashboard.countries as Record<string, string>)[item.country] ?? item.country}
          </span>
          <span aria-hidden="true">·</span>
          <span>{formatDateTime(item.submittedAt)}</span>
          <span aria-hidden="true">·</span>
          <span>
            {dict.meetVerification.review.attempts}: {item.attempts30d}
          </span>
          {item.alreadyVerified ? (
            <StatusChip label={dict.meetVerification.alreadyVerified} tone="info" />
          ) : null}
        </div>

        {item.alreadyVerified ? (
          <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
            {dict.meetVerification.review.alreadyVerifiedNote}
          </p>
        ) : null}

        <section className="rounded-lg border border-outline bg-surface p-lg dark:border-outline-dark dark:bg-surface-dark">
          <p className="text-label-large text-ink-secondary dark:text-ink-dark-secondary">
            {dict.meetVerification.review.poseAsked}
          </p>
          <p className="mt-xs text-title-medium text-ink-primary dark:text-ink-dark-primary">
            {poseLabel(item.poseKey)}
          </p>
        </section>

        {images ? (
          <div className="flex flex-col gap-lg">
            <div className="flex items-center justify-between gap-md">
              <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {dict.meetVerification.review.openNote}
              </p>
              <CountdownTimer
                deadline={images.selfie.expiresAt.toISOString()}
                clockOffsetMs={clockOffsetMs}
                expiredLabel={dict.meetVerification.review.expired}
                className="text-body-small text-ink-secondary dark:text-ink-dark-secondary"
              />
            </div>
            <div className="grid gap-lg sm:grid-cols-2">
              <figure className="flex flex-col gap-sm">
                <figcaption className="text-label-large text-ink-primary dark:text-ink-dark-primary">
                  {dict.meetVerification.review.selfie}
                </figcaption>
                {/* A plain <img>: next/image would proxy and cache a URL that is a capability. */}
                <img
                  src={images.selfie.url}
                  alt={dict.meetVerification.review.selfie}
                  referrerPolicy="no-referrer"
                  className="w-full rounded-md border border-outline object-contain dark:border-outline-dark"
                />
              </figure>
              <div className="flex flex-col gap-sm">
                <p className="text-label-large text-ink-primary dark:text-ink-dark-primary">
                  {dict.meetVerification.review.profilePhotos}
                </p>
                {images.photos.length === 0 ? (
                  <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
                    {dict.meetVerification.review.noPhotos}
                  </p>
                ) : (
                  <div className="grid grid-cols-2 gap-sm">
                    {images.photos.map((photo) => (
                      <figure key={photo.photoId} className="flex flex-col gap-xs">
                        {photo.image ? (
                          <img
                            src={photo.image.url}
                            alt={`${dict.meetVerification.review.profilePhotos} ${photo.position + 1}`}
                            referrerPolicy="no-referrer"
                            className="aspect-[4/5] w-full rounded-md border border-outline object-cover dark:border-outline-dark"
                          />
                        ) : (
                          <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                            {dict.meetVerification.review.photoUnavailable}
                          </p>
                        )}
                        {photo.status === 'pending_review' ? (
                          <figcaption>
                            <StatusChip
                              label={dict.meetVerification.review.photoWaiting}
                              tone="warning"
                            />
                          </figcaption>
                        ) : null}
                      </figure>
                    ))}
                  </div>
                )}
              </div>
            </div>
          </div>
        ) : (
          <section className="flex flex-col gap-md rounded-lg border border-outline bg-surface p-lg dark:border-outline-dark dark:bg-surface-dark">
            <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
              {expired ? dict.meetVerification.review.expired : dict.meetVerification.review.openNote}
            </p>
            {mayView ? (
              <button
                type="button"
                disabled={busy}
                onClick={() => void run({ kind: 'open' })}
                className="self-start rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
              >
                {dict.meetVerification.review.openCta}
              </button>
            ) : null}
          </section>
        )}

        {error ? (
          <p role="alert" className="text-body-small text-error dark:text-error-dark">
            {error}
          </p>
        ) : null}

        {mayReview ? (
          <section className="flex flex-col gap-md border-t border-outline pt-lg dark:border-outline-dark">
            {images === null ? (
              <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {dict.meetVerification.review.compareFirst}
              </p>
            ) : null}
            {rejecting ? (
              <fieldset className="flex flex-col gap-sm" disabled={!canDecide}>
                <legend className="text-label-large text-ink-primary dark:text-ink-dark-primary">
                  {dict.meetVerification.review.rejectTitle}
                </legend>
                {MEET_VERIFICATION_REJECT_REASONS.map((code) => (
                  <label
                    key={code}
                    className="flex items-center gap-sm text-body-medium text-ink-primary dark:text-ink-dark-primary"
                  >
                    <input
                      type="radio"
                      name={`meet-reject-${item.id}`}
                      value={code}
                      checked={reason === code}
                      onChange={() => setReason(code)}
                    />
                    {dict.meetVerification.rejectReasons[code]}
                  </label>
                ))}
                {reasonNote ? (
                  <p className="text-body-small text-warning dark:text-warning-dark">{reasonNote}</p>
                ) : null}
                <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                  {dict.meetVerification.review.rejectNote}
                </p>
                <div className="flex flex-wrap gap-md">
                  <button
                    type="button"
                    onClick={() => void run({ kind: 'decide', approve: false, reason })}
                    className="rounded-md bg-error px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:opacity-90 disabled:opacity-50 dark:bg-error-dark"
                  >
                    {dict.meetVerification.review.confirmReject}
                  </button>
                  <button type="button" onClick={() => setRejecting(false)} className={buttonOutline}>
                    {dict.common.cancel}
                  </button>
                </div>
              </fieldset>
            ) : (
              <div className="flex flex-wrap gap-md">
                <button
                  type="button"
                  disabled={!canDecide}
                  onClick={() => void run({ kind: 'decide', approve: true })}
                  className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
                >
                  {dict.meetVerification.review.approveCta}
                </button>
                <button
                  type="button"
                  disabled={!canDecide}
                  onClick={() => setRejecting(true)}
                  className="rounded-md border border-error px-lg py-sm text-label-large text-error transition-colors duration-normal ease-standard hover:bg-error/10 disabled:opacity-50 dark:border-error-dark dark:text-error-dark dark:hover:bg-error-dark/20"
                >
                  {dict.meetVerification.review.rejectCta}
                </button>
              </div>
            )}
          </section>
        ) : null}
      </div>

      <ReauthModal
        open={pending !== null}
        onClose={() => setPending(null)}
        onConfirm={(code) => void confirmReauth(code)}
        title={dict.auth.reauth.title}
        body={dict.auth.reauth.body}
        codeLabel={dict.auth.mfaCodeLabel}
        confirmLabel={dict.auth.reauth.confirmCta}
        cancelLabel={dict.common.cancel}
        error={reauthError ?? undefined}
      />
    </Drawer>
  );
}
