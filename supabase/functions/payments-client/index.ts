import "@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "@supabase/server";
import { createAdminClient } from "@supabase/server/core";
import { BROWSER_CORS_HEADERS } from "../_shared/http.ts";
import { log } from "../_shared/log.ts";
import { instrument } from "../_shared/observability.ts";
import { sentryReporterFromEnv } from "../_shared/sentry.ts";
import { providersFromEnv } from "../_shared/payments/registry.ts";
import { type CountryPaymentRoute, routesFromRows } from "../_shared/payments/routing.ts";
import { createPaymentsClientHandler, type PaymentRow } from "./handler.ts";

// Called by the apps with the user's session; withSupabase auth "user" verifies the JWT. The
// service role reads the payment and talks to the `gateway_*` seam, after the handler has checked
// the payment is the caller's.
const admin = createAdminClient();
const providers = providersFromEnv((name) => Deno.env.get(name));

let cachedRoutes: { at: number; routes: CountryPaymentRoute[] } | null = null;

async function routes(): Promise<CountryPaymentRoute[]> {
  if (cachedRoutes && Date.now() - cachedRoutes.at < 60_000) return cachedRoutes.routes;
  const { data, error } = await admin.from("countries").select("code, config").in("status", ["beta", "live"]);
  if (error) throw new Error(error.message);
  cachedRoutes = { at: Date.now(), routes: routesFromRows(data ?? []) };
  return cachedRoutes.routes;
}

function rpcOrThrow(error: { message: string } | null) {
  if (error) throw new Error(error.message);
}

const handler = createPaymentsClientHandler({
  providers,
  routes,
  async loadPayment(paymentId) {
    const { data, error } = await admin
      .from("payments")
      .select(
        "id, payer_id, status, amount_minor, currency, gateway, gateway_reference, checkout_url, expires_at, " +
          "last_reconciled_at, method, requests(country_code)",
      )
      .eq("id", paymentId)
      .maybeSingle();
    rpcOrThrow(error);
    if (!data) return null;
    const row = data as unknown as Omit<PaymentRow, "country_code"> & { requests?: { country_code?: string } };
    return { ...row, amount_minor: Number(row.amount_minor), country_code: row.requests?.country_code ?? "" };
  },
  async userEmail(userId) {
    const { data } = await admin.auth.admin.getUserById(userId);
    const email = data?.user?.email;
    return email && email.includes("@") ? email : undefined;
  },
  async recordCheckout(paymentId, gateway, reference, url) {
    rpcOrThrow(
      (await admin.rpc("gateway_record_checkout", {
        p_payment_id: paymentId,
        p_gateway: gateway,
        p_gateway_reference: reference,
        p_checkout_url: url,
      })).error,
    );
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
  async failPayment(gateway, reference, reasonKey) {
    rpcOrThrow(
      (await admin.rpc("gateway_fail_payment", {
        p_gateway: gateway,
        p_gateway_reference: reference,
        p_reason_key: reasonKey,
      })).error,
    );
  },
  async markReconciled(paymentId) {
    rpcOrThrow((await admin.rpc("gateway_mark_reconciled", { p_kind: "payment", p_id: paymentId })).error);
  },
  now: () => Date.now(),
  log,
});

const authed = withSupabase({ auth: "user" }, (req, ctx) => handler(req, ctx.userClaims!.id));

function withCors(response: Response): Response {
  const headers = new Headers(response.headers);
  for (const [k, v] of Object.entries(BROWSER_CORS_HEADERS)) headers.set(k, v);
  return new Response(response.body, { status: response.status, headers });
}

// The website pays too. The preflight carries no Authorization header, so it is answered before
// the session check rather than refused by it.
export default {
  fetch: instrument(
    "payments-client",
    async (req: Request) => {
      if (req.method === "OPTIONS") return withCors(new Response(null, { status: 204 }));
      return withCors(await authed(req));
    },
    { reporter: sentryReporterFromEnv() },
  ),
};
