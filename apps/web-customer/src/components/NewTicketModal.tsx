'use client';

import { useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQueryClient } from '@tanstack/react-query';
import { errorText } from '@/lib/errorText';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { supportRepository } from '@/lib/repositories';
import { MESSAGE_MAX, SUBJECT_MAX, keepTicket } from '@/lib/supportTickets';
import { Modal } from './Modal';

/** A new support ticket, from Help & support or from an errand. One from an errand names it, which is
 * also what lets support read that errand's chat. */
export function NewTicketModal({
  locale,
  dict,
  jobId,
  startSubject = '',
  onClose,
}: {
  locale: Locale;
  dict: Dictionary;
  jobId?: string;
  startSubject?: string;
  onClose: () => void;
}) {
  const router = useRouter();
  const queryClient = useQueryClient();
  const [subject, setSubject] = useState(startSubject);
  const [body, setBody] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // One key per ticket intent; reset after success or when inputs change.
  const [intent, setIntent] = useState<{ key: string; fingerprint: string } | null>(null);

  const submit = async () => {
    const fingerprint = `${subject}|${body}`;
    const current =
      intent && intent.fingerprint === fingerprint
        ? intent
        : { key: newIdempotencyKey(), fingerprint };
    setIntent(current);
    setBusy(true);
    setError(null);
    try {
      const ticket = await supportRepository.createTicket({
        subject: subject.trim(),
        body: body.trim(),
        jobId,
        idempotencyKey: current.key,
      });
      setIntent(null);
      keepTicket(queryClient, ticket);
      router.push(`/${locale}/support/${ticket.id}`);
    } catch (e) {
      setError(errorText(dict, e));
      setBusy(false);
    }
  };

  return (
    <Modal
      open
      onClose={onClose}
      title={jobId ? dict.support.errandCta : dict.support.sheet.title}
      closeLabel={dict.common.close}
    >
      <div className="flex flex-col gap-lg">
        {jobId ? (
          <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
            {dict.support.errandNote}
          </p>
        ) : null}
        <div className="flex flex-col gap-xs">
          <label
            htmlFor="ticket-subject"
            className="text-label-large text-ink-primary dark:text-ink-dark-primary"
          >
            {dict.support.sheet.subjectLabel}
          </label>
          <input
            id="ticket-subject"
            type="text"
            maxLength={SUBJECT_MAX}
            value={subject}
            onChange={(e) => setSubject(e.target.value)}
            className="rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
          />
        </div>
        <div className="flex flex-col gap-xs">
          <label
            htmlFor="ticket-body"
            className="text-label-large text-ink-primary dark:text-ink-dark-primary"
          >
            {dict.support.sheet.bodyLabel}
          </label>
          <textarea
            id="ticket-body"
            rows={4}
            maxLength={MESSAGE_MAX}
            value={body}
            onChange={(e) => setBody(e.target.value)}
            className="rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
          />
        </div>
        {error ? (
          <p role="alert" className="text-body-small text-error dark:text-error-dark">
            {error}
          </p>
        ) : null}
        <button
          type="button"
          disabled={busy || subject.trim() === '' || body.trim() === ''}
          onClick={() => void submit()}
          className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
        >
          {dict.support.sheet.createCta}
        </button>
      </div>
    </Modal>
  );
}
