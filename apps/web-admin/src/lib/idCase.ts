// One person's ID as an officer works on it: the two halves as one line of the list, what may be
// decided about each of them and why not, and what the person is asked for afterwards.
//
// What the person is asked for follows the table the app and the website have for it
// (apps/web-customer/src/lib/idState.ts). tests/idCase.test.mjs holds the two against each other.

import type {
  DecidedStep,
  IdCase,
  IdHalf,
  IdHalfName,
  IdStepIds,
  VerificationQueueItem,
} from '@/mocks/types';

import { KYC_REJECTION_KEYS, type IdReason } from './kycReasons';

/** In the order in which they are refused (`refuseId`). */
const HALVES: readonly IdHalfName[] = ['number', 'photo'];

/** Which half of an ID a step is, or undefined for a step that is no part of one. */
export function idHalfOf(stepKind: string | undefined): IdHalfName | undefined {
  if (stepKind === 'government_id') return 'number';
  return stepKind === 'id_document_capture' ? 'photo' : undefined;
}

// ---------------------------------------------------------------------------
// The lists
// ---------------------------------------------------------------------------

/** The most the server hands out at once of what waits, the ones that were sent first. */
export const QUEUE_LIMIT = 200;

/** How many decisions the list of them is asked for at a time. */
export const DECIDED_PAGE = 100;

/** One person in the list of IDs. */
export interface IdCaseRow {
  personId: string;
  personName: string;
  country: string;
  /** The halves an officer can decide now. None, while a number waits for its photo. */
  waiting: IdHalfName[];
  /** Why nothing can be decided: a number is checked against a photo, and there is none. The next
   * step is the person's, so the dashboard and the alarm leave it out as well. */
  photoMissing?: 'notSent' | 'refused';
  /** When the last piece of it came in. */
  submittedAt: Date;
  priority: VerificationQueueItem['priority'];
  steps: IdStepIds;
}

/** The steps of somebody's ID that the two lists name between them. */
export function idStepsOf(
  personId: string,
  waiting: readonly VerificationQueueItem[],
  decided: readonly DecidedStep[],
): IdStepIds {
  const steps: IdStepIds = {};
  for (const step of decided) {
    const half = step.personId === personId ? idHalfOf(step.stepKind) : undefined;
    if (half) steps[half] = step.stepId;
  }
  for (const item of waiting) {
    const half = item.subjectId === personId ? idHalfOf(item.stepKind) : undefined;
    if (half) steps[half] = item.id;
  }
  return steps;
}

/**
 * One line for each person whose ID waits: first what an officer can work on, the longest wait on
 * top, then the numbers that wait for a photo.
 *
 * The server puts the photo's files on the number's row whatever was decided about the photo, so
 * they say that there is one and not that it is good. `decided` is what was decided lately: it
 * knows a photo that was refused.
 */
export function idCaseRows(
  queue: readonly VerificationQueueItem[],
  decided: readonly DecidedStep[] = [],
): IdCaseRow[] {
  const people = new Map<string, { number?: VerificationQueueItem; photo?: VerificationQueueItem }>();
  for (const item of queue) {
    const half = idHalfOf(item.stepKind);
    if (half) people.set(item.subjectId, { ...people.get(item.subjectId), [half]: item });
  }
  const refused = (personId: string) =>
    decided.some(
      (step) =>
        step.personId === personId &&
        idHalfOf(step.stepKind) === 'photo' &&
        step.decision === 'rejected',
    );

  const rows = [...people].map(([personId, { number, photo }]): IdCaseRow => {
    const sent = [number, photo].filter((item) => item !== undefined);
    const photoMissing =
      !number || photo
        ? undefined
        : (number.uploadRefs ?? []).length === 0
          ? 'notSent'
          : refused(personId)
            ? 'refused'
            : undefined;
    return {
      personId,
      personName: sent[0].subjectName,
      country: sent[0].country,
      waiting: photoMissing ? [] : [...(number ? ['number' as const] : []), ...(photo ? ['photo' as const] : [])],
      photoMissing,
      submittedAt: new Date(Math.max(...sent.map((item) => item.submittedAt.getTime()))),
      priority: sent.some((item) => item.priority === 'high') ? 'high' : 'normal',
      steps: idStepsOf(personId, queue, decided),
    };
  });
  return rows.sort(
    (a, b) =>
      Number(a.waiting.length === 0) - Number(b.waiting.length === 0) ||
      a.submittedAt.getTime() - b.submittedAt.getTime(),
  );
}

