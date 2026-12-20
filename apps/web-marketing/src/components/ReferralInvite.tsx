'use client';

import { useSearchParams } from 'next/navigation';

// The shape the server gives every referral code (the CHECK on referral_codes.code in
// supabase/migrations/20260922120100_referrals.sql). Anything else in the link is not shown:
// this page must never display text chosen by whoever wrote the link.
const REFERRAL_CODE = /^[A-HJ-NP-Z2-9]{8}$/;

/** The code an invitation link carries (`/en/referrals?code=…`), when it carries a real one. */
export function ReferralInvite({
  title,
  codeLabel,
  body,
}: {
  title: string;
  codeLabel: string;
  body: string;
}) {
  const code = (useSearchParams().get('code') ?? '').trim().toUpperCase();
  if (!REFERRAL_CODE.test(code)) return null;

  return (
    <section
      data-testid="referral-invite"
      className="mt-xxl max-w-2xl rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised"
    >
      <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{title}</h2>
      <p className="mt-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
        {codeLabel}:{' '}
        <span
          data-testid="referral-invite-code"
          className="select-all font-semibold text-ink-primary dark:text-ink-dark-primary"
        >
          {code}
        </span>
      </p>
      <p className="mt-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
        {body}
      </p>
    </section>
  );
}
