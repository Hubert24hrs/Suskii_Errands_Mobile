// Backend rows <-> the opening checklist and the testers. Pure and import-free at runtime (type
// imports only), so `node --test` can load it.

import type { MeetChecklistItem, MeetTester } from '../../mocks/types';

type Row = Record<string, unknown>;

const text = (value: unknown): string | undefined =>
  typeof value === 'string' && value.trim() !== '' ? value : undefined;

const date = (value: unknown): Date | undefined =>
  typeof value === 'string' ? new Date(value) : undefined;

/**
 * One row of admin_meet_readiness. A line nobody has touched may carry a note about how the server
 * works it out, which is for engineers; somebody's own note always comes with who and when.
 */
export function mapChecklistItem(row: Row): MeetChecklistItem {
  const changedAt = date(row['set_at']);
  return {
    id: String(row['item']),
    gates: Array.isArray(row['gates']) ? row['gates'].map(String) : [],
    done: row['done'] === true,
    auto: row['auto'] === true,
    changedBy: text(row['set_by']),
    changedAt,
    note: changedAt && text(row['note']),
  };
}

/** One row of admin_meet_testers. Not every account has a name. */
export function mapTester(row: Row): MeetTester {
  return {
    accountId: String(row['user_id']),
    name: text(row['display_name']),
    country: text(row['country_code']),
    note: text(row['note']),
    addedBy: text(row['added_by']),
    addedAt: date(row['added_at']) ?? new Date(0),
  };
}
