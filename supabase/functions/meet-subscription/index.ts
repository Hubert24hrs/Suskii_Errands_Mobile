import "@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "@supabase/server";
import { createAdminClient } from "@supabase/server/core";
import { log } from "../_shared/log.ts";
import { instrument } from "../_shared/observability.ts";
import { sentryReporterFromEnv } from "../_shared/sentry.ts";
import {
  fetchProductStoreIdentifier,
  fetchSubscriptions,
  revenueCatConfigFromEnv,
  searchPurchases,
} from "../_shared/revenuecat/client.ts";
import { createMeetSubscriptionHandler } from "./handler.ts";

// Called by the app with the user's session; withSupabase auth "user" verifies the JWT. The state
// is read as the caller. The claim and the apply run as service_role: the claim for the user that
// session verified, the apply with the customer id the claim returned. Without
// REVENUECAT_V2_SECRET_KEY / REVENUECAT_PROJECT_ID a sync answers 503.
const admin = createAdminClient();
const config = revenueCatConfigFromEnv((k) => Deno.env.get(k));

export default {
  fetch: instrument(
    "meet-subscription",
    withSupabase({ auth: "user" }, (req, ctx) =>
      createMeetSubscriptionHandler({
        async claimSync() {
          const { data, error } = await admin.rpc("gateway_meet_claim_sync", {
            p_user: ctx.userClaims!.id,
          });
          if (error) throw new Error(error.message);
          return data ? String(data) : null;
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
        searchPurchases: config ? (tx) => searchPurchases(config, tx) : null,
        productStoreIdentifier: config ? (id) => fetchProductStoreIdentifier(config, id) : null,
        async applyBoost(ref, purchase) {
          const { data, error } = await admin.rpc("gateway_meet_boost_purchase_apply", {
            p_customer_ref: ref,
            p_purchase: purchase,
            p_event_id: null,
          });
          if (error) throw new Error(error.message);
          return String(data);
        },
        async boostStatus() {
          const { data, error } = await ctx.supabase.rpc("meet_boost_status");
          if (error) throw new Error(error.message);
          return (data ?? {}) as Record<string, unknown>;
        },
        log,
      })(req)),
    { reporter: sentryReporterFromEnv() },
  ),
};
