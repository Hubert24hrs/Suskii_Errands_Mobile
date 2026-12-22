'use client';

// A phone number as people write one, beside the calling code it belongs to (OD-79). It is read as
// E.164 here, so a typo is caught before the server is asked: the server takes nothing else. The
// code starts at the account's own country (`newAccount`: see phoneCountry), and the example
// follows the code.

import { useId, useMemo, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { dialCodeOptions, mobileNumberToE164, type DialCode } from '@/lib/contactPhone';
import { FALLBACK_COUNTRY, browserCountry, phoneCountry } from '@/lib/deviceCountry';
import { bootstrapRepository } from '@/lib/repositories';

const fieldClass =
  'rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary';

export interface PhoneNumber {
  options: DialCode[];
  code: DialCode;
  pickCode: (countryCode: string) => void;
  number: string;
  setNumber: (number: string) => void;
  /** Null while what is typed is not a mobile number. */
  e164: string | null;
}

export function usePhoneNumber({ newAccount = false } = {}): PhoneNumber {
  const bootstrap = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
    retry: false,
  });
  const account =
    bootstrap.data?.user?.countryCode || bootstrap.data?.countryPack.countryCode || FALLBACK_COUNTRY;
  const country = newAccount ? phoneCountry(account, browserCountry(), bootstrap.data?.openCountries) : account;
  const { options, selected } = useMemo(() => dialCodeOptions(country), [country]);
  // Until somebody picks a code, the account's own country's stands, even if it arrives late.
  const [picked, pickCode] = useState<string>();
  const code = options.find((o) => o.countryCode === picked) ?? selected;
  const [number, setNumber] = useState('');
  return { options, code, pickCode, number, setNumber, e164: mobileNumberToE164(number, code.dialCode) };
}

export function PhoneNumberField({
  dict,
  phone,
  label,
  error,
  onEdit,
  testId,
  autoComplete = 'off',
}: {
  dict: Dictionary;
  phone: PhoneNumber;
  label: string;
  error: string | undefined;
  /** At every change, so that the form takes its error away. */
  onEdit: () => void;
  /** Of the group: `<testId>-code`, `<testId>-number` and `<testId>-error`. */
  testId: string;
  /** `tel` for the person's own number. The browser would offer it for somebody else's too. */
  autoComplete?: 'tel' | 'off';
}) {
  const t = dict.contactPhone;
  const ids = useId();
  const numberId = `${ids}-number`;
  const errorId = `${ids}-error`;
  const examples: Partial<Record<string, string>> = t.examples;
  return (
    <div className="flex flex-col gap-xs">
      <label htmlFor={numberId} className="text-label-large text-ink-primary dark:text-ink-dark-primary">
        {label}
      </label>
      <div className="flex gap-sm">
        <select
          aria-label={t.codeLabel}
          data-testid={`${testId}-code`}
          value={phone.code.countryCode}
          onChange={(e) => {
            phone.pickCode(e.target.value);
            onEdit();
          }}
          className={fieldClass}
        >
          {phone.options.map((o) => (
            <option key={o.countryCode} value={o.countryCode}>
              {`${o.countryCode} ${o.dialCode}`}
            </option>
          ))}
        </select>
        <input
          id={numberId}
          data-testid={`${testId}-number`}
          type="tel"
          inputMode="tel"
          autoComplete={autoComplete}
          placeholder={examples[phone.code.countryCode]}
          value={phone.number}
          onChange={(e) => {
            phone.setNumber(e.target.value);
            onEdit();
          }}
          aria-invalid={error ? true : undefined}
          aria-describedby={error ? errorId : undefined}
          className={`min-w-0 flex-1 ${fieldClass}`}
        />
      </div>
      {error ? (
        <p id={errorId} role="alert" data-testid={`${testId}-error`} className="text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}
    </div>
  );
}
