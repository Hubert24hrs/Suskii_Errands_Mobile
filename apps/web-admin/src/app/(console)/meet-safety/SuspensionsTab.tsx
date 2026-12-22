'use client';

// One person, looked up by their account number: how things stand with them, and what changes it.
// Suspend, lift, ask for a permanent ban and sign one, correct a birth date, and answer an appeal
// about a photo.

import { useEffect, useRef, useState, type FormEvent, type MouseEvent } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient, type UseQueryResult } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { suspensionEnd, type MeetViewer } from '@/lib/meetSafety';
import {
  isRunning,
  maySign,
  stillSuspended,
  suspensionChoices,
  waitsForSignature,
} from '@/lib/meetSuspensions';
import { isAppError, meetSafetyRepository } from '@/lib/repositories';
import type { MeetBanRequest, MeetPerson, MeetPersonSuspension } from '@/mocks/types';
import { DataTable, type Column } from '@/components/DataTable';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { errorText, formatDateTime, isSessionError } from '../_shared';
import { Field, inputClass } from '../_form';
import {
  NoticeLine,
  Problem,
  refusalText,
  useDecision,
  useQuestion,
  type Notice,
} from './Confirm';
import { Pictures } from './Evidence';
import { PersonNow, ending, usePerson } from './PersonNow';
import {
  CorrectBirthDate,
  LiftSuspension,
  SignBan,
  SuspendPerson,
  signerFor,
  type SuspendForm,
} from './SuspensionQuestions';
import {
  Panel,
  alertText,
  plainButton,
  primaryButton,
  quiet,
  retryLost,
  strong,
  useServerNow,
} from './parts';
import { staffWord, word } from './words';

const t = dict.meetSafety.suspensions;

export function useBanRequests(superAdmin: boolean) {
  return useQuery({
    queryKey: ['meet-safety', 'bans'],
    queryFn: () => meetSafetyRepository.listBanRequests(),
    // Only a super admin signs one, and nothing else tells them that it waits.
    enabled: superAdmin,
    gcTime: 0,
    retry: retryLost,
  });
}


export function SuspensionsTab({
  bans,
  viewer,
  accountId,
  onOpen,
}: {
  bans: UseQueryResult<MeetBanRequest[]>;
  viewer: MeetViewer;
  /** Who is open. Kept by the page, so they are still open after a look at another tab. */
  accountId: string | null;
  onOpen: (accountId: string | null) => void;
}) {
  if (accountId !== null) {
    return (
      <Person key={accountId} accountId={accountId} viewer={viewer} onBack={() => onOpen(null)} />
    );
  }
  return (
    <>
      <Find onFind={onOpen} />
      {viewer.superAdmin ? <BanRequests query={bans} viewer={viewer} onOpen={onOpen} /> : null}
    </>
  );
}

/** Its field has no name, so not even a browser without our scripts puts the number in a link. */
function Find({ onFind }: { onFind: (accountId: string) => void }) {
  const [typed, setTyped] = useState('');
  const [missing, setMissing] = useState(false);
  const find = (event: FormEvent) => {
    event.preventDefault();
    const accountId = typed.trim();
    if (accountId === '') setMissing(true);
    else onFind(accountId);
  };
  return (
    <form onSubmit={find} className="flex max-w-3xl flex-col gap-md">
      <p className={`text-body-medium ${quiet}`}>{t.intro}</p>
      <Field label={dict.meetSafety.review.person.accountId} hint={t.find.hint}>
        <input
          type="text"
          value={typed}
          autoComplete="off"
          spellCheck={false}
          aria-invalid={missing}
          onChange={(event) => {
            setTyped(event.target.value);
            setMissing(false);
          }}
          className={`min-h-12 ${inputClass}`}
        />
      </Field>
      <Problem text={missing ? t.find.missing : null} />
      <div>
        <button type="submit" className={primaryButton}>
          {t.find.cta}
        </button>
      </div>
    </form>
  );
}

