// The Suspensions tab's rules: who may lift or sign what, how long a suspension starts from, and
// how old a birth date makes somebody. Pure and import-free at runtime (type imports only), so
// `node --test` can load it.
//
// The server decides again (admin_meet_suspend, _approve_ban, _lift_suspension and
// _correct_birth_date in 20261126120300_meet_v5_safety.sql). Change this with them.

import type {
  MeetBanRequest,
  MeetPerson,
  MeetPersonSuspension,
  MeetSuspensionReason,
} from '../mocks/types';
import type { MeetViewer } from './meetSafety';

const DAY = 86_400_000;

/** The only reasons a ban may be permanent for (RB-17 section 5). */
export const BAN_REASONS: readonly MeetSuspensionReason[] = [
  'child_safety',
  'underage',
  'ban_evasion',
];

/** Somebody refused for their age has no profile, and may need their birth date corrected. */
export function hasMeet({
  profile,
  eligibility,
}: Pick<MeetPerson, 'profile' | 'eligibility'>): boolean {
  return profile !== undefined || eligibility !== undefined;
}

export function isRunning(
  suspension: Pick<MeetPersonSuspension, 'liftedAt' | 'endsAt'>,
  now: Date,
): boolean {
  return (
    suspension.liftedAt === undefined &&
    (suspension.endsAt === undefined || suspension.endsAt > now)
  );
}

/** A super admin lifts any; a moderator their own of up to 30 days that nobody made permanent. */
export function mayLift(
  suspension: Pick<
    MeetPersonSuspension,
    'liftedAt' | 'startsAt' | 'endsAt' | 'decidedBy' | 'approvalId'
  >,
  viewer: MeetViewer,
  now: Date,
): boolean {
  if (!isRunning(suspension, now)) return false;
  if (viewer.superAdmin) return true;
  const { startsAt, endsAt, decidedBy, approvalId } = suspension;
  return (
    decidedBy === viewer.accountId &&
    approvalId === undefined &&
    endsAt !== undefined &&
    endsAt.getTime() - startsAt.getTime() <= 30 * DAY
  );
}

/** A super admin signs a permanent ban, never whoever asked for it and never the person it is about. */
export function maySign(
  request: Pick<MeetBanRequest, 'accountId'> & { requestedBy?: string },
  viewer: MeetViewer,
): boolean {
  return (
    viewer.superAdmin &&
    request.requestedBy !== viewer.accountId &&
    request.accountId !== viewer.accountId
  );
}

/** Asked for and not signed yet, also when the suspension it came with has ended by now. */
export function waitsForSignature(
  suspension: Pick<MeetPersonSuspension, 'banRequested' | 'liftedAt'>,
): boolean {
  return suspension.banRequested && suspension.liftedAt === undefined;
}

/** Whether [reason] may be for good. One request is enough: while it waits, that one is signed. */
export function mayAskForGood(
  reason: string,
  suspensions: ReadonlyArray<Pick<MeetPersonSuspension, 'banRequested' | 'liftedAt'>>,
): boolean {
  return BAN_REASONS.some((r) => r === reason) && !suspensions.some(waitsForSignature);
}

/** What the viewer can do about one suspension of [accountId]. */
export function suspensionChoices(
  accountId: string,
  suspension: MeetPersonSuspension,
  viewer: MeetViewer,
  now: Date,
): { sign: boolean; lift: boolean } {
  return {
    sign:
      waitsForSignature(suspension) &&
      maySign({ accountId, requestedBy: suspension.decidedBy }, viewer),
    lift: mayLift(suspension, viewer, now),
  };
}

/**
 * Whether somebody a permanent ban was asked for is still suspended. The request does not say when
 * that ends: 30 days after it when a moderator asked, 365 when a super admin did.
 */
export function stillSuspended(requestedAt: Date, now: Date): 'yes' | 'maybe' | 'no' {
  const days = (now.getTime() - requestedAt.getTime()) / DAY;
  return days < 30 ? 'yes' : days < 365 ? 'maybe' : 'no';
}

/** Where the length starts: the longest where RB-17 asks for it, a month for money, else a week. */
export function startingDays(reason: string, superAdmin: boolean): number {
  if (BAN_REASONS.some((r) => r === reason)) return superAdmin ? 365 : 30;
  return reason === 'scam' || reason === 'solicitation' ? 30 : 7;
}

/**
 * How old [birthDate] ("2004-02-29") makes somebody today, or undefined for one the server
 * refuses. Counted on the calendar in UTC, which is never ahead of the person's own day in the
 * countries we are in; what the server answers is what counts.
 */
export function ageFrom(birthDate: string, today: Date): number | undefined {
  const parts = /^(\d{4})-(\d{2})-(\d{2})$/.exec(birthDate);
  if (!parts) return undefined;
  const [year, month, day] = parts.slice(1).map(Number);
  const born = new Date(Date.UTC(year, month - 1, day));
  if (born.getUTCMonth() !== month - 1 || born.getUTCDate() !== day || born > today) {
    return undefined;
  }
  const birthdayToCome =
    today.getUTCMonth() + 1 < month ||
    (today.getUTCMonth() + 1 === month && today.getUTCDate() < day);
  const age = today.getUTCFullYear() - year - (birthdayToCome ? 1 : 0);
  return age > 99 ? undefined : age;
}