// ---------------------------------------------------------------------------
// What may be decided
// ---------------------------------------------------------------------------

export function isWaiting(half: IdHalf | null): half is IdHalf & { status: 'in_review' } {
  return half?.status === 'in_review';
}

export function isApproved(half: IdHalf | null): half is IdHalf & { status: 'verified' } {
  return half?.status === 'verified';
}

/**
 * Why the number cannot be approved, whoever looks at it. It is held against a photo, so there has
 * to be one that waits or is approved, with a file behind it. The server refuses the same
 * (`ERR_KYC_INCOMPLETE`, `ERR_KYC_STEP_INVALID`), but takes a photo step without a file for a photo.
 */
export type NumberBlock = 'notOnFile' | 'photoNotSent' | 'photoRefused' | 'photoExpired' | 'noFile';

export function numberBlock(idCase: IdCase): NumberBlock | undefined {
  if (!idCase.numberOnFile) return 'notOnFile';
  if (!photoWasSent(idCase)) return 'photoNotSent';
  if (idCase.photo?.status === 'rejected') return 'photoRefused';
  if (idCase.photo?.status === 'expired') return 'photoExpired';
  return photoHasNoFile(idCase) ? 'noFile' : undefined;
}

/** Whether anything has come of the photo yet. A step can be there without that. */
export function photoWasSent({ photo }: IdCase): boolean {
  return photo !== null && ['in_review', 'verified', 'rejected', 'expired'].includes(photo.status);
}

/** A photo step that has no file behind it. Nobody can have looked at that. */
export function photoHasNoFile({ photo }: IdCase): boolean {
  return photo !== null && photo.uploadRefs.length === 0;
}

/**
 * Whether the person has sent something since the officer opened this. A step keeps its id when it is
 * sent again, and each half is judged by the other, so a change in either one counts.
 */
export function idChangedSince(
  seen: IdCase,
  waiting: readonly Pick<VerificationQueueItem, 'stepKind' | 'submittedAt' | 'uploadRefs'>[],
): boolean {
  return waiting.some((item) => {
    const half = idHalfOf(item.stepKind);
    if (!half) return false;
    const known = seen[half];
    if (!isWaiting(known) || known.submittedAt?.getTime() !== item.submittedAt.getTime()) return true;
    // The number's row carries the photo's files too. One more than the officer knows is a new photo.
    return (item.uploadRefs ?? []).some((ref) => !seen.photo?.uploadRefs.includes(ref));
  });
}

/**
 * Whether the other half was decided since the officer opened this: it waited on the screen, and is
 * not among what waits now. About the half this decision is for the server has the last word, because
 * it may have been this very press, whose answer was lost. Only a full queue says nothing about either:
 * the step may have been sent again and wait at its end.
 */
export function idDecidedSince(
  seen: IdCase,
  deciding: IdHalfName,
  waiting: readonly Pick<VerificationQueueItem, 'id'>[],
  queueIsFull: boolean,
): boolean {
  return HALVES.some((name) => {
    const half = seen[name];
    if (!isWaiting(half) || (name === deciding && !queueIsFull)) return false;
    return !waiting.some((item) => item.id === half.stepId);
  });
}

// ---------------------------------------------------------------------------
// What follows from it
// ---------------------------------------------------------------------------

/** What the person is asked for once this half is refused, or its approval taken back. */
export type AskedFor = 'number' | 'photo' | 'numberAndPhoto';

/** The reasons whose words send the person for a new picture, also when the number was refused. */
const WANT_NEW_PHOTO: readonly string[] = ['docUnreadable', 'docExpired'];

