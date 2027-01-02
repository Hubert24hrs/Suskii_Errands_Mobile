'use client';

import { useState } from 'react';
import type { Dictionary } from '@/lib/i18n/en';

/**
 * "Verified" beside a provider's name: Suskii has approved this person's ID. It is shown where the
 * server says so and nowhere else; a provider who is not verified gets no mark and no word about it. A
 * shield and a word, because Meet's blue tick means something else. What it means is said on a tap, and
 * read out by a screen reader at once.
 */
export function VerifiedBadge({ dict }: { dict: Dictionary }) {
  const { verifiedBadge, verifiedBadgeMeaning } = dict.offers;
  const [open, setOpen] = useState(false);
  return (
    <>
      <button
        type="button"
        data-testid="verified-badge"
        title={verifiedBadgeMeaning}
        aria-label={`${verifiedBadge}. ${verifiedBadgeMeaning}`}
        aria-expanded={open}
        onClick={() => setOpen(!open)}
        className="inline-flex shrink-0 items-center gap-xs rounded-pill border border-success bg-surface-raised px-sm py-xs text-label-small text-success dark:border-success-dark dark:bg-surface-dark-raised dark:text-success-dark"
      >
        <svg aria-hidden viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round">
          <path d="M12 3l7.5 3v5.5c0 4.6-3.1 8-7.5 9.5-4.4-1.5-7.5-4.9-7.5-9.5V6z" />
          <path d="M8.7 12l2.3 2.3 4.3-4.6" />
        </svg>
        {verifiedBadge}
      </button>
      {open ? (
        <span
          data-testid="verified-badge-meaning"
          className="text-body-small text-ink-secondary dark:text-ink-dark-secondary"
        >
          {verifiedBadgeMeaning}
        </span>
      ) : null}
    </>
  );
}
