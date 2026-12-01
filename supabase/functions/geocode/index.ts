import "@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "@supabase/server";
import { log } from "../_shared/log.ts";
import { instrument } from "../_shared/observability.ts";
import { sentryReporterFromEnv } from "../_shared/sentry.ts";
import { createGeocodeHandler, withCors } from "./handler.ts";

// Reverse geocoding for the app and the website, signed-in callers only. GOOGLE_GEOCODING_API_KEY
// comes from the `google-geocoding-api-key` secret; without it every call answers 503
// ERR_FEATURE_UNAVAILABLE and the clients ask the customer to type the address. Each account has an
// hourly allowance (`consume_geocode_quota`, 429 ERR_RATE_LIMITED past it).
//
// The browser's CORS preflight carries no Authorization header, so it is answered before the
// session check rather than refused by it.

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
    fetch: (url) => fetch(url, { signal: AbortSignal.timeout(8000) }),
    log,
  })(req));

export default {
  fetch: instrument(
    "geocode",
    async (req: Request) => {
      if (req.method === "OPTIONS") return withCors(new Response(null, { status: 204 }));
      return withCors(await handler(req));
    },
    { reporter: sentryReporterFromEnv() },
  ),
};
