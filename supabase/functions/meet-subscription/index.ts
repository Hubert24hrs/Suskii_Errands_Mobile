import "@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "@supabase/server";
import { createAdminClient } from "@supabase/server/core";
import { log } from "../_shared/log.ts";
import { instrument } from "../_shared/observability.ts";
import { sentryReporterFromEnv } from "../_shared/sentry.ts";
import { fetchSubscriptions, revenueCatConfigFromEnv } from "../_shared/revenuecat/client.ts";
import { createMeetSubscriptionHandler } from "./handler.ts";

// Called by the app with the user's session; withSupabase auth "user" verifies the JWT. Reads run
// as the caller; only the apply runs as service_role, with the customer id the caller's own
// session produced. Without REVENUECAT_V2_SECRET_KEY / REVENUECAT_PROJECT_ID a sync answers 503.
const admin = createAdminClient();
const config = revenueCatConfigFromEnv((k) => Deno.env.get(k));

export default {
  fetch: instrument(
    "meet-subscription",
    withSupabase({ auth: "user" }, (req, ctx) =>
      createMeetSubscriptionHandler({
        async customerRef() {
          const { data, error } = await ctx.supabase.rpc("meet_billing_customer_ref");
          if (error) throw new Error(error.message);
          return String(data);
        },
        async lastCheckedAt() {
          // One row per tier held (ADR-0036): the newest check is the one the throttle needs.
          const { data, error } = await ctx.supabase.from("meet_subscriptions").select("checked_at")
            .order("checked_at", { ascending: false, nullsFirst: false }).limit(1).maybeSingle();
          if (error) throw new Error(error.message);
          return data?.checked_at ? new Date(data.checked_at as string) : null;
        },
        async current() {
          const { data, error } = await ctx.supabase.rpc("my_meet_subscription");
          if (error) throw new Error(error.message);
          return ((Array.isArray(data) ? data[0] : data) ?? { is_vip: false }) as Record<string, unknown>;
        },
        fetchSubscriptions: config ? (ref) => fetchSubscriptions(config, ref) : null,
        async apply(ref, subscriptions) {
          const { data, error } = await admin.rpc("gateway_meet_subscription_apply", {
            p_customer_ref: ref,
            p_subscriptions: subscriptions,
            p_event_id: null,
          });
          if (error) throw new Error(error.message);
          return String(data);
        },
        log,
      })(req)),
    { reporter: sentryReporterFromEnv() },
  ),
};
