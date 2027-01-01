// What is waiting for somebody on the staff side: one card per queue on the overview, shown only
// to the roles that can work it. Pure and import-free at runtime (type imports only), so
// `node --test` can load it; the permission matrix is passed in for the same reason.

import type { AdminAction } from '../mocks/repos/permissions';
import type { AdminRole, CountryMetrics, WaitingCounts } from '../mocks/types';
import type { PermissionMatrix } from './access';
import type { Dictionary } from './i18n';

export type WaitingQueue =
  | 'reports'
  | 'meetReports'
  | 'meetSelfies'
  | 'tickets'
  | 'idChecks'
  | 'withdrawals'
  | 'payoutsByHand'
  | 'exports';

interface QueueRule {
  queue: WaitingQueue;
  field: keyof WaitingCounts;
  /** Where the server says how long the oldest one has waited, for a queue that has it. */
  oldest?: 'meetSelfiesOldestHours';
  /** Missing when the console has no page for it. */
  href?: string;
  /** Who can work it, as the server decides: a permission, or the roles themselves. */
  who: AdminAction | readonly AdminRole[];
}

const QUEUES: readonly QueueRule[] = [
  {
    // user_report_queue
    queue: 'reports',
    field: 'reportsWaiting',
    href: '/reports',
    who: ['super_admin', 'country_admin', 'support_agent'],
  },
  {
    // admin_meet_report_queue
    queue: 'meetReports',
    field: 'meetReportsWaiting',
    href: '/meet-safety',
    who: ['super_admin', 'meet_moderator'],
  },
  {
    // admin_meet_verification_queue, which a country admin may call but has no page for
    queue: 'meetSelfies',
    field: 'meetSelfiesWaiting',
    oldest: 'meetSelfiesOldestHours',
    href: '/meet-verification',
    who: 'meetVerification.review',
  },
  { queue: 'tickets', field: 'ticketsWaiting', href: '/support', who: 'support.manage' },
  { queue: 'idChecks', field: 'kycWaiting', href: '/verification', who: 'verification.review' },
  {
    queue: 'withdrawals',
    field: 'withdrawalsWaiting',
    href: '/payments#withdrawals',
    who: 'payments.approve',
  },
  {
    // staff_manual_payouts
    queue: 'payoutsByHand',
    field: 'payoutsByHandWaiting',
    href: '/payments#by-hand',
    who: 'payments.approve',
  },
  { queue: 'exports', field: 'exportsWaiting', who: ['super_admin'] },
];

/** The queues whose count also stands beside their page in the menu. */
const IN_MENU: readonly WaitingQueue[] = ['meetSelfies'];

export interface WaitingCard {
  queue: WaitingQueue;
  /** Null when the server did not send it. */
  count: number | null;
  /** Whole hours, when something waits in a queue whose age the server sends. */
  oldestHours?: number;
  href?: string;
}

/**
 * A count as `admin_overview` sends it. Null is "not for you", which is not zero. A count it did
 * not send at all is NaN: the server is older than this console, and the card has to say so,
 * because one that is simply not there looks like a queue with nothing in it.
 */
export function waitingCount(value: unknown): number | undefined {
  if (value === null) return undefined;
  return typeof value === 'number' ? value : Number.NaN;
}

/** The queues these roles can work, each counted over the countries on screen. */
export function waitingCards(
  metrics: readonly CountryMetrics[],
  roles: readonly AdminRole[],
  permissions: PermissionMatrix,
): WaitingCard[] {
  return QUEUES.flatMap(({ queue, field, oldest, href, who }) => {
    const allowed = typeof who === 'string' ? permissions[who] : who;
    if (!roles.some((role) => allowed.includes(role))) return [];
    const counts = metrics.map((m) => m[field]).filter((n) => n !== undefined);
    if (counts.length === 0) return [];
    const count = counts.reduce((sum, n) => sum + n, 0);
    const card: WaitingCard = { queue, href, count: Number.isNaN(count) ? null : count };
    const ages = oldest ? metrics.map((m) => m[oldest]).filter((h) => h !== undefined) : [];
    if (ages.length > 0) card.oldestHours = Math.max(...ages);
    return [card];
  });
}

/** The line under a card's number. An age is in hours for two days, and then in days. */
export function cardHint(
  { count, oldestHours, href }: WaitingCard,
  words: Dictionary['dashboard'],
): string | undefined {
  if (count === null) return words.waiting.notReadHint;
  if (oldestHours === undefined) return href ? undefined : words.waiting.exportsHint;
  if (oldestHours < 1) return words.oldest.underHour;
  if (oldestHours < 2) return words.oldest.oneHour;
  return oldestHours < 48
    ? words.oldest.hours.replace('{n}', String(oldestHours))
    : words.oldest.days.replace('{n}', String(Math.floor(oldestHours / 24)));
}

/** What the menu shows beside a page, by its address. Nothing for a zero, or a count not read. */
export function menuCounts(cards: readonly WaitingCard[]): Record<string, number> {
  return Object.fromEntries(
    cards.flatMap(({ queue, href, count }) =>
      IN_MENU.includes(queue) && href && count ? [[href, count]] : [],
    ),
  );
}
