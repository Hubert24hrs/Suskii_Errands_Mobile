'use client';

// What has to be in place before Meet, or the paid plans in it, can open: each line in plain words,
// who ticked it and when, and what is still missing.

import { useEffect, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import {
  CHECKLIST_NOTE_LIMIT,
  OPENING_GOALS,
  OPENING_GROUPS,
  alsoForPlans,
  groupOf,
  missingFor,
} from '@/lib/meetOpening';
import type { MeetViewer } from '@/lib/meetSafety';
import { meetOpeningRepository } from '@/lib/repositories';
import type { MeetChecklistItem } from '@/mocks/types';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { errorText, formatDateTime, isSessionError } from '../_shared';
import {
  ConfirmBox,
  NoteField,
  NoticeLine,
  refusalText,
  useDecision,
  useQuestion,
  type Notice,
} from './Confirm';
import { Panel, alertText, plainButton, quiet, retryLost, strong } from './parts';
import { staffWord } from './words';

const t = dict.meetSafety.checklist;

interface Words {
  name: string;
  means: string;
  where?: string;
}

/** A line the server has and this page does not know is still shown, and still counted. */
const wordsFor = (id: string): Words =>
  (t.items as Record<string, Words>)[id] ?? {
    ...t.unknown,
    name: t.unknown.name.replace('{item}', id),
  };

export function ChecklistTab({ viewer }: { viewer: MeetViewer }) {
  const router = useRouter();
  const query = useQuery({
    queryKey: ['meet-safety', 'checklist'],
    queryFn: () => meetOpeningRepository.listChecklist(),
    // Written to the audit log each time it is read.
    refetchOnWindowFocus: false,
    retry: retryLost,
  });
  const { decide, busy, codePrompt } = useDecision('meetSafety.approve');
  const { open, ask, close, cancel } = useQuestion<string>();
  const [notice, setNotice] = useState<{ id: string; came: Notice } | null>(null);
  const names = useRef<Record<string, HTMLHeadingElement | null>>({});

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
  const items = query.data;

  const change = async (item: MeetChecklistItem, note: string) => {
    const done = !item.done;
    setNotice(null);
    const result = await decide(`${item.id}:${done}:${note}`, (key) =>
      meetOpeningRepository.setChecklistItem(item.id, done, note, key),
    );
    if (!result.ok) {
      setNotice({ id: item.id, came: { ok: false, text: refusalText(result.error) } });
      return;
    }
    close();
    const read = await query.refetch();
    // Two of them need more than a tick. A list that could not be read again says nothing new.
    const counts =
      !done || !read.isSuccess || read.data.some((line) => line.id === item.id && line.done);
    setNotice({
      id: item.id,
      came: { ok: counts, text: !done ? t.untick.done : counts ? t.tick.done : t.tick.notYet },
    });
  };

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

      <div className="grid gap-lg lg:grid-cols-3">
        {OPENING_GOALS.map((goal) => {
          const missing = missingFor(items, goal);
          return (
            <Panel key={goal} title={t.goals[goal]}>
              <p className={`text-body-large ${strong}`}>
                {missing === null
                  ? t.noList
                  : missing.length === 0
                    ? t.nothingMissing
                    : missing.length === 1
                      ? t.oneMissing
                      : t.manyMissing.replace('{n}', String(missing.length))}
              </p>
              <ul className="flex flex-col">
                {missing?.map((item) => (
                  <li key={item.id}>
                    {/* Not a link: where somebody jumps to stays out of the address bar. */}
                    <button
                      type="button"
                      onClick={() => names.current[item.id]?.focus()}
                      className={`min-h-12 text-left text-label-large underline underline-offset-4 ${strong}`}
                    >
                      {wordsFor(item.id).name}
                    </button>
                  </li>
                ))}
              </ul>
            </Panel>
          );
        })}
      </div>

      {OPENING_GROUPS.map((group) => {
        const lines = items.filter((item) => groupOf(item) === group);
        if (lines.length === 0) return null;
        return (
          <Panel key={group} title={t.groups[group]}>
            {group === 'later' ? (
              <p className={`text-body-medium ${quiet}`}>{t.laterIntro}</p>
            ) : null}
            <ul className="flex flex-col divide-y divide-outline dark:divide-outline-dark">
              {lines.map((item) => (
                <li key={item.id} className="flex flex-col gap-md py-lg">
                  <Line
                    item={item}
                    viewer={viewer}
                    nameRef={(el) => {
                      names.current[item.id] = el;
                    }}
                  />
                  <NoticeLine notice={notice?.id === item.id ? notice.came : null} />
                  {item.auto ? null : (
                    <div>
                      <button
                        type="button"
                        disabled={busy}
                        aria-expanded={open === item.id}
                        aria-label={`${(item.done ? t.untick : t.tick).cta}: ${wordsFor(item.id).name}`}
                        onClick={(event) => {
                          setNotice(null);
                          ask(item.id, event);
                        }}
                        className={plainButton}
                      >
                        {(item.done ? t.untick : t.tick).cta}
                      </button>
                    </div>
                  )}
                  {open === item.id ? (
                    <Change
                      done={item.done}
                      busy={busy}
                      onConfirm={(note) => void change(item, note)}
                      onCancel={() => {
                        setNotice(null);
                        cancel();
                      }}
                    />
                  ) : null}
                </li>
              ))}
            </ul>
          </Panel>
        );
      })}
      {codePrompt}
    </>
  );
}

