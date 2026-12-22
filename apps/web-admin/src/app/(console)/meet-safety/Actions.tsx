'use client';

// What staff may do with the open report. Each choice opens a short confirmation under the
// buttons that says what the person will see and what becomes of the report, and nothing is sent
// before it is confirmed there.

import { useRef, useState } from 'react';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import {
  afterSuspension,
  closeOutcome,
  closeTakesDown,
  defaultSuspensionDays,
  isMoney,
  isUrgent,
  leavesContent,
  moneyHint,
  noteRequired,
  onlyDismiss,
  reportActions,
  showsAgain,
  suspensionDays,
  suspensionEnd,
  suspensionReasonFor,
  type MeetReportAction,
  type MeetReportInHand,
  type MeetViewer,
} from '@/lib/meetSafety';
import { isAppError, meetSafetyRepository } from '@/lib/repositories';
import { serverNow } from '@/lib/serverClock';
import {
  MEET_SUSPENSION_REASONS,
  type MeetReportDetail,
  type MeetReportOutcome,
  type MeetSuspensionReason,
} from '@/mocks/types';
import { formatDateTime } from '../_shared';
import { Field, inputClass } from '../_form';
import {
  ConfirmBox,
  NoteField,
  NoticeLine,
  refusalText,
  useQuestion,
  type Notice,
} from './Confirm';
import { Panel, plainButton, primaryButton, quiet, strong, useServerNow } from './parts';
import { useStepUp } from './useStepUp';
import { outcomeWord, word } from './words';

const t = dict.meetSafety.review.actions;
const problems = dict.meetSafety.review.problems;

/**
 * One box feeds both calls: admin_meet_suspend takes 500 characters, and admin_meet_resolve_report
 * takes 1000, which has to hold the note of whoever escalated the report as well.
 */
const NOTE_LIMIT = 490;

/** The server's refusals in words; `details` is the DETAIL it raised them with. */
function problemText(error: unknown, money: boolean): string {
  if (isAppError(error)) {
    const why = typeof error.details === 'string' ? error.details : '';
    if (why === 'escalated') return problems.escalated;
    if (why.includes('repeat')) return problems.repeat;
    if (why.includes('suspend first')) return money ? problems.tooShort : problems.notSuspended;
    if (error.code === 'ERR_PROFILE_NOT_FOUND') return dict.meetSafety.review.person.gone;
  }
  return refusalText(error);
}

