'use client';

// The provider's side of the item float (D4, OD-04): what the goods cost, with the receipt
// photo, filed with submit_float_receipt, or, when they cost more than the float, a request
// for the difference that the customer approves and pays. Nothing above the float is ever
// charged on the provider's word alone.

import { useRef, useState } from 'react';
import { goodsWords, type GoodsWords } from '@/lib/goodsWords';
import type { Dictionary } from '@/lib/i18n/en';
import { newIdempotencyKey } from '@/lib/idempotency';
import { isUploadableImage, prepareImageForUpload } from '@/lib/imageUpload';
import { RECEIPT_BUCKETS } from '@/lib/privateObjects';
import { itemFloatRepository, mediaUploadRepository } from '@/lib/repositories';
import type { JobRequest, JobStatus, Money } from '@/mocks/types';
import { applyBps } from '@/lib/money';
import { MoneyField } from '@/components/MoneyField';
import { formatMoney } from '@/components/MoneyText';
import { PrivateImage } from '@/components/PrivateImage';
import {
  Notice,
  btnPrimary,
  btnSecondary,
  card,
  errorText,
  fill,
  formatDateTime,
  mutedText,
  sectionTitle,
} from '../../_shared';

/** States in which a float job shows its goods money. */
export const FLOAT_STATES: ReadonlySet<JobStatus> = new Set([
  'in_progress',
  'completed_by_provider',
  'confirmed',
  'settlement_pending',
  'settled',
  'closed',
  'disputed',
]);

/** A top-up that stands in for the receipt: open, or paid and filed with it. */
function topUpCarriesReceipt(job: JobRequest): boolean {
  const status = job.floatTopUp?.status;
  return status === 'requested' || status === 'approved' || status === 'paid';
}

/**
 * The one case in which a provider is offered a dispute, as in the app (goods_receipt_card.dart):
 * the goods cost more than was prepaid, the customer never paid the difference, and the work is
 * done.
 */
export function canDisputeGoods(job: JobRequest): boolean {
  const status = job.floatTopUp?.status;
  return (
    (status === 'declined' || status === 'expired') &&
    (job.status === 'completed_by_provider' || job.status === 'confirmed')
  );
}

/** The job has goods money and nothing yet says what it bought: completion waits for that
 * (requests_require_float_receipt). */
export function floatReceiptOutstanding(job: JobRequest): boolean {
  return (job.itemFloat?.amountMinor ?? 0) > 0 && !job.floatReceipt && !topUpCarriesReceipt(job);
}

/**
 * Whether a receipt can be filed now, as submit_float_receipt decides it: while the job runs, and
 * once after the customer confirmed or disputed it if none was. Never after approval, and not
 * while a top-up is waiting on the customer or paid; a declined or expired one has filed the
 * prepaid amount as the receipt, which may still be corrected. The server refuses a dispute
 * opened before the work began.
 */
function canFile(job: JobRequest): boolean {
  if (job.floatReceipt?.approvedAt || topUpCarriesReceipt(job)) return false;
  if (job.status === 'in_progress' || job.status === 'completed_by_provider') return true;
  return (job.status === 'confirmed' || job.status === 'disputed') && !job.floatReceipt;
}

function money(m: Money): string {
  return formatMoney(m.amountMinor, m.currency);
}

/** One status line per state of the receipt and the top-up, in the order they happen. */
function statusLines(job: JobRequest, t: GoodsWords, hours?: number): string[] {
  const lines: string[] = [];
  const topUp = job.floatTopUp;
  const receipt = job.floatReceipt;
  if (topUp) {
    const amount = money(topUp.amount);
    switch (topUp.status) {
      case 'requested':
        lines.push(fill(t.topUpRequested, { amount, time: formatDateTime(topUp.respondBy) }));
        break;
      case 'approved':
        lines.push(fill(t.topUpApproved, { amount }));
        break;
      case 'paid':
        lines.push(fill(t.topUpPaid, { amount, spent: money(topUp.spent) }));
        break;
      case 'declined':
        lines.push(fill(t.topUpDeclined, { amount }));
        break;
      case 'expired':
        lines.push(fill(t.topUpExpired, { amount }));
        break;
      default:
        lines.push(t.topUpWithdrawn);
    }
  }
  if (receipt?.approvedAt) {
    lines.push(fill(t.approved, { spent: money(receipt.spent) }));
  } else if (receipt && !(topUp?.status === 'requested' || topUp?.status === 'approved')) {
    lines.push(fill(t.pending, { spent: money(receipt.spent) }));
    if (hours !== undefined) lines.push(fill(t.autoApprove, { hours }));
  }
  return lines;
}

