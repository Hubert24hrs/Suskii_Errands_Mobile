import {
  type FetchLike,
  RevenueCatUnavailable,
  type SlimPurchase,
  slimSubscriptions,
  STORE_TRANSACTION_ID,
  timingSafeEqual,
} from "../_shared/revenuecat/client.ts";
import { creditBoostPurchases } from "../_shared/revenuecat/boosts.ts";
import { BodyTooLargeError, MAX_WEBHOOK_BYTES, readBody } from "../_shared/body.ts";

// RevenueCat's webhook, for the Meet VIP subscription (ADR-0035). RevenueCat does not sign its
// webhooks; it sends back a fixed Authorization header we chose in its dashboard, so that header
// is the authentication and it is compared in constant time.
//
// The event is a doorbell, not the truth. Whatever it says, we ask RevenueCat's API what the
// customer has now and store that, so an event out of order, replayed or forged with a stolen
// header can only make us re-read the true state. Stored raw first and de-duplicated on
// `event.id`; an event we fail to process answers 500 so RevenueCat retries it.
//
// Paid boosts (ADR-0047) are store consumables. On the three event types that concern a one-time
// purchase (https://www.revenuecat.com/docs/integrations/webhooks/event-types-and-fields:
// NON_RENEWING_PURCHASE "a purchase that won't auto-renew"; CANCELLATION "a subscription or
// non-renewing purchase was canceled or refunded"; REFUND_REVERSED) the event's `transaction_id` is
// looked up in RevenueCat's purchases API and that record is applied. A NON_RENEWING_PURCHASE whose
// purchase RevenueCat cannot find yet answers 500, so the retry looks again.

export interface RevenueCatWebhookDeps {
  /** The Authorization value configured in RevenueCat; null refuses every request. */
  expectedAuth: string | null;
  ingest(eventId: string, payload: unknown): Promise<number | null>;
  markProcessed(rowId: number, note?: string): Promise<void>;
  /** Our user for a RevenueCat app user id, or null for one we never minted. */
  resolveCustomer(appUserId: string): Promise<string | null>;
  /** The customer's subscriptions from the v2 API; null when the API is not configured. */
  fetchSubscriptions: ((customerRef: string) => Promise<unknown[]>) | null;
  apply(customerRef: string, subscriptions: unknown[], eventId: string): Promise<string>;
  /** RevenueCat's one-time purchases for a store transaction id; null when the API is not configured. */
  searchPurchases: ((storeTransactionId: string) => Promise<unknown[]>) | null;
  /** The store identifier for a RevenueCat product id; null when the API is not configured. */
  productStoreIdentifier: ((rcProductId: string) => Promise<string | null>) | null;
  /** `gateway_meet_boost_purchase_apply`. */
  applyBoost(customerRef: string, purchase: SlimPurchase, eventId: string): Promise<string>;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

const ID = /^[A-Za-z0-9._:$-]{1,200}$/;

/** The event types that can concern a one-time purchase. */
export const BOOST_EVENT_TYPES = new Set(["NON_RENEWING_PURCHASE", "CANCELLATION", "REFUND_REVERSED"]);

function candidateIds(event: Record<string, unknown>): string[] {
  const out = new Set<string>();
  const add = (v: unknown) => {
    if (typeof v === "string" && ID.test(v)) out.add(v);
  };
  add(event.app_user_id);
  add(event.original_app_user_id);
  for (const key of ["aliases", "transferred_from", "transferred_to"]) {
    const list = event[key];
    if (Array.isArray(list)) list.forEach(add);
  }
  return [...out].slice(0, 20);
}

export function createRevenueCatWebhookHandler(deps: RevenueCatWebhookDeps) {
  return async function handle(req: Request): Promise<Response> {
    if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
    if (!deps.expectedAuth) {
      deps.log("warn", "revenuecat.webhook.not_configured");
      return new Response("not configured", { status: 503 });
    }
    if (!timingSafeEqual(req.headers.get("authorization") ?? "", deps.expectedAuth)) {
      deps.log("warn", "revenuecat.webhook.bad_auth");
      return new Response("unauthorized", { status: 401 });
    }

    let body: { event?: Record<string, unknown> };
    try {
      body = JSON.parse(await readBody(req, MAX_WEBHOOK_BYTES));
    } catch (err) {
      if (err instanceof BodyTooLargeError) {
        deps.log("warn", "revenuecat.webhook.too_large");
        return new Response("payload too large", { status: 413 });
      }
      return new Response("bad request", { status: 400 });
    }
    const event = body?.event;
    const eventId = event?.id;
    if (!event || typeof eventId !== "string" || !ID.test(eventId)) {
      return new Response("bad request", { status: 400 });
    }
    // Attributes can carry an email or a name; nothing here needs them, so they are not stored.
    const { subscriber_attributes: _drop, ...kept } = event;

    const rowId = await deps.ingest(eventId, {
      event: kept,
      api_version: (body as Record<string, unknown>).api_version,
    });
    if (rowId === null) return new Response("duplicate", { status: 200 });

    const type = typeof event.type === "string" ? event.type : "";
    if (type === "TEST") {
      await deps.markProcessed(rowId, "test_event");
      return new Response("ok", { status: 200 });
    }

    const known: string[] = [];
    for (const id of candidateIds(event)) {
      if (await deps.resolveCustomer(id)) known.push(id);
    }
    if (known.length === 0) {
      await deps.markProcessed(rowId, "unknown_customer");
      deps.log("info", "revenuecat.webhook.unknown_customer", { type });
      return new Response("ok", { status: 200 });
    }
    if (!deps.fetchSubscriptions || !deps.searchPurchases || !deps.productStoreIdentifier) {
      deps.log("error", "revenuecat.webhook.api_not_configured", { type });
      return new Response("api not configured", { status: 500 });
    }
    const search = deps.searchPurchases;
    const storeIdentifier = deps.productStoreIdentifier;
    const transactionId = typeof event.transaction_id === "string" &&
        STORE_TRANSACTION_ID.test(event.transaction_id)
      ? event.transaction_id
      : null;

    try {
      for (const ref of known) {
        const items = await deps.fetchSubscriptions(ref);
        const result = await deps.apply(ref, slimSubscriptions(items), eventId);
        deps.log("info", "revenuecat.webhook.applied", { type, result });
      }
      if (BOOST_EVENT_TYPES.has(type) && transactionId) {
        const boost = await creditBoostPurchases(
          {
            searchPurchases: search,
            productStoreIdentifier: storeIdentifier,
            resolveCustomer: deps.resolveCustomer,
            apply: (ref, purchase, id) => deps.applyBoost(ref, purchase, id ?? eventId),
          },
          transactionId,
          { eventId },
        );
        deps.log("info", "revenuecat.webhook.boost", { type, found: boost.found, results: boost.results });
        if (type === "NON_RENEWING_PURCHASE" && boost.found === 0) {
          deps.log("warn", "revenuecat.webhook.purchase_not_found", { type });
          return new Response("retry", { status: 500 });
        }
      }
    } catch (e) {
      const status = e instanceof RevenueCatUnavailable ? e.status : undefined;
      deps.log("error", "revenuecat.webhook.failed", { type, status, message: (e as Error).message });
      return new Response("retry", { status: 500 });
    }
    await deps.markProcessed(rowId);
    return new Response("ok", { status: 200 });
  };
}

export type { FetchLike };