function BanRequests({
  query,
  viewer,
  onOpen,
}: {
  query: UseQueryResult<MeetBanRequest[]>;
  viewer: MeetViewer;
  onOpen: (accountId: string) => void;
}) {
  const now = useServerNow();
  const columns: Column<MeetBanRequest>[] = [
    {
      key: 'reason',
      label: t.bans.columns.reason,
      render: (ban) => (
        <button
          type="button"
          onClick={(event) => {
            event.stopPropagation();
            onOpen(ban.accountId);
          }}
          className={`min-h-12 text-left text-label-large underline underline-offset-4 ${strong}`}
        >
          {word(dict.meetSafety.review.person.suspensionReasons, ban.reason)}
        </button>
      ),
    },
    {
      key: 'by',
      label: t.bans.columns.by,
      render: (ban) => (
        <span className="inline-block first-letter:uppercase">
          {staffWord(ban.requestedBy, ban.requestedByName, viewer.accountId)}
        </span>
      ),
    },
    {
      key: 'at',
      label: t.bans.columns.at,
      render: (ban) => formatDateTime(ban.requestedAt),
    },
    {
      key: 'next',
      label: t.bans.columns.next,
      render: (ban) =>
        `${t.bans.still[stillSuspended(ban.requestedAt, now)]} ${
          maySign(ban, viewer) ? t.bans.yours : t.bans.others
        }`.trim(),
    },
  ];
  return (
    <Panel title={t.bans.title}>
      <p className={`max-w-3xl text-body-medium ${quiet}`}>{t.bans.intro}</p>
      {query.data ? (
        <DataTable
          columns={columns}
          rows={query.data}
          keyOf={(ban) => ban.approvalId}
          emptyTitle={t.bans.empty}
          onRowClick={(ban) => onOpen(ban.accountId)}
        />
      ) : query.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(query.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void query.refetch()}
        />
      ) : (
        <StateBlock variant="loading" />
      )}
    </Panel>
  );
}

function Person({
  accountId,
  viewer,
  onBack,
}: {
  accountId: string;
  viewer: MeetViewer;
  onBack: () => void;
}) {
  const router = useRouter();
  const query = usePerson(accountId);

  useEffect(() => {
    if (query.error && isSessionError(query.error)) router.replace('/sign-in');
  }, [query.error, router]);

  return (
    <div className="flex flex-col gap-lg">
      <div>
        <button type="button" className={plainButton} onClick={onBack}>
          {t.back}
        </button>
      </div>
      {query.data ? (
        <>
          {/* A decision went through, and reading them again after it did not. */}
          {query.isError ? (
            <div className="flex flex-wrap items-center gap-md">
              <p role="alert" className={`text-body-medium ${alertText}`}>
                {t.stale} {errorText(query.error)}
              </p>
              <button type="button" className={plainButton} onClick={() => void query.refetch()}>
                {dict.common.retry}
              </button>
            </div>
          ) : null}
          <Decisions person={query.data} viewer={viewer} />
        </>
      ) : isAppError(query.error, 'ERR_PROFILE_NOT_FOUND') ? (
        <p role="alert" className={`text-body-large ${strong}`}>
          {t.gone}
        </p>
      ) : query.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(query.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void query.refetch()}
        />
      ) : (
        <StateBlock variant="loading" />
      )}
    </div>
  );
}

type Question = { kind: 'suspend' | 'correct' } | { kind: 'lift' | 'sign'; id: string };