export function ProviderFloatSection({
  job,
  float,
  dict,
  given,
  autoApproveHours,
  topUpMaxBps,
  onUpdated,
}: {
  job: JobRequest;
  float: Money;
  dict: Dictionary;
  /** Whether a business gave them this job: it is paid back for the goods, not they. */
  given: boolean;
  autoApproveHours?: number;
  topUpMaxBps?: number;
  onUpdated: (job: JobRequest) => void;
}) {
  const t = goodsWords(dict, given);
  const receipt = job.floatReceipt;
  const fileable = canFile(job);
  const [editing, setEditing] = useState(false);
  const [spentMinor, setSpentMinor] = useState<number | null>(null);
  const [photo, setPhoto] = useState<{ file: File; version: number } | undefined>(undefined);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ text: string; tone: 'success' | 'error' }>();
  const versions = useRef(0);
  // A picked photo goes up once: a retry of the same receipt reuses the stored path.
  const uploaded = useRef<{ version: number; path: string } | undefined>(undefined);
  // One key per intent, reused on retry. The action, the amount and the photo make the intent,
  // so a corrected figure or a new photo is a new receipt under a new key.
  const intent = useRef<{ fingerprint: string; key: string } | undefined>(undefined);
  const keyFor = (fingerprint: string) => {
    if (intent.current?.fingerprint !== fingerprint) {
      intent.current = { fingerprint, key: newIdempotencyKey() };
    }
    return intent.current.key;
  };

  const extraMinor = spentMinor !== null && spentMinor > float.amountMinor ? spentMinor - float.amountMinor : 0;
  const extra = money({ amountMinor: extraMinor, currency: float.currency });
  // request_float_top_up refuses more than this above the float; say so before the photo goes up.
  const maxExtraMinor = topUpMaxBps === undefined ? undefined : applyBps(float.amountMinor, topUpMaxBps);
  const tooLarge = maxExtraMinor !== undefined && extraMinor > maxExtraMinor;
  // request_float_top_up takes one per job; after a declined or expired one the receipt can be
  // corrected only within the float.
  const topUpTaken = job.floatTopUp !== undefined;
  // A corrected receipt keeps the photo already filed unless a new one is picked.
  const keptPath = photo === undefined ? receipt?.receiptPath : undefined;
  const photoMissing = spentMinor !== null && spentMinor > 0 && photo === undefined && keptPath === undefined;

  async function pickPhoto(original: File) {
    setNotice(undefined);
    const file = await prepareImageForUpload(original);
    if (!isUploadableImage(file)) {
      setNotice({ text: dict.newRequest.photoType, tone: 'error' });
      return;
    }
    versions.current += 1;
    setPhoto({ file, version: versions.current });
  }

  async function send(action: 'receipt' | 'topUp') {
    if (spentMinor === null) return;
    if (photoMissing) {
      setNotice({ text: t.photoNeeded, tone: 'error' });
      return;
    }
    setBusy(true);
    setNotice(undefined);
    try {
      let path = keptPath;
      if (photo !== undefined) {
        if (uploaded.current?.version !== photo.version) {
          // receipts/<request id>/<file>: the folder submit_float_receipt checks.
          const stored = await mediaUploadRepository.upload({
            bucket: 'receipts',
            file: photo.file,
            requestId: job.id,
          });
          uploaded.current = { version: photo.version, path: stored };
        }
        path = uploaded.current.path;
      }
      const spent = { amountMinor: spentMinor, currency: float.currency };
      const idempotencyKey = keyFor(`${action}|${spentMinor}|${path ?? ''}`);
      let updated: JobRequest;
      if (action === 'topUp') {
        if (path === undefined) return;
        updated = await itemFloatRepository.requestTopUp({
          jobId: job.id,
          spent,
          storagePath: path,
          idempotencyKey,
        });
      } else {
        updated = await itemFloatRepository.submitReceipt({
          jobId: job.id,
          spent,
          storagePath: path,
          idempotencyKey,
        });
      }
      intent.current = undefined;
      uploaded.current = undefined;
      setPhoto(undefined);
      setSpentMinor(null);
      setEditing(false);
      onUpdated(updated);
      setNotice({ text: action === 'topUp' ? t.topUpSent : t.sent, tone: 'success' });
    } catch (error) {
      setNotice({ text: errorText(dict, error), tone: 'error' });
    } finally {
      setBusy(false);
    }
  }

  const lines = statusLines(job, t, autoApproveHours);
  // What was just sent is said until the customer has answered it: beside "The customer paid the
  // extra" it read as a second request.
  const answered =
    (notice?.text === t.topUpSent && job.floatTopUp?.status !== 'requested') ||
    (notice?.text === t.sent && job.floatReceipt?.approvedAt !== undefined);
  const shownPath = job.floatTopUp?.receiptPath ?? receipt?.receiptPath;
  const formOpen = fileable && (receipt === undefined || editing);

  return (
    <div className={`${card} flex flex-col gap-sm`} data-testid="float-receipt">
      <span className={sectionTitle}>{t.title}</span>
      {lines.length === 0 ? (
        <p className={mutedText}>{fill(t.body, { float: money(float) })}</p>
      ) : (
        lines.map((line) => (
          <p key={line} className="text-body-medium text-ink-primary dark:text-ink-dark-primary" data-testid="float-receipt-status">
            {line}
          </p>
        ))
      )}
      {shownPath ? (
        <PrivateImage buckets={RECEIPT_BUCKETS} path={shownPath} alt={t.photoLabel} label={t.photoLabel} testId="float-receipt-photo" />
      ) : null}

      {fileable && receipt !== undefined && !editing ? (
        <div>
          <button
            type="button"
            data-testid="float-receipt-edit"
            onClick={() => {
              setEditing(true);
              setSpentMinor(receipt.spent.amountMinor);
              setNotice(undefined);
            }}
            className={btnSecondary}
          >
            {t.resubmit}
          </button>
        </div>
      ) : null}

      {formOpen ? (
        <div className="flex flex-col gap-sm" data-testid="float-receipt-form">
          <MoneyField label={t.spentLabel} currency={float.currency} valueMinor={spentMinor} onChange={setSpentMinor} />
          <div className="flex flex-wrap items-center gap-sm">
            <label className={`${btnSecondary} cursor-pointer`}>
              {photo || keptPath ? t.photoChange : t.photoAdd}
              <input
                type="file"
                accept="image/*"
                className="sr-only"
                data-testid="float-receipt-photo-input"
                disabled={busy}
                onChange={(e) => {
                  const file = e.target.files?.[0];
                  e.target.value = '';
                  if (file) void pickPhoto(file);
                }}
              />
            </label>
            {photo ? <span className={mutedText}>{photo.file.name}</span> : null}
          </div>
          {extraMinor > 0 ? (
            <>
              <p className={mutedText} data-testid="float-topup-hint">
                {topUpTaken
                  ? fill(t.topUpOnce, { float: money(float) })
                  : tooLarge
                  ? fill(t.topUpTooLarge, {
                      amount: extra,
                      max: money({ amountMinor: maxExtraMinor ?? 0, currency: float.currency }),
                    })
                  : fill(t.overFloat, { amount: extra })}
              </p>
              <button
                type="button"
                data-testid="float-topup-request"
                disabled={busy || tooLarge || topUpTaken}
                onClick={() => void send('topUp')}
                className={btnPrimary}
              >
                {fill(t.requestTopUp, { amount: extra })}
              </button>
            </>
          ) : (
            <button
              type="button"
              data-testid="float-receipt-submit"
              disabled={busy || spentMinor === null}
              onClick={() => void send('receipt')}
              className={btnPrimary}
            >
              {receipt ? t.resubmit : t.submit}
            </button>
          )}
        </div>
      ) : null}
      <Notice text={answered ? undefined : notice?.text} tone={notice?.tone} />
    </div>
  );
}
