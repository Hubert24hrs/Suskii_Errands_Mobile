'use client';

// One way of asking on this page: what will happen in words, what has to be filled in, and nothing
// sent before it is confirmed. What came of it takes the focus, because what was pressed is gone.

import {
  useCallback,
  useEffect,
  useId,
  useRef,
  useState,
  type ReactNode,
  type SyntheticEvent,
} from 'react';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { isAppError } from '@/lib/repositories';
import { serverNow } from '@/lib/serverClock';
import { errorText } from '../_shared';
import { Field, inputClass } from '../_form';
import { alertText, dangerButton, plainButton, primaryButton, quiet, strong } from './parts';
import { useStepUp, type StepResult } from './useStepUp';

const t = dict.meetSafety.review.actions;
const problems = dict.meetSafety.review.problems;

export type Notice = { text: string; ok: boolean };

export function NoticeLine({ notice }: { notice: Notice | null }) {
  const ref = useRef<HTMLParagraphElement>(null);
  useEffect(() => {
    if (notice) ref.current?.focus();
  }, [notice]);
  if (!notice) return null;
  return (
    <p
      ref={ref}
      tabIndex={-1}
      role={notice.ok ? 'status' : 'alert'}
      className={`text-body-large outline-none ${
        notice.ok ? 'text-success dark:text-success-dark' : alertText
      }`}
    >
      {notice.text}
    </p>
  );
}

/** Why nothing happened. `null` is a code prompt that was closed instead of answered. */
export function refusalText(error: unknown): string {
  if (error === null) return problems.noCode;
  if (isAppError(error) && typeof error.details === 'string') {
    if (error.details.includes('your own report')) return problems.own;
    if (error.details.includes('your own content')) return problems.ownContent;
    if (error.details === 'escalated') return problems.escalated;
  }
  return errorText(error);
}

/** The question that is open, and the button that opened it, which has the focus back on Cancel. */
export function useQuestion<T>() {
  const [open, setOpen] = useState<T | null>(null);
  const opener = useRef<HTMLElement | null>(null);
  const ask = useCallback((what: T, event: SyntheticEvent<HTMLElement>) => {
    opener.current = event.currentTarget;
    setOpen(what);
  }, []);
  const close = useCallback(() => setOpen(null), []);
  const cancel = useCallback(() => {
    setOpen(null);
    opener.current?.focus();
  }, []);
  return { open, ask, close, cancel };
}

/**
 * Sends a decision under one key and one time for each thing asked for. Both are kept until it went
 * through, so asking again after a lost answer is the same request, and dropped once it did, so
 * asking for the same thing on another day is a new one.
 */
export function useDecision(purpose: string) {
  const { run, codePrompt } = useStepUp(purpose);
  const [busy, setBusy] = useState(false);
  const asked = useRef<Record<string, { key: string; at: Date }>>({});

  const decide = useCallback(
    async (
      intent: string,
      send: (key: string, askedAt: Date) => Promise<void>,
    ): Promise<StepResult> => {
      const { key, at } = (asked.current[intent] ??= { key: newIdempotencyKey(), at: serverNow() });
      setBusy(true);
      const result = await run(() => send(key, at));
      setBusy(false);
      if (result.ok) delete asked.current[intent];
      return result;
    },
    [run],
  );

  return { decide, busy, codePrompt };
}

export function ConfirmBox({
  title,
  rows,
  danger = false,
  busy,
  onConfirm,
  onCancel,
  children,
}: {
  /** The question, and the button that answers it. */
  title: string;
  /** What follows from it, each with its name. Nothing is shown for an empty one. */
  rows: ReadonlyArray<readonly [name: string, text: string | null]>;
  danger?: boolean;
  busy: boolean;
  onConfirm: () => void;
  onCancel: () => void;
  children?: ReactNode;
}) {
  const headingId = useId();
  const headingRef = useRef<HTMLHeadingElement>(null);
  useEffect(() => headingRef.current?.focus(), []);

  return (
    <section
      aria-labelledby={headingId}
      className="flex flex-col gap-lg rounded-lg border border-outline-strong p-lg dark:border-outline-strong-dark"
    >
      <h4
        id={headingId}
        ref={headingRef}
        tabIndex={-1}
        className={`text-title-medium outline-none ${strong}`}
      >
        {title}
      </h4>
      {rows.some(([, text]) => text) ? (
        <dl className="flex flex-col gap-md">
          {rows.map(([name, text]) =>
            text ? (
              <div key={name} className="flex flex-col gap-xs">
                <dt className={`text-label-large ${quiet}`}>{name}</dt>
                <dd className={`text-body-large ${strong}`}>{text}</dd>
              </div>
            ) : null,
          )}
        </dl>
      ) : null}
      {children}
      <div className="flex flex-wrap gap-md">
        <button
          type="button"
          disabled={busy}
          className={danger ? dangerButton : primaryButton}
          onClick={onConfirm}
        >
          {busy ? t.working : title}
        </button>
        <button type="button" disabled={busy} className={plainButton} onClick={onCancel}>
          {dict.common.cancel}
        </button>
      </div>
    </section>
  );
}

/** A box to write in, with what is wrong with it said under it. */
export function NoteField({
  label = t.noteLabel,
  hint,
  value,
  limit,
  busy,
  problem,
  onChange,
}: {
  label?: string;
  hint: string;
  value: string;
  limit: number;
  busy: boolean;
  problem: string | null;
  onChange: (text: string) => void;
}) {
  return (
    <div className="flex flex-col gap-xs">
      <Field label={label} hint={hint}>
        <textarea
          value={value}
          rows={3}
          maxLength={limit}
          disabled={busy}
          aria-invalid={problem !== null}
          onChange={(event) => onChange(event.target.value)}
          className={inputClass}
        />
      </Field>
      <Problem text={problem} />
    </div>
  );
}

/** What has to be put right before anything is sent. */
export function Problem({ text }: { text: string | null }) {
  if (!text) return null;
  return (
    <p role="alert" className={`text-body-medium ${alertText}`}>
      {text}
    </p>
  );
}
