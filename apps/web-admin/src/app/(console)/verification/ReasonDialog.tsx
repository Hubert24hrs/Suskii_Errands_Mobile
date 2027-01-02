'use client';

import { useState, type ReactNode } from 'react';
import { dict } from '@/lib/i18n';
import { Modal } from '@/components/Modal';
import { inputClass, labelClass } from '../_form';
import { alertText, dangerButton, plainButton, strong } from '../meet-safety/parts';
import { WarningBox } from './WarningBox';

const t = dict.verification;

interface Question<T extends string> {
  reasons: readonly T[];
  confirmLabel: string;
  busy: boolean;
  onConfirm: (reason: T) => void;
  onClose: () => void;
  /** What follows from it, before a reason is chosen and after. */
  effects?: (reason: T | undefined) => ReactNode;
  /** Why it cannot be done, or not for this reason. */
  block?: (reason: T | undefined) => string | undefined;
}

/**
 * Asks why something is refused or taken back. No reason stands there beforehand: it is what the
 * person reads, and some reasons ask them for a new photo.
 */
export function ReasonDialog<T extends string>({
  open,
  title,
  intro,
  error,
  ...question
}: Question<T> & {
  open: boolean;
  title: string;
  /** What it is about, where the title does not say it. */
  intro?: string;
  /** Why it did not go through. The dialog stays open then. */
  error?: string;
}) {
  return (
    <Modal open={open} onClose={question.onClose} title={title} closeLabel={dict.common.close}>
      {intro ? <p className={`mb-lg text-title-medium ${strong}`}>{intro}</p> : null}
      {/* It is there only while the dialog is open, so each time begins without a reason. */}
      <ReasonForm {...question}>
        {error ? (
          <p role="alert" className={`text-body-medium ${alertText}`}>
            {error}
          </p>
        ) : null}
      </ReasonForm>
    </Modal>
  );
}

function ReasonForm<T extends string>({
  reasons,
  confirmLabel,
  busy,
  onConfirm,
  onClose,
  effects,
  block,
  children,
}: Question<T> & { children: ReactNode }) {
  const [reason, setReason] = useState<T>();
  const blocked = block?.(reason);
  return (
    <div className="flex flex-col gap-lg">
      <div className="flex flex-col gap-xs">
        <label htmlFor="decision-reason" className={labelClass}>
          {dict.common.reason}
        </label>
        <select
          id="decision-reason"
          value={reason ?? ''}
          disabled={busy}
          onChange={(event) => setReason(event.target.value as T)}
          className={inputClass}
        >
          <option value="" disabled>
            {t.chooseReason}
          </option>
          {reasons.map((key) => (
            <option key={key} value={key}>
              {(t.rejectionReasons as Record<string, string>)[key]}
            </option>
          ))}
        </select>
      </div>
      {effects?.(reason)}
      {blocked ? <WarningBox>{blocked}</WarningBox> : null}
      {children}
      <div className="flex flex-wrap gap-md">
        <button
          type="button"
          disabled={busy || reason === undefined || blocked !== undefined}
          onClick={() => {
            if (reason !== undefined) onConfirm(reason);
          }}
          className={dangerButton}
        >
          {confirmLabel}
        </button>
        <button type="button" onClick={onClose} className={plainButton}>
          {dict.common.cancel}
        </button>
      </div>
    </div>
  );
}
