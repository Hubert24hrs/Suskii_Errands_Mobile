// The Reports page's rules: which reports are one piece of work, what may be done with it, what
// taking something down does and who hears of it. Pure and import-free at runtime (type imports
// only), so `node --test` can load it.
//
// The server's side is user_report_queue, resolve_user_report and apply_moderation_decision
// (supabase/migrations/20261222130100_meetup_reports.sql) and do_cancel_meetup (20261222130200).

import type { CaseContent, CaseFinding, FoundItem, UserReport } from '../mocks/types';

/** The most either list returns. */
export const REPORTS_LIMIT = 200;
export const REPORT_NOTE_LIMIT = 1000;

const CHILD_SAFETY: readonly string[] = ['child_safety', 'underage'];

/** Everything reported about one thing. The server decides all of it in one go. */
export interface ReportWork {
  key: string;
  /** The report the page calls it by: one about child safety when there is one. */
  lead: UserReport;
  reports: UserReport[];
  /** The report to take it through. None when somebody has taken them all. */
  takeId?: string;
}

/** The list as pieces of work, in the order the server gave: child safety first, then due. */
export function groupReports(reports: readonly UserReport[]): ReportWork[] {
  const byThing = new Map<string, UserReport[]>();
  for (const report of reports) {
    const key = report.caseId ?? report.id;
    byThing.set(key, [...(byThing.get(key) ?? []), report]);
  }
  return [...byThing].map(([key, all]) => ({
    key,
    lead: all.find((report) => CHILD_SAFETY.includes(report.reason)) ?? all[0],
    reports: all,
    takeId: all.find((report) => report.status === 'open')?.id,
  }));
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

export function removalOf(content: CaseContent, now: Date): Removal {
  switch (content.kind) {
    case 'meetup':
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

export type ReportDecision = 'take' | 'remove' | 'dealtWith' | 'dismiss';

/**
 * `removal` is what taking it down would do, or undefined when the report has no case. With
 * nothing to take down, the same answer to the server only says that it is dealt with.
 */
export function reportDecisions(removal: Removal | undefined, takeable: boolean): ReportDecision[] {
  const nothingToRemove = removal === undefined || removal === 'gone' || removal === 'onlyMarked';
  return [
    ...(takeable ? (['take'] as const) : []),
    nothingToRemove ? 'dealtWith' : 'remove',
    'dismiss',
  ];
}

/** Nothing on the screen says why something was left alone, or what was done instead. */
export function needsNote(decision: ReportDecision): boolean {
  return decision === 'dealtWith' || decision === 'dismiss';
}

export type Told = 'removed' | 'mayStay' | 'nobody' | 'deleted';

/** Who wrote it hears that it came down, or that it may stay, but never that it was reported. */
export function toldOf(
  { authorId, source }: Pick<FoundItem, 'authorId' | 'source'>,
  takeDown: boolean,
): Told {
  if (!authorId) return 'deleted';
  if (takeDown) return 'removed';
  return source === 'report' ? 'nobody' : 'mayStay';
}
