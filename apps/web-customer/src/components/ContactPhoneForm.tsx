'use client';

// The account's own phone number and its save (OD-79), shared by the question after sign-up and
// by Settings. The server stays the judge (`set_contact_phone`). After sign-up it also takes the
// code of whoever invited this person, which is optional: the number is saved whatever becomes
// of it.

import { useState } from 'react';
import type { Dictionary } from '@/lib/i18n/en';
import { newIdempotencyKey } from '@/lib/idempotency';
import { forgetReferralCode, keptReferralCode } from '@/lib/referralLink';
import { ErrorCodes, isAppError, userRepository } from '@/lib/repositories';
import type { ContactPhone } from '@/mocks/types';
import { errorText } from '@/app/[locale]/(app)/requests/_shared';
import { FriendCodeField, claimFriendCode } from './FriendCodeField';
import { PhoneNumberField, usePhoneNumber } from './PhoneNumberField';

export function ContactPhoneForm({
  dict,
  submitLabel,
  onSaved,
  newAccount = false,
  onBusyChange,
  asksFriendCode = false,
  onNumberSaved,
}: {
  dict: Dictionary;
  submitLabel: string;
  onSaved: (phone: ContactPhone) => void | Promise<void>;
  /** The question after sign-up, and not the change in Settings. */
  newAccount?: boolean;
  /** Told when a save starts and ends, so the question after sign-up holds its Sign out meanwhile. */
  onBusyChange?: (busy: boolean) => void;
  /** Also asks who invited this person, starting from the code of the link they came through. */
  asksFriendCode?: boolean;
  /** Told as soon as the number is saved, before a friend's code is checked. */
  onNumberSaved?: () => void;
}) {
  const t = dict.contactPhone;
  const number = usePhoneNumber({ newAccount });
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  // One key per number: a retry of the same number replays it, and a corrected number is a new
  // intent with a key of its own, because the server claims a key together with the number.
  const [intent, setIntent] = useState<{ key: string; e164: string } | null>(null);
  const [friendCode, setFriendCode] = useState(() => (asksFriendCode ? keptReferralCode() : ''));
  const [friendCodeError, setFriendCodeError] = useState<string>();
  // The number already saved here, so another try with a friend's code does not save it again.
  const [saved, setSaved] = useState<{ e164: string; phone: ContactPhone } | null>(null);

  function changeBusy(value: boolean) {
    setBusy(value);
    onBusyChange?.(value);
  }

  async function save({ withoutCode = false } = {}) {
    if (busy) return;
    const { e164 } = number;
    if (e164 === null) {
      setError(t.invalid);
      return;
    }
    changeBusy(true);
    setError(undefined);
    setFriendCodeError(undefined);
    let phone: ContactPhone;
    if (saved?.e164 === e164) {
      phone = saved.phone;
    } else {
      const current = intent?.e164 === e164 ? intent : { key: newIdempotencyKey(), e164 };
      setIntent(current);
      try {
        phone = await userRepository.setContactPhone(e164, current.key);
      } catch (e) {
        setError(isAppError(e, ErrorCodes.invalidArgument) ? t.invalid : errorText(dict, e));
        changeBusy(false);
        return;
      }
      setIntent(null);
      setSaved({ e164, phone });
      onNumberSaved?.();
    }
    if (asksFriendCode) {
      if (!withoutCode && friendCode.trim() !== '') {
        const problem = await claimFriendCode(dict, friendCode);
        if (problem !== undefined) {
          setFriendCodeError(problem);
          changeBusy(false);
          return;
        }
      }
      // Added or left out: it is not asked for again.
      forgetReferralCode();
    }
    setSaved(null);
    number.setNumber('');
    changeBusy(false);
    await onSaved(phone);
  }

  return (
    <form
      noValidate
      onSubmit={(e) => {
        e.preventDefault();
        void save();
      }}
      className="flex flex-col gap-lg"
    >
      <PhoneNumberField
        dict={dict}
        phone={number}
        label={t.fieldLabel}
        error={error}
        onEdit={() => setError(undefined)}
        testId="contact-phone"
        autoComplete="tel"
      />
      {asksFriendCode ? (
        <FriendCodeField
          label={dict.referrals.codeOptional}
          helper={dict.referrals.codeHelper}
          value={friendCode}
          onChange={(value) => {
            setFriendCode(value);
            setFriendCodeError(undefined);
          }}
          error={friendCodeError}
          disabled={busy}
          testId="contact-phone-friend-code"
        />
      ) : null}
      <button
        type="submit"
        data-testid="contact-phone-save"
        disabled={busy}
        className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
      >
        {submitLabel}
      </button>
      {friendCodeError !== undefined ? (
        <button
          type="button"
          data-testid="contact-phone-no-friend-code"
          disabled={busy}
          onClick={() => void save({ withoutCode: true })}
          className="rounded-md border border-outline px-xl py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:border-brand-primary disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary"
        >
          {dict.referrals.goOnWithout}
        </button>
      ) : null}
    </form>
  );
}
