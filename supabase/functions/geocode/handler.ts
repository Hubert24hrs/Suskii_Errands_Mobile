// The customer's address, both ways round. The app and the website send the device's position and
// get back an address the customer confirms or corrects (owner brief 2026-12-01), or they send an
// address the customer typed and get back where it is, so that the map's pin can go there (owner,
// 2026-12-22). The Google Geocoding API key stays here, server-side, so neither client carries a key
// that can call a paid web service.
//
// Nothing here is stored and nothing here is logged but the outcome: a position and an address are
// personal data, and the address is the customer's to keep, which they do through `set_home_place`.

import { MAX_CLIENT_JSON_BYTES, readJsonObject } from "../_shared/body.ts";
import { errorResponse, json } from "../_shared/http.ts";

export interface GeocodeDeps {
  apiKey: string | null;
  /**
   * Counts this call against the caller's hourly allowance (`consume_geocode_quota`): false when
   * it is spent. Every call spends the project's paid Google quota and an account is free to make.
   */
  allow(): Promise<boolean>;
  /** Whether the platform knows this country (`countries`), open there yet or not. */
  knowsCountry(code: string): Promise<boolean>;
  fetch(url: string): Promise<Response>;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

const LANGUAGE = /^[a-z]{2,3}(-[A-Za-z]{2})?$/;
const COUNTRY = /^[A-Z]{2}$/;
const MIN_ADDRESS = 3;
const MAX_ADDRESS = 200;

interface GoogleResult {
  formatted_address?: string;
  types?: string[];
  address_components?: Array<{ long_name?: string; types?: string[] }>;
  geometry?: { location?: { lat?: number; lng?: number } };
}

export interface Place {
  label: string;
  lat: number;
  lng: number;
}

function isPoint(lat: unknown, lng: unknown): boolean {
  return typeof lat === "number" && typeof lng === "number" && Number.isFinite(lat) && Number.isFinite(lng) &&
    Math.abs(lat) <= 90 && Math.abs(lng) <= 180;
}

function hasAddress(result: GoogleResult): boolean {
  return typeof result.formatted_address === "string" && result.formatted_address.trim().length > 0;
}

function labelOf(result: GoogleResult): string | null {
  let label = result.formatted_address!.trim();
  // "12 Admiralty Way, Lekki, Lagos, Nigeria": the country adds nothing to a pickup label.
  const country = (result.address_components ?? []).find((c) => (c.types ?? []).includes("country"))?.long_name;
  if (country && label.endsWith(`, ${country}`)) label = label.slice(0, -(country.length + 2));
  // A leading plus code ("8Q9X+2C Lekki, ...") is noise to a person reading it, unless the code is
  // the place itself: then they typed it.
  if (!(result.types ?? []).includes("plus_code")) {
    label = label.replace(/^[23456789CFGHJMPQRVWX]{4,8}\+[23456789CFGHJMPQRVWX]{2,3},?\s+/, "");
  }
  return label.length >= 2 ? label.slice(0, MAX_ADDRESS) : null;
}

/** The most specific result that is a place a person can be sent to, never a bare plus code. */
export function pickAddress(results: GoogleResult[]): string | null {
  const first = results.find((r) => hasAddress(r) && !(r.types ?? []).includes("plus_code"));
  return first ? labelOf(first) : null;
}

/**
 * Where a typed address is: Google's best match that is a place. A match no closer than a whole
 * country or state is none, because its point is only the middle of it. A city that is a state of
 * its own is still a city.
 */
export function pickPlace(results: GoogleResult[]): Place | null {
  for (const result of results) {
    const types = result.types ?? [];
    const broad = types.includes("country") || types.includes("administrative_area_level_1");
    const point = result.geometry?.location;
    if (!hasAddress(result) || !isPoint(point?.lat, point?.lng) || (broad && !types.includes("locality"))) continue;
    const label = labelOf(result);
    if (label !== null) return { label, lat: point!.lat!, lng: point!.lng! };
  }
  return null;
}

interface GeocodeBody {
  lat?: unknown;
  lng?: unknown;
  address?: unknown;
  country_code?: unknown;
  language?: unknown;
}

/** What to ask Google for, or null when the request is not a valid one. */
function askedFor(body: GeocodeBody): Record<string, string> | null {
  if (body.address === undefined) {
    if (!isPoint(body.lat, body.lng)) return null;
    // Six decimals is about ten centimetres; more says nothing more about the address.
    return { latlng: `${(body.lat as number).toFixed(6)},${(body.lng as number).toFixed(6)}` };
  }
  const address = typeof body.address === "string" ? body.address.trim() : "";
  if (address.length < MIN_ADDRESS || address.length > MAX_ADDRESS || /\p{Cc}/u.test(address)) return null;
  if (typeof body.country_code !== "string" || !COUNTRY.test(body.country_code)) return null;
  // The country is a filter Google keeps to, so a street name never matches another country's.
  return { address, components: `country:${body.country_code}` };
}

export function createGeocodeHandler(deps: GeocodeDeps) {
  return async (req: Request): Promise<Response> => {
    if (req.method !== "POST") return errorResponse(405, "ERR_METHOD_NOT_ALLOWED");
    const parsed = await readJsonObject<GeocodeBody>(req, MAX_CLIENT_JSON_BYTES);
    if (!parsed.ok) return parsed.response;
    const body = parsed.value;
    const asked = askedFor(body);
    if (!asked) return errorResponse(400, "ERR_INVALID_ARGUMENT");
    const isSearch = body.address !== undefined;
    if (isSearch) {
      try {
        if (!await deps.knowsCountry(body.country_code as string)) return errorResponse(400, "ERR_INVALID_ARGUMENT");
      } catch (err) {
        deps.log("error", "geocode.country_failed", { error: err instanceof Error ? err.name : "unknown" });
        return errorResponse(503, "ERR_FEATURE_UNAVAILABLE");
      }
    }
    const language = typeof body.language === "string" && LANGUAGE.test(body.language) ? body.language : "en";
    if (!deps.apiKey) return errorResponse(503, "ERR_FEATURE_UNAVAILABLE");
    let allowed: boolean;
    try {
      allowed = await deps.allow();
    } catch (err) {
      // Closed, not open: an unmetered call is the cost this exists to stop, and the client
      // already has a way on without it (typing the address).
      deps.log("error", "geocode.quota_failed", { error: err instanceof Error ? err.name : "unknown" });
      return errorResponse(503, "ERR_FEATURE_UNAVAILABLE");
    }
    if (!allowed) {
      deps.log("warn", "geocode.rate_limited");
      return errorResponse(429, "ERR_RATE_LIMITED");
    }

    const url = new URL("https://maps.googleapis.com/maps/api/geocode/json");
    for (const [name, value] of Object.entries(asked)) url.searchParams.set(name, value);
    url.searchParams.set("language", language);
    url.searchParams.set("key", deps.apiKey);

    let payload: { status?: string; results?: GoogleResult[] };
    try {
      const response = await deps.fetch(url.toString());
      if (!response.ok) {
        deps.log("warn", "geocode.upstream_http", { status: response.status });
        return errorResponse(502, "ERR_FEATURE_UNAVAILABLE");
      }
      payload = await response.json();
    } catch (err) {
      deps.log("warn", "geocode.upstream_failed", { error: err instanceof Error ? err.name : "unknown" });
      return errorResponse(502, "ERR_FEATURE_UNAVAILABLE");
    }

    const pick = (results: GoogleResult[]) =>
      isSearch ? pickPlace(results) ?? { label: null, lat: null, lng: null } : { label: pickAddress(results) };
    const status = payload.status ?? "UNKNOWN_ERROR";
    if (status === "ZERO_RESULTS") {
      deps.log("info", "geocode.none");
      return json(pick([]), 200, { "cache-control": "no-store" });
    }
    if (status !== "OK") {
      // REQUEST_DENIED and OVER_QUERY_LIMIT are the key's configuration or quota, not the caller's.
      deps.log("warn", "geocode.upstream_status", { status });
      return errorResponse(status === "REQUEST_DENIED" ? 503 : 502, "ERR_FEATURE_UNAVAILABLE");
    }
    const answer = pick(payload.results ?? []);
    deps.log("info", "geocode.ok", { found: answer.label !== null });
    return json(answer, 200, { "cache-control": "no-store" });
  };
}
