'use client';

import { dict } from '@/lib/i18n';
import { jobsRepository } from '@/lib/repositories';
import type { JobParty } from '@/mocks/types';
import { adminRoles, can, useAdminSession } from '../_shared';
import { ContactNumber } from '../ContactNumber';

const PARTIES: readonly JobParty[] = ['customer', 'provider'];

/** Both sides' phone numbers, for the roles that call them about a paid job that is stuck. */
export function PartyContacts({
  requestId,
  onStale,
}: {
  requestId: string;
  onStale?: () => void;
}) {
  const role = adminRoles(useAdminSession().data);
  if (role === undefined || !can(role, 'jobs.contact')) return null;
  const words = dict.jobs.contact;
  return (
    <div className="flex flex-col gap-sm">
      <div className="flex flex-wrap gap-xl">
        {PARTIES.map((party) => (
          <ContactNumber
            key={`${requestId}:${party}`}
            words={{ ...words[party], refused: words.refused, closed: words.closed }}
            read={() => jobsRepository.jobContact(requestId, party)}
            onStale={onStale}
          />
        ))}
      </div>
      <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
        {words.hint}
      </p>
    </div>
  );
}
