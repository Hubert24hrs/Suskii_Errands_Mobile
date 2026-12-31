import { assert, assertEquals } from "@std/assert";
import { clockLine, errandTime, offsetMinutes } from "./clock.ts";

const migrations = new URL("../../migrations/", import.meta.url);

// The offsets stand in the code, the zones in `public.cities`. A new country, or a city in another
// zone, has to be known here before anybody there says "tomorrow at 4".
Deno.test("every city the database knows has its country's clock, all year", async () => {
  const seen = new Set<string>();
  for await (const entry of Deno.readDir(migrations)) {
    if (!entry.name.endsWith(".sql")) continue;
    const sql = await Deno.readTextFile(new URL(entry.name, migrations));
    for (const m of sql.matchAll(/\('([A-Z]{2})',\s*'[^']+',\s*'(?:[^']|'')+',\s*'([A-Z][A-Za-z]+\/[A-Za-z_]+)'/g)) {
      const [, country, zone] = m;
      seen.add(country);
      for (const month of ["01", "07"]) {
        const at = new Date(`2027-${month}-15T12:00:00Z`);
        const there = new Intl.DateTimeFormat("en-GB", { timeZone: zone, hour: "2-digit", minute: "2-digit" }).format(
          at,
        );
        assertEquals(there, new Date(at.getTime() + offsetMinutes(country) * 60_000).toISOString().slice(11, 16), zone);
      }
    }
  }
  for (const country of ["NG", "RW"]) assert(seen.has(country), country);
});

Deno.test("the clock line names the day where the errand is done", () => {
  const lateEvening = Date.parse("2026-12-31T22:30:00Z");
  assertEquals(clockLine(lateEvening, "NG"), "Thursday 31 December 2026, 23:30");
  assertEquals(clockLine(lateEvening, "RW"), "Friday 1 January 2027, 00:30");
  assertEquals(clockLine(lateEvening, "XX"), "Thursday 31 December 2026, 22:30");
});

Deno.test("a time with another zone is turned into the clock time there", () => {
  assertEquals(errandTime("2027-01-01T16:00:00+04:00", "NG"), "2027-01-01T13:00:00+01:00");
  assertEquals(errandTime("2027-01-01 16:00", "NG"), "2027-01-01T16:00:00+01:00");
  assertEquals(errandTime("2027-13-01T16:00", "NG"), null);
  assertEquals(errandTime("", "NG"), null);
});
