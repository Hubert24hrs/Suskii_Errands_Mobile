// RB-17 sections 3 and 4, short enough to be read while a child may be in danger. Shown above
// everything else on the page.

import { dict } from '@/lib/i18n';
import { strong } from './parts';

const t = dict.meetSafety.review.steps;

export function Steps({
  intro,
  steps,
  ncmec = true,
}: {
  intro: string;
  steps: readonly string[];
  /** Whether sending it to NCMEC is one of the steps. */
  ncmec?: boolean;
}) {
  return (
    <section
      aria-label={t.title}
      className={`flex flex-col gap-md rounded-lg border-2 border-error p-xl dark:border-error-dark ${strong}`}
    >
      <h3 className="text-title-large">{t.title}</h3>
      <p className="text-body-large">{intro}</p>
      <ol className="flex list-decimal flex-col gap-sm pl-xl text-body-large">
        {steps.map((step) => (
          <li key={step}>{step}</li>
        ))}
      </ol>
      {ncmec ? (
        <p>
          <a
            href="https://report.cybertip.org/"
            target="_blank"
            rel="noopener noreferrer"
            className="inline-flex min-h-12 items-center text-label-large underline underline-offset-4"
          >
            {t.ncmecLink}
          </a>
        </p>
      ) : null}
      <p className="text-label-large">{t.never}</p>
    </section>
  );
}
