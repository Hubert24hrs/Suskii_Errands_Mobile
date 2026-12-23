'use client';

import { useEffect, useId, useState } from 'react';
import { exponentOf } from '@/lib/money';
import { amountText, amountToMinor, minorToAmountText } from '@/lib/moneyInput';

// The one exponent table (@/lib/money). A local copy here missed RWF, so every Rwandan amount
// typed on the web went to the server 100x too large. An unknown code still renders, at 2.
function fieldExponent(currency: string): number {
  try {
    return exponentOf(currency);
  } catch {
    return 2;
  }
}

export function MoneyField({
  label,
  currency,
  valueMinor,
  onChange,
  hint,
}: {
  label: string;
  currency: string;
  valueMinor: number | null;
  onChange: (minor: number | null) => void;
  hint?: string;
}) {
  const id = useId();
  const exponent = fieldExponent(currency);
  // What was typed and the amount it was reported as. The text stays the person's own: made again
  // from the amount after every key, "1" became "1.00" and the "5" after it was lost. It is made
  // from the amount only when that came from elsewhere, such as a saved receipt or a cleared form.
  const [typed, setTyped] = useState<{ text: string; minor: number | null; exponent: number }>({
    text: '',
    minor: null,
    exponent,
  });
  const text =
    valueMinor === typed.minor
      ? typed.text
      : valueMinor === null
        ? ''
        : minorToAmountText(valueMinor, exponent);

  const take = (raw: string) => {
    const kept = amountText(raw, exponent);
    const minor = amountToMinor(kept, exponent);
    setTyped({ text: kept, minor, exponent });
    // "15" and "15." are one amount, so a withdrawal of it stays one intent.
    if (minor !== valueMinor) onChange(minor);
  };

  // The country's currency can arrive after somebody has started typing, and the same "1500" is
  // 150000 in kobo but 1500 in francs: the text is kept and counted again.
  useEffect(() => {
    if (typed.exponent !== exponent && typed.minor !== null && typed.minor === valueMinor) take(typed.text);
    // Only when the currency changes.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [exponent]);

  return (
    <div className="flex flex-col gap-xs">
      <label
        htmlFor={id}
        className="text-label-large text-ink-primary dark:text-ink-dark-primary"
      >
        {label}
      </label>
      <div className="flex items-center gap-sm rounded-md border border-outline bg-surface-raised px-md py-sm transition-colors duration-normal ease-standard focus-within:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised">
        <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
          {currency}
        </span>
        <input
          id={id}
          type="text"
          inputMode="decimal"
          value={text}
          placeholder={exponent === 0 ? '0' : '0.00'}
          onChange={(e) => take(e.target.value)}
          className="w-full bg-transparent text-body-large text-ink-primary outline-none placeholder:text-ink-secondary dark:text-ink-dark-primary dark:placeholder:text-ink-dark-secondary"
        />
      </div>
      {hint ? (
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{hint}</p>
      ) : null}
    </div>
  );
}
