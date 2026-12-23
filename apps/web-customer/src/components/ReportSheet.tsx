'use client';

// The sheet behind Report and Block, for a meet-up and its host and for the other person on an
// errand: one reason, details if wanted, and whether to block as well. The page that opens it says
// what happened. Mirrors _ReportSheet in apps/mobile/lib/features/meet/common/meet_common.dart.

import { useId, useRef, useState } from 'react';
import type { Dictionary } from '@/lib/i18n/en';
import { errorText } from '@/lib/errorText';
import { newIdempotencyKey } from '@/lib/idempotency';
import { ErrorCodes, isAppError } from '@/lib/repositories';
import { Modal } from './Modal';

/** The server's reason codes, with their words in `dict.report.reasons`. */
export type ReportReason = keyof Dictionary['report']['reasons'];

export interface Report<R extends ReportReason> {
  reason: R;
  details?: string;
  block: boolean;
}

export function ReportSheet<R extends ReportReason, Answer>({
  dict,
  open,
  onClose,
  title,
  about,
  body,
  reasons,
  words = {},
  blockLabel,
  blockEffect,
  notes,
  sendLabel = dict.report.send,
  send,
  onSent,
}: {
  dict: Dictionary;
  open: boolean;
  onClose: () => void;
  title: string;
  /** What is being reported, when the title does not say. */
  about?: string;
  body?: string;
  reasons: readonly R[];
  /** Other words for some reasons. */
  words?: Partial<Record<ReportReason, string>>;
  /** The switch that blocks as well, on to begin with. Without one a report always blocks. */
  blockLabel?: string;
  /** Under the switch: what the block does. */
  blockEffect?: string;
  /** Above the button: what a report does. */
  notes: readonly string[];
  sendLabel?: string;
  /** Sends it. The key is the same while the reason, the details and the block are, so that a retry
   * is not a second report and changed words are not lost. */
  send: (report: Report<R>, idempotencyKey: string) => Promise<Answer>;
  onSent: (answer: Answer) => void;
}) {
  const t = dict.report;
  const id = useId();
  const [reason, setReason] = useState<R>();
  const [details, setDetails] = useState('');
  const [block, setBlock] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string>();
  const key = useRef<{ forReport: string; value: string } | undefined>(undefined);

  const submit = async () => {
    if (reason === undefined || busy) return;
    const report: Report<R> = {
      reason,
      details: details.trim() || undefined,
      block: blockLabel === undefined || block,
    };
    const forReport = JSON.stringify([report.reason, report.details, report.block]);
    if (key.current?.forReport !== forReport) key.current = { forReport, value: newIdempotencyKey() };
    setBusy(true);
    setError(undefined);
    try {
      const answer = await send(report, key.current.value);
      key.current = undefined;
      setReason(undefined);
      setDetails('');
      setBlock(true);
      onSent(answer);
    } catch (e) {
      // The limit on reports is for the day, so "wait a moment" would be wrong.
      setError(isAppError(e, ErrorCodes.rateLimited) ? t.tooMany : errorText(dict, e));
    } finally {
      setBusy(false);
    }
  };

  const close = () => {
    // Not while it is on its way: whoever closed the sheet then would not learn that it failed.
    if (busy) return;
    setError(undefined);
    onClose();
  };

  return (
    <Modal open={open} onClose={close} title={title} closeLabel={dict.common.close}>
      <form
        data-testid="report-sheet"
        className="flex flex-col gap-lg"
        onSubmit={(e) => {
          e.preventDefault();
          void submit();
        }}
      >
        {about ? (
          <p className="break-words text-title-small text-ink-primary dark:text-ink-dark-primary">{about}</p>
        ) : null}
        {body ? <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{body}</p> : null}
        <fieldset className="flex flex-col gap-sm">
          <legend className="mb-sm text-label-large text-ink-primary dark:text-ink-dark-primary">
            {t.reasonLabel}
          </legend>
          {reasons.map((code) => (
            <label
              key={code}
              className="flex items-center gap-sm text-body-medium text-ink-primary dark:text-ink-dark-primary"
            >
              <input
                type="radio"
                name={`${id}-reason`}
                data-testid={`report-reason-${code}`}
                checked={reason === code}
                onChange={() => setReason(code)}
                className="h-4 w-4 accent-brand-primary"
              />
              {words[code] ?? t.reasons[code]}
            </label>
          ))}
        </fieldset>
        <label className="flex flex-col gap-xs text-label-large text-ink-primary dark:text-ink-dark-primary">
          {t.details}
          <textarea
            data-testid="report-details"
            rows={3}
            maxLength={2000}
            value={details}
            onChange={(e) => setDetails(e.target.value)}
            className="w-full rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
          />
        </label>
        {blockLabel !== undefined ? (
          <label className="flex items-center gap-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">
            <input
              type="checkbox"
              data-testid="report-block"
              checked={block}
              onChange={(e) => setBlock(e.target.checked)}
              className="h-5 w-5 shrink-0 accent-brand-primary"
            />
            <span>
              {blockLabel}
              {blockEffect ? (
                <span className="block text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                  {blockEffect}
                </span>
              ) : null}
            </span>
          </label>
        ) : null}
        {notes.map((note) => (
          <p key={note} className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
            {note}
          </p>
        ))}
        {error ? (
          <p role="alert" data-testid="report-error" className="text-body-small text-error dark:text-error-dark">
            {error}
          </p>
        ) : null}
        <button
          type="submit"
          data-testid="report-send"
          disabled={reason === undefined || busy}
          className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
        >
          {sendLabel}
        </button>
      </form>
    </Modal>
  );
}
