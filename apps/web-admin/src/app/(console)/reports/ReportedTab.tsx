'use client';

// What people reported about errands, meet-ups and each other. Every report about the same meet-up
// is one piece of work, because the server closes them together, but one about a child is always
// taken by itself, so that somebody has read it.

import { useEffect, useRef, useState } from 'react';
import type { UseQueryResult } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { dueText } from '@/lib/meetSafety';
import { isAppError, userReportsRepository } from '@/lib/repositories';
import {
  REPORT_NOTE_LIMIT,
  aboutText,
  goesToMeetSafety,
  isAboutChild,
  needsNote,
  refusalOf,
  removalOf,
  reportDecisions,
  sentByThem,
  toldOf,
  type Removal,
  type ReportDecision,
  type ReportWork,
} from '@/lib/userReports';
import type { CaseContent, CaseDetail, UserReport } from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import type { Column } from '@/components/DataTable';
import { StatusChip } from '@/components/StatusChip';
import { formatDateTime } from '../_shared';
import {
  ConfirmBox,
  NoteField,
  NoticeLine,
  refusalText,
  useDecision,
  useQuestion,
  type Notice,
} from '../meet-safety/Confirm';
import { Steps } from '../meet-safety/Steps';
import {
  Fact,
  Panel,
  Quote,
  alertText,
  plainButton,
  quiet,
  strong,
  useServerNow,
} from '../meet-safety/parts';
import { reasonWord, takenLine, takenWord } from '../meet-safety/words';
import { Choices, effectText } from './Choices';
import { Opener, Queue } from './Queue';
import { What, Who, WithCase } from './What';

const t = dict.userReports;
const shared = dict.meetSafety;

export interface Viewer {
  accountId: string;
  superAdmin: boolean;
  /** Decides in Meet safety as well, so what goes on there from here is theirs already. */
  meetStaff: boolean;
}

export function ReportedTab({
  query,
  works,
  work,
  onOpen,
  ...rest
}: {
  query: UseQueryResult<UserReport[]>;
  works: ReportWork[];
  /** What is open, as the newest list has it. */
  work: ReportWork | undefined;
  viewer: Viewer;
  onOpen: (key: string | null) => void;
  /** Reads the lists again. */
  onChanged: () => Promise<unknown>;
  onDecided: (notice: Notice) => void;
}) {
  const now = useServerNow();
  if (work) return <Work key={work.key} work={work} onBack={() => onOpen(null)} {...rest} />;

  const columns: Column<ReportWork>[] = [
    {
      key: 'reason',
      label: shared.columns.reason,
      render: (row) => (
        <Opener
          onOpen={() => onOpen(row.key)}
          chips={<Chips work={row} viewerId={rest.viewer.accountId} />}
        >
          {reasonWord(row.lead.reason)}
        </Opener>
      ),
    },
    {
      key: 'about',
      label: t.reports.columnAbout,
      render: ({ lead }) => (
        <span className="line-clamp-2 max-w-md break-words">
          {aboutText(lead, t.reports.about)}
        </span>
      ),
    },
    {
      key: 'due',
      label: shared.columns.due,
      render: ({ lead, escalatedAt }) => {
        if (escalatedAt) return t.reports.sentOn.replace('{date}', formatDateTime(escalatedAt));
        const due = dueText(lead.dueAt, now, shared.due);
        return <span className={due.overdue ? alertText : undefined}>{due.text}</span>;
      },
    },
    {
      key: 'received',
      label: shared.columns.received,
      render: ({ lead }) => formatDateTime(lead.createdAt),
    },
  ];

  return (
    <Queue
      query={query}
      intro={t.reports.intro}
      columns={columns}
      rows={works}
      keyOf={(row) => row.key}
      empty={t.reports.empty}
      onOpen={(row) => onOpen(row.key)}
    />
  );
}

