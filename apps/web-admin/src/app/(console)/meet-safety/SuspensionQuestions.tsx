'use client';

// What the Suspensions tab asks before it does anything, one box for each decision.

import { useState } from 'react';
import { dict } from '@/lib/i18n';
import {
  isOpenReport,
  suspensionDays,
  suspensionEnd,
  type MeetViewer,
} from '@/lib/meetSafety';
import { ageFrom, mayAskForGood, startingDays } from '@/lib/meetSuspensions';
import {
  MEET_SUSPENSION_REASONS,
  type MeetPerson,
  type MeetPersonSuspension,
  type MeetSuspensionReason,
} from '@/mocks/types';
import { formatDateTime } from '../_shared';
import { Field, inputClass } from '../_form';
import { ConfirmBox, NoteField, NoticeLine, Problem, type Notice } from './Confirm';
import { strong, useServerNow } from './parts';
import { word } from './words';

const t = dict.meetSafety.suspensions;
const words = dict.meetSafety.review.actions;
/** What the server takes for every note of this tab. */
const NOTE_LIMIT = 500;

interface Asked {
  busy: boolean;
  /** Why the last try did not go through. */
  problem: Notice | null;
  onCancel: () => void;
}

export interface SuspendForm {
  reason: MeetSuspensionReason;
  /** null asks for a permanent ban. */
  days: number | null;
  note: string;
}

const FOR_GOOD = 'for-good';

/** Who signs a permanent ban this viewer asks for. */
export const signerFor = (viewer: MeetViewer) =>
  viewer.superAdmin ? t.suspend.signers.superAdmin : t.suspend.signers.moderator;

export function SuspendPerson({
  person,
  viewer,
  until,
  busy,
  problem,
  onConfirm,
  onCancel,
}: Asked & {
  person: MeetPerson;
  viewer: MeetViewer;
  /** When the suspension they have now ends. */
  until?: Date;
  onConfirm: (form: SuspendForm) => void;
}) {
  const now = useServerNow();
  const [reason, setReason] = useState<MeetSuspensionReason | ''>('');
  /** Undefined until somebody picks one, so that it follows the reason. */
  const [length, setLength] = useState<string>();
  const [note, setNote] = useState('');
  const [missing, setMissing] = useState(false);

  const lengths = suspensionDays('other', viewer.superAdmin);
  const longest = lengths[lengths.length - 1];
  const canBeForGood = mayAskForGood(reason, person.suspensions);
  const forGood = length === FOR_GOOD && canBeForGood;
  const signer = signerFor(viewer);
  const days =
    length === undefined || length === FOR_GOOD
      ? startingDays(reason, viewer.superAdmin)
      : Number(length);
  const ends = formatDateTime(suspensionEnd(days, viewer.superAdmin, now));

  return (
    <ConfirmBox
      title={words.suspend.confirm}
      rows={[
        [words.whatTheySee, words.suspend.sees],
        [t.alsoKnow, until ? t.suspend.already.replace('{date}', formatDateTime(until)) : null],
        [
          words.whatHappens,
          person.recentReports.some((r) => isOpenReport(r.status)) ? t.suspend.reports : null,
        ],
      ]}
      danger
      busy={busy}
      onConfirm={() => {
        const written = note.trim();
        if (reason === '' || written === '') setMissing(true);
        else onConfirm({ reason, days: forGood ? null : days, note: written });
      }}
      onCancel={onCancel}
    >
      <div className="flex flex-col gap-xs">
        <Field label={words.reasonLabel}>
          <select
            value={reason}
            disabled={busy}
            aria-invalid={missing && reason === ''}
            onChange={(event) => setReason(event.target.value as MeetSuspensionReason)}
            className={`min-h-12 ${inputClass}`}
          >
            <option value="" disabled>
              {dict.meetSafety.content.chooseReason}
            </option>
            {MEET_SUSPENSION_REASONS.map((code) => (
              <option key={code} value={code}>
                {word(dict.meetSafety.review.person.suspensionReasons, code)}
              </option>
            ))}
          </select>
        </Field>
        <Problem
          text={missing && reason === '' ? dict.meetSafety.content.reasonNeeded : null}
        />
      </div>
      <Field
        label={words.lengthLabel}
        hint={(forGood ? t.suspend.forGoodHint.replace('{who}', signer) : words.hourNote).replace(
          '{date}',
          ends,
        )}
      >
        <select
          value={forGood ? FOR_GOOD : days}
          disabled={busy}
          onChange={(event) => setLength(event.target.value)}
          className={`min-h-12 ${inputClass}`}
        >
          {lengths.map((n) => (
            <option key={n} value={n}>
              {n === longest
                ? words.longest.replace('{n}', String(n))
                : n === 1
                  ? words.oneDay
                  : words.days.replace('{n}', String(n))}
            </option>
          ))}
          {canBeForGood ? (
            <option value={FOR_GOOD}>{t.suspend.forGood.replace('{who}', signer)}</option>
          ) : null}
        </select>
      </Field>
      <NoteField
        hint={words.noteHint}
        value={note}
        limit={NOTE_LIMIT}
        busy={busy}
        problem={missing && note.trim() === '' ? words.noteNeeded : null}
        onChange={setNote}
      />
      <NoticeLine notice={problem} />
    </ConfirmBox>
  );
}

