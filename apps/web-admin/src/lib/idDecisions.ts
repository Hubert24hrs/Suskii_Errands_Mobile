// Refusing one half of an ID, and taking an approval back. Mostly that is one call. Where an ID has
// run out it is two, and this is where their order is kept.
//
// Somebody whose ID has run out sends another one, and its number may be new. The server lets nobody
// change an approved number, so the approval of the number goes together with the photo. It goes
// first: if the second call is lost, the person is already asked for the whole ID, and the photo is
// still on an officer's desk. The other way round they could send a photo and nothing else, and no
// officer would see that.

import type { IdCase, IdHalfName } from '@/mocks/types';

import { AppError, ErrorCodes } from '@/mocks/errors';

import { numberGoesToo } from './idCase';

/** What this needs of the server, or of the demo's stand-in for it. */
export interface IdDecisionCalls {
  /** ERR_SENT_AGAIN when the person has sent something since this was opened. */
  checkIdUnchanged(seen: IdCase): Promise<void>;
  rejectIdHalf(
    seen: IdCase,
    half: IdHalfName,
    reason: string,
    idempotencyKey: string,
  ): Promise<void>;
  /** Takes back the approval that was given at this time, and no later one. */
  takeBack(
    stepId: string,
    reviewedAt: string,
    reason: string,
    idempotencyKey: string,
  ): Promise<void>;
  /** When the signed-in officer approved this step, as the server wrote it, or null when it is not
   * approved any more. */
  ownApprovalOf(stepId: string): Promise<string | null>;
}

export interface Press {
  /** The key of one call: the same one whenever that call is made again. */
  keyOf: (call: string) => string;
  /** The approval of the number is taken back, and the photo is next. Should that fail, this much
   * has happened all the same. */
  onNumberTakenBack: () => void;
}

/** When a half was approved. An approval given in this very opening has no time on the page yet. */
async function approvalOf(
  server: IdDecisionCalls,
  seen: IdCase,
  half: IdHalfName,
): Promise<{ stepId: string; reviewedAt: string } | null> {
  const step = seen[half];
  if (!step) throw new AppError(ErrorCodes.decidedAgain);
  const reviewedAt = step.reviewedAt ?? (await server.ownApprovalOf(step.stepId));
  return reviewedAt === null ? null : { stepId: step.stepId, reviewedAt };
}

async function takeNumberBackToo(
  server: IdDecisionCalls,
  seen: IdCase,
  reason: string,
  press: Press,
): Promise<void> {
  // Before anything is written: nobody loses an approval over a photo that was replaced meanwhile.
  await server.checkIdUnchanged(seen);
  const number = await approvalOf(server, seen, 'number');
  // Null: an earlier press has done it, and its answer was lost.
  if (number) {
    await server.takeBack(
      number.stepId,
      number.reviewedAt,
      reason,
      press.keyOf(`takeBack:${number.stepId}`),
    );
  }
  press.onNumberTakenBack();
}

export async function refuseIdHalf(
  server: IdDecisionCalls,
  seen: IdCase,
  half: IdHalfName,
  reason: string,
  press: Press,
): Promise<void> {
  if (numberGoesToo(seen, half, reason)) await takeNumberBackToo(server, seen, reason, press);
  await server.rejectIdHalf(seen, half, reason, press.keyOf(`reject:${seen[half]?.stepId}`));
}

export async function takeIdHalfBack(
  server: IdDecisionCalls,
  seen: IdCase,
  half: IdHalfName,
  reason: string,
  press: Press,
): Promise<void> {
  const approval = await approvalOf(server, seen, half);
  if (!approval) throw new AppError(ErrorCodes.decidedAgain);
  if (numberGoesToo(seen, half, reason)) await takeNumberBackToo(server, seen, reason, press);
  await server.takeBack(
    approval.stepId,
    approval.reviewedAt,
    reason,
    press.keyOf(`takeBack:${approval.stepId}`),
  );
}
