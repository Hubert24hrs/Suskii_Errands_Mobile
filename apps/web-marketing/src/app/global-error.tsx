'use client';

import './globals.css';
import { ErrorScreen } from '@/components/ErrorScreen';
import errorPageEn from '@/lib/i18n/errorPage.en';
import { bodyFont, displayFont } from './fonts';

// Shown when even the layouts fail, in place of the root layout, so it brings its own <html> and
// <body>; in English, since the locale is part of what failed.
export default function GlobalError({
  error,
  reset,
}: {
  error: Error & { digest?: string };
  reset: () => void;
}) {
  return (
    <html lang="en" className={`${bodyFont.variable} ${displayFont.variable}`}>
      <body className="bg-surface-background font-sans text-body-large text-ink-primary antialiased dark:bg-surface-dark-background dark:text-ink-dark-primary">
        <ErrorScreen t={errorPageEn} digest={error.digest} onRetry={reset} />
      </body>
    </html>
  );
}
