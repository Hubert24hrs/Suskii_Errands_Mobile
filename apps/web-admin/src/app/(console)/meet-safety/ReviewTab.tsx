'use client';

import { useCallback, useEffect, useRef, type RefObject } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { dueText, isOpenReport, isUrgent, type MeetViewer } from '@/lib/meetSafety';
import { meetSafetyRepository } from '@/lib/repositories';
import type { MeetReportDetail } from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { errorText, formatDateTime, isSessionError } from '../_shared';
import { Actions } from './Actions';
import { Evidence } from './Evidence';
import { PersonNow } from './PersonNow';
import { Fact, alertText, plainButton, quiet, retryLost, strong, useServerNow } from './parts';
import { outcomeWord, reasonWord, subjectWord } from './words';

const t = dict.meetSafety.review;

export function ReviewTab({
  reportId,
  ...rest
}: {
  reportId: string | null;
  viewer: MeetViewer;
  onBack: () => void;
  onPerson: (accountId: string) => void;
  onClosed: (message: string) => void;
}) {
  if (reportId === null) {
    return (
      <div className="flex flex-col items-center">
        <StateBlock variant="empty" emptyTitle={t.nothingChosen} emptyBody={t.nothingChosenBody} />
        <button type="button" className={plainButton} onClick={rest.onBack}>
          {t.back}
        </button>
      </div>
    );
  }
  return <Review key={reportId} reportId={reportId} {...rest} />;
}

function Review({
  reportId,
  viewer,
  onBack,
  onPerson,
  onClosed,
}: {
  reportId: string;
  viewer: MeetViewer;
  onBack: () => void;
  onPerson: (accountId: string) => void;
  onClosed: (message: string) => void;
}) {
  const router = useRouter();
  const queryClient = useQueryClient();
  const headingRef = useRef<HTMLHeadingElement>(null);
  const query = useQuery({
    queryKey: ['meet-safety', 'report', reportId],
    queryFn: () => meetSafetyRepository.getReport(reportId),
    // Each read is written to the audit log, so nothing reads it again unasked, and what somebody
    // reported is not kept in the page once the report is left.
    gcTime: 0,
    refetchOnWindowFocus: false,
    refetchOnReconnect: false,
    retry: retryLost,
  });
  const report = query.data;
  const loaded = report !== undefined;

  useEffect(() => {
    if (query.error && isSessionError(query.error)) router.replace('/sign-in');
  }, [query.error, router]);

  useEffect(() => {
    if (loaded) headingRef.current?.focus();
  }, [loaded]);

  const { refetch } = query;
  const reload = useCallback(async () => {
    // Suspending somebody changes who they are now as much as it changes the report.
    void queryClient.invalidateQueries({ queryKey: ['meet-safety', 'person'] });
    return (await refetch()).data;
  }, [queryClient, refetch]);

  return (
    <div className="flex flex-col gap-lg">
      <div>
        <button type="button" className={plainButton} onClick={onBack}>
          {t.back}
        </button>
      </div>
      {report ? (
        <>
          <Heading report={report} viewer={viewer} headingRef={headingRef} />
          {isUrgent(report.reason) && isOpenReport(report.status) ? (
            <Steps reason={report.reason} />
          ) : null}
          <Evidence report={report} />
          <PersonNow
            accountId={report.subjectId}
            nobody={report.subjectKind === 'none' ? t.person.nobody : undefined}
            reportId={report.id}
            profileNow={report.profileNow}
            onManage={onPerson}
          />
          <Actions report={report} viewer={viewer} onChanged={reload} onClosed={onClosed} />
        </>
      ) : query.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(query.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void refetch()}
        />
      ) : (
        <StateBlock variant="loading" />
      )}
    </div>
  );
}

function Heading({
  report,
  viewer,
  headingRef,
}: {
  report: MeetReportDetail;
  viewer: MeetViewer;
  headingRef: RefObject<HTMLHeadingElement | null>;
}) {
  const now = useServerNow();
  const due = dueText(report.dueAt, now, dict.meetSafety.due);
  const open = isOpenReport(report.status);
  return (
    <div className="flex flex-col gap-md">
      <div className="flex flex-wrap items-center gap-sm">
        <h2
          ref={headingRef}
          tabIndex={-1}
          className={`text-headline-small outline-none ${strong}`}
        >
          {reasonWord(report.reason)}
        </h2>
        {isUrgent(report.reason) ? (
          <StatusChip label={dict.meetSafety.urgent} tone="error" />
        ) : null}
        <StatusChip
          label={dict.meetSafety.statuses[report.status]}
          tone={open ? 'warning' : 'neutral'}
        />
        {report.origin === 'system' ? (
          <StatusChip label={dict.meetSafety.ourCheck} tone="neutral" />
        ) : null}
      </div>
      <p className={`text-body-medium ${quiet}`}>
        {subjectWord(report.subjectKind)}.{' '}
        {t.received.replace('{date}', formatDateTime(report.createdAt))}.{' '}
        {open ? (
          <span className={due.overdue ? alertText : undefined}>{due.text}.</span>
        ) : report.resolvedAt ? (
          `${t.closedOn.replace('{date}', formatDateTime(report.resolvedAt))}.`
        ) : null}
      </p>
      {report.suspendedUntil ? (
        <p className={`text-body-large ${strong}`}>
          {report.suspendedUntil === 'permanent'
            ? t.suspendedForGood
            : t.suspendedUntil.replace('{date}', formatDateTime(report.suspendedUntil))}
        </p>
      ) : null}
      <div className="flex flex-wrap items-center gap-md">
        <dl className="min-w-0">
          <Fact name={t.reportNumber}>{report.id}</Fact>
        </dl>
        <CopyButton
          text={report.id}
          label={t.copyReport}
          copiedLabel={dict.common.copied}
          className={plainButton}
        />
      </div>
      {report.note || report.outcome ? (
        <dl className="flex flex-col gap-md">
          <Fact name={dict.meetSafety.columns.outcome}>
            {report.outcome ? outcomeWord(report.outcome) : undefined}
          </Fact>
          <Fact name={t.closedBy}>
            {report.resolvedBy === viewer.accountId ? t.you : report.resolvedBy}
          </Fact>
          <Fact name={t.staffNote}>{report.note}</Fact>
        </dl>
      ) : null}
    </div>
  );
}

/** RB-17 sections 3 and 4, short enough to be read while a child may be in danger. */
function Steps({ reason }: { reason: string }) {
  const steps = t.steps;
  return (
    <section
      aria-label={steps.title}
      className={`flex flex-col gap-md rounded-lg border-2 border-error p-xl dark:border-error-dark ${strong}`}
    >
      <h3 className="text-title-large">{steps.title}</h3>
      <p className="text-body-large">
        {reason === 'underage' ? steps.underage : steps.child_safety}
      </p>
      <ol className="flex list-decimal flex-col gap-sm pl-xl text-body-large">
        {steps.list.map((step) => (
          <li key={step}>{step}</li>
        ))}
      </ol>
      <p>
        <a
          href="https://report.cybertip.org/"
          target="_blank"
          rel="noopener noreferrer"
          className="inline-flex min-h-12 items-center text-label-large underline underline-offset-4"
        >
          {steps.ncmecLink}
        </a>
      </p>
      <p className="text-label-large">{steps.never}</p>
    </section>
  );
}
