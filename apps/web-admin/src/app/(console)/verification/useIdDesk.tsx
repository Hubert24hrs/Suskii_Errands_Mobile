'use client';

// One person's ID on an officer's desk: what was opened, what was decided about it, and when it goes
// off the screen again.
//
// The server writes a line in the access log for everything it hands out. So an ID is read by a
// press and by nothing else: no effect, which React may run again, and no query, which is read again
// when the tab gets the focus back or when somebody confirms a code. What came is held here and
// nowhere else. After a decision the page changes what it knows, and does not ask again.

import { useCallback, useEffect, useRef, useState, type ReactNode } from 'react';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { afterDecision, isApproved, isWaiting } from '@/lib/idCase';
import { refuseId } from '@/lib/idDecisions';
import type { IdReason } from '@/lib/kycReasons';
import { ErrorCodes, isAppError, verificationRepository } from '@/lib/repositories';
import { rowIsOutOfDate } from '@/lib/supabase/verificationMappers';
import type {
  IdCase,
  IdDetails,
  IdHalfName,
  IdStepIds,
  OpenedFile,
  OpenedId,
} from '@/mocks/types';
import { errorText } from '../_shared';
import type { Notice } from '../meet-safety/Confirm';
import { useStepUp } from '../meet-safety/useStepUp';

/** Nobody's ID stays on a screen that was left open. */
const ON_SCREEN_MS = 60_000;

/** The second press of a double click lands on the dimmed page beside what the first one opened, and
 * would put it away again: a line in the log for nothing, and the next one for the next try. */
const DOUBLE_CLICK_MS = 500;

const t = dict.verification;

export interface IdTarget {
  personId: string;
  personName: string;
  country: string;
  steps: IdStepIds;
  /** Opened from the list of decisions, so nothing has to wait for one. */
  recheck: boolean;
  /** Ask at once about taking this approval back. */
  takeBack?: { half: IdHalfName; reviewedAt: string };
}

export interface IdQuestion {
  kind: 'reject' | 'takeBack';
  half: IdHalfName;
}

export interface IdOnDesk {
  /** Each opening has its own, so an answer that comes late changes nothing but its own. */
  id: number;
  target: IdTarget;
  reading: boolean;
  /** How it stands. Undefined until it was read, and null when nothing is on file. */
  idCase?: IdCase | null;
  /** What is on the ID, for as long as it may be looked at. */
  shown?: { details: IdDetails | null; files: OpenedFile[]; until: number };
  timeUp: boolean;
  /** Why it could not be opened, and why its photo could not. */
  problem?: string;
  photoProblem?: string;
  /** The files of the photo that were on the screen in this opening. */
  seen: readonly string[];
  question?: IdQuestion;
  deciding: boolean;
  /** The half the last press was about, and why it did not go through. */
  pressed?: IdHalfName;
  refusal?: string;
  /** What came of the last one. */
  notice?: Notice;
}

/** What nobody can decide about any more: the ID on the screen is not the one on file. The number of a
 * suspended provider is not among it: it is on file as it was, and the photo can be decided. */
function isOutOfDate(error: unknown): boolean {
  return (
    isAppError(error) &&
    (rowIsOutOfDate(error.code) ||
      ['ERR_DECIDED_AGAIN', 'ERR_KYC_INCOMPLETE', 'ERR_KYC_STEP_INVALID'].includes(error.code))
  );
}

/** `null` is a code window that was closed instead of answered. */
export function refusalText(error: unknown): string {
  if (error === null) return dict.meetSafety.review.problems.noCode;
  if (
    isAppError(error, 'ERR_PERMISSION_DENIED') &&
    typeof error.details === 'string' &&
    error.details.includes('you onboarded this account')
  ) {
    return t.onboardedByYou;
  }
  return errorText(error);
}