export function Actions({
  report: read,
  viewer,
  onChanged,
  onClosed,
}: {
  report: MeetReportDetail;
  viewer: MeetViewer;
  /** Reads the report again; what is offered next follows from what the server says. */
  onChanged: () => Promise<MeetReportDetail | undefined>;
  onClosed: (message: string) => void;
}) {
  const now = useServerNow();
  const { run, codePrompt } = useStepUp('meetSafety.act');
  const { open: chosen, ask, close: closeQuestion, cancel } = useQuestion<MeetReportAction>();
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<Notice | null>(null);
  /** A suspension made here, in case the report cannot be read again to show it. */
  const [suspendedHere, setSuspendedHere] = useState<Date | null>(null);
  const [removedHere, setRemovedHere] = useState(false);

  // One key for each thing asked for, and one end date for each suspension: asking again for the
  // same thing sends the same, and a change of mind sends something new.
  const keys = useRef<Record<string, string>>({});
  const ends = useRef<Record<string, Date>>({});
  const keyFor = (intent: string) => (keys.current[intent] ??= newIdempotencyKey());

  const report: MeetReportInHand = {
    ...read,
    suspendedUntil: read.suspendedUntil ?? suspendedHere ?? undefined,
    contentRemoved: removedHere,
  };
  const { actions, blocked } = reportActions(report, viewer, now);
  const urgent = isUrgent(report.reason);
  const money = isMoney(report.reason);
  const hint = moneyHint(report, viewer, now);
  const canClose = actions.includes('close');

  const resolve = (outcome: MeetReportOutcome, note: string) => {
    // The server keeps one note for each report, and the audit log none, so what a moderator wrote
    // when they escalated it goes along with what a super admin writes.
    const notes = [report.note, note].filter(Boolean).join('\n\n');
    return meetSafetyRepository.resolveReport(
      report.id,
      outcome,
      notes === '' ? null : notes,
      keyFor(`${outcome}:${notes}`),
    );
  };

  const removeContent = () =>
    meetSafetyRepository.removeContent(report.caseId!, keyFor('remove'));

  const confirm = async (action: MeetReportAction, form: ConfirmForm) => {
    const { note, days, reason } = form;
    const made: { suspendedUntil?: Date } = {};
    const next = action === 'suspend' ? afterSuspension(report, viewer) : null;
    const onlyRemoves = action === 'remove' && (urgent || form.keepOpen);

    setBusy(true);
    setNotice(null);
    const result = await run(async () => {
      switch (action) {
        case 'take':
          return meetSafetyRepository.takeReport(report.id, keyFor('take'));
        case 'dismiss':
          return resolve('dismissed', note);
        case 'remove':
          return onlyRemoves ? removeContent() : resolve('content_removed', note);
        case 'warn':
          return resolve('warned', note);
        case 'pause':
          return resolve('restricted', note);
        case 'escalate':
          return resolve('escalated', note);
        case 'close': {
          const outcome = closeOutcome(report, now)!;
          if (outcome === 'suspended' && closeTakesDown(report)) {
            await removeContent().catch((error) => {
              // Decided already, which is all that closing needs.
              if (!isAppError(error, 'ERR_ILLEGAL_TRANSITION')) throw error;
            });
          }
          return resolve(outcome, note);
        }
        case 'suspend': {
          const intent = `suspend:${days}:${reason}:${note}`;
          const until = (ends.current[intent] ??= suspensionEnd(
            days,
            viewer.superAdmin,
            serverNow(),
          ));
          await meetSafetyRepository.suspend(
            report.subjectId!,
            until,
            reason,
            note,
            keyFor(intent),
          );
          made.suspendedUntil = until;
          if (next) await resolve(next, note);
        }
      }
    });
    setBusy(false);

    if (result.ok) {
      closeQuestion();
      if (onlyRemoves) setRemovedHere(true);
      const done = doneText(action, onlyRemoves, next);
      const stays = action === 'take' || action === 'escalate' || onlyRemoves;
      if (stays || (action === 'suspend' && next !== 'suspended')) {
        if (made.suspendedUntil) setSuspendedHere(made.suspendedUntil);
        await onChanged();
        setNotice({ ok: true, text: done });
      } else {
        onClosed(done);
      }
      return;
    }
    if (made.suspendedUntil) {
      setSuspendedHere(made.suspendedUntil);
      closeQuestion();
      const fresh = await onChanged();
      if (fresh?.outcome === next) {
        // Both calls went through; only the answer to the second was lost.
        if (next === 'escalated') setNotice({ ok: true, text: t.suspend.doneMoney });
        else onClosed(t.suspend.done);
        return;
      }
      setNotice({
        ok: false,
        text: (next === 'escalated' ? t.suspend.halfMoney : t.suspend.half).replace(
          '{why}',
          problemText(result.error, money),
        ),
      });
      return;
    }
    if (isAppError(result.error, 'ERR_ILLEGAL_TRANSITION')) {
      closeQuestion();
      await onChanged();
      setNotice({ ok: false, text: onlyRemoves ? t.remove.already : problems.moved });
      return;
    }
    setNotice({ ok: false, text: problemText(result.error, money) });
  };

  return (
    <Panel title={t.title}>
      <NoticeLine notice={notice} />

      {blocked ? (
        <p className={`text-body-large ${strong}`}>
          {blocked === 'closed'
            ? t.closed.replace('{outcome}', outcomeWord(report.outcome ?? report.status))
            : blocked === 'own'
              ? t.own
              : t.escalatedAway}
        </p>
      ) : (
        <>
          {onlyDismiss(report) ? (
            <p className={`text-body-medium ${quiet}`}>{t.nobody}</p>
          ) : urgent ? (
            <p className={`text-body-medium ${quiet}`}>{t.kept}</p>
          ) : null}
          {urgent && actions.includes('escalate') ? (
            <p className={`text-body-medium ${quiet}`}>{t.waiting}</p>
          ) : null}
          {hint ? (
            <p
              className={
                hint === 'moneyLonger' ? `text-body-large ${strong}` : `text-body-medium ${quiet}`
              }
            >
              {t[hint]}
            </p>
          ) : null}
          <div className="flex flex-wrap gap-sm">
            {actions
              .filter((action) => action !== 'close')
              .map((action) => (
                <button
                  key={action}
                  type="button"
                  disabled={busy}
                  aria-expanded={chosen === action}
                  onClick={(event) => {
                    setNotice(null);
                    ask(action, event);
                  }}
                  className={action === 'take' ? primaryButton : plainButton}
                >
                  {t[action].cta}
                </button>
              ))}
          </div>
          {canClose ? (
            <div className="flex flex-wrap items-center gap-md border-t border-outline pt-md dark:border-outline-dark">
              <p className={`text-body-large ${strong}`}>
                {urgent
                  ? t.finishUrgentTitle
                  : closeOutcome(report, now) === 'suspended'
                    ? t.finishTitle
                    : t.finishRemovedTitle}
              </p>
              <button
                type="button"
                disabled={busy}
                aria-expanded={chosen === 'close'}
                onClick={(event) => {
                  setNotice(null);
                  ask('close', event);
                }}
                className={urgent ? plainButton : primaryButton}
              >
                {t.close.cta}
              </button>
            </div>
          ) : null}
          {chosen && actions.includes(chosen) ? (
            <Confirm
              // Another choice starts with an empty note and its own length and reason.
              key={chosen}
              action={chosen}
              report={report}
              viewer={viewer}
              busy={busy}
              onConfirm={(form) => void confirm(chosen, form)}
              onCancel={() => {
                setNotice(null);
                cancel();
              }}
            />
          ) : null}
        </>
      )}
      {codePrompt}
    </Panel>
  );
}

