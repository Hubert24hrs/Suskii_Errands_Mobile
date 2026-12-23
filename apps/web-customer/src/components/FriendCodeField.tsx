'use client';

// Who invited this person: a friend's referral code, or their whole link, typed or pasted at
// sign-up (ContactPhoneForm) and on the Referrals page. Mirrors
// apps/mobile/lib/features/account/friend_code.dart.

import { useId } from 'react';
import type { Dictionary } from '@/lib/i18n/en';
import { withDeadline } from '@/lib/deadline';
import { errorText } from '@/lib/errorText';
import { newIdempotencyKey } from '@/lib/idempotency';
import { forgetReferralCode, referralCodeFrom } from '@/lib/referralLink';
import { AppError, ErrorCodes, referralRepository } from '@/lib/repositories';

/** How long somebody waits before they are told there was no answer: at sign-up everything else
 * is behind this. */
const ANSWER_WITHIN_MS = 10_000;

/** By code, and for the whole site rather than one page: when the answer at sign-up is lost, the
 * same code on the Referrals page is the same request, and is added rather than already used. */
const keys = new Map<string, string>();

/** Records who invited this person. Nothing back once it is recorded, else what is wrong, in
 * words. */
export async function claimFriendCode(dict: Dictionary, typed: string): Promise<string | undefined> {
  const code = referralCodeFrom(typed);
  if (code === null) return dict.referrals.codeInvalid;
  const key = keys.get(code) ?? newIdempotencyKey();
  keys.set(code, key);
  try {
    await withDeadline(referralRepository.claimCode(code, key), ANSWER_WITHIN_MS, () => {
      throw new AppError(ErrorCodes.network);
    });
  } catch (error) {
    return errorText(dict, error);
  }
  keys.delete(code);
  forgetReferralCode();
  return undefined;
}

export function FriendCodeField({
  label,
  helper,
  value,
  onChange,
  error,
  disabled,
  testId,
}: {
  label: string;
  helper?: string;
  value: string;
  onChange: (value: string) => void;
  error?: string;
  disabled?: boolean;
  /** Of the field; its error is `<testId>-error`. */
  testId: string;
}) {
  const ids = useId();
  const inputId = `${ids}-code`;
  const noteId = `${ids}-note`;
  const note = error ?? helper;
  return (
    <div className="flex flex-col gap-xs">
      <label htmlFor={inputId} className="text-label-large text-ink-primary dark:text-ink-dark-primary">
        {label}
      </label>
      {/* No length limit: a pasted link is longer than a code. */}
      <input
        id={inputId}
        data-testid={testId}
        type="text"
        autoComplete="off"
        autoCapitalize="characters"
        spellCheck={false}
        value={value}
        disabled={disabled}
        onChange={(e) => onChange(e.target.value)}
        aria-invalid={error ? true : undefined}
        aria-describedby={note ? noteId : undefined}
        className="w-full rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary disabled:opacity-50 dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
      />
      {error ? (
        <p id={noteId} role="alert" data-testid={`${testId}-error`} className="text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : helper ? (
        <p id={noteId} className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {helper}
        </p>
      ) : null}
    </div>
  );
}