function Line({
  item,
  viewer,
  nameRef,
}: {
  item: MeetChecklistItem;
  viewer: MeetViewer;
  nameRef: (el: HTMLHeadingElement | null) => void;
}) {
  const words = wordsFor(item.id);
  return (
    <>
      <div className="flex flex-wrap items-center gap-sm">
        <h4 ref={nameRef} tabIndex={-1} className={`scroll-mt-xl text-title-medium ${strong}`}>
          {words.name}
        </h4>
        <StatusChip
          label={item.done ? t.done : t.missing}
          tone={item.done ? 'success' : 'warning'}
        />
      </div>
      <div className="flex flex-col gap-xs">
        <p className={`max-w-3xl text-body-large ${strong}`}>
          {words.means}
          {alsoForPlans(item) ? ` ${t.alsoPlans}` : null}
        </p>
        {words.where ? (
          <p className={`max-w-3xl text-body-medium ${quiet}`}>
            {t.where}: {words.where}
          </p>
        ) : null}
        {item.auto ? <p className={`text-body-medium ${quiet}`}>{t.automatic}</p> : null}
        {item.changedAt ? (
          <p className={`text-body-medium ${quiet}`}>
            {(item.done ? t.ticked : t.changed)
              .replace('{who}', staffWord(item.changedBy, item.changedByName, viewer.accountId))
              .replace('{date}', formatDateTime(item.changedAt))}
          </p>
        ) : null}
        {item.note ? (
          <p className={`max-w-3xl whitespace-pre-wrap break-words text-body-large ${strong}`}>
            {t.note}: {item.note}
          </p>
        ) : null}
      </div>
    </>
  );
}

function Change({
  done,
  busy,
  onConfirm,
  onCancel,
}: {
  /** How it is now; what is asked is the other way round. */
  done: boolean;
  busy: boolean;
  onConfirm: (note: string) => void;
  onCancel: () => void;
}) {
  const [note, setNote] = useState('');
  const [missing, setMissing] = useState(false);
  const words = done ? t.untick : t.tick;
  return (
    <ConfirmBox
      title={words.confirm}
      rows={[[dict.meetSafety.suspensions.alsoKnow, words.know]]}
      busy={busy}
      onConfirm={() => {
        const written = note.trim();
        if (written === '') setMissing(true);
        else onConfirm(written);
      }}
      onCancel={onCancel}
    >
      <NoteField
        label={words.noteLabel}
        hint={words.noteHint}
        value={note}
        limit={CHECKLIST_NOTE_LIMIT}
        busy={busy}
        problem={missing && note.trim() === '' ? words.noteNeeded : null}
        onChange={setNote}
      />
    </ConfirmBox>
  );
}
