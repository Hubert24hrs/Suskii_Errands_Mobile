'use client';

// Who may use Meet while it is closed to everybody else.

import { useEffect, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { TESTER_LIMIT, TESTER_NOTE_LIMIT } from '@/lib/meetOpening';
import type { MeetViewer } from '@/lib/meetSafety';
import { isAppError, meetOpeningRepository } from '@/lib/repositories';
import type { MeetTester } from '@/mocks/types';
import { DataTable, type Column } from '@/components/DataTable';
import { StateBlock } from '@/components/StateBlock';
import { countryName, errorText, formatDateTime, isSessionError } from '../_shared';
import { Field, inputClass } from '../_form';
import {
  ConfirmBox,
  NoteField,
  NoticeLine,
  Problem,
  refusalText,
  useDecision,
  useQuestion,
  type Notice,
} from './Confirm';
import { alertText, plainButton, primaryButton, quiet, retryLost, strong } from './parts';
import { staffWord } from './words';

const t = dict.meetSafety.testers;

export function TestersTab({ viewer }: { viewer: MeetViewer }) {
  const router = useRouter();
  const query = useQuery({
    queryKey: ['meet-safety', 'testers'],
    queryFn: () => meetOpeningRepository.listTesters(),
    // Written to the audit log each time it is read.
    refetchOnWindowFocus: false,
    retry: retryLost,
  });
  const { decide, busy, codePrompt } = useDecision('meetSafety.approve');
  const { open, ask, close, cancel } = useQuestion<'add' | MeetTester>();
  const [notice, setNotice] = useState<Notice | null>(null);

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

  const change = async (accountId: string, on: boolean, note: string | null) => {
    setNotice(null);
    const result = await decide(`${accountId}:${on}:${note}`, (key) =>
      meetOpeningRepository.setTester(accountId, on, note, key),
    );
    if (!result.ok) {
      setNotice({
        ok: false,
        text: isAppError(result.error, 'ERR_PROFILE_NOT_FOUND')
          ? t.gone
          : refusalText(result.error),
      });
      return;
    }
    close();
    await query.refetch();
    setNotice({ ok: true, text: on ? t.add.done : t.remove.done });
  };
  const stop = () => {
    setNotice(null);
    cancel();
  };

  const columns: Column<MeetTester>[] = [
    {
      key: 'name',
      label: t.columns.name,
      render: (tester) => (
        <span className="flex flex-col gap-xs">
          <span className={`text-label-large ${strong}`}>{tester.name ?? t.noName}</span>
          <span className={`break-all text-body-small ${quiet}`}>{tester.accountId}</span>
        </span>
      ),
    },
    {
      key: 'country',
      label: t.columns.country,
      render: (tester) => (tester.country ? countryName(tester.country) : ''),
    },
    { key: 'note', label: t.columns.note, render: (tester) => tester.note ?? '' },
    {
      key: 'added',
      label: t.columns.added,
      render: (tester) =>
        t.addedBy
          .replace('{date}', formatDateTime(tester.addedAt))
          .replace('{who}', staffWord(tester.addedBy, tester.addedByName, viewer.accountId)),
    },
    {
      key: 'action',
      label: t.columns.action,
      render: (tester) => (
        <button
          type="button"
          disabled={busy}
          aria-label={`${t.remove.cta}: ${tester.name ?? tester.accountId}`}
          onClick={(event) => {
            setNotice(null);
            ask(tester, event);
          }}
          className={plainButton}
        >
          {t.remove.cta}
        </button>
      ),
    },
  ];

  return (
    <>
      <p className={`max-w-3xl text-body-medium ${quiet}`}>{t.intro}</p>
      <NoticeLine notice={notice} />
      <div>
        <button
          type="button"
          disabled={busy}
          aria-expanded={open === 'add'}
          onClick={(event) => {
            setNotice(null);
            ask('add', event);
          }}
          className={primaryButton}
        >
          {t.add.cta}
        </button>
      </div>
      {open === 'add' ? (
        <Add
          busy={busy}
          isListed={(accountId) => query.data.some((tester) => tester.accountId === accountId)}
          onConfirm={(accountId, note) => void change(accountId, true, note)}
          onCancel={stop}
        />
      ) : open ? (
        <ConfirmBox
          key={open.accountId}
          title={t.remove.confirm.replace('{name}', () => open.name ?? open.accountId)}
          rows={[[dict.meetSafety.review.actions.whatTheySee, t.remove.sees]]}
          danger
          busy={busy}
          onConfirm={() => void change(open.accountId, false, null)}
          onCancel={stop}
        />
      ) : null}
      {query.isError ? (
        <p role="alert" className={`text-body-medium ${alertText}`}>
          {errorText(query.error)}
        </p>
      ) : null}
      <DataTable
        columns={columns}
        rows={query.data}
        keyOf={(tester) => tester.accountId}
        emptyTitle={t.empty}
      />
      {query.data.length >= TESTER_LIMIT ? (
        <p className={`text-body-small ${quiet}`}>{dict.meetSafety.limitNote}</p>
      ) : null}
      {codePrompt}
    </>
  );
}

function Add({
  busy,
  isListed,
  onConfirm,
  onCancel,
}: {
  busy: boolean;
  /** Adding somebody twice would put this note in the place of the one they have. */
  isListed: (accountId: string) => boolean;
  onConfirm: (accountId: string, note: string | null) => void;
  onCancel: () => void;
}) {
  const [accountId, setAccountId] = useState('');
  const [note, setNote] = useState('');
  const [problem, setProblem] = useState<string | null>(null);

  return (
    <ConfirmBox
      title={t.add.confirm}
      rows={[[dict.meetSafety.review.actions.whatTheySee, t.add.sees]]}
      busy={busy}
      onConfirm={() => {
        const account = accountId.trim().toLowerCase();
        const wrong =
          account === ''
            ? dict.meetSafety.suspensions.find.missing
            : isListed(account)
              ? t.add.already
              : null;
        setProblem(wrong);
        if (wrong === null) onConfirm(account, note.trim() || null);
      }}
      onCancel={onCancel}
    >
      <div className="flex flex-col gap-xs">
        <Field label={dict.meetSafety.review.person.accountId} hint={t.add.hint}>
          <input
            type="text"
            value={accountId}
            autoComplete="off"
            spellCheck={false}
            disabled={busy}
            aria-invalid={problem !== null}
            onChange={(event) => {
              setAccountId(event.target.value);
              setProblem(null);
            }}
            className={`min-h-12 ${inputClass}`}
          />
        </Field>
        <Problem text={problem} />
      </div>
      <NoteField
        label={t.add.noteLabel}
        hint={t.add.noteHint}
        value={note}
        limit={TESTER_NOTE_LIMIT}
        busy={busy}
        problem={null}
        onChange={setNote}
      />
    </ConfirmBox>
  );
}
