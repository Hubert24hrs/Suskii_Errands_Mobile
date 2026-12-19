'use client';

// One dispute as the signed-in person's side sees it: what was decided and what it meant for
// them, what they filed, what the dispute team asked them, and adding evidence while their
// window is open. Mirrors apps/mobile/lib/features/shared/dispute_detail_page.dart.

import { useEffect, useRef, useState } from 'react';
import Link from 'next/link';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { isUploadableImage, reencodeImage } from '@/lib/imageUpload';
import { disputeRepository, isAppError } from '@/lib/repositories';
import { ErrorCodes } from '@/mocks/errors';
import type { Dispute } from '@/mocks/types';
import { Modal } from '@/components/Modal';
import { PrivateImage } from '@/components/PrivateImage';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import {
  errorText,
  fill,
  formatDate,
  formatDateTime,
  isActive,
  openedByLabel,
  OutcomeCard,
  outcomeLabel,
  reasonLabel,
  statusLabel,
  statusTone,
} from '../_view';

/** Each side reads only its own folder of this bucket. */
const EVIDENCE_BUCKETS = ['dispute-evidence'] as const;

const card =
  'rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised';
const muted = 'text-body-small text-ink-secondary dark:text-ink-dark-secondary';
const body = 'text-body-medium text-ink-primary dark:text-ink-dark-primary';
const secondaryButton =
  'rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted';
const primaryButton =
  'rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50';

/** A photo chosen but not yet filed. Its uuid names the object and the filing, so a retry
 * after a lost answer uploads once and files once; a new photo gets a new one. */
interface PendingPhoto {
  file: File;
  uuid: string;
}

function otherSideText(dict: Dictionary, count: number): string {
  const t = dict.disputes.otherSideCount;
  if (count === 0) return t.zero;
  if (count === 1) return t.one;
  return fill(t.other, { count });
}

