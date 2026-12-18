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
import { createRevenueCatWebhookHandler } from "./handler.ts";

// Called by RevenueCat, not by an app (config.toml sets verify_jwt = false). Secrets:
// REVENUECAT_WEBHOOK_AUTH (the Authorization value set in RevenueCat's webhook settings),
// REVENUECAT_V2_SECRET_KEY and REVENUECAT_PROJECT_ID. Never logged. The v2 key needs
// `customer_information:subscriptions:read` and, for paid boosts (ADR-0047),
// `customer_information:purchases:read` and `project_configuration:products:read`.
const admin = createAdminClient();
const env = (k: string) => Deno.env.get(k);
const config = revenueCatConfigFromEnv(env);

const handler = createRevenueCatWebhookHandler({
  expectedAuth: env("REVENUECAT_WEBHOOK_AUTH")?.trim() || null,
  async ingest(eventId, payload) {
    const { data, error } = await admin.rpc("gateway_ingest_webhook", {
      p_gateway: "revenuecat",
      p_event_id: eventId,
      p_signature_valid: true,
      p_payload: payload,
    });
    if (error) throw new Error(error.message);
    return (data as number | null) ?? null;
  },
  async markProcessed(rowId, note) {
    const { error } = await admin.rpc("gateway_mark_webhook_processed", { p_id: rowId, p_error: note ?? null });
    if (error) throw new Error(error.message);
  },
  async resolveCustomer(appUserId) {
    const { data, error } = await admin.rpc("gateway_meet_customer", { p_customer_ref: appUserId });
    if (error) throw new Error(error.message);
    return (data as string | null) ?? null;
  },
  fetchSubscriptions: config ? (ref) => fetchSubscriptions(config, ref) : null,
  async apply(ref, subscriptions, eventId) {
    const { data, error } = await admin.rpc("gateway_meet_subscription_apply", {
      p_customer_ref: ref,
      p_subscriptions: subscriptions,
      p_event_id: eventId,
    });
    if (error) throw new Error(error.message);
    return String(data);
  },
  searchPurchases: config ? (tx) => searchPurchases(config, tx) : null,
  productStoreIdentifier: config ? (id) => fetchProductStoreIdentifier(config, id) : null,
  async applyBoost(ref, purchase, eventId) {
    const { data, error } = await admin.rpc("gateway_meet_boost_purchase_apply", {
      p_customer_ref: ref,
      p_purchase: purchase,
      p_event_id: eventId,
    });
    if (error) throw new Error(error.message);
    return String(data);
  },
  log,
});

export default {
  fetch: instrument(
    "revenuecat-webhook",
    // auth: public (signature-verified) — the Authorization value set in RevenueCat's dashboard,
    // compared in constant time before the body is read.
    withSupabase({ auth: "none", cors: "disabled" }, (req) => handler(req)),
    { reporter: sentryReporterFromEnv() },
  ),
};
