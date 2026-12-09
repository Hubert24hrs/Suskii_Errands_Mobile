// RevenueCat REST API v2, read side only. Facts and sources: docs/research/revenuecat-api.md.
//
// We ask "what does this customer have?" with GET .../customers/{id}/subscriptions and never use
// v1 "Get or Create Customer", which creates a customer on read. A 404 means RevenueCat has never
// seen the customer, which is an honest "nothing", not an error.

export interface RevenueCatConfig {
  projectId: string;
  secretKey: string;
  baseUrl: string;
}

export function revenueCatConfigFromEnv(env: (k: string) => string | undefined): RevenueCatConfig | null {
  const projectId = env("REVENUECAT_PROJECT_ID")?.trim();
  const secretKey = env("REVENUECAT_V2_SECRET_KEY")?.trim();
  if (!projectId || !secretKey) return null;
  return { projectId, secretKey, baseUrl: env("REVENUECAT_API_BASE")?.trim() || "https://api.revenuecat.com" };
}

export class RevenueCatUnavailable extends Error {
  constructor(readonly status: number, readonly retryAfterS?: number) {
    super(`revenuecat ${status}`);
  }
}

export type FetchLike = (input: string, init?: RequestInit) => Promise<Response>;

/** The `items` of the subscriptions list, every page. Throws RevenueCatUnavailable on failure. */
export async function fetchSubscriptions(
  config: RevenueCatConfig,
  customerRef: string,
  fetcher: FetchLike = fetch,
): Promise<unknown[]> {
  const items: unknown[] = [];
  let path: string | null = `/v2/projects/${encodeURIComponent(config.projectId)}/customers/${
    encodeURIComponent(customerRef)
  }/subscriptions?limit=50`;
  for (let page = 0; path && page < 10; page++) {
    const res = await fetcher(new URL(path, config.baseUrl).toString(), {
      headers: { authorization: `Bearer ${config.secretKey}`, accept: "application/json" },
    });
    if (res.status === 404) {
      await res.body?.cancel();
      return items;
    }
    if (!res.ok) {
      await res.body?.cancel();
      const retry = Number(res.headers.get("retry-after"));
      throw new RevenueCatUnavailable(res.status, Number.isFinite(retry) && retry > 0 ? retry : undefined);
    }
    const body = await res.json() as { items?: unknown[]; next_page?: string | null };
    if (Array.isArray(body.items)) items.push(...body.items);
    // `next_page` is a path on the same host; anything else is not followed.
    path = typeof body.next_page === "string" && body.next_page.startsWith("/v2/") ? body.next_page : null;
  }
  return items;
}

/** A store transaction id as we accept one: printable ASCII, no spaces, at most 255 characters. */
export const STORE_TRANSACTION_ID = /^[\x21-\x7e]{1,255}$/;

/**
 * RevenueCat's one-time purchases with this store transaction id (ADR-0047): GET
 * /v2/projects/{project_id}/purchases?store_purchase_identifier=… ("Search one-time purchases",
 * permission `customer_information:purchases:read`, https://www.revenuecat.com/docs/api-v2/purchase).
 * The docs describe the identifier as an App Store `transactionId` or a Google Play order id; that
 * it equals the webhook's `transaction_id` is not stated (VERIFY-IN-RESEARCH), so an empty answer
 * is a normal outcome, never a grant. Throws RevenueCatUnavailable on failure.
 */
export async function searchPurchases(
  config: RevenueCatConfig,
  storeTransactionId: string,
  fetcher: FetchLike = fetch,
): Promise<unknown[]> {
  if (!STORE_TRANSACTION_ID.test(storeTransactionId)) return [];
  const items: unknown[] = [];
  let path: string | null = `/v2/projects/${encodeURIComponent(config.projectId)}/purchases?store_purchase_identifier=${
    encodeURIComponent(storeTransactionId)
  }`;
  for (let page = 0; path && page < 5; page++) {
    const res = await fetcher(new URL(path, config.baseUrl).toString(), {
      headers: { authorization: `Bearer ${config.secretKey}`, accept: "application/json" },
    });
    if (res.status === 404) {
      await res.body?.cancel();
      return items;
    }
    if (!res.ok) {
      await res.body?.cancel();
      const retry = Number(res.headers.get("retry-after"));
      throw new RevenueCatUnavailable(res.status, Number.isFinite(retry) && retry > 0 ? retry : undefined);
    }
    const body = await res.json() as { items?: unknown[]; next_page?: string | null };
    if (Array.isArray(body.items)) items.push(...body.items);
    path = typeof body.next_page === "string" && body.next_page.startsWith("/v2/") ? body.next_page : null;
  }
  return items;
}

export interface SlimPurchase {
  id: string;
  customer_id: string | null;
  original_customer_id: string | null;
  product_id: string | null;
  purchased_at: number | null;
  quantity: number | null;
  status: string | null;
  environment: string | null;
  store: string | null;
  store_purchase_identifier: string | null;
}

/** The fields `gateway_meet_boost_purchase_apply` reads, from v2 `purchase` objects. */
export function slimPurchases(items: unknown[]): SlimPurchase[] {
  const str = (v: unknown) => (typeof v === "string" && v.length > 0 && v.length <= 1500 ? v : null);
  const num = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : null);
  return items
    .filter((i): i is Record<string, unknown> => typeof i === "object" && i !== null)
    .filter((i) => typeof i.id === "string" && STORE_TRANSACTION_ID.test(i.id))
    .map((i) => ({
      id: i.id as string,
      customer_id: str(i.customer_id),
      original_customer_id: str(i.original_customer_id),
      product_id: str(i.product_id),
      purchased_at: num(i.purchased_at),
      quantity: num(i.quantity),
      status: str(i.status),
      environment: str(i.environment),
      store: str(i.store),
      store_purchase_identifier: str(i.store_purchase_identifier),
    }));
}

/** Only the fields `gateway_meet_subscription_apply` reads, so nothing else is stored. */
export function slimSubscriptions(items: unknown[]): Record<string, unknown>[] {
  return items.filter((i): i is Record<string, unknown> => typeof i === "object" && i !== null).map((i) => ({
    gives_access: i.gives_access === true,
    status: typeof i.status === "string" ? i.status : null,
    store: typeof i.store === "string" ? i.store : null,
    product_id: typeof i.product_id === "string" ? i.product_id : null,
    environment: typeof i.environment === "string" ? i.environment : null,
    auto_renewal_status: typeof i.auto_renewal_status === "string" ? i.auto_renewal_status : null,
    current_period_ends_at: typeof i.current_period_ends_at === "number" ? i.current_period_ends_at : null,
    entitlements: entitlementKeys(i.entitlements),
  }));
}

/** The lookup keys of a v2 subscription's `entitlements` list (`premium`, `gold`, `vip`). */
function entitlementKeys(list: unknown): string[] {
  const items = typeof list === "object" && list !== null ? (list as { items?: unknown }).items : null;
  if (!Array.isArray(items)) return [];
  return items
    .map((e) => (typeof e === "object" && e !== null ? (e as { lookup_key?: unknown }).lookup_key : null))
    .filter((k): k is string => typeof k === "string" && /^[a-z_]{1,40}$/.test(k));
}

/** Constant-time comparison for the webhook's Authorization header; length is not secret. */
export function timingSafeEqual(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  if (x.length !== y.length) return false;
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}
