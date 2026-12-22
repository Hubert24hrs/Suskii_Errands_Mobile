// The console's words for what the server sends as codes, shared by the Meet safety tabs. A code
// without words of its own reads as "Something else", never as the code.

import { dict } from '@/lib/i18n';
import { policeStep } from '@/lib/meetSafety';
import type { TakenBy } from '@/mocks/types';
import { countryName, formatDateTime } from '../_shared';

const t = dict.meetSafety;

export function word(
  table: Record<string, string>,
  code: string,
  fallback: string = table['unknown'] ?? t.reasons.other,
): string {
  return table[code] ?? fallback;
}

export const reasonWord = (code: string) => word(t.reasons, code);
export const subjectWord = (code: string) => word(t.subjects, code);
export const outcomeWord = (code: string) => word(t.outcomes, code, t.statuses.actioned);

/** Who to call first when a child may be in danger, above every other step. */
export const policeWord = (subjectCountry: string | undefined, reporterCountry?: string) =>
  policeStep(
    subjectCountry,
    reporterCountry,
    { ...t.police, shortCode: dict.sos.emergency.shortCodeNote },
    countryName,
  );

/** Who on the staff did something, by name where the reader may know it. */
export const staffWord = (id: string | undefined, name: string | undefined, readerId: string) =>
  id === readerId ? t.suspensions.you : (name ?? t.suspensions.someStaff);

/** Who has a report, short enough for a chip, and with the date as a sentence. */
export const takenWord = (taken: TakenBy | undefined, readerId: string) =>
  t.takenBy.replace('{who}', () => staffWord(taken?.accountId, taken?.name, readerId));
export const takenLine = (taken: TakenBy, readerId: string) =>
  t.takenByOn
    .replace('{date}', formatDateTime(taken.at))
    .replace('{who}', () => staffWord(taken.accountId, taken.name, readerId));
