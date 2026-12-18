'use client';

import './globals.css';
import { ErrorScreen } from '@/components/ErrorScreen';
import { bodyFont, displayFont } from './fonts';

// Shown when even the root layout fails, in its place, so it brings its own <html> and <body>.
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
        <ErrorScreen digest={error.digest} onRetry={reset} />
      </body>
    </html>
  );
}
