import { MAX_CLIENT_JSON_BYTES, readJsonObject } from "../_shared/body.ts";
import { errorResponse, json } from "../_shared/http.ts";
import type { PaymentProvider, PayoutInstitution } from "../_shared/payments/provider.ts";
import { checkoutOptions, type CountryPaymentRoute, providersFor, routeFor } from "../_shared/payments/routing.ts";
import { WireError, wireStatus } from "../_shared/wire.ts";

export { checkoutOptions };

// The app's door to the gateway (ADR-0034). Three things a person waiting on a screen cannot get
// from the outbox fast enough:
//
//   checkout      the hosted payment page for a pending payment of theirs, now rather than when
//                 the worker next runs; an existing link is returned, never replaced
//   verify        "I'm back from the payment page" — asks the gateway, and holds the funds if it
//                 says paid. Throttled per payment, because a client can call it in a loop
//   institutions  the banks and mobile money operators a provider can be paid through. A
//                 directory changes rarely and each fetch costs a gateway call, so it is kept per
//                 country, and each person may ask a bounded number of times
//
// The caller is a signed-in user and every decision about money is still the database's: this
// function reads the payment with the service role, checks it belongs to the caller, and hands
// what the gateway says to the same `gateway_*` functions the webhook uses. Nothing the client
// sends is used as an amount, a reference or a status.

export interface PaymentRow {
  id: string;
  payer_id: string;
  status: string;
  amount_minor: number;
  currency: string;
  gateway: string | null;
  gateway_reference: string | null;
  checkout_url: string | null;
  expires_at: string | null;
  last_reconciled_at: string | null;
  country_code: string;
  /** What the customer chose in the app (`start_payment` p_method); null before 2026-12-08. */
  method?: string | null;
}

