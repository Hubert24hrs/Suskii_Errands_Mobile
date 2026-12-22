// The console's words for what the server sends as codes, shared by the Meet safety tabs. A code
// without words of its own reads as "Something else", never as the code.

import { dict } from '@/lib/i18n';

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

/** Who on the staff did something, by name where the reader may know it. */
export const staffWord = (id: string | undefined, name: string | undefined, readerId: string) =>
  id === readerId ? t.suspensions.you : (name ?? t.suspensions.someStaff);