export function useIdDesk({
  onChanged,
  onLeft,
}: {
  /** Something was decided, here or by somebody else: the lists are old. */
  onChanged: () => void;
  /** An ID was put away with something to say about it. */
  onLeft: (notice: Notice) => void;
}): {
  desk: IdOnDesk | null;
  open: (target: IdTarget) => void;
  openAgain: () => void;
  openPhoto: (uploadRef: string) => void;
  onSeen: (uploadRef: string) => void;
  ask: (question: IdQuestion | undefined) => void;
  approve: (half: IdHalfName) => void;
  answer: (reason: IdReason) => void;
  close: () => void;
  codePrompt: ReactNode;
} {
  const opening = useStepUp('verification.view_document');
  const deciding = useStepUp('verification.take_back');
  const [desk, setDesk] = useState<IdOnDesk | null>(null);
  const openings = useRef(0);
  /** The opening that is on the desk now, and since when. */
  const current = useRef<{ id: number; at: number } | null>(null);
  // One key for each call of a decision, kept until the decision went through.
  const keys = useRef<Record<string, string>>({});

  const change = useCallback((id: number, next: (now: IdOnDesk) => IdOnDesk | null) => {
    setDesk((now) => (now?.id === id ? next(now) : now));
  }, []);

  const until = desk?.shown?.until;
  const openId = desk?.id;
  useEffect(() => {
    if (until === undefined || openId === undefined) return;
    const timer = setTimeout(
      () => change(openId, (now) => ({ ...now, shown: undefined, timeUp: true })),
      until - Date.now(),
    );
    return () => clearTimeout(timer);
  }, [until, openId, change]);

  const read = async (id: number, target: IdTarget, first: boolean) => {
    const got: { opened: OpenedId | null } = { opened: null };
    const result = await opening.run(async () => {
      got.opened = await verificationRepository.openId(target.personId, target.steps, {
        recheck: target.recheck,
      });
    });
    if (!result.ok) {
      const problem = result.error === null ? t.id.noCode : errorText(result.error);
      change(id, (now) => ({ ...now, reading: false, problem }));
      return;
    }
    const { opened } = got;
    const asked = first ? target.takeBack : undefined;
    const half = asked && opened?.idCase[asked.half];
    // An approval is named by its time. Another time is another approval, which nobody has looked at.
    const stands = half ? isApproved(half) && half.reviewedAt === asked.reviewedAt : false;
    if (asked && !stands) onChanged();
    change(id, (now) => ({
      ...now,
      reading: false,
      problem: undefined,
      timeUp: false,
      idCase: opened?.idCase ?? null,
      shown: opened
        ? {
            details: opened.details,
            files: opened.file ? [opened.file] : [],
            until: Date.now() + ON_SCREEN_MS,
          }
        : undefined,
      photoProblem: opened?.fileError === undefined ? undefined : errorText(opened.fileError),
      question: asked && stands ? { kind: 'takeBack', half: asked.half } : undefined,
      notice: asked && !stands ? { ok: false, text: dict.errors.ERR_DECIDED_AGAIN } : undefined,
    }));
  };

  const open = (target: IdTarget) => {
    const id = (openings.current += 1);
    current.current = { id, at: Date.now() };
    setDesk({ id, target, reading: true, timeUp: false, seen: [], deciding: false });
    void read(id, target, true);
  };

  const openAgain = () => {
    if (!desk || desk.reading) return;
    const { id, target, idCase } = desk;
    // The list may have known one of the two steps. By now both are known.
    const steps = {
      number: idCase?.number?.stepId ?? target.steps.number,
      photo: idCase?.photo?.stepId ?? target.steps.photo,
    };
    change(id, (now) => ({ ...now, reading: true, problem: undefined }));
    void read(id, { ...target, steps }, false);
  };

  /** One more file of the photo, or the first one again where it did not come. It is there for a
   * minute of its own, and what it is compared with stays beside it that long. */
  const openPhoto = async (uploadRef: string) => {
    if (!desk || desk.reading) return;
    const { id, target } = desk;
    change(id, (now) => ({ ...now, reading: true, photoProblem: undefined }));
    const got: { file?: OpenedFile } = {};
    const result = await opening.run(async () => {
      got.file = await verificationRepository.openIdFile(uploadRef, { recheck: target.recheck });
    });
    change(id, (now) => {
      if (!result.ok || !got.file) {
        const photoProblem = result.ok ? undefined : refusalText(result.error);
        return { ...now, reading: false, photoProblem };
      }
      const others = now.shown?.files.filter((file) => file.uploadRef !== uploadRef) ?? [];
      return {
        ...now,
        reading: false,
        timeUp: false,
        shown: {
          details: now.shown?.details ?? null,
          files: [...others, got.file],
          until: Date.now() + ON_SCREEN_MS,
        },
      };
    });
  };

  const onSeen = (uploadRef: string) => {
    if (!desk || desk.seen.includes(uploadRef)) return;
    change(desk.id, (now) => ({ ...now, seen: [...now.seen, uploadRef] }));
  };

  const ask = (question: IdQuestion | undefined) => {
    if (desk) change(desk.id, (now) => ({ ...now, question, refusal: undefined }));
  };

  const close = () => {
    if (current.current && Date.now() - current.current.at <= DOUBLE_CLICK_MS) return;
    current.current = null;
    setDesk(null);
  };

  /** Says on the page what came of it, and closes this opening if it is still the one on the desk. */
  const leave = (id: number, notice: Notice) => {
    if (current.current?.id === id) current.current = null;
    change(id, () => null);
    onLeft(notice);
  };

  const decide = async (half: IdHalfName, kind: 'approve' | IdQuestion['kind'], reason?: IdReason) => {
    const step = desk?.idCase?.[half];
    if (!desk?.idCase || !step || desk.deciding) return;
    const { id, target, idCase: before } = desk;
    let seen: IdCase = before;
    change(id, (now) => ({
      ...now,
      deciding: true,
      pressed: half,
      refusal: undefined,
      notice: undefined,
    }));

    // The name of a call is all it asks for. The same press again has the same keys; another reason,
    // or something sent since, is another call.
    const used = new Set<string>();
    const keyOf = (call: string): string => {
      used.add(call);
      return (keys.current[call] ??= newIdempotencyKey());
    };
    const onStep = (next: IdCase) => {
      seen = next;
      change(id, (now) => withCase(now, next));
    };

    // Run again after a code, it goes on from what is done by then.
    const result = await deciding.run(async () => {
      if (kind !== 'approve') {
        await refuseId(verificationRepository, seen, half, reason!, { keyOf, onStep });
        return;
      }
      const call = ['approve', step.stepId, step.submittedAt?.getTime()].join(':');
      await verificationRepository.approveIdHalf(seen, half, keyOf(call));
      onStep(afterDecision(seen, half, 'approved'));
    });

    if (!result.ok) {
      const { error } = result;
      // The first of two calls went through, and it is the number's.
      const photoIsLeft = seen.number?.status !== before.number?.status;
      const refusal = `${photoIsLeft ? `${t.id.photoIsLeft} ` : ''}${refusalText(error)}`;
      const old = isOutOfDate(error);
      if (old || photoIsLeft) onChanged();
      // An officer who has closed it meanwhile reads on the page what came of it.
      if (old || current.current?.id !== id) {
        leave(id, { ok: false, text: `${target.personName}: ${refusal}` });
      } else if (isAppError(error, ErrorCodes.numberKept) && error.details instanceof Date) {
        // Suspended since this was opened. The question is still there, and says so now.
        const suspendedUntil = error.details;
        change(id, (now) => ({
          ...now,
          deciding: false,
          idCase: now.idCase && { ...now.idCase, suspendedUntil },
        }));
      } else {
        change(id, (now) => ({
          ...now,
          deciding: false,
          refusal,
          // A question about the number has nothing left to ask. The photo has buttons of its own.
          ...(photoIsLeft && half === 'number' ? { question: undefined, pressed: 'photo' } : {}),
        }));
      }
      return;
    }

    for (const name of used) delete keys.current[name];
    onChanged();
    const notice: Notice = { ok: true, text: doneText(target.personName, before, seen, kind) };
    // Something of it still waits, and it lies open: the officer goes on.
    if (isWaiting(seen.number) || isWaiting(seen.photo)) {
      change(id, (now) => ({ ...withCase(now, seen), deciding: false, question: undefined, notice }));
    } else {
      leave(id, notice);
    }
  };

  return {
    desk,
    open,
    openAgain,
    openPhoto: (uploadRef) => void openPhoto(uploadRef),
    onSeen,
    ask,
    approve: (half) => void decide(half, 'approve'),
    answer: (reason) => {
      if (desk?.question) void decide(desk.question.half, desk.question.kind, reason);
    },
    close,
    // Only one of the two is ever open.
    codePrompt: (
      <>
        {opening.codePrompt}
        {deciding.codePrompt}
      </>
    ),
  };
}

/** The desk after something about the ID has changed. What is off file goes off the screen as well. */
function withCase(now: IdOnDesk, idCase: IdCase): IdOnDesk {
  const shown = now.shown && !idCase.numberOnFile ? { ...now.shown, details: null } : now.shown;
  return { ...now, idCase, shown };
}

/** What this press has changed, in words. */
function doneText(
  name: string,
  before: IdCase,
  after: IdCase,
  kind: 'approve' | IdQuestion['kind'],
): string {
  const { done } = t.id;
  const number = before.number?.status !== after.number?.status;
  const photo = before.photo?.status !== after.photo?.status;
  const which = number && photo ? 'both' : number ? 'number' : 'photo';
  const text =
    kind === 'approve'
      ? done.approved[isApproved(after.number) && isApproved(after.photo) ? 'both' : which]
      : kind === 'takeBack' && which !== 'both'
        ? t.takeBack.done
        : done.rejected[which];
  return text.replace('{name}', () => name);
}
