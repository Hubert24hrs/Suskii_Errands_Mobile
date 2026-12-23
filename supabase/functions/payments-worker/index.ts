import "@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "@supabase/server";
import { createAdminClient } from "@supabase/server/core";
import { log } from "../_shared/log.ts";
import { instrument } from "../_shared/observability.ts";
import { sentryReporterFromEnv } from "../_shared/sentry.ts";
import { providersFromEnv } from "../_shared/payments/registry.ts";
import { type CountryPaymentRoute, routesFromRows } from "../_shared/payments/routing.ts";
import { type ClaimedEvent, createPaymentsWorker, type PayoutTarget, type ReconcileCandidate } from "./handler.ts";

// Drains the outbox, calls a gateway, and reconciles what a webhook should have told us. Invoked
// every minute there is work (cron `payments-dispatch`) with the named secret API key "worker".
//
// Account numbers are opened inside the database by `gateway_payout_target` (ADR-0018 field
// encryption, key in Vault), which audits every open; this function never holds a key.
const admin = createAdminClient();
const providers = providersFromEnv((name) => Deno.env.get(name));

let cachedRoutes: { at: number; routes: CountryPaymentRoute[] } | null = null;

async function routes(): Promise<CountryPaymentRoute[]> {
  if (cachedRoutes && Date.now() - cachedRoutes.at < 60_000) return cachedRoutes.routes;
  const { data, error } = await admin
    .from("countries")
    .select("code, config")
    .in("status", ["beta", "live"]);
  if (error) throw new Error(error.message);
  cachedRoutes = { at: Date.now(), routes: routesFromRows(data ?? []) };
  return cachedRoutes.routes;
}

function rpcOrThrow(error: { message: string } | null) {
  if (error) throw new Error(error.message);
}

async function target(fn: string, args: Record<string, string>): Promise<PayoutTarget | null> {
  const { data, error } = await admin.rpc(fn, args);
  rpcOrThrow(error);
  const row = (data as Array<Record<string, string>> | null)?.[0];
  if (!row?.account_number) return null;
  return {
    rail: row.rail === "mobile_money" ? "mobile_money" : "bank",
    institutionCode: row.institution_code,
    accountNumber: row.account_number,
    holderName: row.holder_name ?? "",
    countryCode: row.country_code,
  };
}

