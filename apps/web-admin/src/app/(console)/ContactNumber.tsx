'use client';

// One person's phone number, for staff who have to call them. It is fetched only on a tap,
// because every read writes an audit row, and held in this component's state and nowhere else:
// closing what it sits in drops the number.

import { useState } from 'react';
import { useRouter } from 'next/navigation';
import { contactRefusal } from '@/lib/contactNumber';
import { dict } from '@/lib/i18n';
import { isAppError } from '@/lib/repositories';
import { telHref } from '@/lib/sos';
import { errorText, isSessionError } from './_shared';

export interface ContactWords {
  label: string;
  showCta: string;
  /** This person may not see the number. */
  refused: string;
  /** Nobody may see it now: the reason for showing it is over. */
  closed: string;
  hint?: string;
}

type ContactState =
  | { kind: 'idle' }
  | { kind: 'loading' }
  | { kind: 'shown'; phone: string }
  | { kind: 'message'; text: string; retry: boolean };

const mutedText = 'text-body-small text-ink-secondary dark:text-ink-dark-secondary';
const secondaryButton =
  'rounded-md border border-outline px-xl py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted';

export function ContactNumber({
  words,
  read,
  onStale,
}: {
  words: ContactWords;
  read: () => Promise<string | null>;
  /** The page around it is out of date: the alert closed, or the job is gone. */
  onStale?: () => void;
}) {
  const router = useRouter();
  const [contact, setContact] = useState<ContactState>({ kind: 'idle' });

  const show = () => {
    setContact({ kind: 'loading' });
    void (async () => {
      try {
        const phone = await read();
        setContact(
          phone === null
            ? { kind: 'message', text: dict.contactNumber.none, retry: false }
            : { kind: 'shown', phone },
        );
      } catch (e) {
        if (isSessionError(e)) {
          router.replace('/sign-in');
          return;
        }
        const refusal = contactRefusal(isAppError(e) ? e.code : undefined);
        setContact({
          kind: 'message',
          text: refusal.words ? words[refusal.words] : errorText(e),
          retry: refusal.retry,
        });
        if (refusal.stale) onStale?.();
      }
    })();
  };

  const href = contact.kind === 'shown' ? telHref(contact.phone) : undefined;
  const mayAsk =
    contact.kind === 'idle' ||
    contact.kind === 'loading' ||
    (contact.kind === 'message' && contact.retry);

  return (
    <section className="flex flex-col gap-sm">
      <h3 className="text-label-large text-ink-primary dark:text-ink-dark-primary">
        {words.label}
      </h3>
      {contact.kind === 'shown' ? (
        <div className="flex flex-wrap items-center gap-md">
          {href ? (
            <a
              href={href}
              aria-label={dict.contactNumber.callLabel.replace('{number}', contact.phone)}
              className="font-mono text-title-medium text-brand-primary underline"
            >
              {contact.phone}
            </a>
          ) : (
            <span className="font-mono text-title-medium text-ink-primary dark:text-ink-dark-primary">
              {contact.phone}
            </span>
          )}
          <button
            type="button"
            onClick={() => setContact({ kind: 'idle' })}
            className={secondaryButton}
          >
            {dict.contactNumber.hideCta}
          </button>
        </div>
      ) : null}
      {contact.kind === 'shown' ? (
        <p className={mutedText}>{dict.contactNumber.typedNote}</p>
      ) : null}
      {contact.kind === 'message' ? (
        <p role="status" className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
          {contact.text}
        </p>
      ) : null}
      {mayAsk ? (
        <div>
          <button
            type="button"
            disabled={contact.kind === 'loading'}
            onClick={show}
            className={secondaryButton}
          >
            {words.showCta}
          </button>
        </div>
      ) : null}
      {words.hint ? <p className={mutedText}>{words.hint}</p> : null}
    </section>
  );
}
