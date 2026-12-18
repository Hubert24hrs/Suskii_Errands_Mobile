import { MAX_CLIENT_JSON_BYTES, readJsonObject } from "../_shared/body.ts";
import { errorResponse, json } from "../_shared/http.ts";
import { type SlimPurchase, slimSubscriptions, STORE_TRANSACTION_ID } from "../_shared/revenuecat/client.ts";
import { creditBoostPurchases } from "../_shared/revenuecat/boosts.ts";

// The app's "I just bought, or restored, VIP — check now" (ADR-0035). The store receipt never
// comes here: the app only asks, and we ask RevenueCat's API what this person has, so nothing the
// client sends can grant a perk. Called with the user's session.
//
// Every sync first claims the caller's slot (`gateway_meet_claim_sync`, ten seconds), before
// RevenueCat is asked and whatever it then answers. Inside the window the stored state is returned
// instead; the webhook keeps that state current in between.
//
// `boost_sync` (ADR-0047) is the same question for a paid boost: the app names the store
// transaction its purchase returned, and we credit RevenueCat's own record of that transaction, and
// only when the record belongs to the caller. A transaction id is a lookup key, never a grant;
// `gateway_meet_boost_purchase_apply` is idempotent on RevenueCat's purchase id, so this racing the
// webhook credits once. The answer is the caller's `meet_boost_status()` and an outcome:
// `credited`, `refunded`, `not_credited` or `pending` (not found yet, or inside the window: the
// webhook will credit it).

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
  /** Null when RevenueCat is not configured on this environment. */
  searchPurchases?: ((storeTransactionId: string) => Promise<unknown[]>) | null;
  /** Null when RevenueCat is not configured on this environment. */
  productStoreIdentifier?: ((rcProductId: string) => Promise<string | null>) | null;
  /** As service_role: `gateway_meet_boost_purchase_apply`. */
  applyBoost?: (customerRef: string, purchase: SlimPurchase) => Promise<string>;
  /** As the caller: `meet_boost_status()`. */
  boostStatus?: () => Promise<Record<string, unknown>>;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

function boostOutcome(results: string[]): string {
  if (results.some((r) => r === "credited" || r === "already_applied")) return "credited";
  if (results.includes("refunded")) return "refunded";
  if (results.includes("not_credited")) return "not_credited";
  return "pending";
}

export function createMeetSubscriptionHandler(deps: MeetSubscriptionDeps) {
  return async function handle(req: Request): Promise<Response> {
    if (req.method !== "POST") return errorResponse(405, "ERR_METHOD_NOT_ALLOWED");
    const parsed = await readJsonObject<{ action?: unknown; transaction_id?: unknown }>(req, MAX_CLIENT_JSON_BYTES);
    if (!parsed.ok) return parsed.response;
    const body = parsed.value;
    if (body.action === "boost_sync") return boostSync(body.transaction_id);
    if (body.action !== "sync") return errorResponse(400, "ERR_INVALID_ARGUMENT");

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

  async function boostSync(transactionId: unknown): Promise<Response> {
    if (typeof transactionId !== "string" || !STORE_TRANSACTION_ID.test(transactionId)) {
      return errorResponse(400, "ERR_INVALID_ARGUMENT");
    }
    const { searchPurchases, productStoreIdentifier, applyBoost, boostStatus } = deps;
    if (!searchPurchases || !productStoreIdentifier || !applyBoost || !boostStatus) {
      return errorResponse(503, "ERR_SUBSCRIPTIONS_UNAVAILABLE");
    }
    const ref = await deps.claimSync();
    if (ref === null) return json({ outcome: "pending", boost: await boostStatus() });
    let outcome: string;
    try {
      const { found, results } = await creditBoostPurchases(
        {
          searchPurchases,
          productStoreIdentifier,
          resolveCustomer: (r) => Promise.resolve(r === ref ? ref : null),
          apply: (r, purchase) => applyBoost(r, purchase),
        },
        transactionId,
        { onlyFor: ref },
      );
      outcome = boostOutcome(results);
      deps.log("info", "meet.boost.synced", { found, results });
    } catch (e) {
      deps.log("error", "meet.boost.sync_failed", { message: (e as Error).message });
      return errorResponse(503, "ERR_SUBSCRIPTIONS_UNAVAILABLE");
    }
    return json({ outcome, boost: await boostStatus() });
  }
}
