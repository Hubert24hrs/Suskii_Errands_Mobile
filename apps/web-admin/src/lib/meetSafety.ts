// The Meet safety page's rules: what staff may do with a report, how it is ordered, how its
// deadline reads and how long a suspension runs. Pure and import-free at runtime (type imports
// only), so `node --test` can load it, and the mock repository refuses by the same rules.
//
// The server decides every one of these again (admin_meet_resolve_report, admin_meet_suspend,
// admin_meet_take_report); this keeps the console from offering what it would refuse.

import type {
  MeetReportDetail,
  MeetReportItem,
  MeetReportOutcome,
  MeetReportStatus,
  MeetSuspensionReason,
} from '../mocks/types';

const HOUR = 3_600_000;
const DAY = 24 * HOUR;

/** The most one call of the queue returns (admin_meet_report_queue). */
export const QUEUE_LIMIT = 200;

/** How long pictures can be looked at before somebody has to ask for them again. */
export const PICTURE_SECONDS = 300;

/** Child safety and under 18: two hours to act, and RB-17 sections 3 and 4 apply. */
export function isUrgent(reason: string): boolean {
  return reason === 'child_safety' || reason === 'underage';
}

/** Asking for money or gifts: a suspension of 30 days or more, dismiss or escalate, nothing between. */
export function isMoney(reason: string): boolean {
  return reason === 'scam_or_money_request' || reason === 'asking_for_gifts';
}

export function isOpenReport(status: MeetReportStatus): boolean {
  return status === 'open' || status === 'reviewing' || status === 'escalated';
}

// ---------------------------------------------------------------------------
// Order and deadlines
// ---------------------------------------------------------------------------

/** Urgent first, always. Then by deadline, or the newest first once they are closed. */
export function sortReports<T extends Pick<MeetReportItem, 'reason' | 'dueAt' | 'resolvedAt'>>(
  reports: readonly T[],
  closed: boolean,
): T[] {
  return [...reports].sort((a, b) => {
    const urgent = Number(isUrgent(b.reason)) - Number(isUrgent(a.reason));
    if (urgent !== 0) return urgent;
    return closed
      ? (b.resolvedAt?.getTime() ?? 0) - (a.resolvedAt?.getTime() ?? 0)
      : a.dueAt.getTime() - b.dueAt.getTime();
  });
}

export interface DueWords {
  dueIn: string;
  overdueBy: string;
  underMinute: string;
  minutes: string;
  hours: string;
  days: string;
}

/** "Due in 1 h 20 min", or "Overdue by 3 d 4 h". */
export function dueText(
  dueAt: Date,
  now: Date,
  words: DueWords,
): { text: string; overdue: boolean } {
  const left = dueAt.getTime() - now.getTime();
  const overdue = left < 0;
  const minutes = Math.floor(Math.abs(left) / 60_000);
  const h = Math.floor(minutes / 60);
  const d = Math.floor(h / 24);
  const time =
    minutes < 1
      ? words.underMinute
      : h < 1
        ? words.minutes.replace('{m}', String(minutes))
        : d < 1
          ? words.hours.replace('{h}', String(h)).replace('{m}', String(minutes % 60))
          : words.days.replace('{d}', String(d)).replace('{h}', String(h % 24));
  return { text: (overdue ? words.overdueBy : words.dueIn).replace('{time}', time), overdue };
}

// ---------------------------------------------------------------------------
// A child who may be in danger
// ---------------------------------------------------------------------------

/** The countries whose police number we have checked. It is 112 in each (RB-17 section 4). */
const POLICE_ON_112: readonly string[] = ['NG', 'RW'];

export interface PoliceWords {
  known: string;
  other: string;
  unknown: string;
  subject: string;
  reporter: string;
  onlyReporter: string;
  lookUp: string;
  thatCountry: string;
  shortCode: string;
}

/**
 * Who to call first, and from where: 112 reaches the police of the country the phone is in, not of
 * the country the child is in. The best sign of that one is the account a report is about. The
 * reporter's comes next, and the step says that it is only theirs.
 */
