import { errorResponse, json } from "../_shared/http.ts";
import { slimSubscriptions } from "../_shared/revenuecat/client.ts";

// The app's "I just bought, or restored, VIP — check now" (ADR-0035). The store receipt never
// comes here: the app only asks, and we ask RevenueCat's API what this person has, so nothing the
// client sends can grant a perk. Called with the user's session.
//
// Every sync first claims the caller's slot (`gateway_meet_claim_sync`, ten seconds), before
// RevenueCat is asked and whatever it then answers. Inside the window the stored state is returned
// instead; the webhook keeps that state current in between.

export interface MeetSubscriptionDeps {
  /**
   * As service_role, for the verified caller: `gateway_meet_claim_sync`. Their customer id, minted
   * on first use, when the sync may go ahead; null inside the window.
   */
  claimSync(): Promise<string | null>;
  /** As the caller: `my_meet_subscription()`. */
  current(): Promise<Record<string, unknown>>;
  /** Null when RevenueCat is not configured on this environment. */
  fetchSubscriptions: ((customerRef: string) => Promise<unknown[]>) | null;
  /** As service_role: `gateway_meet_subscription_apply`. */
  apply(customerRef: string, subscriptions: unknown[]): Promise<string>;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

export function createMeetSubscriptionHandler(deps: MeetSubscriptionDeps) {
  return async function handle(req: Request): Promise<Response> {
    if (req.method !== "POST") return errorResponse(405, "ERR_METHOD_NOT_ALLOWED");
    let body: { action?: unknown };
    try {
      body = await req.json();
    } catch {
      return errorResponse(400, "ERR_INVALID_ARGUMENT");
    }
    if (body?.action !== "sync") return errorResponse(400, "ERR_INVALID_ARGUMENT");

    if (!deps.fetchSubscriptions) return errorResponse(503, "ERR_SUBSCRIPTIONS_UNAVAILABLE");
    const ref = await deps.claimSync();
    if (ref === null) return json(await deps.current());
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
