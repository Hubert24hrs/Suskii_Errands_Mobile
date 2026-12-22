'use client';

import { useQuery } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { jobsRepository } from '@/lib/repositories';
import type { JobAdminView, JobChatMessage } from '@/mocks/types';
import { StateBlock } from '@/components/StateBlock';
import { adminRoles, can, errorText, formatDateTime, useAdminSession } from '../_shared';

const REFRESH_MS = 15_000;
const quiet = 'text-body-small text-ink-secondary dark:text-ink-dark-secondary';

function Line({ message }: { message: JobChatMessage }) {
  const t = dict.jobs.chat;
  const what = message.text ?? (message.kind === 'text' ? '' : t.kinds[message.kind]);
  if (message.from === 'system') {
    return (
      <li className={quiet}>
        {formatDateTime(message.at)} · {what}
      </li>
    );
  }
  return (
    <li className="flex flex-col gap-xs">
      <span className={quiet}>
        {message.name ? `${t.sides[message.from]}, ${message.name}` : t.sides[message.from]} ·{' '}
        {formatDateTime(message.at)}
        {message.withheld ? ` · ${t.withheld}` : ''}
      </span>
      <span className="whitespace-pre-wrap break-words text-body-medium text-ink-primary dark:text-ink-dark-primary">
        {what}
      </span>
      {message.url ? (
        <a
          href={message.url}
          target="_blank"
          rel="noreferrer"
          className="self-start text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
        >
          {t.openFile}
        </a>
      ) : null}
    </li>
  );
}

/**
 * What the two sides of an errand wrote to each other. The server shows it to support once a ticket
 * names the errand and to a dispute officer once it has a dispute, and says the same "nothing" in
 * every other case, so this page cannot say which it was.
 */
export function ErrandChat({ job }: { job: Pick<JobAdminView, 'id' | 'customerId'> }) {
  const t = dict.jobs.chat;
  const role = adminRoles(useAdminSession().data);
  const mayAsk = role !== undefined && (can(role, 'support.read') || can(role, 'disputes.read'));
  const chat = useQuery({
    queryKey: ['jobs', 'chat', job.id],
    queryFn: () => jobsRepository.getChat(job),
    enabled: mayAsk,
    refetchInterval: REFRESH_MS,
    // Somebody's conversation, so it leaves the page's memory with the page.
    gcTime: 0,
  });
  if (!mayAsk) return null;
  return (
    <section
      data-testid="errand-chat"
      className="rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised lg:col-span-2"
    >
      <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.title}</h2>
      <div className="mt-md">
        {chat.isPending ? (
          <StateBlock variant="loading" />
        ) : chat.data === undefined ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(chat.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void chat.refetch()}
          />
        ) : chat.data === null ? (
          <p className={quiet}>{t.none}</p>
        ) : chat.data.length === 0 ? (
          <p className={quiet}>{t.empty}</p>
        ) : (
          <ul className="flex max-h-[32rem] flex-col gap-md overflow-y-auto">
            {chat.data.map((message) => (
              <Line key={message.id} message={message} />
            ))}
          </ul>
        )}
      </div>
    </section>
  );
}
