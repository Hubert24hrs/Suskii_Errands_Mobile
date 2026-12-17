import "@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "@supabase/server";
import { createAdminClient } from "@supabase/server/core";
import { log } from "../_shared/log.ts";
import { instrument } from "../_shared/observability.ts";
import { sentryReporterFromEnv } from "../_shared/sentry.ts";
import { providersFromEnv } from "../_shared/payments/registry.ts";
import { payoutIdFromReference } from "../_shared/payments/provider.ts";
// The money functions live in `private`, which PostgREST cannot reach and must not. The
// `gateway_*` wrappers in `public` are the seam's only door, granted to `service_role` alone.
import { createPaymentsWebhookHandler } from "./handler.ts";

// Called by a payment gateway, not by an app: no JWT and no API key, authenticated by the
// provider's own signature inside the handler (config.toml sets verify_jwt = false).
//
// Flutterwave signs with the dashboard's secret hash in `verif-hash` (FLW_SECRET_HASH); the
// console provider with its own HMAC. A gateway whose secret is not configured is not registered,
// so its route answers 404 instead of accepting events nobody can verify.
const admin = createAdminClient();
const providers = providersFromEnv((name) => Deno.env.get(name));

const handler = createPaymentsWebhookHandler({
  providers,
  async ingest(gateway, eventId, signatureValid, payload) {
    const { data, error } = await admin.rpc("gateway_ingest_webhook", {
      p_gateway: gateway,
      p_event_id: eventId,
      p_signature_valid: signatureValid,
      p_payload: payload,
    });
    if (error) throw new Error(error.message);
    return (data as number | null) ?? null;
  },
  async capturePayment(gateway, reference, amountMinor, currency, feeMinor, chargeId) {
    const { data, error } = await admin.rpc("gateway_capture_payment", {
      p_gateway: gateway,
      p_gateway_reference: reference,
      p_amount_minor: amountMinor,
      p_currency: currency,
      p_fee_minor: feeMinor,
      p_charge_id: chargeId ?? null,
    });
    if (error) throw new Error(error.message);
    return String(data);
  },
  async recordOvercharge(gateway, reference, chargedMinor, currency, chargeId) {
    const { data, error } = await admin.rpc("gateway_record_overcharge", {
      p_gateway: gateway,
      p_gateway_reference: reference,
      p_charged_minor: chargedMinor,
      p_currency: currency,
      p_charge_id: chargeId ?? null,
    });
    if (error) throw new Error(error.message);
    return data === true;
  },
  async failPayment(gateway, reference, reasonKey) {
    const { error } = await admin.rpc("gateway_fail_payment", {
      p_gateway: gateway,
      p_gateway_reference: reference,
      p_reason_key: reasonKey,
    });
    if (error) throw new Error(error.message);
  },
  async markProcessed(rowId, note) {
    const { error } = await admin.rpc("gateway_mark_webhook_processed", { p_id: rowId, p_error: note ?? null });
    if (error) throw new Error(error.message);
  },
  async recordPayoutResult(gateway, reference, status, feeMinor, reasonKey) {
    const { data, error } = await admin
      .from("payouts")
      .select("id")
      .eq("gateway", gateway)
      .eq("gateway_reference", reference)
      .maybeSingle();
    if (error) throw new Error(error.message);
    let payoutId = data?.id as string | undefined;
    if (!payoutId) {
      // The attempt that made this transfer may never have heard back, so the payout carries no
      // reference yet. Our references name the payout; take it from there, but only for a payout
      // that has no other gateway or reference recorded.
      const named = payoutIdFromReference(reference);
      if (named) {
        const found = await admin
          .from("payouts")
          .select("id, gateway, gateway_reference")
          .eq("id", named)
          .maybeSingle();
        if (found.error) throw new Error(found.error.message);
        const row = found.data;
        if (
          row && (row.gateway === null || row.gateway === gateway) &&
          (row.gateway_reference === null || row.gateway_reference === reference)
        ) payoutId = row.id;
      }
    }
    // A transfer we did not make (one sent from the dashboard by hand) is not ours to record.
    if (!payoutId) return;
    const { error: rpcError } = await admin.rpc("gateway_record_payout_result", {
      p_payout_id: payoutId,
      p_status: status,
      p_gateway: gateway,
      p_gateway_reference: reference,
      p_fee_minor: feeMinor,
      p_reason_key: reasonKey ?? null,
    });
    if (rpcError) throw new Error(rpcError.message);
  },
  async recordChargeback(gateway, reference, feeMinor) {
    const { data, error } = await admin
      .from("payments")
      .select("id")
      .eq("gateway", gateway)
      .eq("gateway_reference", reference)
      .maybeSingle();
    if (error) throw new Error(error.message);
    if (!data) throw new Error("payment not found for reference");
    const { error: rpcError } = await admin.rpc("gateway_record_chargeback", {
      p_payment_id: data.id,
      p_chargeback_fee_minor: feeMinor,
      p_reason_key: "gateway_chargeback",
    });
    if (rpcError) throw new Error(rpcError.message);
  },
  log,
});

export default {
  fetch: instrument(
    "payments-webhook",
    withSupabase({ auth: "none", cors: "disabled" }, (req) => handler(req)),
    { reporter: sentryReporterFromEnv() },
  ),
};
