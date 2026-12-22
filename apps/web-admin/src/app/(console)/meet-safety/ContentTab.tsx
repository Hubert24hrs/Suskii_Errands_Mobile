'use client';

// What waits for a person: pictures that were not cleared on their own, words our filter held, and
// people a count of strikes brought here. Each is opened and judged on its own.

import { useEffect, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, type UseQueryResult } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import {
  WAITING_LIMIT,
  aboutThePerson,
  decidedHere,
  effectOf,
  hidesTheirProfile,
  isUrgentItem,
  needsPhotoReason,
  opensUrgentReport,
  seenByThem,
  waitingReasons,
  type WaitingDecision,
} from '@/lib/meetContent';
import { dueText } from '@/lib/meetSafety';
import { isAppError, meetSafetyRepository } from '@/lib/repositories';
import {
  MEET_PHOTO_REASONS,
  type MeetPhotoReason,
  type MeetWaitingItem,
} from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import { DataTable, type Column } from '@/components/DataTable';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { errorText, isSessionError } from '../_shared';
import { Field, inputClass } from '../_form';
import {
  ConfirmBox,
  NoticeLine,
  Problem,
  refusalText,
  useDecision,
  useQuestion,
  type Notice,
} from './Confirm';
import { Content, Pictures } from './Evidence';
import { PersonNow } from './PersonNow';
import {
  Fact,
  Panel,
  alertText,
  plainButton,
  quiet,
  retryLost,
  strong,
  useServerNow,
} from './parts';
import { policeWord, subjectWord } from './words';

const t = dict.meetSafety.content;

export function useWaiting(allowed: boolean, shown: boolean) {
  return useQuery({
    queryKey: ['meet-safety', 'waiting'],
    queryFn: () => meetSafetyRepository.listWaiting(),
    // Read once for its count. Every read is written to the audit log, so it is read again each
    // minute only while it is on the screen.
    enabled: allowed,
    refetchInterval: shown ? 60_000 : false,
    refetchOnWindowFocus: shown,
    gcTime: 0,
    retry: retryLost,
  });
}

const nameOf = (item: MeetWaitingItem) =>
  aboutThePerson(item) ? t.aPerson : subjectWord(item.kind);

const reasonsOf = (item: MeetWaitingItem) => waitingReasons(item, t.why, dict.meetSafety.reasons);

export function ContentTab({
  query,
  item,
  onOpen,
  onReports,
  onPerson,
  onDecided,
}: {
  query: UseQueryResult<MeetWaitingItem[]>;
  /** The one that is open. Kept by the page, so it is still open after a look at another tab. */
  item: MeetWaitingItem | null;
  onOpen: (item: MeetWaitingItem | null) => void;
  onReports: () => void;
  onPerson: (accountId: string) => void;
  onDecided: (notice: Notice) => void;
}) {
  if (item) {
    return (
      <Item
        key={item.caseId}
        item={item}
        onBack={() => onOpen(null)}
        onPerson={onPerson}
        onDecided={onDecided}
      />
    );
  }
  return <Waiting query={query} onOpen={onOpen} onReports={onReports} />;
}