function Chips({
  work: { lead, reports, takeId, escalatedAt },
  viewerId,
}: {
  work: ReportWork;
  viewerId: string;
}) {
  return (
    <>
      {lead.urgent ? <StatusChip label={shared.urgent} tone="error" /> : null}
      {escalatedAt ? (
        <StatusChip label={shared.statuses.escalated} tone="info" />
      ) : takeId ? null : (
        <StatusChip label={takenWord(lead.taken, viewerId)} tone="info" />
      )}
      {reports.length > 1 ? (
        <StatusChip
          label={t.reports.many.replace('{n}', String(reports.length))}
          tone="neutral"
        />
      ) : null}
    </>
  );
}

function Work({
  work,
  viewer,
  onBack,
  onChanged,
  onDecided,
}: {
  work: ReportWork;
  viewer: Viewer;
  onBack: () => void;
  onChanged: () => Promise<unknown>;
  onDecided: (notice: Notice) => void;
}) {
  const now = useServerNow();
  const headingRef = useRef<HTMLHeadingElement>(null);
  useEffect(() => headingRef.current?.focus(), []);
  const { lead, reports, escalatedAt } = work;
  const due = dueText(lead.dueAt, now, shared.due);
  const rest = (content: CaseContent | undefined, detail?: CaseDetail) => (
    <>
      <What content={content} takenDown={detail?.takenDown} />
      <Who
        title={t.person.reported}
        name={lead.subjectName}
        accountId={lead.subjectId}
        nobody={lead.kind === 'meetup' ? shared.review.person.deleted : t.person.nobody}
      />
      <Decide
        work={work}
        detail={detail}
        viewer={viewer}
        onChanged={onChanged}
        onDecided={onDecided}
      />
    </>
  );

  return (
    <div className="flex flex-col gap-lg">
      <div>
        <button type="button" className={plainButton} onClick={onBack}>
          {t.reports.back}
        </button>
      </div>

      <div className="flex flex-col gap-md">
        <div className="flex flex-wrap items-center gap-sm">
          <h2
            ref={headingRef}
            tabIndex={-1}
            className={`text-headline-small outline-none ${strong}`}
          >
            {reasonWord(lead.reason)}
          </h2>
          <Chips work={work} viewerId={viewer.accountId} />
        </div>
        <p className={`text-body-medium ${!escalatedAt && due.overdue ? alertText : quiet}`}>
          {escalatedAt
            ? t.reports.sentUp.replace('{date}', formatDateTime(escalatedAt))
            : `${due.text}.`}
        </p>
        <div className="flex flex-wrap items-center gap-md">
          <dl className="min-w-0">
            <Fact name={shared.review.reportNumber}>{lead.id}</Fact>
          </dl>
          <CopyButton
            text={lead.id}
            label={shared.review.copyReport}
            copiedLabel={dict.common.copied}
            className={plainButton}
          />
        </div>
      </div>

      {lead.urgent && (viewer.superAdmin || !escalatedAt) ? (
        <Steps
          intro={shared.review.steps.child_safety}
          steps={[
            ...t.steps.first,
            ...(escalatedAt ? [] : [t.steps.take]),
            ...(lead.kind === 'meetup'
              ? t.steps.meetup[viewer.meetStaff ? 'meetStaff' : 'support']
              : t.steps.errand[viewer.superAdmin ? 'superAdmin' : 'support']),
            ...(viewer.superAdmin && lead.kind === 'errand' && !escalatedAt
              ? [shared.review.actions.waiting]
              : []),
          ]}
          ncmec={viewer.superAdmin && lead.kind === 'errand'}
        />
      ) : null}

      <Panel title={t.reports.listTitle}>
        <ul className="flex flex-col gap-lg">
          {reports.map((report) => (
            <li key={report.id} className="flex flex-col gap-xs">
              <p className={`text-label-large ${strong}`}>{reasonWord(report.reason)}</p>
              <p className={`text-body-small ${quiet}`}>{reportedBy(report)}</p>
              {report.taken ? (
                <p className={`text-body-small ${quiet}`}>
                  {takenLine(report.taken, viewer.accountId)}
                </p>
              ) : reports.length > 1 && report.status === 'open' ? (
                <p className={`text-body-small ${strong}`}>{t.reports.notTaken}</p>
              ) : null}
              {report.details ? (
                <Quote>{report.details}</Quote>
              ) : (
                <p className={`text-body-large ${strong}`}>{shared.review.evidence.noWords}</p>
              )}
            </li>
          ))}
        </ul>
      </Panel>

      {lead.caseId ? (
        <WithCase caseId={lead.caseId}>{(detail) => rest(detail.content, detail)}</WithCase>
      ) : (
        rest(
          lead.errand
            ? { kind: 'request', ...lead.errand }
            : lead.kind === 'meetup'
              ? { kind: 'gone' }
              : undefined,
        )
      )}
    </div>
  );
}