export function policeStep(
  subjectCountry: string | undefined,
  reporterCountry: string | undefined,
  words: PoliceWords,
  nameOf: (country: string) => string,
): string {
  const code = subjectCountry ?? reporterCountry;
  const on112 = code === undefined || POLICE_ON_112.includes(code);
  return [
    code === undefined ? words.unknown : on112 ? words.known : words.other,
    ...(code !== undefined && subjectCountry === undefined ? [words.onlyReporter] : []),
    on112 ? words.shortCode : words.lookUp,
  ]
    .join(' ')
    .replace('{whose}', subjectCountry === undefined ? words.reporter : words.subject)
    .replaceAll('{country}', () => (code === undefined ? words.thatCountry : nameOf(code)));
}

// ---------------------------------------------------------------------------
// What may be done with a report
// ---------------------------------------------------------------------------

/** `close` ends a report whose person is already suspended, or an urgent one kept open until now. */
export type MeetReportAction =
  | 'take'
  | 'dismiss'
  | 'remove'
  | 'warn'
  | 'pause'
  | 'suspend'
  | 'escalate'
  | 'close';

/** Why nothing is offered: it is closed, it is about or from the viewer, or it is a super admin's. */
export type MeetReportBlock = 'closed' | 'own' | 'escalated';

export interface MeetViewer {
  accountId: string;
  superAdmin: boolean;
}

/** A report being decided: what the server says of it, and what was done with it here since. */
export interface MeetReportInHand extends MeetReportDetail {
  /** Its content was taken down just now. The server does not say whether a case is still open. */
  contentRemoved?: boolean;
}

type Judged = Pick<
  MeetReportInHand,
  | 'status'
  | 'reason'
  | 'caseId'
  | 'subjectId'
  | 'reporterId'
  | 'suspendedUntil'
  | 'held'
  | 'contentRemoved'
>;

function isSuspended(report: Judged, now: Date): boolean {
  const until = report.suspendedUntil;
  if (until === undefined) return false;
  if (until === 'permanent') return true;
  // A money report only closes as suspended while 30 days or more of the suspension are left.
  return until.getTime() > now.getTime() + (isMoney(report.reason) ? 30 * DAY : 0);
}

/** How `close` is written down, or undefined when the server would refuse it. */
export function closeOutcome(report: Judged, now: Date): 'suspended' | 'content_removed' | undefined {
  if (report.subjectId !== undefined && isSuspended(report, now)) return 'suspended';
  // Removing the content left the report open, always on an urgent one, so this is how it ends
  // without a suspension.
  if (report.caseId !== undefined && (isUrgent(report.reason) || report.contentRemoved)) {
    return 'content_removed';
  }
  return undefined;
}

/**
 * An urgent report is closed with its content. Closing it as suspended decides nothing about the
 * case behind the content, and a child safety case that no open report shows sets the safety alarm
 * off again (get_safety_alarm).
 */
export function closeTakesDown(report: Judged): boolean {
  return isUrgent(report.reason) && report.caseId !== undefined && !report.contentRemoved;
}

/** Whether the reported content is left for somebody to decide on its own. */
export function leavesContent(action: MeetReportAction, report: Judged): boolean {
  if (report.caseId === undefined || report.contentRemoved) return false;
  if (action === 'close') return !closeTakesDown(report);
  return action === 'warn' || action === 'pause' || action === 'suspend';
}

export function reportActions(
  report: Judged,
  viewer: MeetViewer,
  now: Date,
): { actions: MeetReportAction[]; blocked?: MeetReportBlock } {
  if (!isOpenReport(report.status)) return { actions: [], blocked: 'closed' };
  if (report.subjectId === viewer.accountId || report.reporterId === viewer.accountId) {
    return { actions: [], blocked: 'own' };
  }
  if (report.status === 'escalated' && !viewer.superAdmin) {
    return { actions: [], blocked: 'escalated' };
  }
  const named = report.subjectId !== undefined;
  const money = isMoney(report.reason);
  // A warning or a pause closes the report, which ends the hold on the profile and starts the
  // clock on the evidence; and the subject of a child safety report is never warned (RB-17 §4).
  const mild = named && !money && !isUrgent(report.reason);
  const offered: Array<[MeetReportAction, boolean]> = [
    ['take', report.status === 'open'],
    ['dismiss', true],
    ['remove', report.caseId !== undefined && !money && !report.contentRemoved],
    ['warn', mild],
    ['pause', mild],
    ['suspend', named],
    ['escalate', report.status !== 'escalated'],
    ['close', closeOutcome(report, now) !== undefined],
  ];
  return { actions: offered.filter(([, on]) => on).map(([action]) => action) };
}