function Waiting({
  query,
  onOpen,
  onReports,
}: {
  query: UseQueryResult<MeetWaitingItem[]>;
  onOpen: (item: MeetWaitingItem) => void;
  onReports: () => void;
}) {
  const router = useRouter();
  const now = useServerNow();

  useEffect(() => {
    if (query.error && isSessionError(query.error)) router.replace('/sign-in');
  }, [query.error, router]);

  if (!query.data) {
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

  const items = query.data.filter(decidedHere);
  const reported = query.data.length - items.length;
  const columns: Column<MeetWaitingItem>[] = [
    {
      key: 'kind',
      label: t.columns.kind,
      render: (item) => (
        <span className="flex flex-wrap items-center gap-sm">
          <button
            type="button"
            onClick={(event) => {
              event.stopPropagation();
              onOpen(item);
            }}
            className={`min-h-12 text-left text-label-large underline underline-offset-4 ${strong}`}
          >
            {nameOf(item)}
          </button>
          {isUrgentItem(item) ? <StatusChip label={dict.meetSafety.urgent} tone="error" /> : null}
        </span>
      ),
    },
    {
      key: 'why',
      label: t.columns.why,
      render: (item) => (
        <ul className="flex flex-col gap-xs">
          {reasonsOf(item).map((reason) => (
            <li key={reason}>{reason}</li>
          ))}
        </ul>
      ),
    },
    {
      key: 'seen',
      label: t.columns.seen,
      render: (item) => (aboutThePerson(item) ? '' : t.seen[item.visibility]),
    },
    {
      key: 'due',
      label: dict.meetSafety.columns.due,
      render: (item) => {
        const due = dueText(item.dueAt, now, dict.meetSafety.due);
        return <span className={due.overdue ? alertText : undefined}>{due.text}</span>;
      },
    },
  ];

  return (
    <>
      <div className="flex flex-wrap items-start justify-between gap-md">
        <p className={`max-w-3xl text-body-medium ${quiet}`}>{t.intro}</p>
        <button
          type="button"
          onClick={() => void query.refetch()}
          disabled={query.isFetching}
          className={plainButton}
        >
          {dict.meetSafety.refresh}
        </button>
      </div>
      {query.isError ? (
        <p role="alert" className={`text-body-medium ${alertText}`}>
          {errorText(query.error)}
        </p>
      ) : null}
      {reported > 0 ? (
        <div className="flex flex-wrap items-center gap-md">
          <p className={`text-body-medium ${strong}`}>
            {reported === 1 ? t.reportedOne : t.reportedMany.replace('{n}', String(reported))}
          </p>
          <button type="button" className={plainButton} onClick={onReports}>
            {t.toReports}
          </button>
        </div>
      ) : null}
      <DataTable
        columns={columns}
        rows={items}
        keyOf={(item) => item.caseId}
        emptyTitle={t.empty}
        onRowClick={onOpen}
      />
      {query.data.length >= WAITING_LIMIT ? (
        <p className={`text-body-small ${quiet}`}>{dict.meetSafety.limitNote}</p>
      ) : null}
    </>
  );
}

function Item({
  item,
  onBack,
  onPerson,
  onDecided,
}: {
  item: MeetWaitingItem;
  onBack: () => void;
  onPerson: (accountId: string) => void;
  onDecided: (notice: Notice) => void;
}) {
  const now = useServerNow();
  const headingRef = useRef<HTMLHeadingElement>(null);
  useEffect(() => headingRef.current?.focus(), []);
  const about = aboutThePerson(item);
  const due = dueText(item.dueAt, now, dict.meetSafety.due);
  const inChat = item.kind === 'meet_message' && item.visibility === 'shown';

  return (
    <div className="flex flex-col gap-lg">
      <div>
        <button type="button" className={plainButton} onClick={onBack}>
          {t.back}
        </button>
      </div>

      <div className="flex flex-col gap-md">
        <div className="flex flex-wrap items-center gap-sm">
          <h2
            ref={headingRef}
            tabIndex={-1}
            className={`text-headline-small outline-none ${strong}`}
          >
            {nameOf(item)}
          </h2>
          {isUrgentItem(item) ? <StatusChip label={dict.meetSafety.urgent} tone="error" /> : null}
        </div>
        <p className={`text-body-medium ${quiet}`}>
          <span className={due.overdue ? alertText : undefined}>{due.text}.</span>
          {about ? null : ` ${inChat ? t.inChat : t.seenNow[item.visibility]}`}
        </p>
        <div className="flex flex-wrap items-center gap-md">
          <dl className="min-w-0">
            <Fact name={t.caseNumber}>{item.caseId}</Fact>
          </dl>
          <CopyButton
            text={item.caseId}
            label={t.copyCase}
            copiedLabel={dict.common.copied}
            className={plainButton}
          />
        </div>
      </div>

      {isUrgentItem(item) ? <Urgent item={item} /> : null}

      <Panel title={t.whyTitle}>
        <ul className={`flex list-disc flex-col gap-xs pl-xl text-body-large ${strong}`}>
          {reasonsOf(item).map((reason) => (
            <li key={reason}>{reason}</li>
          ))}
        </ul>
        {item.sameFileAccounts > 0 ? (
          <p className={`text-body-large ${strong}`}>
            {item.sameFileAccounts === 1
              ? t.sameFileOne
              : t.sameFileMany.replace('{n}', String(item.sameFileAccounts))}
          </p>
        ) : null}
      </Panel>

      <Panel title={t.whatTitle}>
        {about ? (
          <p className={`text-body-large ${strong}`}>{t.aboutPerson}</p>
        ) : item.content ? (
          <Content evidence={item.content} writer={t.writer} />
        ) : (
          <p className={`text-body-large ${strong}`}>{t.nothingLeft}</p>
        )}
        <Pictures paths={item.picturePaths} words={t.pictures} captions={t.captions} />
      </Panel>

      <PersonNow accountId={item.accountId} profileNow={item.profileNow} onManage={onPerson} />
      <Decide item={item} onDecided={onDecided} />
    </div>
  );
}

function Urgent({ item }: { item: MeetWaitingItem }) {
  const hold = hidesTheirProfile(item) ? t.urgent.hidden : t.urgent.notHidden;
  return (
    <section
      aria-label={t.urgent.title}
      className={`flex flex-col gap-md rounded-lg border-2 border-error p-xl dark:border-error-dark ${strong}`}
    >
      <h3 className="text-title-large">{t.urgent.title}</h3>
      <ul className="flex list-disc flex-col gap-sm pl-xl text-body-large">
        {[policeWord(item.country), ...t.urgent.list].map((line) => (
          <li key={line}>{line.replace('{hold}', hold)}</li>
        ))}
      </ul>
    </section>
  );
}

const DECISIONS: readonly WaitingDecision[] = ['allow', 'remove'];

function Decide({
  item,
  onDecided,
}: {
  item: MeetWaitingItem;
  onDecided: (notice: Notice) => void;
}) {
  const { decide, busy, codePrompt } = useDecision('meetSafety.act');
  const { open: decision, ask, cancel } = useQuestion<WaitingDecision>();
  const [reason, setReason] = useState<MeetPhotoReason | ''>('');
  const [missing, setMissing] = useState(false);
  const [notice, setNotice] = useState<Notice | null>(null);
  const words = aboutThePerson(item) ? t.person : t.decisions;

  const send = async (chosen: WaitingDecision) => {
    const given = needsPhotoReason(item, chosen) ? reason : null;
    if (given === '') {
      setMissing(true);
      return;
    }
    setNotice(null);
    const result = await decide(`${chosen}:${given}`, (key) =>
      meetSafetyRepository.decideContent(item.caseId, chosen === 'remove', given, key),
    );
    if (result.ok) {
      onDecided({ ok: true, text: opensUrgentReport(given) ? t.doneUrgent : words[chosen].done });
    } else if (
      isAppError(result.error, 'ERR_ILLEGAL_TRANSITION') ||
      isAppError(result.error, 'ERR_MODERATION_CASE_NOT_FOUND')
    ) {
      onDecided({ ok: false, text: t.moved });
    } else {
      setNotice({ ok: false, text: refusalText(result.error) });
    }
  };

  return (
    <Panel title={dict.meetSafety.review.actions.title}>
      <NoticeLine notice={notice} />
      <p className={`text-body-medium ${quiet}`}>{words.hint}</p>
      <div className="flex flex-wrap gap-sm">
        {DECISIONS.map((id) => (
          <button
            key={id}
            type="button"
            disabled={busy}
            aria-expanded={decision === id}
            onClick={(event) => {
              setNotice(null);
              setMissing(false);
              ask(id, event);
            }}
            className={plainButton}
          >
            {words[id].cta}
          </button>
        ))}
      </div>
      {decision ? (
        <ConfirmBox
          key={decision}
          title={words[decision].confirm}
          rows={[
            [t.whatHappens, t.effects[effectOf(item, decision)]],
            [dict.meetSafety.review.actions.whatTheySee, t.told[seenByThem(item, decision)]],
            [
              t.whatElse,
              decision === 'remove' && opensUrgentReport(reason || null) ? t.under18 : null,
            ],
          ]}
          danger={decision === 'remove' && !aboutThePerson(item)}
          busy={busy}
          onConfirm={() => void send(decision)}
          onCancel={cancel}
        >
          {needsPhotoReason(item, decision) ? (
            <div className="flex flex-col gap-xs">
              <Field label={t.reasonLabel} hint={t.reasonHint}>
                <select
                  value={reason}
                  disabled={busy}
                  aria-invalid={missing}
                  onChange={(event) => {
                    setReason(event.target.value as MeetPhotoReason | '');
                    setMissing(false);
                  }}
                  className={`min-h-12 ${inputClass}`}
                >
                  <option value="">{t.chooseReason}</option>
                  {MEET_PHOTO_REASONS.map((code) => (
                    <option key={code} value={code}>
                      {t.photoReasons[code]}
                    </option>
                  ))}
                </select>
              </Field>
              <Problem text={missing ? t.reasonNeeded : null} />
            </div>
          ) : null}
        </ConfirmBox>
      ) : null}
      {codePrompt}
    </Panel>
  );
}
