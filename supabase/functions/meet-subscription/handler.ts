import { errorResponse, json } from "../_shared/http.ts";
import { slimSubscriptions } from "../_shared/revenuecat/client.ts";

// The app's "I just bought, or restored, VIP — check now" (ADR-0035). The store receipt never
// comes here: the app only asks, and we ask RevenueCat's API what this person has, so nothing the
// client sends can grant a perk. Called with the user's session.
//
// A sync within THROTTLE_MS of the last check returns the stored state instead of calling
// RevenueCat again; the webhook keeps that state current in between.

export const THROTTLE_MS = 10_000;

export interface MeetSubscriptionDeps {
  /** As the caller: `meet_billing_customer_ref()`, minting the id on first use. */
  customerRef(): Promise<string>;
  /** As the caller: when their row was last checked, or null. */
  lastCheckedAt(): Promise<Date | null>;
  /** As the caller: `my_meet_subscription()`. */
  current(): Promise<Record<string, unknown>>;
  /** Null when RevenueCat is not configured on this environment. */
  fetchSubscriptions: ((customerRef: string) => Promise<unknown[]>) | null;
  /** As service_role: `gateway_meet_subscription_apply`. */
  apply(customerRef: string, subscriptions: unknown[]): Promise<string>;
  now?: () => number;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

export function createMeetSubscriptionHandler(deps: MeetSubscriptionDeps) {
  const now = deps.now ?? Date.now;
  return async function handle(req: Request): Promise<Response> {
    if (req.method !== "POST") return errorResponse(405, "ERR_METHOD_NOT_ALLOWED");
    let body: { action?: unknown };
    try {
      body = await req.json();
    } catch {
      return errorResponse(400, "ERR_INVALID_ARGUMENT");
    }
    if (body?.action !== "sync") return errorResponse(400, "ERR_INVALID_ARGUMENT");

    const last = await deps.lastCheckedAt();
    if (last && now() - last.getTime() < THROTTLE_MS) return json(await deps.current());

    if (!deps.fetchSubscriptions) return errorResponse(503, "ERR_SUBSCRIPTIONS_UNAVAILABLE");
    const ref = await deps.customerRef();
    try {
      const items = await deps.fetchSubscriptions(ref);
      const result = await deps.apply(ref, slimSubscriptions(items));
      deps.log("info", "meet.subscription.synced", { result });
    } catch (e) {
      deps.log("error", "meet.subscription.sync_failed", { message: (e as Error).message });
      return errorResponse(503, "ERR_SUBSCRIPTIONS_UNAVAILABLE");
    }
    return json(await deps.current());
  };
}
