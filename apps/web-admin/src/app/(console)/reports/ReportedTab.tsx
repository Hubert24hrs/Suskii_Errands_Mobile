'use client';

// What people reported about errands, meet-ups and each other. Every report about the same meet-up
// is one piece of work, because the server decides them together.

import { useEffect, useRef, useState } from 'react';
import type { UseQueryResult } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { dueText } from '@/lib/meetSafety';
import { isAppError, userReportsRepository } from '@/lib/repositories';
import {
  REPORT_NOTE_LIMIT,
  aboutText,
  needsNote,
  removalOf,
  reportDecisions,
  sentByThem,
  toldOf,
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
import { reasonWord } from '../meet-safety/words';
import { Choices, effectText } from './Choices';
import { Opener, Queue } from './Queue';
import { What, Who, WithCase } from './What';

const t = dict.userReports;
const shared = dict.meetSafety;

export interface Viewer {
  accountId: string;
  superAdmin: boolean;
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
  onTaken: () => void;
  onDecided: (notice: Notice) => void;
}) {
  const now = useServerNow();
  if (work) return <Work key={work.key} work={work} onBack={() => onOpen(null)} {...rest} />;

  const columns: Column<ReportWork>[] = [
    {
      key: 'reason',
      label: shared.columns.reason,
      render: (row) => (
        <Opener onOpen={() => onOpen(row.key)} chips={<Chips work={row} />}>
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
      render: ({ lead }) => {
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

function Chips({ work: { lead, reports, takeId } }: { work: ReportWork }) {
  return (
    <>
      {lead.urgent ? <StatusChip label={shared.urgent} tone="error" /> : null}
      {takeId ? null : <StatusChip label={t.reports.taken} tone="info" />}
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
  onTaken,
  onDecided,
}: {
  work: ReportWork;
  viewer: Viewer;
  onBack: () => void;
  onTaken: () => void;
  onDecided: (notice: Notice) => void;
}) {
  const now = useServerNow();
  const headingRef = useRef<HTMLHeadingElement>(null);
  useEffect(() => headingRef.current?.focus(), []);
  const { lead, reports } = work;
  const due = dueText(lead.dueAt, now, shared.due);
  const rest = (content: CaseContent | undefined, detail?: CaseDetail) => (
    <>
      <What content={content} />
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
        onTaken={onTaken}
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
          <Chips work={work} />
        </div>
        <p className={`text-body-medium ${quiet}`}>
          <span className={due.overdue ? alertText : undefined}>{due.text}.</span>
          {work.takeId ? null : ` ${t.reports.isTaken}`}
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

      {lead.urgent ? (
        <Steps
          intro={shared.review.steps.child_safety}
          steps={[
            ...t.steps.first,
            t.steps.take,
            ...(viewer.superAdmin ? t.steps.superAdmin : t.steps.support),
          ]}
          ncmec={viewer.superAdmin}
        />
      ) : null}

      <Panel title={t.reports.listTitle}>
        <ul className="flex flex-col gap-lg">
          {reports.map((report) => (
            <li key={report.id} className="flex flex-col gap-xs">
              <p className={`text-label-large ${strong}`}>{reasonWord(report.reason)}</p>
              <p className={`text-body-small ${quiet}`}>{reportedBy(report)}</p>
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
        rest(lead.errand && { kind: 'request', ...lead.errand })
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
  onTaken,
  onDecided,
}: {
  work: ReportWork;
  /** Undefined when there is no case, so nothing the server could take down. */
  detail: CaseDetail | undefined;
  viewer: Viewer;
  onTaken: () => void;
  onDecided: (notice: Notice) => void;
}) {
  const now = useServerNow();
  const { decide, busy, codePrompt } = useDecision('reports.act');
  const { open, ask, close, cancel } = useQuestion<ReportDecision>();
  const [note, setNote] = useState('');
  const [missing, setMissing] = useState(false);
  const [notice, setNotice] = useState<Notice | null>(null);
  // The list says so too, once it has been read again.
  const [takenId, setTakenId] = useState<string>();
  const { lead, reports } = work;
  const takeId = work.takeId === takenId ? undefined : work.takeId;
  const removal = detail && removalOf(detail.content, now);
  const choices = reportDecisions(removal, takeId !== undefined);
  // Somebody else may take it while it is being asked about.
  const asked = open !== null && choices.includes(open) ? open : null;

  if (sentByThem(reports, viewer.accountId)) {
    return (
      <Panel title={shared.review.actions.title}>
        <p className={`text-body-large ${strong}`}>{shared.review.problems.own}</p>
      </Panel>
    );
  }

  const send = async (decision: ReportDecision) => {
    const words = note.trim();
    if (needsNote(decision) && !words) {
      setMissing(true);
      return;
    }
    setNotice(null);
    const id = decision === 'take' ? takeId! : lead.id;
    const result = await decide(`${decision}:${id}:${words}`, (key) =>
      decision === 'take'
        ? userReportsRepository.takeReport(id, key)
        : userReportsRepository.closeReport(
            id,
            decision === 'dismiss' ? 'dismissed' : 'actioned',
            words || null,
            key,
          ),
    );
    const moved = !result.ok && isAppError(result.error, 'ERR_ILLEGAL_TRANSITION');
    if (decision === 'take' && (result.ok || moved)) {
      const { done, moved: alreadyTaken } = t.decisions.take;
      close();
      setTakenId(id);
      setNotice({ ok: result.ok, text: result.ok ? done : alreadyTaken });
      onTaken();
    } else if (result.ok) {
      onDecided({ ok: true, text: decision === 'take' ? '' : doneText(decision, lead) });
    } else if (moved) {
      onDecided({ ok: false, text: t.moved });
    } else if (isAppError(result.error, 'ERR_REPORT_NOT_FOUND')) {
      onDecided({ ok: false, text: refusalText(result.error) });
    } else {
      setNotice({ ok: false, text: refusalText(result.error) });
    }
  };

  return (
    <Panel title={shared.review.actions.title}>
      <NoticeLine notice={notice} />
      {reports.length > 1 ? (
        <p className={`text-body-large ${strong}`}>
          {t.decisions.together.replace('{n}', String(reports.length))}
        </p>
      ) : null}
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
          rows={[
            [shared.content.whatHappens, effectText(asked, removal, lead.urgent)],
            [
              t.hears,
              asked === 'take'
                ? null
                : t.told[detail ? toldOf(detail, asked !== 'dismiss') : 'noCase'],
            ],
            [t.reporters, asked === 'take' ? null : t.reportersHear],
          ]}
          danger={asked === 'remove'}
          busy={busy}
          onConfirm={() => void send(asked)}
          onCancel={cancel}
        >
          {asked === 'take' ? null : (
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

function doneText(decision: 'remove' | 'dealtWith' | 'dismiss', { id, urgent }: UserReport): string {
  if (!urgent || decision === 'dismiss') return t.decisions[decision].done;
  return t.decisions[decision].doneUrgent.replace('{number}', id);
}
