// The Reports page's rules: which reports are one piece of work, what may be done with it, what
// taking something down does and who hears of it. Pure and import-free at runtime (type imports
// only), so `node --test` can load it, and the mock repository refuses by the same rules.
//
// The server's side is user_report_queue, resolve_user_report and apply_moderation_decision
// (supabase/migrations/20261222130100_meetup_reports.sql) and do_cancel_meetup (20261222130200).

import type { CaseContent, CaseDetail, CaseFinding, FoundItem, UserReport } from '../mocks/types';

/** The most either list returns. */
export const REPORTS_LIMIT = 200;
export const REPORT_NOTE_LIMIT = 1000;

/**
 * The DETAIL of a refusal that is about the other reports on the same thing. Somebody may report a
 * meet-up for child safety while the page is open, and that report has to be read before anything is
 * decided.
 */
export const CHILD_WAITS = 'a report about a child is waiting';
/** The DETAIL when a report was sent to a super admin and somebody else tries to close it. */
export const SENT_UP = 'escalated';

const CHILD_SAFETY: readonly string[] = ['child_safety', 'underage'];

export function isAboutChild({ reason }: Pick<UserReport, 'reason'>): boolean {
  return CHILD_SAFETY.includes(reason);
}

/** Everything reported about one thing. Closing or sending up one report of it does so to all. */
export interface ReportWork {
  key: string;
  /** The report the page calls it by, and the one it is decided through. */
  lead: UserReport;
  reports: UserReport[];
  /** The report to take next. None when somebody has taken them all. */
  takeId?: string;
  /** Another report about a child waits untaken, so the server decides nothing yet. */
  takeFirst: boolean;
  /** One of them was sent to a super admin, so nobody else closes any of them. */
  sentUp: boolean;
  /**
   * Since when it only waits for a super admin, and is never late. A report about a child that came
   * in after that is work again.
   */
  escalatedAt?: Date;
}

/** The list as pieces of work, in the order the server gave: child safety first, then due. */
export function groupReports(reports: readonly UserReport[]): ReportWork[] {
  const byThing = new Map<string, UserReport[]>();
  for (const report of reports) {
    const key = report.caseId ?? report.id;
    byThing.set(key, [...(byThing.get(key) ?? []), report]);
  }
  return [...byThing].map(([key, all]) => {
    const child = all.filter(isAboutChild);
    const live = child.find(({ escalatedAt }) => !escalatedAt);
    // The server refuses every other report while one is about a child.
    const lead = live ?? child[0] ?? all[0];
    const open = all.filter(({ status }) => status === 'open');
    const sent = all.flatMap(({ escalatedAt }) => (escalatedAt ? [escalatedAt.getTime()] : []));
    return {
      key,
      lead,
      reports: all,
      takeId: (open.find(isAboutChild) ?? open[0])?.id,
      takeFirst: open.some((report) => report !== lead && isAboutChild(report)),
      sentUp: sent.length > 0,
      escalatedAt: sent.length > 0 && !live ? new Date(Math.max(...sent)) : undefined,
    };
  });
}

export interface AboutWords {
  meetup: string;
  meetupGone: string;
  errand: string;
  errandNoWords: string;
  person: string;
}

/** What a report is about, in one line. People's own words go in as they are. */
export function aboutText(
  { kind, errand, meetup }: Pick<UserReport, 'kind' | 'errand' | 'meetup'>,
  words: AboutWords,
): string {
  if (kind === 'meetup') {
    return meetup ? words.meetup.replace('{title}', () => meetup.title) : words.meetupGone;
  }
  if (!errand) return words.person;
  const { text } = errand;
  return text ? words.errand.replace('{text}', () => text) : words.errandNoWords;
}

export interface FindingWords {
  rules: Readonly<Record<string, string>>;
  categories: Readonly<Record<string, string>> & { unknown: string };
}

/** Why the filter, or somebody, thought a person should look: each thing once. */
export function findingTexts(
  findings: readonly CaseFinding[],
  words: FindingWords,
  reasonText: (code: string) => string,
): string[] {
  const texts = findings.map(({ rule = '', category = '', reason }) =>
    reason !== undefined
      ? reasonText(reason)
      : (words.rules[rule] ?? words.categories[category] ?? words.categories.unknown),
  );
  return texts.length > 0 ? [...new Set(texts)] : [words.categories.unknown];
}

export function isUrgentFound(item: Pick<FoundItem, 'findings'>): boolean {
  return item.findings.some(({ reason, category }) =>
    [reason, category].some((code) => code !== undefined && CHILD_SAFETY.includes(code)),
  );
}

/** The server has no deadline for these, so the oldest is first, and child safety before it. */
export function sortFound(items: readonly FoundItem[]): FoundItem[] {
  return [...items].sort(
    (a, b) =>
      Number(isUrgentFound(b)) - Number(isUrgentFound(a)) ||
      a.createdAt.getTime() - b.createdAt.getTime(),
  );
}

