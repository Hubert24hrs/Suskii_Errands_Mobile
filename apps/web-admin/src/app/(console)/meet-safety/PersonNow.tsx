'use client';

// The person something is about as they are today: their age, whether other people can see them,
// what has happened with them before and, when a child may be concerned, their whole profile.

import { useEffect } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { isOpenReport } from '@/lib/meetSafety';
import { isAppError, meetSafetyRepository } from '@/lib/repositories';
import type { MeetPerson, MeetReportDetail } from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import { StateBlock } from '@/components/StateBlock';
import { countryName, errorText, formatDateTime, isSessionError } from '../_shared';
import { Content, Pictures } from './Evidence';
import { Fact, Panel, alertText, plainButton, quiet, retryLost, strong } from './parts';
import { outcomeWord, reasonWord, word } from './words';

const t = dict.meetSafety.review.person;

export function usePerson(accountId: string) {
  return useQuery({
    queryKey: ['meet-safety', 'person', accountId],
    queryFn: () => meetSafetyRepository.getPerson(accountId),
    // Audited each time it is read, and not kept after the person is left.
    gcTime: 0,
    refetchOnWindowFocus: false,
    refetchOnReconnect: false,
    retry: retryLost,
  });
}

export function PersonNow({
  accountId,
  nobody = t.deleted,
  reportId,
  profileNow,
  onManage,
}: {
  accountId?: string;
  /** What is said when there is no account to show. */
  nobody?: string;
  /** The report on the screen, which is left out of what became of the others. */
  reportId?: string;
  profileNow?: MeetReportDetail['profileNow'];
  /**
   * Opens them in the Suspensions tab. Without it this is that tab, which lists the suspensions by
   * itself.
   */
  onManage?: (accountId: string) => void;
}) {
  if (accountId === undefined) {
    return (
      <Panel title={t.title}>
        <p className={`text-body-large ${strong}`}>{nobody}</p>
      </Panel>
    );
  }
  return (
    <Panel title={t.title}>
      <div className="flex flex-wrap items-center justify-between gap-sm">
        <dl className="min-w-0">
          <Fact name={t.accountId}>{accountId}</Fact>
        </dl>
        <div className="flex flex-wrap gap-sm">
          <CopyButton
            text={accountId}
            label={t.copyAccount}
            copiedLabel={dict.common.copied}
            className={plainButton}
          />
          {onManage ? (
            <button type="button" className={plainButton} onClick={() => onManage(accountId)}>
              {t.manage}
            </button>
          ) : null}
        </div>
      </div>
      <Summary accountId={accountId} reportId={reportId} suspensions={onManage !== undefined} />
      {profileNow ? (
        <div className="flex flex-col gap-md border-t border-outline pt-md dark:border-outline-dark">
          <h4 className={`text-label-large ${quiet}`}>{t.profileNow}</h4>
          <Content evidence={profileNow.profile} />
          <Pictures
            paths={profileNow.picturePaths}
            words={dict.meetSafety.review.pictures.profile}
          />
        </div>
      ) : null}
    </Panel>
  );
}

function Summary({
  accountId,
  reportId,
  suspensions,
}: {
  accountId: string;
  reportId?: string;
  suspensions: boolean;
}) {
  const router = useRouter();
  const query = usePerson(accountId);

  useEffect(() => {
    if (query.error && isSessionError(query.error)) router.replace('/sign-in');
  }, [query.error, router]);

  if (query.data) {
    return <Facts person={query.data} reportId={reportId} suspensions={suspensions} />;
  }
  if (query.isError) {
    if (isAppError(query.error, 'ERR_PROFILE_NOT_FOUND')) {
      return <p className={`text-body-large ${strong}`}>{t.gone}</p>;
    }
    return (
      <div className="flex flex-wrap items-center gap-md">
        <p role="alert" className={`text-body-medium ${alertText}`}>
          {errorText(query.error)}
        </p>
        <button type="button" className={plainButton} onClick={() => void query.refetch()}>
          {dict.common.retry}
        </button>
      </div>
    );
  }
  return <StateBlock variant="loading" />;
}

