'use client';

// The phone number field and its save (OD-79), shared by the question after sign-up and by
// Settings: a calling code beside a number as people write one, read as E.164 here so a typo is
// caught before the server is asked. The server stays the judge (`set_contact_phone`).

import { useId, useMemo, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { dialCodeOptions, mobileNumberToE164 } from '@/lib/contactPhone';
import { FALLBACK_COUNTRY } from '@/lib/deviceCountry';
import { newIdempotencyKey } from '@/lib/idempotency';
import { bootstrapRepository, ErrorCodes, isAppError, userRepository } from '@/lib/repositories';
import type { ContactPhone } from '@/mocks/types';
import { errorText } from '@/app/[locale]/(app)/requests/_shared';

const fieldClass =
  'rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary';

export function ContactPhoneForm({
  dict,
  submitLabel,
  onSaved,
  onBusyChange,
}: {
  dict: Dictionary;
  submitLabel: string;
  onSaved: (phone: ContactPhone) => void | Promise<void>;
  /** Told when a save starts and ends, so the question after sign-up holds its Sign out meanwhile. */
  onBusyChange?: (busy: boolean) => void;
}) {
  const t = dict.contactPhone;
  const ids = useId();
  const bootstrap = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
    retry: false,
  });
  const country =
    bootstrap.data?.user?.countryCode || bootstrap.data?.countryPack.countryCode || FALLBACK_COUNTRY;
  const { options, selected } = useMemo(() => dialCodeOptions(country), [country]);
  // Until somebody picks a code, the account's own country's stands, even if it arrives late.
  const [picked, setPicked] = useState<string>();
  const code = options.find((o) => o.countryCode === picked) ?? selected;
  const [number, setNumber] = useState('');
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  // One key per number: a retry of the same number replays it, and a corrected number is a new
  // intent with a key of its own, because the server claims a key together with the number.
  const [intent, setIntent] = useState<{ key: string; e164: string } | null>(null);

  function changeBusy(value: boolean) {
    setBusy(value);
    onBusyChange?.(value);
  }

  async function save() {
    if (busy) return;
    const e164 = mobileNumberToE164(number, code.dialCode);
    if (e164 === null) {
      setError(t.invalid);
      return;
    }
    const current = intent?.e164 === e164 ? intent : { key: newIdempotencyKey(), e164 };
    setIntent(current);
    changeBusy(true);
    setError(undefined);
    let phone: ContactPhone;
    try {
      phone = await userRepository.setContactPhone(e164, current.key);
    } catch (e) {
      setError(isAppError(e, ErrorCodes.invalidArgument) ? t.invalid : errorText(dict, e));
      changeBusy(false);
      return;
    }
    setIntent(null);
    setNumber('');
    changeBusy(false);
    await onSaved(phone);
  }

  const numberId = `${ids}-number`;
  const errorId = `${ids}-error`;
  return (
    <form
      noValidate
      onSubmit={(e) => {
        e.preventDefault();
        void save();
      }}
      className="flex flex-col gap-lg"
    >
      <div className="flex flex-col gap-xs">
        <label htmlFor={numberId} className="text-label-large text-ink-primary dark:text-ink-dark-primary">
          {t.fieldLabel}
        </label>
        <div className="flex gap-sm">
          <select
            aria-label={t.codeLabel}
            data-testid="contact-phone-code"
            value={code.countryCode}
            onChange={(e) => {
              setPicked(e.target.value);
              setError(undefined);
            }}
            className={fieldClass}
          >
            {options.map((o) => (
              <option key={o.countryCode} value={o.countryCode}>
                {`${o.countryCode} ${o.dialCode}`}
              </option>
            ))}
          </select>
          <input
            id={numberId}
            data-testid="contact-phone-number"
            type="tel"
            inputMode="tel"
            autoComplete="tel"
            value={number}
            onChange={(e) => {
              setNumber(e.target.value);
              if (error) setError(undefined);
            }}
            aria-invalid={error ? true : undefined}
            aria-describedby={error ? errorId : undefined}
            className={`min-w-0 flex-1 ${fieldClass}`}
          />
        </div>
        {error ? (
          <p id={errorId} role="alert" data-testid="contact-phone-error" className="text-body-small text-error dark:text-error-dark">
            {error}
          </p>
        ) : null}
      </div>
      <button
        type="submit"
        data-testid="contact-phone-save"
        disabled={busy}
        className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
      >
        {submitLabel}
      </button>
    </form>
  );
}
