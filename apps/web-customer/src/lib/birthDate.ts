// A birth date as somebody types it, part by part: the day and the year as digits, and the month
// chosen by its name, because 4/5 is April to some people and May to others. Mirrors
// apps/mobile/lib/features/provider/birth_date_field.dart.
//
// It stays text all the way to the server. A JavaScript Date is a moment, and the moment a day begins
// here is still the day before somewhere else.

export interface BirthDateParts {
  day: string;
  /** From `1` for January. */
  month: string;
  year: string;
}

export const NO_BIRTH_DATE: BirthDateParts = { day: '', month: '', year: '' };

export type BirthDateProblem = 'empty' | 'yearShort' | 'impossible';

const DAYS_IN_MONTH = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];

const isLeapYear = (year: number): boolean =>
  (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0;

/** What can be typed into a part: digits, and no more than `most` of them. */
export const digitsOnly = (typed: string, most: number): string =>
  typed.replace(/[^0-9]/g, '').slice(0, most);

/** `YYYY-MM-DD`, or undefined when there is no such day. */
export function birthDateToWire({ day, month, year }: BirthDateParts): string | undefined {
  if (!/^[0-9]{1,2}$/.test(day) || !/^[0-9]{1,2}$/.test(month) || !/^[0-9]{4}$/.test(year)) {
    return undefined;
  }
  const days = Number(month) === 2 && isLeapYear(Number(year)) ? 29 : DAYS_IN_MONTH[Number(month) - 1];
  if (days === undefined || Number(day) < 1 || Number(day) > days) return undefined;
  return [year, month.padStart(2, '0'), day.padStart(2, '0')].join('-');
}

/** What is wrong with it, or undefined for a day that there was or will be. Whether it can be this
 * person's birthday is the server's to say. */
export function birthDateProblem(parts: BirthDateParts): BirthDateProblem | undefined {
  if (parts.day === '' || parts.month === '' || parts.year === '') return 'empty';
  // Also 0095, which is a year of its own.
  if (Number(parts.year) < 1000) return 'yearShort';
  return birthDateToWire(parts) === undefined ? 'impossible' : undefined;
}