export function LiftSuspension({
  suspension,
  another,
  viewer,
  busy,
  problem,
  onConfirm,
  onCancel,
}: Asked & {
  suspension: MeetPersonSuspension;
  /** Another one is still running, so Meet stays closed for them. */
  another: boolean;
  viewer: MeetViewer;
  onConfirm: (note: string) => void;
}) {
  const [note, setNote] = useState('');
  const [missing, setMissing] = useState(false);
  return (
    <ConfirmBox
      title={t.lift.confirm}
      rows={[
        [words.whatTheySee, another ? t.lift.seesOther : t.lift.sees],
        [
          t.alsoKnow,
          suspension.endsAt === undefined
            ? t.lift.forGood
            : suspension.banRequested
              ? t.lift.cancels
              : null,
        ],
        [t.lift.appeal, suspension.decidedBy === viewer.accountId ? t.lift.own : null],
      ]}
      busy={busy}
      onConfirm={() => {
        const written = note.trim();
        if (written === '') setMissing(true);
        else onConfirm(written);
      }}
      onCancel={onCancel}
    >
      <NoteField
        hint={t.lift.noteHint}
        value={note}
        limit={NOTE_LIMIT}
        busy={busy}
        problem={missing && note.trim() === '' ? words.noteNeeded : null}
        onChange={setNote}
      />
      <NoticeLine notice={problem} />
    </ConfirmBox>
  );
}

export function SignBan({
  ended,
  busy,
  problem,
  onConfirm,
  onCancel,
}: Asked & {
  /** The suspension it was asked for with is over. */
  ended: boolean;
  onConfirm: () => void;
}) {
  return (
    <ConfirmBox
      title={t.sign.confirm}
      rows={[
        [words.whatTheySee, ended ? t.sign.seesEnded : t.sign.sees],
        [t.alsoKnow, t.sign.know],
      ]}
      danger
      busy={busy}
      onConfirm={onConfirm}
      onCancel={onCancel}
    >
      <NoticeLine notice={problem} />
    </ConfirmBox>
  );
}

export function CorrectBirthDate({
  suspended,
  busy,
  problem,
  onConfirm,
  onCancel,
}: Asked & {
  suspended: boolean;
  onConfirm: (birthDate: string, note: string) => void;
}) {
  const now = useServerNow();
  const [birthDate, setBirthDate] = useState('');
  const [note, setNote] = useState('');
  const [missing, setMissing] = useState(false);
  const age = ageFrom(birthDate, now);
  const adult = age !== undefined && age >= 18;

  return (
    <ConfirmBox
      title={t.correct.confirm}
      rows={
        age === undefined
          ? []
          : [
              [t.correct.whatHappens, adult ? t.correct.adult : t.correct.under18],
              [words.whatTheySee, t.correct.sees],
              [t.alsoKnow, adult && suspended ? t.correct.stillSuspended : null],
            ]
      }
      danger={age !== undefined && !adult}
      busy={busy}
      onConfirm={() => {
        const written = note.trim();
        if (age === undefined || written === '') setMissing(true);
        else onConfirm(birthDate, written);
      }}
      onCancel={onCancel}
    >
      <div className="flex flex-col gap-xs">
        <Field label={t.correct.dateLabel}>
          <input
            type="date"
            value={birthDate}
            max={now.toISOString().slice(0, 10)}
            autoComplete="off"
            disabled={busy}
            aria-invalid={missing && age === undefined}
            onChange={(event) => setBirthDate(event.target.value)}
            className={`min-h-12 ${inputClass}`}
          />
        </Field>
        <p aria-live="polite" className={`text-body-large ${strong}`}>
          {age === undefined ? '' : t.correct.makesThem.replace('{n}', String(age))}
        </p>
        <Problem text={missing && age === undefined ? t.correct.dateNeeded : null} />
      </div>
      <NoteField
        label={t.correct.noteLabel}
        hint={t.correct.noteHint}
        value={note}
        limit={NOTE_LIMIT}
        busy={busy}
        problem={missing && note.trim() === '' ? t.correct.noteNeeded : null}
        onChange={setNote}
      />
      <NoticeLine notice={problem} />
    </ConfirmBox>
  );
}