export function askedFor(idCase: IdCase, half: IdHalfName, reason: string): AskedFor {
  const { number, photo } = idCase;
  if (half === 'number') {
    const photoStays = isWaiting(photo) || isApproved(photo);
    return photoStays && !photoHasNoFile(idCase) && !WANT_NEW_PHOTO.includes(reason)
      ? 'number'
      : 'numberAndPhoto';
  }
  const numberStays = idCase.numberOnFile && number !== null && number.status !== 'expired';
  return numberStays && reason !== 'docExpired' ? 'photo' : 'numberAndPhoto';
}

/** What is done to one half: refused while it waits, or its approval taken back. */
export interface Refusal {
  half: IdHalfName;
  how: 'reject' | 'takeBack';
}

/**
 * What a refusal takes with it, in the order it is done.
 *
 * Whoever is asked for the whole ID has both halves refused. The app up to 1.6.1 asks for what is
 * refused and for nothing else: with the photo left standing its user sends a new number, and the
 * officer has it beside the photo of the old ID. And an approved number cannot be changed by its
 * holder in any version, so they could not send a new ID at all.
 */
export function refusalsOf(idCase: IdCase, half: IdHalfName, reason: string): Refusal[] {
  const whole = askedFor(idCase, half, reason) === 'numberAndPhoto';
  return HALVES.flatMap((name): Refusal[] => {
    if (name !== half && !whole) return [];
    if (isWaiting(idCase[name])) return [{ half: name, how: 'reject' }];
    return isApproved(idCase[name]) ? [{ half: name, how: 'takeBack' }] : [];
  });
}

/** What the same press does to the other half, if it does anything. */
export function otherGoesToo(
  idCase: IdCase,
  half: IdHalfName,
  reason: string,
): Refusal['how'] | undefined {
  return refusalsOf(idCase, half, reason).find((one) => one.half !== half)?.how;
}

/** Whether it takes back the approval of the number, which then is free for any account. */
export function takesNumberBack(idCase: IdCase, half: IdHalfName, reason: string): boolean {
  return refusalsOf(idCase, half, reason).some(
    (one) => one.half === 'number' && one.how === 'takeBack',
  );
}

/** Until when they are suspended as a provider, or undefined once that is over. While it lasts the
 * server takes back the approval of their number for a super admin and for nobody else. */
export function suspendedNow(
  of: { suspendedUntil?: Date },
  now: number = Date.now(),
): Date | undefined {
  return of.suspendedUntil && of.suspendedUntil.getTime() > now ? of.suspendedUntil : undefined;
}

/** The case after a decision, for the page that is open on it: reading it again would be another
 * opening in the access log. When it was decided nobody has told the page (`ownApprovalOf`). */
export function afterDecision(
  idCase: IdCase,
  half: IdHalfName,
  decision: 'approved' | { refusedFor: IdReason },
): IdCase {
  const refused = decision !== 'approved';
  const change: Partial<IdHalf> = {
    status: refused ? 'rejected' : 'verified',
    reasonKey: refused ? KYC_REJECTION_KEYS[decision.refusedFor] : undefined,
    reviewedAt: undefined,
  };
  if (half === 'photo') {
    return { ...idCase, photo: idCase.photo && { ...idCase.photo, ...change } };
  }
  return {
    ...idCase,
    number: idCase.number && { ...idCase.number, ...change },
    // A refused number is let go, for the person it belongs to.
    ...(refused ? { numberOnFile: false, numberOnAnotherAccount: false } : {}),
  };
}

// ---------------------------------------------------------------------------
// Words out of what is on file
// ---------------------------------------------------------------------------

const MONTHS = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October',
  'November', 'December',
];

/** "4 March 1992" for `1992-03-04`. The month as a word cannot be mixed up with the day, and no Date
 * is made of it, which could move it by a day. */
export function birthDateText(date: string): string {
  const [, year, month, day] = /^(\d{4})-(\d{2})-(\d{2})$/.exec(date) ?? [];
  const name = MONTHS[Number(month) - 1];
  return name === undefined ? date : `${Number(day)} ${name} ${year}`;
}

/** The name of any country, for an ID another one may have issued. `known` are the console's own. */
export function issuerName(code: string, known: Readonly<Record<string, string>>): string {
  const own = known[code];
  if (own !== undefined) return own;
  try {
    return new Intl.DisplayNames(['en'], { type: 'region' }).of(code) ?? code;
  } catch {
    return code;
  }
}
