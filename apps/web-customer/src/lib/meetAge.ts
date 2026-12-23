// Hosting or joining a meet-up needs a date of birth, once Suskii Meet is on for the account; looking
// at meet-ups never does. The server decides. Mirrors meetAsksAge and afterMeetAge in
// apps/mobile/lib/features/meet/gate/meet_gate_page.dart.

import { ErrorCodes, isAppError } from '@/mocks/errors';
import type { MeetState } from '@/mocks/types';

/** An unknown state asks nothing here: the server does, if it has to. */
export function asksMeetAge(state: MeetState | undefined): boolean {
  return state !== undefined && state.v5 && state.eligibility !== 'eligible';
}

/**
 * Runs `action`, which hosts or joins a meet-up, once `ask` says that the account may. Undefined
 * when the person went back instead, or may not.
 *
 * The server asks too when the state read here is behind. It does so before it uses the action's
 * key, so the same action is then simply run again.
 */
export async function afterMeetAge<T>(
  state: MeetState | undefined,
  ask: () => Promise<boolean>,
  action: () => Promise<T>,
): Promise<T | undefined> {
  if (asksMeetAge(state) && !(await ask())) return undefined;
  try {
    return await action();
  } catch (error) {
    if (!isAppError(error, ErrorCodes.meetEligibilityRequired)) throw error;
    return (await ask()) ? action() : undefined;
  }
}

/** For the queries that read meet-ups: a lost answer is asked for again, three times as usual. One
 * that is gone, or closed to this person, is an answer. */
export function retryMeetup(failures: number, error: unknown): boolean {
  const answered = [ErrorCodes.meetUnavailable, ErrorCodes.meetupNotFound].some((code) => isAppError(error, code));
  return !answered && failures < 3;
}

/** How old somebody born on `birthDate` (YYYY-MM-DD) is today, where they are. */
export function ageOn(birthDate: string, today: Date): number {
  const [year, month, day] = birthDate.split('-').map(Number);
  const now = [today.getMonth() + 1, today.getDate()];
  const hadBirthday = now[0] > month || (now[0] === month && now[1] >= day);
  return today.getFullYear() - year - (hadBirthday ? 0 : 1);
}
