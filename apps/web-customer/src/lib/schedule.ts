// When an errand is wanted, as the server takes it: later than now (`requests_scheduled_future`)
// and at most 92 days ahead (`requests_schedule_guard`). Import-free, so `node --test` can load it.

const FURTHEST_MS = 92 * 24 * 60 * 60 * 1000;

export type ScheduleProblem = 'missing' | 'past' | 'far';

/** What is wrong with the time an errand is wanted, or null. A date that is none, as an empty
 * `datetime-local` box gives, is missing. */
export function scheduleProblem(at: Date, now: Date): ScheduleProblem | null {
  const ahead = at.getTime() - now.getTime();
  if (Number.isNaN(ahead)) return 'missing';
  if (ahead <= 0) return 'past';
  return ahead > FURTHEST_MS ? 'far' : null;
}
