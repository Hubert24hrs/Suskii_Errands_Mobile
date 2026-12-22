'use client';

// Ends every sign-in a customer has. It is the only thing the console can do to a customer
// account, so the dialog says what it does not do.

import { useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { SIGN_OUT_REASONS, type SignOutReasonKey } from '@/lib/directoryActions';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { directoryRepository } from '@/lib/repositories';
import { Modal } from '@/components/Modal';
import { errorText, isSessionError } from '../_shared';

const text = 'text-body-medium text-ink-primary dark:text-ink-dark-primary';

export function SignOutEverywhere({ userId }: { userId: string }) {
  const router = useRouter();
  const words = dict.directory.signOut;
  const [open, setOpen] = useState(false);
  const [reason, setReason] = useState<SignOutReasonKey>(SIGN_OUT_REASONS[0]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [ended, setEnded] = useState<number | null>(null);
  // One key per reason, kept across a failed attempt and dropped after success.
  const intent = useRef<{ key: string; reason: SignOutReasonKey } | null>(null);

  const signOut = async () => {
    if (intent.current?.reason !== reason) {
      intent.current = { key: newIdempotencyKey(), reason };
    }
    setBusy(true);
    setError(null);
    try {
      setEnded(await directoryRepository.signOutEverywhere(userId, reason, intent.current.key));
      intent.current = null;
      setOpen(false);
    } catch (e) {
      if (isSessionError(e)) router.replace('/sign-in');
      else setError(errorText(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="flex flex-col gap-sm">
      <button
        type="button"
        onClick={() => {
          setError(null);
          setEnded(null);
          setOpen(true);
        }}
        className="w-fit rounded-md border border-error px-xl py-sm text-label-large text-error transition-colors duration-normal ease-standard hover:bg-error/10 dark:border-error-dark dark:text-error-dark dark:hover:bg-error-dark/20"
      >
        {words.cta}
      </button>
      {ended !== null ? (
        <p role="status" className={text}>
          {ended === 0 ? words.none : words.done.replace('{n}', String(ended))}
        </p>
      ) : null}

      <Modal
        open={open}
        onClose={() => setOpen(false)}
        title={words.cta}
        closeLabel={dict.common.close}
      >
        <div className="flex flex-col gap-lg">
          <p className={text}>{words.intro}</p>
          <p className={text}>{words.limits}</p>
          <div className="flex flex-col gap-xs">
            <label
              htmlFor="sign-out-reason"
              className="text-label-large text-ink-primary dark:text-ink-dark-primary"
            >
              {words.reasonLabel}
            </label>
            <select
              id="sign-out-reason"
              value={reason}
              onChange={(e) => setReason(e.target.value as SignOutReasonKey)}
              className="rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
            >
              {SIGN_OUT_REASONS.map((key) => (
                <option key={key} value={key}>
                  {words.reasons[key]}
                </option>
              ))}
            </select>
          </div>
          {error ? (
            <p role="alert" className="text-body-small text-error dark:text-error-dark">
              {error}
            </p>
          ) : null}
          <div className="flex gap-md">
            <button
              type="button"
              disabled={busy}
              onClick={() => void signOut()}
              className="rounded-md bg-error px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:opacity-90 disabled:opacity-50 dark:bg-error-dark"
            >
              {dict.common.confirm}
            </button>
            <button
              type="button"
              onClick={() => setOpen(false)}
              className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
            >
              {dict.common.cancel}
            </button>
          </div>
        </div>
      </Modal>
    </div>
  );
}
