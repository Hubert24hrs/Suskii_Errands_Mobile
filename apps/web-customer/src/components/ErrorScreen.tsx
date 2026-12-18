'use client';

import type { ErrorPageDictionary } from '@/lib/i18n/errorPage.en';

/**
 * What a visitor sees when a page fails: a plain message, a way to try again, and Next's digest
 * of a server error as a reference, which is also in the Worker's log next to the error. Never
 * the error's own message, which can carry internals.
 */
export function ErrorScreen({
  t,
  digest,
  onRetry,
}: {
  t: ErrorPageDictionary;
  digest?: string;
  onRetry: () => void;
}) {
  return (
    <div className="mx-auto flex min-h-[60vh] w-full max-w-3xl flex-col items-center justify-center px-lg py-xxxl text-center">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">{t.title}</h1>
      <p className="mt-md text-body-large text-ink-secondary dark:text-ink-dark-secondary">{t.body}</p>
      <button
        type="button"
        onClick={onRetry}
        data-testid="error-retry"
        className="mt-xxl rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
      >
        {t.retry}
      </button>
      {digest ? (
        <p className="mt-lg text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {t.reference}: <code data-testid="error-reference">{digest}</code>
        </p>
      ) : null}
    </div>
  );
}
