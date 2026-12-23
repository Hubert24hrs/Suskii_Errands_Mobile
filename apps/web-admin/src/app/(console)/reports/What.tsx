'use client';

// What a report or a found text is about, and the person behind it, as they are now.

import { useEffect, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import Link from 'next/link';
import { useQuery } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { userReportsRepository } from '@/lib/repositories';
import type { CaseContent, CaseDetail } from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import { StateBlock } from '@/components/StateBlock';
import { countryName, errorText, formatDateTime, isSessionError } from '../_shared';
import {
  Fact,
  Panel,
  Quote,
  plainButton,
  quiet,
  retryLost,
  strong,
  useServerNow,
} from '../meet-safety/parts';
import { word } from '../meet-safety/words';

const t = dict.userReports.what;
const person = dict.userReports.person;

/** Reads a case and shows [children] with it, and until then why it is not there. */
export function WithCase({
  caseId,
  children,
}: {
  caseId: string;
  children: (detail: CaseDetail) => ReactNode;
}) {
  const router = useRouter();
  const query = useQuery({
    queryKey: ['user-reports', 'case', caseId],
    queryFn: () => userReportsRepository.getCase(caseId),
    // Every look at a case is written to the audit log, so opening it once is one look.
    refetchOnWindowFocus: false,
    refetchOnReconnect: false,
    gcTime: 0,
    retry: retryLost,
  });
  useEffect(() => {
    if (query.error && isSessionError(query.error)) router.replace('/sign-in');
  }, [query.error, router]);

  if (query.data) return children(query.data);
  return query.isError ? (
    <StateBlock
      variant="error"
      errorMessage={errorText(query.error)}
      retryLabel={dict.common.retry}
      onRetry={() => void query.refetch()}
    />
  ) : (
    <StateBlock variant="loading" />
  );
}

/** [content] is undefined when a report names a person and nothing else. */
export function What({
  content,
  takenDown = false,
}: {
  content: CaseContent | undefined;
  takenDown?: boolean;
}) {
  return (
    <Panel title={t.title}>
      {takenDown ? <p className={`text-label-large ${strong}`}>{t.takenDown}</p> : null}
      {content ? (
        <Content content={content} takenDown={takenDown} />
      ) : (
        <p className={`text-body-large ${strong}`}>{t.onlyPerson}</p>
      )}
    </Panel>
  );
}

function Content({ content, takenDown }: { content: CaseContent; takenDown: boolean }) {
  const now = useServerNow();
  switch (content.kind) {
    case 'meetup': {
      const over = content.endsAt.getTime() <= now.getTime();
      const state = content.erased
        ? t.erased
        : takenDown
          ? null
          : content.status !== 'published'
            ? t.off
            : over
              ? t.over
              : null;
      return (
        <>
          {state ? <p className={`text-label-large ${strong}`}>{state}</p> : null}
          <Words title={t.meetup} text={content.title} />
          {content.text ? <Words title={t.words} text={content.text} /> : null}
          <dl className="grid gap-md md:grid-cols-2">
            <Fact name={t.venue}>{content.venue}</Fact>
            <Fact name={t.when}>
              {t.fromTo
                .replace('{start}', formatDateTime(content.startsAt))
                .replace('{end}', formatDateTime(content.endsAt))}
            </Fact>
            <Fact name={t.going}>{String(content.going)}</Fact>
            <Fact name={t.host}>{content.hostName}</Fact>
          </dl>
        </>
      );
    }
    case 'request':
      return (
        <>
          {content.label ? <Words title={t.errand} text={content.label} /> : null}
          <Words title={t.words} text={content.text} />
          <dl>
            <Fact name={t.status}>{word(dict.jobs.statuses, content.status)}</Fact>
          </dl>
          <ErrandLink errandId={content.id} />
        </>
      );
    case 'message':
      return (
        <>
          <Words title={t.words} text={content.text} />
          <ErrandLink errandId={content.errandId} />
        </>
      );
    case 'rating':
      return (
        <>
          <Words title={t.words} text={content.text} />
          <dl className="grid gap-md md:grid-cols-2">
            <Fact name={t.stars}>{t.starsOf.replace('{n}', String(content.stars))}</Fact>
            <Fact name={t.tags}>
              {content.tags.map((tag) => word(t.tagWords, tag)).join(', ')}
            </Fact>
          </dl>
          <ErrandLink errandId={content.errandId} />
        </>
      );
    case 'profile':
      return <Words title={dict.userReports.kinds.profile} text={content.name} />;
    default:
      return <p className={`text-body-large ${strong}`}>{t[content.kind]}</p>;
  }
}

function Words({ title, text }: { title: string; text: string | undefined }) {
  return (
    <div className="flex flex-col gap-xs">
      <p className={`text-label-large ${quiet}`}>{title}</p>
      {text ? <Quote>{text}</Quote> : <p className={`text-body-large ${strong}`}>{t.noWords}</p>}
    </div>
  );
}

function ErrandLink({ errandId }: { errandId: string | undefined }) {
  if (!errandId) return null;
  return (
    <p>
      <Link href={`/jobs/${errandId}`} className={plainButton}>
        {t.openErrand}
      </Link>
    </p>
  );
}

/** Who to look up elsewhere: nothing on this page stops a person. */
export function Who({
  title,
  name,
  accountId,
  country,
  nobody,
}: {
  title: string;
  name?: string;
  accountId: string | undefined;
  country: string | undefined;
  /** What to say when there is no account to name. */
  nobody: string;
}) {
  const words = dict.meetSafety.review;
  return (
    <Panel title={title}>
      {accountId ? (
        <>
          <div className="flex flex-wrap items-start justify-between gap-md">
            <dl className="flex min-w-0 flex-wrap gap-xl">
              <Fact name={words.evidence.firstName}>{name}</Fact>
              <Fact name={words.person.accountId}>{accountId}</Fact>
              <Fact name={words.person.country}>{country && countryName(country)}</Fact>
            </dl>
            <CopyButton
              text={accountId}
              label={words.person.copyAccount}
              copiedLabel={dict.common.copied}
              className={plainButton}
            />
          </div>
          <p className={`max-w-3xl text-body-medium ${quiet}`}>{person.suspend}</p>
        </>
      ) : (
        <p className={`text-body-large ${strong}`}>{nobody}</p>
      )}
    </Panel>
  );
}