export interface ClientDeps {
  providers: ReadonlyMap<string, PaymentProvider>;
  routes(): Promise<CountryPaymentRoute[]>;
  loadPayment(paymentId: string): Promise<PaymentRow | null>;
  userEmail(userId: string): Promise<string | undefined>;
  recordCheckout(paymentId: string, gateway: string, reference: string, url: string): Promise<void>;
  capturePayment(
    gateway: string,
    reference: string,
    amountMinor: number,
    currency: string,
    feeMinor: number,
    chargeId?: string,
  ): Promise<string>;
  failPayment(gateway: string, reference: string, reasonKey: string): Promise<void>;
  markReconciled(paymentId: string): Promise<void>;
  now(): number;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const VERIFY_EVERY_MS = 10_000;
const TIMEOUT_MS = 10_000;

/** A directory a gateway answered is kept this long; one it did not, only briefly. */
export const DIRECTORY_FRESH_MS = 60 * 60_000;
export const DIRECTORY_RETRY_MS = 60_000;
/**
 * Per person and per isolate. The app asks once when the bank picker opens; a durable limit across
 * isolates needs a database counter like `consume_geocode_quota`.
 */
export const DIRECTORY_LOOKUPS_PER_WINDOW = 20;
export const DIRECTORY_WINDOW_MS = 10 * 60_000;
const TRACKED_PEOPLE = 10_000;

function ok(body: unknown): Response {
  return json(body, 200, { "cache-control": "no-store" });
}

const refuse = (status: number, code: string) => errorResponse(status, code);

export function createPaymentsClientHandler(deps: ClientDeps) {
  const directory = directoryCache(deps);
  const mayLookUp = windowLimiter(deps.now, DIRECTORY_LOOKUPS_PER_WINDOW, DIRECTORY_WINDOW_MS);

  async function act(body: Record<string, unknown>, userId: string): Promise<Response> {
    const action = body.action;

    if (action === "institutions") {
      const country = typeof body.country_code === "string" ? body.country_code.toUpperCase() : "";
      if (!/^[A-Z]{2}$/.test(country)) return refuse(400, "ERR_INVALID_ARGUMENT");
      if (!mayLookUp(userId)) {
        deps.log("warn", "payments.client.institutions_rate_limited");
        return refuse(429, "ERR_RATE_LIMITED");
      }
      return ok({ institutions: await directory(country) });
    }

    if (action !== "checkout" && action !== "verify") return refuse(400, "ERR_INVALID_ARGUMENT");
    const paymentId = typeof body.payment_id === "string" ? body.payment_id : "";
    if (!UUID.test(paymentId)) return refuse(400, "ERR_INVALID_ARGUMENT");

    const payment = await deps.loadPayment(paymentId);
    // Somebody else's payment and no payment at all look the same from outside.
    if (!payment || payment.payer_id !== userId) return refuse(404, "ERR_PAYMENT_NOT_FOUND");

    return action === "checkout" ? await checkout(deps, payment, userId) : await verify(deps, payment);
  }

  return async function handle(req: Request, userId: string): Promise<Response> {
    if (req.method !== "POST") return refuse(405, "ERR_METHOD_NOT_ALLOWED");
    const body = await readJsonObject<Record<string, unknown>>(req, MAX_CLIENT_JSON_BYTES);
    if (!body.ok) return body.response;
    try {
      return await act(body.value, userId);
    } catch (err) {
      // A refusal the database explains with a code is the client's to act on. Anything else is
      // ours: instrument() reports it and answers 500 with a request id.
      if (err instanceof WireError) return refuse(wireStatus(err.code), err.code);
      throw err;
    }
  };
}

interface Directory {
  institutions: PayoutInstitution[];
  /** A gateway answered with its banks, so the answer is worth keeping. */
  answered: boolean;
}

/** One fetch per country however many ask at once, kept for as long as the answer deserves. */
function directoryCache(deps: ClientDeps): (country: string) => Promise<PayoutInstitution[]> {
  const entries = new Map<string, { until: number; value: Promise<Directory> }>();
  return (country) => {
    const hit = entries.get(country);
    if (hit && hit.until > deps.now()) return hit.value.then((d) => d.institutions);
    const entry = { until: deps.now() + DIRECTORY_RETRY_MS, value: institutions(deps, country) };
    entries.set(country, entry);
    entry.value.then(
      (d) => {
        if (d.answered) entry.until = deps.now() + DIRECTORY_FRESH_MS;
      },
      () => {
        if (entries.get(country) === entry) entries.delete(country);
      },
    );
    return entry.value.then((d) => d.institutions);
  };
}

/** A fixed window per key. The oldest windows are forgotten first, so memory stays bounded. */
function windowLimiter(now: () => number, limit: number, windowMs: number): (key: string) => boolean {
  const windows = new Map<string, { start: number; count: number }>();
  return (key) => {
    const t = now();
    const current = windows.get(key);
    if (current && t - current.start < windowMs) {
      if (current.count >= limit) return false;
      current.count++;
      return true;
    }
    windows.delete(key);
    windows.set(key, { start: t, count: 1 });
    for (const [k, w] of windows) {
      if (windows.size <= TRACKED_PEOPLE && t - w.start < windowMs) break;
      windows.delete(k);
    }
    return true;
  };
}

async function institutions(deps: ClientDeps, country: string): Promise<Directory> {
  const route = routeFor(country, await deps.routes());
  if (!route) return { institutions: [], answered: false };
  // Mobile money operators first: in Rwanda they are how most providers are paid.
  const operators: PayoutInstitution[] = (route.mobileMoneyOperators ?? []).map((o) => ({
    code: o.code,
    name: o.name,
    rail: "mobile_money",
  }));
  let published: readonly PayoutInstitution[] = [];
  for (const name of directoryOrder(route)) {
    const provider = deps.providers.get(name);
    if (!provider) continue;
    const listed = await provider.listBanks(country, AbortSignal.timeout(TIMEOUT_MS));
    if (listed.ok) return { institutions: [...operators, ...listed.banks], answered: true };
    deps.log("warn", "payments.client.banks_not_listed", { gateway: name, country, reason: listed.reason });
    if (published.length === 0) published = listed.published ?? [];
  }
  // No gateway says today. A provider who cannot name a bank cannot be paid at all, so they pick
  // from the list we keep, and the gateway is asked again in a minute.
  return { institutions: [...operators, ...published], answered: false };
}

/**
 * Whose bank directory to show. A payout gateway's own list comes first, because the code saved
 * with an account must be one that gateway can pay into. A country that pays out through the
 * development provider (staging, until ADR-0039's relay exists) still lists the real banks from
 * the gateway it collects through, so a provider picks the bank they actually use. The development
 * provider's single placeholder is the answer only when no gateway gives one.
 */
export function directoryOrder(route: CountryPaymentRoute): string[] {
  const names = [...new Set([...route.payoutProviders, ...route.providers])];
  return [...names.filter((n) => n !== "console"), ...names.filter((n) => n === "console")];
}

async function checkout(deps: ClientDeps, payment: PaymentRow, userId: string): Promise<Response> {
  if (payment.status !== "pending") return refuse(409, "ERR_ILLEGAL_TRANSITION");
  if (payment.expires_at && Date.parse(payment.expires_at) <= deps.now()) return refuse(409, "ERR_PAYMENT_TTL_EXPIRED");
  if (payment.checkout_url) return ok({ checkout_url: payment.checkout_url, status: payment.status });

  const route = routeFor(payment.country_code, await deps.routes());
  if (!route) return refuse(409, "ERR_COUNTRY_NOT_SUPPORTED");
  const provider = providersFor(route, { amountMinor: payment.amount_minor })
    .map((name) => deps.providers.get(name))
    .find((p) => p !== undefined);
  if (!provider) {
    deps.log("error", "payments.client.no_provider", { country: payment.country_code });
    return refuse(503, "ERR_PAYMENT_FAILED");
  }

  const minutes = payment.expires_at
    ? Math.max(Math.floor((Date.parse(payment.expires_at) - deps.now()) / 60_000), 1)
    : undefined;
  const result = await provider.createCheckout({
    paymentId: payment.id,
    amountMinor: payment.amount_minor,
    currency: payment.currency,
    countryCode: payment.country_code,
    reference: `suskii-${payment.id}`,
    customerRef: userId,
    customerEmail: await deps.userEmail(userId),
    sessionMinutes: minutes,
    paymentOptions: checkoutOptions(payment.method, route.paymentOptions),
  }, AbortSignal.timeout(TIMEOUT_MS));
  if (!result.ok || !result.gatewayReference || !result.checkoutUrl) {
    deps.log("warn", "payments.client.checkout_failed", { payment_id: payment.id, reason: result.reason });
    return refuse(502, "ERR_PAYMENT_FAILED");
  }
  await deps.recordCheckout(payment.id, provider.name, result.gatewayReference, result.checkoutUrl);
  return ok({ checkout_url: result.checkoutUrl, status: payment.status });
}

async function verify(deps: ClientDeps, payment: PaymentRow): Promise<Response> {
  if (payment.status !== "pending" || !payment.gateway || !payment.gateway_reference) {
    return ok({ status: payment.status });
  }
  const last = payment.last_reconciled_at ? Date.parse(payment.last_reconciled_at) : 0;
  if (deps.now() - last < VERIFY_EVERY_MS) return ok({ status: payment.status });
  const provider = deps.providers.get(payment.gateway);
  if (!provider) return ok({ status: payment.status });

  await deps.markReconciled(payment.id);
  const checked = await provider.verifyCharge(payment.gateway_reference, AbortSignal.timeout(TIMEOUT_MS));
  if (checked.ok && checked.settled && checked.amountMinor !== undefined && checked.currency) {
    const result = await deps.capturePayment(
      payment.gateway,
      payment.gateway_reference,
      checked.amountMinor,
      checked.currency,
      checked.feeMinor ?? 0,
      checked.chargeId,
    );
    // An exception (a short or wrong-currency payment) is finance's to resolve, not the payer's.
    if (result === "held" || result === "already_held") return ok({ status: "held" });
    // The errand could not take the money, so all of it goes back by itself: nobody is checking it.
    if (result === "refunded" || result === "already_refunded") return ok({ status: "failed" });
    return ok({ status: payment.status, under_review: true });
  }
  if (checked.ok && checked.failed) {
    await deps.failPayment(payment.gateway, payment.gateway_reference, "gateway_declined");
    return ok({ status: "failed" });
  }
  return ok({ status: payment.status });
}
