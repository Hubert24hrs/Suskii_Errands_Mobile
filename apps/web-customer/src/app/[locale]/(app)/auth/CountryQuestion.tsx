'use client';

// Where will this person use Suskii? Asked before an account is made when their browser does not
// say, or names a country that is not open yet (OD-90), and from the form's Change button. Every
// open country is a button. The same words as the app's closed_country_page.dart.

import { useEffect, useRef } from 'react';
import type { Dictionary } from '@/lib/i18n/en';
import { countryName } from '@/lib/deviceCountry';

export function CountryQuestion({
  locale,
  t,
  openCountries,
  closedCountry,
  forGoogle = false,
  onPick,
}: {
  locale: string;
  t: Dictionary['auth']['country'];
  openCountries: readonly string[];
  /** Where they are, when Suskii is not open there. */
  closedCountry?: string;
  /** Google signs in and signs up alike, so somebody with an account sees this too. */
  forGoogle?: boolean;
  onPick: (code: string) => void;
}) {
  // It takes the place of what was pressed, so the keyboard and the screen reader go on from here.
  const title = useRef<HTMLHeadingElement>(null);
  useEffect(() => title.current?.focus(), []);

  const name = (code: string) => countryName(code, locale);
  const muted = 'text-body-medium text-ink-secondary dark:text-ink-dark-secondary';
  return (
    <section
      data-testid="auth-country-question"
      aria-labelledby="auth-country-title"
      className="mt-lg flex flex-col gap-md rounded-md border border-outline p-lg dark:border-outline-dark"
    >
      <h2
        id="auth-country-title"
        ref={title}
        tabIndex={-1}
        className="text-title-medium text-ink-primary outline-none dark:text-ink-dark-primary"
      >
        {closedCountry ? t.closedTitle.replace('{country}', name(closedCountry)) : t.question}
      </h2>
      {closedCountry ? (
        <p className={muted}>
          {t.closedBody.replace('{open}', new Intl.ListFormat(locale).format(openCountries.map(name)))}
        </p>
      ) : null}
      {forGoogle ? <p className={muted}>{t.accountKeepsIts}</p> : null}
      <div className="flex flex-wrap gap-sm">
        {openCountries.map((code) => (
          <button
            key={code}
            type="button"
            data-testid={`auth-country-${code}`}
            onClick={() => onPick(code)}
            className="flex-1 whitespace-nowrap rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
          >
            {closedCountry ? t.goOnIn.replace('{country}', name(code)) : name(code)}
          </button>
        ))}
      </div>
    </section>
  );
}
