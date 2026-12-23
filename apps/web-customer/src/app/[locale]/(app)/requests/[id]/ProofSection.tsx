'use client';

// What the provider added to show the work is done, with the time the server received it. The
// customer checks it before confirming, because confirming releases the money. Mirrors
// _ProofSection in apps/mobile/lib/features/customer/request_detail_page.dart.

import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { JOB_PROOF_BUCKETS } from '@/lib/privateObjects';
import { providerJobRepository } from '@/lib/repositories';
import type { JobStatus } from '@/mocks/types';
import { PrivateImage } from '@/components/PrivateImage';
import { formatDateTime } from '../_shared';

export const PROOF_STATES: ReadonlySet<JobStatus> = new Set([
  'completed_by_provider',
  'confirmed',
  'settlement_pending',
  'settled',
  'closed',
  'disputed',
]);

export function ProofSection({ jobId, dict }: { jobId: string; dict: Dictionary }) {
  const t = dict.requests.proofs;
  const query = useQuery({
    queryKey: ['requests', jobId, 'proofs'],
    queryFn: () => providerJobRepository.getProofs(jobId),
  });
  const proofs = query.data;

  return (
    <section
      data-testid="request-proofs"
      className="mt-xxl rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised"
    >
      <h2 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">{t.title}</h2>
      {proofs === undefined ? (
        query.isError ? (
          <div role="alert" className="mt-sm flex flex-wrap items-center justify-between gap-md">
            <p className="text-body-medium text-error dark:text-error-dark">{t.loadFailed}</p>
            <button
              type="button"
              onClick={() => void query.refetch()}
              className="min-h-12 text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
            >
              {dict.common.retry}
            </button>
          </div>
        ) : (
          <p className="mt-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
            {dict.common.loading}
          </p>
        )
      ) : proofs.length === 0 ? (
        <p className="mt-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">{t.none}</p>
      ) : (
        <ul className="mt-sm flex flex-wrap gap-lg">
          {proofs.map((proof) => {
            const kind = t.kinds[proof.kind];
            const received = t.received.replace('{time}', formatDateTime(proof.createdAt));
            return (
              <li key={proof.id} className="flex max-w-40 flex-col gap-xs">
                <PrivateImage
                  buckets={JOB_PROOF_BUCKETS}
                  path={proof.storagePath}
                  alt={`${kind}, ${received}`}
                  label={kind}
                  failedLabel={t.photoFailed.replace('{kind}', kind)}
                />
                <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                  {kind} · {received}
                </span>
              </li>
            );
          })}
        </ul>
      )}
    </section>
  );
}