/** Nobody decides a report they sent, whichever of the reports about a thing it was. */
export function sentByThem(
  reports: ReadonlyArray<Pick<UserReport, 'reporterId'>>,
  accountId: string,
): boolean {
  return reports.some((report) => report.reporterId === accountId);
}

// ---------------------------------------------------------------------------
// What "Remove" does
// ---------------------------------------------------------------------------

export type Removal =
  | 'meetup'
  | 'meetupOver'
  | 'meetupOff'
  | 'takenDown'
  | 'errand'
  | 'errandGoesOn'
  | 'errandOver'
  | 'message'
  | 'rating'
  | 'onlyMarked'
  | 'gone';

/** Nobody has agreed to do these yet, so the server cancels them. */
const NOT_AGREED: readonly string[] = ['draft', 'published', 'offers_received', 'negotiating'];
const OVER: readonly string[] = [
  'confirmed',
  'settlement_pending',
  'settled',
  'closed',
  'expired',
  'refunded',
  'cancelled',
];

export function removalOf(
  { content, takenDown }: Pick<CaseDetail, 'content' | 'takenDown'>,
  now: Date,
): Removal {
  if (takenDown) return 'takenDown';
  switch (content.kind) {
    case 'meetup':
      if (content.erased) return 'gone';
      if (content.status !== 'published') return 'meetupOff';
      return content.endsAt.getTime() > now.getTime() ? 'meetup' : 'meetupOver';
    case 'request':
      if (NOT_AGREED.includes(content.status)) return 'errand';
      return OVER.includes(content.status) ? 'errandOver' : 'errandGoesOn';
    case 'message':
    case 'rating':
    case 'gone':
      return content.kind;
    default:
      return 'onlyMarked';
  }
}

// ---------------------------------------------------------------------------
// What may be done with a report, and who hears of it
// ---------------------------------------------------------------------------

export type ReportDecision = 'take' | 'remove' | 'dealtWith' | 'dismiss' | 'escalate';

const NOTHING_TO_REMOVE: ReadonlyArray<Removal | undefined> = [
  undefined,
  'takenDown',
  'onlyMarked',
  'gone',
];

/**
 * `removal` is what taking it down would do, or undefined when the report has no case. With
 * nothing to take down, the same answer to the server only says that it is dealt with.
 */
export function reportDecisions(
  { takeId, takeFirst, sentUp, escalatedAt }: ReportWork,
  removal: Removal | undefined,
  superAdmin: boolean,
): ReportDecision[] {
  if (takeFirst) return ['take'];
  const closes = superAdmin || !sentUp;
  const offered: Array<[ReportDecision, boolean]> = [
    ['take', takeId !== undefined && !escalatedAt],
    [NOTHING_TO_REMOVE.includes(removal) ? 'dealtWith' : 'remove', closes],
    ['dismiss', closes],
    ['escalate', !escalatedAt],
  ];
  return offered.filter(([, on]) => on).map(([decision]) => decision);
}

/** Nothing on the screen says why something was left alone, or what was done instead. */
export function needsNote(decision: ReportDecision): boolean {
  return decision === 'dealtWith' || decision === 'dismiss';
}

/**
 * A meet-up reported for child safety is not finished here. When the report is upheld the server
 * opens one in Meet's own queue, where somebody who can suspend decides about the host.
 */
export function goesToMeetSafety(lead: UserReport, decision: ReportDecision): boolean {
  return (
    lead.kind === 'meetup' &&
    isAboutChild(lead) &&
    (decision === 'remove' || decision === 'dealtWith')
  );
}

/**
 * While a report about a child is open, whoever it is about is hidden on Meet. Closing it ends that,
 * except for a meet-up's that is upheld: the one it opens in Meet safety goes on hiding the host.
 */
export function showsAgain(lead: UserReport, decision: ReportDecision): boolean {
  return (
    lead.hidesSubject &&
    decision !== 'take' &&
    decision !== 'escalate' &&
    !goesToMeetSafety(lead, decision)
  );
}

/**
 * What a refusal says about the work itself: another report has to be read first, a super admin has
 * it, or somebody else was quicker. Undefined when it is about anything else.
 */
export type Refusal = 'childWaits' | 'sentUp' | 'moved';

export function refusalOf({
  code,
  details,
}: {
  code: string;
  details?: unknown;
}): Refusal | undefined {
  if (details === SENT_UP) return 'sentUp';
  if (code !== 'ERR_ILLEGAL_TRANSITION') return undefined;
  return details === CHILD_WAITS ? 'childWaits' : 'moved';
}

export type Told = 'removed' | 'mayStay' | 'nobody' | 'deleted';

/** Who wrote it hears that it came down, or that it may stay, but never that it was reported. */
export function toldOf(
  { authorId, source, takenDown }: Pick<CaseDetail, 'authorId' | 'source' | 'takenDown'>,
  takeDown: boolean,
): Told {
  if (takenDown) return 'nobody';
  if (!authorId) return 'deleted';
  if (takeDown) return 'removed';
  return source === 'report' ? 'nobody' : 'mayStay';
}