const run = createPaymentsWorker({
  providers,
  routes,
  async claim(aggregates, limit) {
    const { data, error } = await admin.rpc("gateway_claim_outbox", { p_aggregates: aggregates, p_limit: limit });
    rpcOrThrow(error);
    return (data ?? []) as ClaimedEvent[];
  },
  async complete(id) {
    rpcOrThrow((await admin.rpc("gateway_complete_outbox", { p_id: id })).error);
  },
  async fail(id, reasonKey, retry) {
    rpcOrThrow((await admin.rpc("gateway_fail_outbox", { p_id: id, p_reason_key: reasonKey, p_retry: retry })).error);
  },
  async defer(id, reasonKey, waitMinutes) {
    const { error } = await admin.rpc("gateway_defer_outbox", {
      p_id: id,
      p_reason_key: reasonKey,
      p_wait_minutes: waitMinutes,
    });
    // A database older than this worker cannot put an event off (PGRST202, no such function). It
    // goes back the way it did then: tried again a minute later, and stuck after eight tries.
    if (error?.code === "PGRST202") {
      rpcOrThrow((await admin.rpc("gateway_fail_outbox", { p_id: id, p_reason_key: reasonKey, p_retry: true })).error);
      return;
    }
    rpcOrThrow(error);
  },
  async checkoutContext(paymentId) {
    const { data, error } = await admin.from("payments").select("payer_id, expires_at, status, checkout_url")
      .eq("id", paymentId).maybeSingle();
    rpcOrThrow(error);
    if (!data) return null;
    const { data: user } = await admin.auth.admin.getUserById(String(data.payer_id));
    const email = user?.user?.email;
    return {
      email: email && email.includes("@") ? email : undefined,
      expiresAt: data.expires_at ?? undefined,
      pending: data.status === "pending",
      hasCheckout: !!data.checkout_url,
    };
  },
  async recordCheckout(paymentId, gateway, reference, checkoutUrl) {
    rpcOrThrow(
      (await admin.rpc("gateway_record_checkout", {
        p_payment_id: paymentId,
        p_gateway: gateway,
        p_gateway_reference: reference,
        p_checkout_url: checkoutUrl === "" ? null : checkoutUrl,
      })).error,
    );
  },
  async recordPayoutResult(payoutId, status, gateway, reference) {
    rpcOrThrow(
      (await admin.rpc("gateway_record_payout_result", {
        p_payout_id: payoutId,
        p_status: status,
        p_gateway: gateway,
        p_gateway_reference: reference,
        p_fee_minor: 0,
        p_reason_key: null,
      })).error,
    );
  },
  async recordPayoutFinal(payoutId, status, gateway, feeMinor, reasonKey) {
    rpcOrThrow(
      (await admin.rpc("gateway_record_payout_result", {
        p_payout_id: payoutId,
        p_status: status,
        p_gateway: gateway === "" ? null : gateway,
        p_gateway_reference: null,
        p_fee_minor: feeMinor,
        p_reason_key: reasonKey ?? null,
      })).error,
    );
  },
  async recordTransferId(payoutId, transferId) {
    rpcOrThrow(
      (await admin.rpc("gateway_record_transfer_id", { p_payout_id: payoutId, p_transfer_id: transferId }))
        .error,
    );
  },
  async recordAccountVerification(accountId, verified, holderName, nameCheck) {
    rpcOrThrow(
      (await admin.rpc("gateway_record_account_check", {
        p_payout_account_id: accountId,
        p_verified: verified,
        p_holder_name: holderName ?? null,
        p_name_check: nameCheck ?? (verified ? "matched" : "failed"),
      })).error,
    );
  },
  resolvePayoutTarget: (payoutId) => target("gateway_payout_target", { p_payout_id: payoutId }),
  resolveAccountTarget: (accountId) => target("gateway_payout_account_target", { p_payout_account_id: accountId }),
  // A refund names the charge it reverses, and the charge names the gateway it was taken on:
  // a refund has to go back through the same one, whatever the country pack now routes to.
  async resolveRefund(refundId) {
    const { data, error } = await admin
      .from("refunds")
      .select("payments(gateway, gateway_reference, gateway_charge_id), requests(country_code)")
      .eq("id", refundId)
      .maybeSingle();
    rpcOrThrow(error);
    const payment = (data as
      | {
        payments?: { gateway?: string | null; gateway_reference?: string | null; gateway_charge_id?: string | null };
      }
      | null)?.payments;
    const country = (data as { requests?: { country_code?: string } | null } | null)?.requests?.country_code;
    if (!payment?.gateway || !payment.gateway_reference) return null;
    return {
      gatewayReference: payment.gateway_reference,
      countryCode: country ?? "",
      gateway: payment.gateway,
      chargeId: payment.gateway_charge_id ?? undefined,
    };
  },
  async recordRefundResult(refundId, succeeded, reference, reasonKey) {
    const { error } = succeeded
      ? await admin.rpc("gateway_execute_refund", { p_refund_id: refundId, p_gateway_reference: reference })
      : await admin.rpc("gateway_fail_refund", { p_refund_id: refundId, p_reason_key: reasonKey ?? "gateway_refused" });
    rpcOrThrow(error);
  },
  async holdRefund(refundId, reasonKey) {
    rpcOrThrow(
      (await admin.rpc("gateway_refund_outcome_unknown", {
        p_refund_id: refundId,
        p_reason_key: reasonKey,
      })).error,
    );
  },
  async beginRefund(refundId) {
    const { data, error } = await admin.rpc("gateway_refund_begin", { p_refund_id: refundId });
    rpcOrThrow(error);
    return data === "send" || data === "hold" ? data : "done";
  },
  async refundUnsent(refundId) {
    rpcOrThrow((await admin.rpc("gateway_refund_unsent", { p_refund_id: refundId })).error);
  },
  async reconcileCandidates(limit) {
    const { data, error } = await admin.rpc("gateway_reconcile_candidates", { p_limit: limit });
    rpcOrThrow(error);
    return (data ?? []) as ReconcileCandidate[];
  },
  async markReconciled(kind, id) {
    rpcOrThrow((await admin.rpc("gateway_mark_reconciled", { p_kind: kind, p_id: id })).error);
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
    rpcOrThrow(error);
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
    rpcOrThrow(
      (await admin.rpc("gateway_fail_payment", {
        p_gateway: gateway,
        p_gateway_reference: reference,
        p_reason_key: reasonKey,
      })).error,
    );
  },
  log,
});

export default {
  fetch: instrument(
    "payments-worker",
    withSupabase({ auth: "secret:worker", cors: "disabled" }, async () => {
      const result = await run();
      return new Response(JSON.stringify(result), { status: 200, headers: { "content-type": "application/json" } });
    }),
    { reporter: sentryReporterFromEnv() },
  ),
};
