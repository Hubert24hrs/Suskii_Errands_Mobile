// Reverse geocoding for the customer's address (owner brief 2026-12-01): the app and the website
// send the device's position and get back an address the customer confirms or corrects. The
// Google Geocoding API key stays here, server-side, so neither client carries a key that can call
// a paid web service.
//
// Nothing here is stored and nothing here is logged but the outcome: a position is personal data
// and the address is the customer's to keep, which they do through `set_home_place`.

import { errorResponse, json } from "../_shared/http.ts";

export interface GeocodeDeps {
  apiKey: string | null;
  /**
   * Counts this call against the caller's hourly allowance (`consume_geocode_quota`): false when
   * it is spent. Every call spends the project's paid Google quota and an account is free to make.
   */
  allow(): Promise<boolean>;
  fetch(url: string): Promise<Response>;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

/** CORS for the website: a bearer token travels in a header, never a cookie, so any origin is safe. */
export const CORS_HEADERS: Record<string, string> = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "authorization, x-client-info, apikey, content-type",
  "access-control-allow-methods": "POST, OPTIONS",
  "access-control-max-age": "86400",
};

export function withCors(response: Response): Response {
  const headers = new Headers(response.headers);
  for (const [k, v] of Object.entries(CORS_HEADERS)) headers.set(k, v);
  return new Response(response.body, { status: response.status, headers });
}

const LANGUAGE = /^[a-z]{2,3}(-[A-Za-z]{2})?$/;

interface GoogleResult {
  formatted_address?: string;
  types?: string[];
  address_components?: Array<{ long_name?: string; types?: string[] }>;
}

/** The most specific result that is a place a person can be sent to, never a bare plus code. */
export function pickAddress(results: GoogleResult[]): string | null {
  const usable = results.filter((r) =>
    typeof r.formatted_address === "string" && r.formatted_address.trim().length > 0 &&
    !(r.types ?? []).includes("plus_code")
  );
  const first = usable[0];
  if (!first) return null;
  let label = first.formatted_address!.trim();
  // "12 Admiralty Way, Lekki, Lagos, Nigeria": the country adds nothing to a pickup label.
  const country = (first.address_components ?? []).find((c) => (c.types ?? []).includes("country"))?.long_name;
  if (country && label.endsWith(`, ${country}`)) label = label.slice(0, -(country.length + 2));
  // A leading plus code ("8Q9X+2C Lekki, ...") is noise to a person reading it.
  label = label.replace(/^[23456789CFGHJMPQRVWX]{4,8}\+[23456789CFGHJMPQRVWX]{2,3},?\s+/, "");
  return label.length >= 2 ? label.slice(0, 200) : null;
}

export function createGeocodeHandler(deps: GeocodeDeps) {
  return async (req: Request): Promise<Response> => {
    if (req.method !== "POST") return errorResponse(405, "ERR_METHOD_NOT_ALLOWED");
    let body: { lat?: unknown; lng?: unknown; language?: unknown };
    try {
      body = await req.json();
    } catch {
      return errorResponse(400, "ERR_INVALID_ARGUMENT");
    }
    const lat = typeof body.lat === "number" ? body.lat : NaN;
    const lng = typeof body.lng === "number" ? body.lng : NaN;
    if (!Number.isFinite(lat) || !Number.isFinite(lng) || Math.abs(lat) > 90 || Math.abs(lng) > 180) {
      return errorResponse(400, "ERR_INVALID_ARGUMENT");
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
    // Six decimals is about ten centimetres; more says nothing more about the address.
    url.searchParams.set("latlng", `${lat.toFixed(6)},${lng.toFixed(6)}`);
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

    const status = payload.status ?? "UNKNOWN_ERROR";
    if (status === "ZERO_RESULTS") {
      deps.log("info", "geocode.none");
      return json({ label: null }, 200, { "cache-control": "no-store" });
    }
    if (status !== "OK") {
      // REQUEST_DENIED and OVER_QUERY_LIMIT are the key's configuration or quota, not the caller's.
      deps.log("warn", "geocode.upstream_status", { status });
      return errorResponse(status === "REQUEST_DENIED" ? 503 : 502, "ERR_FEATURE_UNAVAILABLE");
    }
    const label = pickAddress(payload.results ?? []);
    deps.log("info", "geocode.ok", { found: label !== null });
    return json({ label }, 200, { "cache-control": "no-store" });
  };
}
