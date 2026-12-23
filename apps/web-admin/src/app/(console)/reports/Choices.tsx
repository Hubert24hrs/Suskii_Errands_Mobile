'use client';

// What may be done with a report or a found text, and what follows from it in words.

import type { MouseEvent } from 'react';
import { dict } from '@/lib/i18n';
import type { Removal, ReportDecision } from '@/lib/userReports';
import { Fact, plainButton } from '../meet-safety/parts';

const t = dict.userReports;

export type Choice = ReportDecision | 'allow';

export function Choices<T extends Choice>({
  choices,
  removal,
  asked,
  busy,
  onAsk,
}: {
  choices: readonly T[];
  removal: Removal | undefined;
  /** The one being asked about, which says itself what it does. */
  asked: T | null;
  busy: boolean;
  onAsk: (choice: T, event: MouseEvent<HTMLElement>) => void;
}) {
  const removable = choices.some((choice) => choice === 'remove');
  return (
    <>
      {removal && removable && asked !== 'remove' ? (
        <dl className="max-w-3xl">
          <Fact name={t.decisions.removeDoes}>{t.removal[removal]}</Fact>
        </dl>
      ) : null}
      <div className="flex flex-wrap gap-sm">
        {choices.map((choice) => (
          <button
            key={choice}
            type="button"
            disabled={busy}
            aria-expanded={asked === choice}
            onClick={(event) => onAsk(choice, event)}
            className={plainButton}
          >
            {t.decisions[choice].cta}
          </button>
        ))}
      </div>
    </>
  );
}

export function effectText(
  choice: Choice,
  removal: Removal | undefined,
  { urgent = false, superAdmin = false } = {},
): string {
  const { take, escalate } = t.decisions;
  if (choice === 'remove') return t.removal[removal ?? 'onlyMarked'];
  if (choice === 'take' && urgent) return take.doesUrgent;
  if (choice === 'escalate' && urgent) {
    return superAdmin ? escalate.doesUrgentOwn : escalate.doesUrgent;
  }
  return t.decisions[choice].does;
}
