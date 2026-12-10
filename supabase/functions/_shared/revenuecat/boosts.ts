import { type SlimPurchase, slimPurchases } from "./client.ts";

// Paid Meet boosts (ADR-0047), shared by `revenuecat-webhook` and `meet-subscription`'s
// `boost_sync`. A store transaction id is only a lookup key: what is credited is RevenueCat's own
// record of the purchase, and only to the customer that record names.

export interface BoostCreditDeps {
  /** RevenueCat's purchases with this store transaction id (v2 search). */
  searchPurchases(storeTransactionId: string): Promise<unknown[]>;
  /**
   * The store's identifier for RevenueCat's product id (`fetchProductStoreIdentifier`); null when
   * RevenueCat has no such product. Throws when it cannot be asked, so nothing is applied.
   */
  productStoreIdentifier(rcProductId: string): Promise<string | null>;
  /** Our user for a RevenueCat customer id, or null for one we never minted. */
  resolveCustomer(customerRef: string): Promise<string | null>;
  /** `gateway_meet_boost_purchase_apply`. */
  apply(customerRef: string, purchase: SlimPurchase, eventId: string | null): Promise<string>;
}

export interface BoostCreditResult {
  /** How many purchase records RevenueCat returned. */
  found: number;
  /** The apply result per purchase, or why it was skipped. */
  results: string[];
}

/**
 * Looks the transaction up and applies each purchase to the one customer of ours it belongs to.
 * With `onlyFor`, a purchase is applied only when it belongs to that customer: the app's sync can
 * name a transaction, never choose who gets it.
 */
export async function creditBoostPurchases(
  deps: BoostCreditDeps,
  storeTransactionId: string,
  opts: { eventId?: string | null; onlyFor?: string } = {},
): Promise<BoostCreditResult> {
  const purchases = slimPurchases(await deps.searchPurchases(storeTransactionId));
  const results: string[] = [];
  // One lookup per product per invocation: a search can return the same product many times.
  const storeIds = new Map<string, Promise<string | null>>();
  const storeIdOf = (rcProductId: string) => {
    let got = storeIds.get(rcProductId);
    if (!got) {
      got = deps.productStoreIdentifier(rcProductId);
      storeIds.set(rcProductId, got);
    }
    return got;
  };
  for (const p of purchases) {
    const candidates = [...new Set([p.customer_id, p.original_customer_id].filter((c): c is string => !!c))];
    if (opts.onlyFor !== undefined && !candidates.includes(opts.onlyFor)) {
      results.push("not_yours");
      continue;
    }
    const owners = new Map<string, string>();
    for (const ref of opts.onlyFor !== undefined ? [opts.onlyFor] : candidates) {
      const user = await deps.resolveCustomer(ref);
      if (user && !owners.has(user)) owners.set(user, ref);
    }
    if (owners.size === 0) {
      results.push("unknown_customer");
      continue;
    }
    if (owners.size > 1) {
      // Two of our accounts on one RevenueCat record: nothing to decide automatically.
      results.push("ambiguous_customer");
      continue;
    }
    const [ref] = [...owners.values()];
    // The minutes are mapped from the store's product id, which only RevenueCat's product record
    // gives: the purchase names RevenueCat's own id, and the event body is never trusted.
    const storeId = p.product_id ? await storeIdOf(p.product_id) : null;
    if (!storeId) {
      results.push("unknown_product");
      continue;
    }
    results.push(
      await deps.apply(ref, { ...p, product_id: storeId, rc_product_id: p.product_id }, opts.eventId ?? null),
    );
  }
  return { found: purchases.length, results };
}
