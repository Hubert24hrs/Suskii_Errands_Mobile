'use client';

// Small pieces the Meet safety tabs share: panels, name-and-value lists, buttons a thumb can hit,
// and the clock the deadlines are read against.

import { useEffect, useState, type ReactNode } from 'react';
import { dict } from '@/lib/i18n';
import { serverNow } from '@/lib/serverClock';
import { isAppError } from '@/lib/repositories';
import type { MeetReportItem } from '@/mocks/types';
import { StatusChip } from '@/components/StatusChip';
import { panelClass } from '../_form';

const tall = 'inline-flex min-h-12 items-center justify-center';

export const primaryButton = `${tall} rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50`;
export const plainButton = `${tall} rounded-md border border-outline-strong px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-strong-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted`;
export const dangerButton = `${tall} rounded-md bg-error px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:opacity-90 disabled:opacity-50 dark:bg-error-dark`;

export const quiet = 'text-ink-secondary dark:text-ink-dark-secondary';
export const strong = 'text-ink-primary dark:text-ink-dark-primary';
export const alertText = 'text-error dark:text-error-dark';

export function Panel({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section className={panelClass} aria-label={title}>
      <h3 className={`text-title-large ${strong}`}>{title}</h3>
      {children}
    </section>
  );
}

/** One name and its value; nothing at all when there is no value. */
export function Fact({ name, children }: { name: string; children: ReactNode }) {
  if (children === undefined || children === null || children === '') return null;
  return (
    <div className="flex flex-col gap-xs">
      <dt className={`text-label-large ${quiet}`}>{name}</dt>
      <dd className={`whitespace-pre-wrap break-words text-body-large ${strong}`}>{children}</dd>
    </div>
  );
}

/** Somebody's own words, set apart from ours. */
export function Quote({ children }: { children: string }) {
  return (
    <blockquote
      className={`whitespace-pre-wrap break-words border-l-4 border-outline-strong pl-md text-body-large dark:border-outline-strong-dark ${strong}`}
    >
      {children}
    </blockquote>
  );
}

/** Where a report came from when nobody on Meet sent it. */
export function OriginChip({ report: { origin, subjectKind } }: { report: MeetReportItem }) {
  if (origin !== 'system') return null;
  const { fromReports, ourCheck } = dict.meetSafety;
  return <StatusChip label={subjectKind === 'meetup' ? fromReports : ourCheck} tone="neutral" />;
}

/** The server's time, again every [everyMs], so "Due in 1 h 20 min" keeps moving. */
export function useServerNow(everyMs = 15_000): Date {
  const [now, setNow] = useState(() => serverNow());
  useEffect(() => {
    const timer = setInterval(() => setNow(serverNow()), everyMs);
    return () => clearInterval(timer);
  }, [everyMs]);
  return now;
}

/** Ask again only when the call may not have arrived: a refusal will not change its mind. */
export const retryLost = (failures: number, error: Error): boolean =>
  failures < 2 && isAppError(error, 'ERR_NETWORK');