function age(person: MeetPerson): string {
  const eligibility = person.eligibility;
  if (eligibility?.status === 'refused_minor') return t.refused;
  if (eligibility?.status === 'revoked') return t.revoked;
  if (eligibility?.age === undefined) return t.ageUnknown;
  const method = word(t.ageMethods, eligibility.method ?? '', '');
  return method ? `${eligibility.age}, ${method}` : String(eligibility.age);
}

/** "until 5 Jan 2027, 12:20", or how it is over. */
export function ending(at: { liftedAt?: Date; endsAt?: Date }): string {
  if (at.liftedAt) return t.lifted.replace('{date}', formatDateTime(at.liftedAt));
  if (!at.endsAt) return t.permanent;
  return (at.endsAt.getTime() < Date.now() ? t.ended : t.until).replace(
    '{date}',
    formatDateTime(at.endsAt),
  );
}

function Facts({
  person,
  reportId,
  suspensions,
}: {
  person: MeetPerson;
  reportId?: string;
  suspensions: boolean;
}) {
  const { profile } = person;
  const others = person.recentReports.filter((r) => r.id !== reportId);
  const list = (items: string[]) => (items.length > 0 ? items.join(', ') : t.none);
  return (
    <dl className="grid gap-lg sm:grid-cols-2">
      <Fact name={t.country}>{person.country && countryName(person.country)}</Fact>
      <Fact name={t.age}>{age(person)}</Fact>
      <Fact name={t.profile}>
        {profile
          ? [
              word(t.profileStatuses, profile.status),
              ...(profile.paused ? [t.paused] : []),
              ...(profile.verified ? [t.verified] : []),
            ].join(', ')
          : t.noProfile}
      </Fact>
      {profile ? (
        <>
          <Fact name={t.hold}>
            {profile.holdReason ? word(t.holds, profile.holdReason) : t.notHeld}
          </Fact>
          <Fact name={t.joined}>{formatDateTime(profile.createdAt)}</Fact>
          <Fact name={t.photos}>
            {list(
              person.photos.map(({ status, count }) => `${count} ${word(t.photoStatuses, status)}`),
            )}
          </Fact>
        </>
      ) : null}
      <Fact name={reportId ? t.reports : t.reportsAll}>
        {list(person.reports.map(({ reason, count }) => `${reasonWord(reason)} (${count})`))}
      </Fact>
      {others.length > 0 ? (
        <Fact name={reportId ? t.others : t.othersAll}>
          <History
            items={others.map((r) =>
              t.otherReport
                .replace('{reason}', reasonWord(r.reason))
                .replace(
                  '{outcome}',
                  isOpenReport(r.status)
                    ? dict.meetSafety.statuses[r.status]
                    : outcomeWord(r.outcome ?? r.status),
                )
                .replace('{date}', formatDateTime(r.createdAt)),
            )}
          />
        </Fact>
      ) : null}
      <Fact name={t.events}>
        {list(person.events.map(({ kind, count }) => `${word(t.eventKinds, kind)} (${count})`))}
      </Fact>
      <Fact name={t.restrictions}>
        <History
          items={person.restrictions.map(
            (r) => `${word(t.restrictionScopes, r.scope)}, ${ending(r)}`,
          )}
        />
      </Fact>
      {suspensions ? (
        <Fact name={t.suspensions}>
          <History
            items={person.suspensions.map((s) => {
              const line = [
                word(t.suspensionReasons, s.reason),
                ending(s),
                ...(s.banRequested && !s.liftedAt ? [t.banRequested] : []),
              ].join(', ');
              return s.note ? `${line}. ${dict.meetSafety.review.staffNote}: ${s.note}` : line;
            })}
          />
        </Fact>
      ) : null}
    </dl>
  );
}

function History({ items }: { items: string[] }) {
  if (items.length === 0) return t.none;
  return (
    <ul className="flex flex-col gap-xs">
      {items.map((item, i) => (
        <li key={i}>{item}</li>
      ))}
    </ul>
  );
}
