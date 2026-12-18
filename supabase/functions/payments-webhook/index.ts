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
import { createPaymentsWebhookHandler, type PayoutRecord } from "./handler.ts";

// Called by a payment gateway, not by an app: no JWT and no API key, authenticated by the
// provider's own signature inside the handler (config.toml sets verify_jwt = false).
//
// Flutterwave signs with the dashboard's secret hash in `verif-hash` (FLW_SECRET_HASH); the
// console provider with its own HMAC. A gateway whose secret is not configured is not registered,
// so its route answers 404 instead of accepting events nobody can verify.
const admin = createAdminClient();
const providers = providersFromEnv((name) => Deno.env.get(name));

const PAYOUT_COLUMNS = "id, gateway, gateway_reference, gateway_transfer_id";

function payoutRecord(row: Record<string, unknown>): PayoutRecord {
  return {
    id: String(row.id),
    gateway: (row.gateway as string | null) ?? null,
    gatewayReference: (row.gateway_reference as string | null) ?? null,
    gatewayTransferId: (row.gateway_transfer_id as string | null) ?? null,
  };
}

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
  async noteInvalidSignature(gateway) {
    // A bounded counter per gateway for alerting; it stores no body. Ignored when it fails or does
    // not exist yet: refusing the event is the part that matters.
    await admin.rpc("gateway_note_invalid_webhook", { p_gateway: gateway }).abortSignal(AbortSignal.timeout(1500));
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
  async findPayout(gateway, reference) {
    const { data, error } = await admin
      .from("payouts")
      .select(PAYOUT_COLUMNS)
      .eq("gateway", gateway)
      .eq("gateway_reference", reference)
      .maybeSingle();
    if (error) throw new Error(error.message);
    if (data) return payoutRecord(data);
    // The attempt that made this transfer may never have heard back, so the payout carries no
    // reference yet. Our references name the payout; take it from there, but only for a payout
    // that has no other gateway or reference recorded.
    const named = payoutIdFromReference(reference);
    if (!named) return null;
    const found = await admin.from("payouts").select(PAYOUT_COLUMNS).eq("id", named).maybeSingle();
    if (found.error) throw new Error(found.error.message);
    const row = found.data;
    if (
      row && (row.gateway === null || row.gateway === gateway) &&
      (row.gateway_reference === null || row.gateway_reference === reference)
    ) return payoutRecord(row);
    return null;
  },
  async recordPayoutResult(payoutId, gateway, reference, status, feeMinor, reasonKey) {
    const { error } = await admin.rpc("gateway_record_payout_result", {
      p_payout_id: payoutId,
      p_status: status,
      p_gateway: gateway,
      p_gateway_reference: reference,
      p_fee_minor: feeMinor,
      p_reason_key: reasonKey ?? null,
    });
    if (error) throw new Error(error.message);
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
    // auth: public (signature-verified) — each provider's verifyWebhook, before anything is stored.
    withSupabase({ auth: "none", cors: "disabled" }, (req) => handler(req)),
    { reporter: sentryReporterFromEnv() },
  ),
};
