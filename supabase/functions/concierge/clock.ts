// The clock where the errand is done: the one a customer means by "tomorrow at 4", also when they
// order from another country. One offset for each country is right, because none of them changes its
// clocks during the year (clock_test.ts compares them with the cities the database knows).

const OFFSET_MINUTES: Record<string, number> = { CI: 0, GH: 0, KE: 180, NG: 60, RW: 120, UG: 180, ZA: 120 };
const DAYS = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
const MONTHS = [
  "January",
  "February",
  "March",
  "April",
  "May",
  "June",
  "July",
  "August",
  "September",
  "October",
  "November",
  "December",
];
const CLOCK_TIME = /^(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2})(?::\d{2}(?:\.\d+)?)?(Z|[+-]\d{2}:\d{2})?$/i;

/** Minutes ahead of UTC; a country nobody listed counts as UTC. */
export function offsetMinutes(countryCode: string): number {
  return OFFSET_MINUTES[countryCode] ?? 0;
}

function offsetText(minutes: number): string {
  const part = (n: number) => String(n).padStart(2, "0");
  return `+${part(Math.floor(minutes / 60))}:${part(minutes % 60)}`;
}

/** "Thursday 31 December 2026, 16:05" where the errand is done. */
export function clockLine(now: number, countryCode: string): string {
  const d = new Date(now + offsetMinutes(countryCode) * 60_000);
  return `${DAYS[d.getUTCDay()]} ${d.getUTCDate()} ${MONTHS[d.getUTCMonth()]} ${d.getUTCFullYear()}, ` +
    d.toISOString().slice(11, 16);
}

/**
 * The time a model wrote, as the clock time where the errand is done with its offset, or null when
 * it is not a day and a time. The model is asked for clock time with no zone, so a "Z" it adds out
 * of habit is not one either: read as UTC, four in the afternoon in Lagos would become five.
 */
export function errandTime(value: string, countryCode: string): string | null {
  const m = CLOCK_TIME.exec(value.trim());
  if (!m) return null;
  const minutes = offsetMinutes(countryCode);
  const zone = m[3] && m[3].toUpperCase() !== "Z" ? m[3] : offsetText(minutes);
  const at = Date.parse(`${m[1]}T${m[2]}:00${zone}`);
  if (Number.isNaN(at)) return null;
  return new Date(at + minutes * 60_000).toISOString().slice(0, 19) + offsetText(minutes);
}
