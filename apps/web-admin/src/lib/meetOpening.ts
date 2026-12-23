// The opening checklist's rules: what each thing on it is needed for, and what is still missing
// before Meet, or the paid plans in it, can open. Pure and import-free at runtime (type imports
// only), so `node --test` can load it.
//
// The server refuses to open either while something is missing
// (private.meet_flag_readiness_guard, 20261206120000_meet_vip_revenuecat.sql).

import type { MeetChecklistItem } from '../mocks/types';

/** What the server asks for in the list: `admin_meet_testers` returns at most 500. */
export const TESTER_LIMIT = 200;
/** What it takes for a tester's note, and for a line of the checklist. */
export const TESTER_NOTE_LIMIT = 200;
export const CHECKLIST_NOTE_LIMIT = 500;

export const OPENING_GOALS = ['m1', 'vip_testers', 'vip'] as const;
export type OpeningGoal = (typeof OPENING_GOALS)[number];

type Gated = Pick<MeetChecklistItem, 'gates' | 'done'>;

/**
 * What still stands in the way of [goal], a line this page has no words for included. `null` when
 * the server has no line for it at all, which it takes as not ready, not as nothing missing.
 */
export function missingFor<T extends Gated>(items: readonly T[], goal: OpeningGoal): T[] | null {
  const needed = items.filter((item) => item.gates.includes(goal));
  return needed.length === 0 ? null : needed.filter((item) => !item.done);
}

export const OPENING_GROUPS = ['meet', 'plans', 'later'] as const;
export type OpeningGroup = (typeof OPENING_GROUPS)[number];

/** Each line stands once, under the first thing it is needed for. */
export function groupOf(item: Pick<MeetChecklistItem, 'gates'>): OpeningGroup {
  if (item.gates.includes('m1')) return 'meet';
  return item.gates.includes('vip_testers') || item.gates.includes('vip') ? 'plans' : 'later';
}

/** Paid plans wait for some of what Meet waits for. */
export function alsoForPlans(item: Pick<MeetChecklistItem, 'gates'>): boolean {
  return groupOf(item) === 'meet' && item.gates.includes('vip');
}
