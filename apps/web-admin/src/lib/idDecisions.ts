// Refusing an ID, and taking its approval back. Where the person is asked for the whole ID again that
// is two calls (`refusalsOf`), and this is where they are made.
//
// The number goes first. If the second call is lost, the photo is still on an officer's desk and the
// next press finishes it. The other way round the number would be left waiting for a photo, and that
// is on nobody's list of work. The number's approval is also the one thing the server keeps for a
// while (`beforeTakingBack`), and then nothing has been changed yet.

import type { IdCase, IdHalfName } from '@/mocks/types';

import { AppError, ErrorCodes } from '@/mocks/errors';

import { afterDecision, refusalsOf, suspendedNow, takesNumberBack } from './idCase';
import type { IdReason } from './kycReasons';

/** What this needs of the server, or of the demo's stand-in for it. */
export interface IdDecisionCalls {
  /** ERR_SENT_AGAIN when the person has sent something since this was opened, and
   * ERR_ILLEGAL_TRANSITION when the half this is not about was decided since. */
  checkIdUnchanged(seen: IdCase, deciding: IdHalfName): Promise<void>;
  rejectIdHalf(
    seen: IdCase,
    half: IdHalfName,
    reason: string,
    idempotencyKey: string,
  ): Promise<void>;
  /** ERR_REAUTH_REQUIRED without a fresh code. Answers until when the person is suspended as a
   * provider, if they are. */
  beforeTakingBack(personId: string): Promise<Date | undefined>;
  /** Takes back the approval that was given at this time, and no later one. ERR_NUMBER_KEPT for the
   * number of a suspended provider, unless a super admin asks. */
  takeBack(
    stepId: string,
    reviewedAt: string,
    reason: string,
    idempotencyKey: string,
  ): Promise<void>;
  /** When the signed-in officer approved this step, as the server wrote it, or null when they have
   * refused it since. */
  ownApprovalOf(stepId: string): Promise<string | null>;
}

export interface Press {
  /** The key of one call, by everything it asks for: the same one whenever it is made again. */
  keyOf: (call: string) => string;
  /** How the ID stands after each step of the press. Should the next one fail, this much is so. */
  onStep: (seen: IdCase) => void;
}

/** Refuses this half, or takes its approval back, and the other half with it where it has to go. */
export async function refuseId(
  server: IdDecisionCalls,
  opened: IdCase,
  half: IdHalfName,
  reason: IdReason,
  press: Press,
): Promise<void> {
  let seen = opened;
  const step = (next: IdCase) => {
    seen = next;
    press.onStep(next);
  };
  const refusals = refusalsOf(opened, half, reason);
  if (refusals.length === 0) throw new AppError('ERR_ILLEGAL_TRANSITION');

  // Before anything is written: a code that is asked for between two calls can be left unanswered.
  if (refusals.some(({ how }) => how === 'takeBack')) {
    const suspendedUntil = await server.beforeTakingBack(seen.personId);
    // The server does it for a super admin without another word, so the page has to ask them first.
    // What the officer was not shown before the press was never asked.
    if (suspendedUntil && !suspendedNow(seen) && takesNumberBack(seen, half, reason)) {
      throw new AppError(ErrorCodes.numberKept, { details: suspendedUntil });
    }
  }
  if (refusals[0].how === 'takeBack') await server.checkIdUnchanged(seen, refusals[0].half);

  for (const { half: name, how } of refusals) {
    const { stepId, submittedAt } = seen[name]!;
    if (how === 'reject') {
      const call = ['reject', stepId, reason, submittedAt?.getTime()].join(':');
      await server.rejectIdHalf(seen, name, reason, press.keyOf(call));
    } else {
      // An approval given in this very opening has no time on the page yet.
      const reviewedAt = seen[name]!.reviewedAt ?? (await server.ownApprovalOf(stepId));
      if (reviewedAt === null && name === half) throw new AppError(ErrorCodes.decidedAgain);
      if (reviewedAt !== null) {
        // Now it has. Pressed again, this is the same call about the same approval.
        step({ ...seen, [name]: { ...seen[name], reviewedAt } });
        const call = ['takeBack', stepId, reason, reviewedAt].join(':');
        await server.takeBack(stepId, reviewedAt, reason, press.keyOf(call));
      }
    }
    step(afterDecision(seen, name, { refusedFor: reason }));
  }
}