function reportedBy({ reporterId, reporterName, createdAt }: UserReport): string {
  const words = t.reports;
  const date = formatDateTime(createdAt);
  if (!reporterId) return words.byDeleted.replace('{date}', date);
  const sent = reporterName
    ? words.by.replace('{date}', date).replace('{name}', () => reporterName)
    : words.byNoName.replace('{date}', date);
  return `${sent} ${words.byAccount.replace('{id}', reporterId)}`;
}

function Decide({
  work,
  detail,
  viewer,
  onChanged,
  onDecided,
}: {
  work: ReportWork;
  /** Undefined when there is no case, so nothing the server could take down. */
  detail: CaseDetail | undefined;
  viewer: Viewer;
  onChanged: () => Promise<unknown>;
  onDecided: (notice: Notice) => void;
}) {
  const now = useServerNow();
  const { decide, busy, codePrompt } = useDecision('reports.act');
  const { open, ask, close, cancel } = useQuestion<ReportDecision>();
  const [note, setNote] = useState('');
  const [missing, setMissing] = useState(false);
  const [notice, setNotice] = useState<Notice | null>(null);
  const { lead, reports, takeId } = work;
  const removal = detail && removalOf(detail, now);
  const choices = reportDecisions(work, removal, viewer.superAdmin);
  // The list is read again while somebody is being asked, and may no longer offer this one.
  const asked = open !== null && choices.includes(open) ? open : null;

  const blocked = sentByThem(reports, viewer.accountId)
    ? shared.review.problems.own
    : choices.length === 0
      ? shared.review.actions.escalatedAway
      : null;
  if (blocked) {
    return (
      <Panel title={shared.review.actions.title}>
        <p className={`text-body-large ${strong}`}>{blocked}</p>
      </Panel>
    );
  }

  /** Says what came of it once the page shows it too, so what is offered next is right. */
  const stay = async (came: Notice) => {
    close();
    await onChanged();
    setNotice(came);
  };

  const send = async (decision: ReportDecision) => {
    const words = note.trim();
    if (needsNote(decision) && !words) {
      setMissing(true);
      return;
    }
    setNotice(null);
    const id = decision === 'take' ? takeId! : lead.id;
    const result = await decide(`${decision}:${id}:${words}`, (key) => {
      switch (decision) {
        case 'take':
          return userReportsRepository.takeReport(id, key);
        case 'escalate':
          return userReportsRepository.escalateReport(id, key);
        default:
          return userReportsRepository.closeReport(
            id,
            decision === 'dismiss' ? 'dismissed' : 'actioned',
            words || null,
            key,
          );
      }
    });
    if (result.ok) {
      if (decision === 'take') await stay({ ok: true, text: t.decisions.take.done });
      else onDecided({ ok: true, text: doneText(decision, lead, viewer) });
      return;
    }
    const { error } = result;
    const refusal = isAppError(error) ? refusalOf(error) : undefined;
    if (refusal === 'childWaits') {
      await stay({ ok: false, text: t.childWaits });
    } else if (refusal === 'moved' && decision === 'take') {
      await stay({ ok: false, text: t.decisions.take.moved });
    } else if (refusal === 'moved' && decision === 'escalate') {
      await stay({ ok: false, text: shared.review.problems.moved });
    } else if (refusal === 'moved') {
      onDecided({ ok: false, text: t.moved });
    } else if (refusal === 'sentUp' || isAppError(error, 'ERR_REPORT_NOT_FOUND')) {
      onDecided({ ok: false, text: refusalText(error) });
    } else {
      setNotice({ ok: false, text: refusalText(error) });
    }
  };

  const hint = work.takeFirst
    ? t.decisions.takeEach
    : work.sentUp && !work.escalatedAt && !viewer.superAdmin
      ? t.decisions.partSentUp
      : reports.length > 1
        ? t.decisions.together.replace('{n}', String(reports.length))
        : null;

  return (
    <Panel title={shared.review.actions.title}>
      <NoticeLine notice={notice} />
      {hint ? <p className={`text-body-large ${strong}`}>{hint}</p> : null}
      <Choices
        choices={choices}
        removal={removal}
        asked={asked}
        busy={busy}
        onAsk={(id, event) => {
          setNotice(null);
          setMissing(false);
          ask(id, event);
        }}
      />
      {asked ? (
        <ConfirmBox
          key={asked}
          title={t.decisions[asked].confirm}
          rows={confirmRows(asked, work, detail, removal, viewer)}
          danger={asked === 'remove'}
          busy={busy}
          onConfirm={() => void send(asked)}
          onCancel={cancel}
        >
          {asked === 'take' || asked === 'escalate' ? null : (
            <NoteField
              hint={
                asked === 'remove'
                  ? shared.review.actions.noteOptional
                  : t.decisions[asked].noteHint
              }
              value={note}
              limit={REPORT_NOTE_LIMIT}
              busy={busy}
              problem={missing ? shared.review.actions.noteNeeded : null}
              onChange={(text) => {
                setNote(text);
                setMissing(false);
              }}
            />
          )}
        </ConfirmBox>
      ) : null}
      {codePrompt}
    </Panel>
  );
}

