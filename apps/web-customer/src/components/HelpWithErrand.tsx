'use client';

import { useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { isOnErrand } from '@/lib/jobPeople';
import { userRepository } from '@/lib/repositories';
import type { JobRequest } from '@/mocks/types';
import { NewTicketModal } from './NewTicketModal';

/**
 * Asks support for help from the errand itself, for both sides of it. Support may read an errand's
 * chat only when a ticket names the errand, and nobody has to describe which one they mean. Mirrors
 * apps/mobile/lib/features/shared/job_help_button.dart.
 */
export function HelpWithErrand({
  job,
  service,
  locale,
  dict,
  className = '',
}: {
  job: JobRequest;
  /** The errand's service in the reader's words, which starts the ticket's subject. */
  service: string;
  locale: Locale;
  dict: Dictionary;
  className?: string;
}) {
  const t = dict.support;
  const [open, setOpen] = useState(false);
  const me = useQuery({ queryKey: ['user', 'me'], queryFn: () => userRepository.getProfile() }).data?.id;
  // A colleague sees an errand of their business without being on it, and the server takes a ticket
  // about an errand only from somebody who is.
  if (!isOnErrand(job, me)) return null;
  return (
    <div className={className}>
      <button
        type="button"
        data-testid="job-help"
        onClick={() => setOpen(true)}
        className="text-label-large text-brand-primary underline-offset-4 hover:underline dark:text-brand-secondary"
      >
        {t.errandCta}
      </button>
      {open ? (
        <NewTicketModal
          locale={locale}
          dict={dict}
          jobId={job.id}
          startSubject={t.errandSubject.replace('{service}', service)}
          onClose={() => setOpen(false)}
        />
      ) : null}
    </div>
  );
}