function Decisions({ person, viewer }: { person: MeetPerson; viewer: MeetViewer }) {
  const queryClient = useQueryClient();
  const now = useServerNow();
  const { decide, busy, codePrompt } = useDecision('meetSafety.act');
  const { open, ask, close, cancel } = useQuestion<Question>();
  const [notice, setNotice] = useState<Notice | null>(null);
  const [problem, setProblem] = useState<Notice | null>(null);
  const headingRef = useRef<HTMLHeadingElement>(null);
  useEffect(() => headingRef.current?.focus(), []);

  const { accountId } = person;
  const running = person.suspensions.filter((s) => isRunning(s, now));
  const banned = running.some((s) => s.endsAt === undefined);
  const until = running.reduce<Date | undefined>(
    (last, s) => (s.endsAt && (!last || s.endsAt > last) ? s.endsAt : last),
    undefined,
  );

  /** One decision, and the person read again after it, because it changed how things stand. */
  const send = async (
    intent: string,
    what: (key: string, askedAt: Date) => Promise<void>,
    done: () => string,
    moved?: string,
  ) => {
    setNotice(null);
    setProblem(null);
    const result = await decide(`${accountId}:${intent}`, what);
    const late =
      !result.ok &&
      (isAppError(result.error, 'ERR_MEET_SUSPENSION_NOT_FOUND') ||
        isAppError(result.error, 'ERR_ILLEGAL_TRANSITION'));
    if (!result.ok && !(late && moved)) {
      const own =
        isAppError(result.error) && String(result.error.details).includes('second person');
      setProblem({ ok: false, text: own ? t.sign.own : refusalText(result.error) });
      return;
    }
    close();
    await Promise.all(
      ['person', 'bans', 'reports', 'waiting'].map((key) =>
        queryClient.invalidateQueries({ queryKey: ['meet-safety', key] }),
      ),
    );
    setNotice(result.ok ? { ok: true, text: done() } : { ok: false, text: moved! });
  };

  const suspend = ({ reason, days, note }: SuspendForm) =>
    send(
      `suspend:${days}:${reason}:${note}`,
      (key, askedAt) =>
        meetSafetyRepository.suspend(
          accountId,
          days === null ? null : suspensionEnd(days, viewer.superAdmin, askedAt),
          reason,
          note,
          key,
        ),
      () =>
        days === null
          ? t.suspend.doneForGood.replace('{who}', signerFor(viewer))
          : t.suspend.done,
    );

  const lift = (id: string, note: string) =>
    send(
      `lift:${id}:${note}`,
      (key) => meetSafetyRepository.liftSuspension(id, note, key),
      () => (running.length > 1 ? t.lift.doneOther : t.lift.done),
      t.lift.moved,
    );

  const sign = (approvalId: string) =>
    send(
      `sign:${approvalId}`,
      (key) => meetSafetyRepository.approveBan(approvalId, key),
      () => t.sign.done,
      t.sign.moved,
    );

  const correct = async (birthDate: string, note: string) => {
    let age: number | undefined;
    await send(
      // The date is part of it: the server compares only whether it makes them an adult.
      `correct:${birthDate}:${note}`,
      async (key) => {
        age = (await meetSafetyRepository.correctBirthDate(accountId, birthDate, note, key)).age;
      },
      () =>
        age === undefined ? t.correct.doneUnder18 : t.correct.done.replace('{n}', String(age)),
    );
  };

  const start = (question: Question) => (event: MouseEvent<HTMLButtonElement>) => {
    setNotice(null);
    setProblem(null);
    ask(question, event);
  };
  const stop = () => {
    setProblem(null);
    cancel();
  };
  const asked = { busy, problem, onCancel: stop };

  return (
    <>
      <div className="flex flex-wrap items-center gap-sm">
        <h2
          ref={headingRef}
          tabIndex={-1}
          className={`text-headline-small outline-none ${strong}`}
        >
          {banned
            ? dict.meetSafety.review.suspendedForGood
            : until
              ? dict.meetSafety.review.suspendedUntil.replace('{date}', formatDateTime(until))
              : t.notSuspended}
        </h2>
        {!banned && person.suspensions.some(waitsForSignature) ? (
          <StatusChip label={dict.meetSafety.review.person.banRequested} tone="warning" />
        ) : null}
      </div>
      <NoticeLine notice={notice} />

      <PersonNow accountId={accountId} />

      <Panel title={dict.meetSafety.review.person.suspensions}>
        {person.suspensions.length === 0 ? (
          <p className={`text-body-large ${strong}`}>{t.none}</p>
        ) : (
          <ul className="flex flex-col gap-lg">
            {person.suspensions.map((s) => (
              <li key={s.id} className="flex flex-col gap-md">
                <Suspension
                  suspension={s}
                  person={person}
                  viewer={viewer}
                  now={now}
                  asked={open && 'id' in open && open.id === s.id ? open.kind : null}
                  busy={busy}
                  onLift={start({ kind: 'lift', id: s.id })}
                  onSign={start({ kind: 'sign', id: s.id })}
                />
                {open?.kind === 'lift' && open.id === s.id ? (
                  <LiftSuspension
                    suspension={s}
                    another={running.length > 1}
                    viewer={viewer}
                    onConfirm={(note) => void lift(s.id, note)}
                    {...asked}
                  />
                ) : null}
                {open?.kind === 'sign' && open.id === s.id && s.approvalId ? (
                  <SignBan
                    ended={!isRunning(s, now)}
                    onConfirm={() => void sign(s.approvalId!)}
                    {...asked}
                  />
                ) : null}
              </li>
            ))}
          </ul>
        )}
        {banned ? null : (
          <div className="border-t border-outline pt-md dark:border-outline-dark">
            <button
              type="button"
              disabled={busy}
              aria-expanded={open?.kind === 'suspend'}
              onClick={start({ kind: 'suspend' })}
              className={plainButton}
            >
              {dict.meetSafety.review.actions.suspend.cta}
            </button>
          </div>
        )}
        {open?.kind === 'suspend' ? (
          <SuspendPerson
            person={person}
            viewer={viewer}
            until={until}
            onConfirm={(form) => void suspend(form)}
            {...asked}
          />
        ) : null}
      </Panel>

      {person.refusedPhotos.length > 0 ? (
        <RefusedPhotos person={person} viewer={viewer} />
      ) : null}

      {viewer.superAdmin && person.eligibility ? (
        <Panel title={t.correct.title}>
          <p className={`max-w-3xl text-body-medium ${quiet}`}>{t.correct.intro}</p>
          <div>
            <button
              type="button"
              disabled={busy}
              aria-expanded={open?.kind === 'correct'}
              onClick={start({ kind: 'correct' })}
              className={plainButton}
            >
              {t.correct.cta}
            </button>
          </div>
          {open?.kind === 'correct' ? (
            <CorrectBirthDate
              suspended={running.length > 0}
              onConfirm={(birthDate, note) => void correct(birthDate, note)}
              {...asked}
            />
          ) : null}
        </Panel>
      ) : null}
      {codePrompt}
    </>
  );
}