function confirmRows(
  asked: ReportDecision,
  { lead, reports, takeId }: ReportWork,
  detail: CaseDetail | undefined,
  removal: Removal | undefined,
  viewer: Viewer,
): Array<[name: string, text: string | null]> {
  const effect = effectText(asked, removal, {
    urgent: lead.urgent,
    superAdmin: viewer.superAdmin,
  });
  const taking = reports.length > 1 ? reports.find(({ id }) => id === takeId) : undefined;
  if (asked === 'take') {
    return [
      [t.decisions.which, taking ? whichText(taking) : null],
      [shared.content.whatHappens, effect],
    ];
  }
  // While a report about a child is open on a meet-up, its host is hidden on Meet.
  const hidesHost =
    lead.kind === 'meetup' && isAboutChild(lead) && lead.subjectId !== undefined;
  const next = t.next[viewer.meetStaff ? 'meetStaff' : 'support'];
  return [
    [
      shared.content.whatHappens,
      asked === 'dismiss' && hidesHost
        ? `${effect} ${shared.review.actions.visibleAgain}`
        : effect,
    ],
    [
      t.next.title,
      goesToMeetSafety(lead, asked) ? (hidesHost ? `${next} ${t.next.hidden}` : next) : null,
    ],
    [
      t.hears,
      asked === 'escalate'
        ? t.told.nobody
        : t.told[detail ? toldOf(detail, asked !== 'dismiss') : 'noCase'],
    ],
    [t.reporters, asked === 'escalate' ? null : t.reportersHear],
  ];
}

function whichText({ reason, createdAt }: UserReport): string {
  return t.decisions.whichOne
    .replace('{reason}', reasonWord(reason))
    .replace('{date}', formatDateTime(createdAt));
}

function doneText(
  decision: Exclude<ReportDecision, 'take'>,
  lead: UserReport,
  viewer: Viewer,
): string {
  const { done } = t.decisions[decision];
  if (goesToMeetSafety(lead, decision)) {
    return `${done} ${viewer.meetStaff ? t.next.doneOwn : t.next.done}`;
  }
  return decision === 'dealtWith' && lead.urgent
    ? t.decisions.dealtWith.doneUrgent.replace('{number}', lead.id)
    : done;
}