export function DisputeDetailClient({
  locale,
  disputeId,
  dict,
}: {
  locale: Locale;
  disputeId: string;
  dict: Dictionary;
}) {
  const d = dict.disputes;
  const queryClient = useQueryClient();
  const query = useQuery({
    queryKey: ['disputes', 'detail', disputeId],
    queryFn: () => disputeRepository.getDispute(disputeId),
  });

  const [pending, setPending] = useState<PendingPhoto | null>(null);
  const [uploading, setUploading] = useState(false);
  const [note, setNote] = useState('');
  const [noteKey, setNoteKey] = useState<string | null>(null);
  const [sending, setSending] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [confirmWithdraw, setConfirmWithdraw] = useState(false);
  const [withdrawKey, setWithdrawKey] = useState<string | null>(null);
  const [withdrawing, setWithdrawing] = useState(false);
  const fileInput = useRef<HTMLInputElement>(null);

  const jobId = query.data?.jobId;
  // The job's dispute stream is the tick for status changes (a decision, a question).
  useEffect(() => {
    if (!jobId) return;
    return disputeRepository.watchDispute(jobId, () => {
      void queryClient.invalidateQueries({ queryKey: ['disputes', 'detail', disputeId] });
    });
  }, [jobId, disputeId, queryClient]);

  const refresh = async () => {
    await queryClient.invalidateQueries({ queryKey: ['disputes'] });
  };

  // A photo waiting for a retry is dropped as soon as the server says nothing more can be filed,
  // whatever asked it again: a retry would only be refused.
  const current = query.data;
  useEffect(() => {
    if (!current || !pending || uploading) return;
    if (current.canSubmitEvidence && (current.photoSlotsLeft ?? 0) > 0) return;
    setPending(null);
    setError(
      current.canSubmitEvidence
        ? dict.errors.ERR_EVIDENCE_LIMIT_REACHED
        : dict.errors.ERR_EVIDENCE_WINDOW_CLOSED,
    );
  }, [current, pending, uploading, dict]);

  const upload = async (photo: PendingPhoto) => {
    setUploading(true);
    setError(null);
    setNotice(null);
    try {
      await disputeRepository.submitEvidencePhoto({
        disputeId,
        clientUuid: photo.uuid,
        file: photo.file,
        contentType: photo.file.type,
      });
      setPending(null);
      setNotice(d.photoAdded);
    } catch (e) {
      // Nothing more can be filed: keeping the photo for a retry would only fail again.
      if (
        isAppError(e) &&
        (e.code === ErrorCodes.evidenceWindowClosed || e.code === ErrorCodes.evidenceLimitReached)
      ) {
        setPending(null);
      }
      // A refusal the server could not explain, or anything without a code we know, reads as a
      // failed upload and never as a permission.
      const table = dict.errors as Record<string, string>;
      const named =
        isAppError(e) &&
        table[e.code] !== undefined &&
        e.code !== ErrorCodes.unknown &&
        e.code !== ErrorCodes.internal &&
        e.code !== ErrorCodes.permissionDenied;
      setError(named ? errorText(dict, e) : d.photoUploadFailed);
    } finally {
      setUploading(false);
      await refresh();
    }
  };

  const choose = async (picked: File | undefined) => {
    if (!picked) return;
    setNotice(null);
    // Drawn onto a canvas and re-encoded, so the photo's location and other metadata stay
    // behind. A photo that cannot be redrawn is refused rather than sent as it is.
    const prepared = await reencodeImage(picked);
    if (!prepared) {
      setError(d.photoNotPrepared);
      return;
    }
    if (!isUploadableImage(prepared)) {
      setError(d.photoTooLarge);
      return;
    }
    const photo = { file: prepared, uuid: newIdempotencyKey() };
    setPending(photo);
    await upload(photo);
  };

  const sendNote = async () => {
    const text = note.trim();
    if (text === '') return;
    const key = noteKey ?? newIdempotencyKey();
    setNoteKey(key);
    setSending(true);
    setError(null);
    setNotice(null);
    try {
      await disputeRepository.submitEvidenceNote({ disputeId, note: text, idempotencyKey: key });
      setNote('');
      setNoteKey(null);
      setNotice(d.noteSent);
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setSending(false);
      await refresh();
    }
  };

  const withdraw = async () => {
    const key = withdrawKey ?? newIdempotencyKey();
    setWithdrawKey(key);
    setWithdrawing(true);
    setError(null);
    try {
      await disputeRepository.withdrawDispute({ disputeId, idempotencyKey: key });
      setConfirmWithdraw(false);
      setNotice(d.withdrawn);
    } catch (e) {
      setConfirmWithdraw(false);
      setError(errorText(dict, e));
    } finally {
      setWithdrawing(false);
      await refresh();
    }
  };

  if (query.isPending) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock variant="loading" />
      </div>
    );
  }
  if (query.isError) {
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

  const dispute: Dispute = query.data;
  const active = isActive(dispute);
  const openedBy = openedByLabel(dict, dispute);
  const photos = (dispute.myEvidence ?? []).filter((e) => e.storagePath !== undefined);
  const notes = (dispute.myEvidence ?? []).filter((e) => e.storagePath === undefined && e.note);
  const slotsLeft = dispute.photoSlotsLeft ?? 0;
  const jobHref =
    dispute.myRole === 'provider'
      ? `/${locale}/provider/jobs/${dispute.jobId}`
      : `/${locale}/requests/${dispute.jobId}`;

  return (
    <div className="mx-auto flex w-full max-w-3xl flex-col gap-xl px-lg py-xxxl">
      <Link href={`/${locale}/disputes`} className={`${muted} hover:underline`}>
        {d.backToList}
      </Link>

      <section className={card}>
        <div className="flex flex-wrap items-center justify-between gap-md">
          <h1 className="text-headline-small text-ink-primary dark:text-ink-dark-primary">
            {reasonLabel(dict, dispute.reasonKey)}
          </h1>
          <StatusChip
            label={
              dispute.outcome
                ? outcomeLabel(dict, dispute.outcome.resolutionKey)
                : statusLabel(dict, dispute.status)
            }
            tone={statusTone(dispute.status)}
          />
        </div>
        <p className={`mt-sm ${muted}`}>
          {fill(d.openedOn, { date: formatDateTime(dispute.createdAt) })}
          {openedBy === null ? null : ` · ${openedBy}`}
        </p>
        {active && dispute.slaDeadline ? (
          <p className={`mt-xs ${muted}`}>
            {fill(d.respondBy, { date: formatDateTime(dispute.slaDeadline) })}
          </p>
        ) : null}
        {dispute.details ? (
          <div className="mt-md">
            <p className={muted}>{d.detailsLabel}</p>
            <p className={body}>{dispute.details}</p>
          </div>
        ) : null}
        <Link
          href={jobHref}
          className="mt-md inline-block text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
        >
          {d.openJob}
        </Link>
      </section>

      <OutcomeCard dispute={dispute} dict={dict} />

      {(dispute.infoRequests ?? []).length > 0 ? (
        <section className={card} data-testid="dispute-info-requests">
          <h2 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
            {d.infoRequestsTitle}
          </h2>
          <ul className="mt-md flex flex-col gap-md">
            {(dispute.infoRequests ?? []).map((r) => (
              <li key={r.id}>
                <p className={body}>{r.message}</p>
                {r.dueAt ? (
                  <p className={muted}>{fill(d.infoRequestDue, { date: formatDateTime(r.dueAt) })}</p>
                ) : null}
              </li>
            ))}
          </ul>
        </section>
      ) : null}

      <section className={card} data-testid="dispute-evidence">
        <h2 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
          {d.yourEvidence}
        </h2>
        <p className={`mt-xs ${muted}`}>{d.evidenceHelp}</p>

        {dispute.evidencePurgedAt ? (
          <p className={`mt-md ${body}`} data-testid="dispute-evidence-purged">
            {fill(d.evidencePurged, { date: formatDate(dispute.evidencePurgedAt) })}
          </p>
        ) : (dispute.myEvidence ?? []).length === 0 && !pending ? (
          <p className={`mt-md ${body}`}>{d.noEvidenceYet}</p>
        ) : null}

        {photos.length > 0 || pending ? (
          <div className="mt-md flex flex-wrap gap-sm">
            {photos.map((photo, i) => (
              <PrivateImage
                key={photo.id}
                buckets={EVIDENCE_BUCKETS}
                path={photo.storagePath ?? ''}
                alt={fill(d.photoLabel, { index: i + 1 })}
                label={fill(d.photoLabel, { index: i + 1 })}
              />
            ))}
            {pending ? (
              <div className="flex flex-col gap-xs rounded-md border border-dashed border-outline p-md dark:border-outline-dark">
                <span className={muted}>{uploading ? d.photoUploading : pending.file.name}</span>
                {!uploading ? (
                  <div className="flex gap-sm">
                    <button type="button" className={secondaryButton} onClick={() => void upload(pending)}>
                      {d.photoRetry}
                    </button>
                    <button type="button" className={secondaryButton} onClick={() => setPending(null)}>
                      {d.photoDiscard}
                    </button>
                  </div>
                ) : null}
              </div>
            ) : null}
          </div>
        ) : null}

        {notes.length > 0 ? (
          <ul className="mt-md flex flex-col gap-sm">
            {notes.map((n) => (
              <li key={n.id} className="rounded-md bg-surface-muted p-md dark:bg-surface-dark-muted">
                <p className={body}>{n.note}</p>
                <p className={muted}>{formatDateTime(n.createdAt)}</p>
              </li>
            ))}
          </ul>
        ) : null}

        <p className={`mt-md ${muted}`} data-testid="dispute-other-side">
          {otherSideText(dict, dispute.otherSideEvidenceCount ?? 0)}
        </p>

        {dispute.canSubmitEvidence ? (
          <div className="mt-lg flex flex-col gap-md">
            {dispute.evidenceDueAt ? (
              <p className={muted}>{fill(d.evidenceDue, { date: formatDateTime(dispute.evidenceDueAt) })}</p>
            ) : null}
            {slotsLeft > 0 ? (
              <div className="flex flex-wrap items-center gap-md">
                <input
                  ref={fileInput}
                  type="file"
                  accept="image/jpeg,image/png,image/webp"
                  className="hidden"
                  data-testid="dispute-photo-input"
                  onChange={(e) => {
                    const picked = e.target.files?.[0];
                    e.target.value = '';
                    void choose(picked);
                  }}
                />
                <button
                  type="button"
                  className={secondaryButton}
                  disabled={uploading || pending !== null}
                  onClick={() => fileInput.current?.click()}
                  data-testid="dispute-add-photo"
                >
                  {d.addPhoto}
                </button>
                <span className={muted}>{fill(d.photosLeft, { count: slotsLeft })}</span>
              </div>
            ) : (
              <p className={muted}>{d.noPhotosLeft}</p>
            )}
            <div className="flex flex-col gap-xs">
              <label htmlFor="dispute-note" className="text-label-large text-ink-primary dark:text-ink-dark-primary">
                {d.noteLabel}
              </label>
              <textarea
                id="dispute-note"
                rows={3}
                maxLength={2000}
                value={note}
                placeholder={d.noteHint}
                onChange={(e) => {
                  setNote(e.target.value);
                  // Different words are a different note.
                  setNoteKey(null);
                }}
                className="rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
              />
              <button
                type="button"
                className={`${primaryButton} w-fit`}
                disabled={sending || note.trim() === ''}
                onClick={() => void sendNote()}
              >
                {d.noteSend}
              </button>
            </div>
          </div>
        ) : active ? (
          <p
            className="mt-lg rounded-md bg-surface-muted p-md text-body-medium text-ink-primary dark:bg-surface-dark-muted dark:text-ink-dark-primary"
            data-testid="dispute-window-closed"
          >
            {d.windowClosed}
          </p>
        ) : null}
      </section>

      {notice ? (
        <p role="status" className="text-body-medium text-success dark:text-success-dark">
          {notice}
        </p>
      ) : null}
      {error ? (
        <p role="alert" className="text-body-medium text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}

      {dispute.canWithdraw ? (
        <button
          type="button"
          className={`${secondaryButton} w-fit`}
          onClick={() => setConfirmWithdraw(true)}
          data-testid="dispute-withdraw"
        >
          {d.withdrawCta}
        </button>
      ) : null}

      <Modal
        open={confirmWithdraw}
        onClose={() => setConfirmWithdraw(false)}
        title={d.withdrawConfirmTitle}
        closeLabel={dict.common.close}
      >
        <div className="flex flex-col gap-lg">
          <p className={body}>{d.withdrawConfirmBody}</p>
          <div className="flex flex-wrap gap-md">
            <button
              type="button"
              className={primaryButton}
              disabled={withdrawing}
              onClick={() => void withdraw()}
            >
              {d.withdrawConfirm}
            </button>
            <button type="button" className={secondaryButton} onClick={() => setConfirmWithdraw(false)}>
              {d.withdrawKeep}
            </button>
          </div>
        </div>
      </Modal>
    </div>
  );
}
