// The start-up answer for somebody the server has no country for: a visitor, or an account that
// has not got one yet. Without a country it carries no country pack, and no page can open.
// Import-free, so `node --test` can load it.

type Payload = Record<string, unknown>;

/** The first open country of the answer's list, a live one before one still on trial. */
function firstOpenCountry(payload: Payload): string | undefined {
  const countries = Array.isArray(payload['countries']) ? (payload['countries'] as Payload[]) : [];
  const first = countries.find((c) => c['status'] === 'live') ?? countries[0];
  return typeof first?.['code'] === 'string' ? first['code'] : undefined;
}

/**
 * Asks naming the country the visitor is in; an account's own country goes before it on the server.
 * Where that one is not open, asks again with the first open country, as the app does (audit
 * 2026-09-27 Y.26), and says so: `closedCountry` is the one they are in, for a visitor or an account
 * without a country of its own (OD-90). Null when no country is open.
 */
export async function bootstrapWithCountry(
  ask: (countryCode: string | null) => Promise<Payload>,
  here: string | null,
): Promise<{ payload: Payload; closedCountry?: string } | null> {
  const payload = await ask(here);
  if (payload['country_pack'] != null) return { payload };
  const open = firstOpenCountry(payload);
  if (!open || open === here) return null;
  const again = await ask(open);
  if (again['country_pack'] == null) return null;
  const own = (payload['user'] as Payload | null | undefined)?.['country_code'];
  return own == null && here !== null ? { payload: again, closedCountry: here } : { payload: again };
}
