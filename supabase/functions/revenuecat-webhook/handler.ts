import {
  type FetchLike,
  RevenueCatUnavailable,
  slimSubscriptions,
  timingSafeEqual,
} from "../_shared/revenuecat/client.ts";

// RevenueCat's webhook, for the Meet VIP subscription (ADR-0035). RevenueCat does not sign its
// webhooks; it sends back a fixed Authorization header we chose in its dashboard, so that header
// is the authentication and it is compared in constant time.
//
// The event is a doorbell, not the truth. Whatever it says, we ask RevenueCat's API what the
// customer has now and store that, so an event out of order, replayed or forged with a stolen
// header can only make us re-read the true state. Stored raw first and de-duplicated on
// `event.id`; an event we fail to process answers 500 so RevenueCat retries it.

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
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

const ID = /^[A-Za-z0-9._:$-]{1,200}$/;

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
      body = await req.json();
    } catch {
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
    if (!deps.fetchSubscriptions) {
      deps.log("error", "revenuecat.webhook.api_not_configured", { type });
      return new Response("api not configured", { status: 500 });
    }

    try {
      for (const ref of known) {
        const items = await deps.fetchSubscriptions(ref);
        const result = await deps.apply(ref, slimSubscriptions(items), eventId);
        deps.log("info", "revenuecat.webhook.applied", { type, result });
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
