import "@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "@supabase/server";
import { withBrowserCors } from "../_shared/http.ts";
import { log } from "../_shared/log.ts";
import { instrument } from "../_shared/observability.ts";
import { sentryReporterFromEnv } from "../_shared/sentry.ts";
import { createGeocodeHandler } from "./handler.ts";

// The address of a position, and the place of a typed address, for the app and the website; signed-in
// callers only. GOOGLE_GEOCODING_API_KEY comes from the `google-geocoding-api-key` secret; without it
// every call answers 503 ERR_FEATURE_UNAVAILABLE and the clients ask the customer to type the address
// or to move the pin. Each account has one hourly allowance for both (`consume_geocode_quota`, 429
// ERR_RATE_LIMITED past it).
//
// CORS is outermost: the browser's preflight carries no Authorization header, so it is answered
// before the session check, and the 500 an uncaught error becomes still carries the headers.

const apiKey = Deno.env.get("GOOGLE_GEOCODING_API_KEY")?.trim() || null;

const handler = withSupabase({ auth: "user" }, (req, ctx) =>
  createGeocodeHandler({
    apiKey,
    // The admin client: the allowance is spent on the caller's behalf, never by the caller.
    async allow() {
      const { data, error } = await ctx.supabaseAdmin.rpc("consume_geocode_quota", {
        p_user_id: ctx.userClaims!.id,
      });
      if (error) throw new Error(error.message);
      return data === true;
    },
    async knowsCountry(code) {
      const { data, error } = await ctx.supabaseAdmin.from("countries").select("code").eq("code", code).maybeSingle();
      if (error) throw new Error(error.message);
      return data !== null;
    },
    fetch: (url) => fetch(url, { signal: AbortSignal.timeout(8000) }),
    log,
  })(req));

const instrumented = instrument("geocode", handler, { reporter: sentryReporterFromEnv() });

export default {
  fetch: (req: Request) => withBrowserCors(req, instrumented),
};
