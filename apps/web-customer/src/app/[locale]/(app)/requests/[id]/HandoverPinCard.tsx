'use client';

import { useState } from 'react';
import type { Dictionary } from '@/lib/i18n/en';
import { jobProgressRepository } from '@/lib/repositories';
import type { HandoverPinKind } from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import { errorText } from '../_shared';

/**
 * Customer-only handover PINs. PINs are never carried on the job object: the server hands them out
 * on demand (`reveal_job_pin`), and every call issues another one with a fresh count of tries. That
 * is the way out when the provider has typed too many wrong ones, so each PIN can be asked for again
 * from here, one at a time: asking for one leaves the other as it is.
 */
export function HandoverPinCard({
  jobId,
  kinds,
  dict,
}: {
  jobId: string;
  kinds: HandoverPinKind[];
  dict: Dictionary;
}) {
  const t = dict.requests.handoverPin;
  const [asking, setAsking] = useState<HandoverPinKind | undefined>(undefined);
  const [pins, setPins] = useState<Partial<Record<HandoverPinKind, string>>>({});
  const [error, setError] = useState<string | null>(null);

  const reveal = async (kind: HandoverPinKind) => {
    setAsking(kind);
    setError(null);
    // The server replaces the PIN before it answers, so the one shown is over even when the answer
    // is lost.
    setPins((current) => ({ ...current, [kind]: undefined }));
    try {
      const pin = await jobProgressRepository.revealHandoverPin(jobId, kind);
      setPins((current) => ({ ...current, [kind]: pin }));
    } catch (e) {
      setError(`${errorText(dict, e)} ${t.mayBeOld}`);
    } finally {
      setAsking(undefined);
    }
  };

  return (
    <section className="rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised">
      <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.title}</h2>
      <p className="mt-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{t.body}</p>
      <p className="mt-xs text-body-small text-warning dark:text-warning-dark">{t.rotateWarning}</p>
      {kinds.map((kind) => {
        const pin = pins[kind];
        return (
          <div
            key={kind}
            data-testid={`handover-pin-${kind}`}
            className="mt-md flex flex-wrap items-center gap-md"
          >
            <span
              id={`handover-pin-label-${kind}`}
              className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary"
            >
              {kind === 'pickup' ? t.pickupLabel : t.deliveryLabel}
            </span>
            {pin ? (
              <>
                <span className="text-headline-medium font-bold tracking-widest text-ink-primary dark:text-ink-dark-primary">
                  {pin}
                </span>
                <CopyButton text={pin} label={dict.common.copy} copiedLabel={dict.common.copied} />
              </>
            ) : null}
            <button
              type="button"
              disabled={asking !== undefined}
              aria-describedby={`handover-pin-label-${kind}`}
              onClick={() => void reveal(kind)}
              className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
            >
              {pin ? t.newCta : t.revealCta}
            </button>
          </div>
        );
      })}
      {error ? (
        <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}
    </section>
  );
}