function Suspension({
  suspension: s,
  person,
  viewer,
  now,
  asked,
  busy,
  onLift,
  onSign,
}: {
  suspension: MeetPersonSuspension;
  person: MeetPerson;
  viewer: MeetViewer;
  now: Date;
  asked: Question['kind'] | null;
  busy: boolean;
  onLift: (event: MouseEvent<HTMLButtonElement>) => void;
  onSign: (event: MouseEvent<HTMLButtonElement>) => void;
}) {
  const running = isRunning(s, now);
  const waits = waitsForSignature(s);
  const may = suspensionChoices(person.accountId, s, viewer, now);
  return (
    <>
      <div className="flex flex-col gap-xs">
        <p className={`text-label-large ${running || waits ? strong : quiet}`}>
          {word(dict.meetSafety.review.person.suspensionReasons, s.reason)}, {ending(s)}
        </p>
        <p className={`text-body-medium ${quiet}`}>
          {t.given
            .replace('{date}', formatDateTime(s.startsAt))
            .replace(
              '{who}',
              staffWord(s.decidedBy, person.staff[s.decidedBy ?? ''], viewer.accountId),
            )}
        </p>
        {s.note ? (
          <p className={`whitespace-pre-wrap break-words text-body-large ${strong}`}>
            {dict.meetSafety.review.staffNote}: {s.note}
          </p>
        ) : null}
        {waits ? (
          <p className={`text-body-large ${strong}`}>
            {running ? null : `${t.sign.ended} `}
            {may.sign
              ? running
                ? t.sign.waiting
                : t.sign.waitingEnded
              : s.decidedBy === viewer.accountId
                ? t.sign.own.replace('{who}', signerFor(viewer))
                : t.sign.superAdmin}
          </p>
        ) : null}
      </div>
      {running || may.sign ? (
        <div className="flex flex-wrap gap-sm">
          {may.sign ? (
            <button
              type="button"
              disabled={busy}
              aria-expanded={asked === 'sign'}
              onClick={onSign}
              className={plainButton}
            >
              {t.sign.cta}
            </button>
          ) : null}
          {may.lift ? (
            <button
              type="button"
              disabled={busy}
              aria-expanded={asked === 'lift'}
              onClick={onLift}
              className={plainButton}
            >
              {t.lift.cta}
            </button>
          ) : running ? (
            <p className={`text-body-medium ${quiet}`}>{t.lift.superAdmin}</p>
          ) : null}
        </div>
      ) : null}
    </>
  );
}

/** RB-17 section 6: what somebody appeals against when they write "my photo was refused". */
function RefusedPhotos({ person, viewer }: { person: MeetPerson; viewer: MeetViewer }) {
  return (
    <Panel title={t.photos.title}>
      <p className={`max-w-3xl text-body-medium ${quiet}`}>{t.photos.intro}</p>
      <ul className="flex flex-col gap-lg">
        {person.refusedPhotos.map((photo) => (
          <li key={photo.id} className="flex flex-col gap-sm">
            <p className={`text-label-large ${strong}`}>
              {word(dict.meetSafety.content.photoReasons, photo.reason)}
            </p>
            <p className={`text-body-medium ${quiet}`}>
              {(photo.status === 'rejected' ? t.photos.refused : t.photos.takenDown)
                .replace('{date}', photo.decidedAt ? formatDateTime(photo.decidedAt) : t.noDate)
                .replace(
                  '{who}',
                  staffWord(
                    photo.decidedBy,
                    person.staff[photo.decidedBy ?? ''],
                    viewer.accountId,
                  ),
                )}
            </p>
            {photo.picturePaths.length > 0 ? (
              <Pictures
                paths={photo.picturePaths}
                words={dict.meetSafety.content.pictures}
                captions={dict.meetSafety.content.captions}
              />
            ) : (
              <p className={`text-body-medium ${quiet}`}>{t.photos.erased}</p>
            )}
          </li>
        ))}
      </ul>
    </Panel>
  );
}