function doneText(
  action: MeetReportAction,
  onlyRemoves: boolean,
  next: ReturnType<typeof afterSuspension>,
): string {
  if (action === 'suspend') {
    if (next === null) return t.suspend.doneUrgent;
    return next === 'escalated' ? t.suspend.doneMoney : t.suspend.done;
  }
  if (onlyRemoves) return t.remove.doneOpen;
  return t[action].done;
}

interface ConfirmForm {
  note: string;
  days: number;
  reason: MeetSuspensionReason;
  /** Removing the content of an ordinary report: whether the report stays open for more. */
  keepOpen: boolean;
}

function Confirm({
  action,
  report,
  viewer,
  busy,
  onConfirm,
  onCancel,
}: {
  action: MeetReportAction;
  report: MeetReportInHand;
  viewer: MeetViewer;
  busy: boolean;
  onConfirm: (form: ConfirmForm) => void;
  onCancel: () => void;
}) {
  const now = useServerNow();
  const [note, setNote] = useState('');
  const [missing, setMissing] = useState(false);
  const [days, setDays] = useState(() => defaultSuspensionDays(report.reason, viewer.superAdmin));
  const [reason, setReason] = useState<MeetSuspensionReason>(() =>
    suspensionReasonFor(report.reason),
  );
  const [keepOpen, setKeepOpen] = useState(false);
  const urgent = isUrgent(report.reason);
  const onlyRemoves = action === 'remove' && (urgent || keepOpen);
  const needsNote = noteRequired(action);
  // Nothing keeps the note of a report that is only taken, or of content removed on its own.
  const takesNote = action !== 'take' && !onlyRemoves;

  const lengths = suspensionDays(report.reason, viewer.superAdmin);
  const longest = lengths[lengths.length - 1];
  const lengthWord = (n: number) =>
    n === longest
      ? t.longest.replace('{n}', String(n))
      : n === 1
        ? t.oneDay
        : t.days.replace('{n}', String(n));

  const whatHappens = onlyRemoves
    ? t.remove.reportOpen
    : showsAgain(action, report, now)
      ? `${reportText(action, report, viewer, now)} ${t.visibleAgain}`
      : reportText(action, report, viewer, now);

  return (
    <ConfirmBox
      title={t[action].confirm}
      rows={[
        [
          t.whatTheySee,
          action === 'close' && closeTakesDown(report) ? t.close.seesRemoved : t[action].sees,
        ],
        [
          t.whatContent,
          !leavesContent(action, report)
            ? null
            : urgent || isMoney(report.reason)
              ? t.contentStays
              : t.contentStaysOrRemove,
        ],
        [t.whatHappens, whatHappens],
      ]}
      danger={action === 'suspend' || action === 'remove'}
      busy={busy}
      onConfirm={() => {
        const written = note.trim();
        if (needsNote && written === '') setMissing(true);
        else onConfirm({ note: takesNote ? written : '', days, reason, keepOpen });
      }}
      onCancel={onCancel}
    >
      {action === 'remove' && !urgent && report.subjectId !== undefined ? (
        <label className={`flex min-h-12 items-center gap-md text-body-large ${strong}`}>
          <input
            type="checkbox"
            checked={keepOpen}
            disabled={busy}
            onChange={(event) => setKeepOpen(event.target.checked)}
            className="h-5 w-5 shrink-0"
          />
          {t.remove.keepOpen}
        </label>
      ) : null}
      {action === 'suspend' ? (
        <>
          <Field
            label={t.lengthLabel}
            hint={t.hourNote.replace(
              '{date}',
              formatDateTime(suspensionEnd(days, viewer.superAdmin, now)),
            )}
          >
            <select
              value={days}
              disabled={busy}
              onChange={(event) => setDays(Number(event.target.value))}
              className={`min-h-12 ${inputClass}`}
            >
              {lengths.map((n) => (
                <option key={n} value={n}>
                  {lengthWord(n)}
                </option>
              ))}
            </select>
          </Field>
          <Field label={t.reasonLabel}>
            <select
              value={reason}
              disabled={busy}
              onChange={(event) => setReason(event.target.value as MeetSuspensionReason)}
              className={`min-h-12 ${inputClass}`}
            >
              {MEET_SUSPENSION_REASONS.map((code) => (
                <option key={code} value={code}>
                  {word(dict.meetSafety.review.person.suspensionReasons, code)}
                </option>
              ))}
            </select>
          </Field>
        </>
      ) : null}
      {takesNote ? (
        <NoteField
          hint={`${needsNote ? t.noteHint : t.noteOptional}${report.note ? ` ${t.noteKept}` : ''}`}
          value={note}
          limit={NOTE_LIMIT}
          busy={busy}
          problem={missing ? t.noteNeeded : null}
          onChange={(text) => {
            setNote(text);
            setMissing(false);
          }}
        />
      ) : null}
    </ConfirmBox>
  );
}

function reportText(
  action: MeetReportAction,
  report: MeetReportInHand,
  viewer: MeetViewer,
  now: Date,
): string {
  const urgent = isUrgent(report.reason);
  switch (action) {
    case 'take':
      return urgent ? t.take.reportUrgent : t.take.report;
    case 'escalate':
      if (!urgent) return t.escalate.report;
      return viewer.superAdmin ? t.escalate.reportUrgentOwn : t.escalate.reportUrgent;
    case 'suspend': {
      const next = afterSuspension(report, viewer);
      if (next === null) return t.suspend.reportUrgent;
      return next === 'escalated' ? t.suspend.reportMoney : t.suspend.report;
    }
    case 'close':
      return (urgent ? t.close.reportUrgent : t.close.report).replace(
        '{outcome}',
        outcomeWord(closeOutcome(report, now) ?? 'suspended'),
      );
    default:
      return t[action].report;
  }
}