/** Nobody to suspend and nothing the server would let go: dismissing is the one way to close it. */
export function onlyDismiss(report: Judged): boolean {
  return report.subjectId === undefined && (report.caseId === undefined || isMoney(report.reason));
}

/**
 * Which line about money stands above the choices. A super admin gets a money report from a
 * moderator whose 30 days are too short to close it, and only a longer suspension will.
 */
export function moneyHint(
  report: Judged,
  viewer: Pick<MeetViewer, 'superAdmin'>,
  now: Date,
): 'money' | 'moneyOwn' | 'moneyLonger' | undefined {
  if (!isMoney(report.reason) || report.subjectId === undefined) return undefined;
  if (!viewer.superAdmin) return 'money';
  if (isSuspended(report, now)) return undefined;
  const until = report.suspendedUntil;
  return until instanceof Date && until > now ? 'moneyLonger' : 'moneyOwn';
}

/**
 * What follows a suspension made from a report. An urgent report stays open: closing it starts the
 * clock on its evidence (RB-17 §4). A moderator's 30 days, the most the role allows, are already
 * less than 30 by the time the report is closed, so the server refuses them on a money report and
 * a super admin closes it. Everybody else's closes with the suspension.
 */
export function afterSuspension(
  report: Pick<MeetReportItem, 'reason'>,
  viewer: Pick<MeetViewer, 'superAdmin'>,
): Extract<MeetReportOutcome, 'suspended' | 'escalated'> | null {
  if (isUrgent(report.reason)) return null;
  if (isMoney(report.reason) && !viewer.superAdmin) return 'escalated';
  return 'suspended';
}

/**
 * Whether other people see the profile again because of this: closing a report ends the hold it
 * put on the profile, and only a suspension keeps somebody out of sight after that.
 */
export function showsAgain(action: MeetReportAction, report: Judged, now: Date): boolean {
  const closes =
    action === 'dismiss' ||
    action === 'warn' ||
    action === 'pause' ||
    action === 'close' ||
    (action === 'remove' && !isUrgent(report.reason));
  const until = report.suspendedUntil;
  const suspended = until === 'permanent' || (until !== undefined && until > now);
  return closes && report.held && !suspended;
}

/** Staff write down why for these. The others say it by themselves. */
export function noteRequired(action: MeetReportAction): boolean {
  return action === 'dismiss' || action === 'suspend' || action === 'escalate';
}

// ---------------------------------------------------------------------------
// Suspensions
// ---------------------------------------------------------------------------

/** `admin_meet_suspend`: 30 days for a moderator, 365 for a super admin. */
const longestDays = (superAdmin: boolean) => (superAdmin ? 365 : 30);

/** The lengths on offer. A super admin's shortest for money leaves a day to close the report in. */
export function suspensionDays(reason: string, superAdmin: boolean): number[] {
  if (isMoney(reason)) return superAdmin ? [31, 90, 180, 365] : [30];
  const days = [1, 3, 7, 14, 30];
  return superAdmin ? [...days, 90, 180, 365] : days;
}

/** The longest the role allows for child safety and under 18 (RB-17 §3); a week otherwise. */
export function defaultSuspensionDays(reason: string, superAdmin: boolean): number {
  if (isUrgent(reason)) return longestDays(superAdmin);
  return isMoney(reason) ? suspensionDays(reason, superAdmin)[0] : 7;
}

/**
 * When a suspension of [days] ends. The longest one ends an hour early: the server measures the
 * limit on its own clock, and a laptop running a minute fast would have it refused.
 */
export function suspensionEnd(days: number, superAdmin: boolean, now: Date): Date {
  const early = days >= longestDays(superAdmin) ? HOUR : 0;
  return new Date(now.getTime() + days * DAY - early);
}

const SUSPENSION_REASON: Record<string, MeetSuspensionReason> = {
  underage: 'underage',
  child_safety: 'child_safety',
  fake_or_impersonation: 'fake_profile',
  scam_or_money_request: 'scam',
  asking_for_gifts: 'solicitation',
  sexual_content: 'sexual_content',
  harassment: 'harassment',
  hate: 'harassment',
  threat_or_violence: 'harassment',
};

/** The suspension reason a report starts from; staff may pick another. */
export function suspensionReasonFor(reason: string): MeetSuspensionReason {
  return SUSPENSION_REASON[reason] ?? 'other';
}
