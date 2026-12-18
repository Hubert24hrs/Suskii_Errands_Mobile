import { assertEquals } from "@std/assert";
import { createRevenueCatWebhookHandler, type RevenueCatWebhookDeps } from "./handler.ts";
import {
  fetchProductStoreIdentifier,
  fetchSubscriptions,
  RevenueCatUnavailable,
  searchPurchases,
  timingSafeEqual,
} from "../_shared/revenuecat/client.ts";

const REF = "8b6a2c1e-3f4d-4a5b-9c8d-7e6f5a4b3c2d";
const AUTH = "Bearer test-webhook-auth-value";

function harness(over: Partial<RevenueCatWebhookDeps> = {}) {
  const seen = new Set<string>();
  const calls: string[] = [];
  const deps: RevenueCatWebhookDeps = {
    expectedAuth: AUTH,
    ingest(id, payload) {
      calls.push(`ingest:${id}:${JSON.stringify(payload).includes("subscriber_attributes")}`);
      if (seen.has(id)) return Promise.resolve(null);
      seen.add(id);
      return Promise.resolve(7);
    },
    markProcessed(_row, note) {
      calls.push(`processed:${note ?? ""}`);
      return Promise.resolve();
    },
    resolveCustomer: (id) => Promise.resolve(id === REF ? "user-1" : null),
    fetchSubscriptions: () => Promise.resolve([{ gives_access: true, status: "active", extra: "dropped" }]),
    apply(ref, subs, eventId) {
      calls.push(`apply:${ref}:${JSON.stringify(subs)}:${eventId}`);
      return Promise.resolve("vip");
    },
    searchPurchases: () => Promise.resolve([]),
    // RevenueCat's product ids (the purchase's `product_id`) to the store's.
    productStoreIdentifier: (id) =>
      Promise.resolve(
        ({ prodc17b09a4a9: "meet_boost_45", prod_vip: "meet_vip_weekly_699" } as Record<string, string>)[id] ?? null,
      ),
    applyBoost(ref, purchase, eventId) {
      calls.push(`boost:${ref}:${purchase.id}:${purchase.product_id}:${purchase.status}:${eventId}`);
      return Promise.resolve("credited");
    },
    log: () => {},
    ...over,
  };
  const handler = createRevenueCatWebhookHandler(deps);
  const post = (body: unknown, auth: string | null = AUTH) =>
    handler(
      new Request("http://x/revenuecat-webhook", {
        method: "POST",
        headers: auth ? { authorization: auth } : {},
        body: JSON.stringify(body),
      }),
    );
  return { post, calls };
}

const ev = (over: Record<string, unknown> = {}) => ({
  api_version: "1.0",
  event: {
    id: "evt-1",
    type: "INITIAL_PURCHASE",
    app_user_id: REF,
    subscriber_attributes: { $email: { value: "a@b.c" } },
    ...over,
  },
});

Deno.test("refuses everything when the auth value is not configured", async () => {
  const { post, calls } = harness({ expectedAuth: null });
  assertEquals((await post(ev())).status, 503);
  assertEquals(calls, []);
});

Deno.test("a wrong or missing Authorization header is refused and nothing is stored", async () => {
  const { post, calls } = harness();
  assertEquals((await post(ev(), "Bearer wrong")).status, 401);
  assertEquals((await post(ev(), null)).status, 401);
  assertEquals(calls, []);
});

Deno.test("re-reads RevenueCat and applies only the fields we keep; attributes are not stored", async () => {
  const { post, calls } = harness();
  assertEquals((await post(ev())).status, 200);
  assertEquals(calls[0], "ingest:evt-1:false");
  assertEquals(
    calls[1],
    `apply:${REF}:[{"gives_access":true,"status":"active","store":null,"product_id":null,"environment":null,` +
      `"auto_renewal_status":null,"current_period_ends_at":null,"entitlements":[]}]:evt-1`,
  );
  assertEquals(calls[2], "processed:");
});

Deno.test("a replayed event is acknowledged and not applied twice", async () => {
  const { post, calls } = harness();
  await post(ev());
  assertEquals((await post(ev())).status, 200);
  assertEquals(calls.filter((c) => c.startsWith("apply")).length, 1);
});

Deno.test("TEST events and unknown customers are acknowledged and change nothing", async () => {
  const t = harness();
  assertEquals((await t.post(ev({ type: "TEST" }))).status, 200);
  assertEquals(t.calls.at(-1), "processed:test_event");
  const u = harness();
  assertEquals((await u.post(ev({ app_user_id: "$RCAnonymousID:abc" }))).status, 200);
  assertEquals(u.calls.at(-1), "processed:unknown_customer");
  assertEquals(u.calls.some((c) => c.startsWith("apply")), false);
});

Deno.test("an alias or transfer target we minted is enough", async () => {
  const { post, calls } = harness();
  await post(ev({ app_user_id: "$RCAnonymousID:abc", type: "TRANSFER", transferred_to: [REF] }));
  assertEquals(calls.some((c) => c.startsWith(`apply:${REF}`)), true);
});

Deno.test("a RevenueCat outage answers 500 and leaves the event unprocessed for the retry", async () => {
  const { post, calls } = harness({ fetchSubscriptions: () => Promise.reject(new RevenueCatUnavailable(503)) });
  assertEquals((await post(ev())).status, 500);
  assertEquals(calls.some((c) => c.startsWith("processed")), false);
});

Deno.test("a malformed body or event id is a 400", async () => {
  const { post } = harness();
  assertEquals((await post({ nope: true })).status, 400);
  assertEquals((await post(ev({ id: "bad id with spaces" }))).status, 400);
});

Deno.test("a body over 64 KiB is refused with 413 and nothing is stored; the auth check still comes first", async () => {
  const { post, calls } = harness();
  const big = ev({ padding: "x".repeat(70_000) });
  assertEquals((await post(big)).status, 413);
  assertEquals(calls, []);
  assertEquals((await post(big, "Bearer wrong")).status, 401);
});

Deno.test("fetchSubscriptions: 404 is an empty list, errors carry the status, pages are followed", async () => {
  const cfg = { projectId: "proj1", secretKey: "sk_test", baseUrl: "https://api.example" };
  const urls: string[] = [];
  const pages = [
    { items: [{ id: "a" }], next_page: "/v2/projects/proj1/customers/c/subscriptions?starting_after=a" },
    { items: [{ id: "b" }], next_page: null },
  ];
  const got = await fetchSubscriptions(cfg, "c", (u, init) => {
    urls.push(u);
    assertEquals((init?.headers as Record<string, string>).authorization, "Bearer sk_test");
    return Promise.resolve(Response.json(pages.shift()));
  });
  assertEquals(got, [{ id: "a" }, { id: "b" }]);
  assertEquals(urls[0], "https://api.example/v2/projects/proj1/customers/c/subscriptions?limit=50");
  assertEquals(await fetchSubscriptions(cfg, "c", () => Promise.resolve(new Response("", { status: 404 }))), []);
  let status = 0;
  try {
    await fetchSubscriptions(cfg, "c", () => Promise.resolve(new Response("", { status: 429 })));
  } catch (e) {
    status = (e as RevenueCatUnavailable).status;
  }
  assertEquals(status, 429);
});

Deno.test("fetchSubscriptions does not follow a next_page off the API", async () => {
  const cfg = { projectId: "p", secretKey: "k", baseUrl: "https://api.example" };
  let n = 0;
  await fetchSubscriptions(cfg, "c", () => {
    n++;
    return Promise.resolve(Response.json({ items: [], next_page: "https://evil.example/v2/x" }));
  });
  assertEquals(n, 1);
});

Deno.test("timingSafeEqual", () => {
  assertEquals(timingSafeEqual("abc", "abc"), true);
  assertEquals(timingSafeEqual("abc", "abd"), false);
  assertEquals(timingSafeEqual("abc", "abcd"), false);
});

// Paid boosts (ADR-0047).
const PURCHASE = {
  object: "purchase",
  id: "rc-purchase-1",
  customer_id: REF,
  original_customer_id: REF,
  product_id: "prodc17b09a4a9", // RevenueCat's own id, as API v2 returns it
  purchased_at: 1765280000000,
  quantity: 1,
  status: "owned",
  environment: "sandbox",
  store: "play_store",
  store_purchase_identifier: "GPA.1234-5678-9012-34567",
  revenue_in_usd: { currency: "USD", gross: 1.45, tax: 0, proceeds: 1.23 },
};

Deno.test("NON_RENEWING_PURCHASE looks the transaction up and credits RevenueCat's record, not the event", async () => {
  const asked: string[] = [];
  const { post, calls } = harness({
    searchPurchases: (tx) => {
      asked.push(tx);
      return Promise.resolve([PURCHASE]);
    },
  });
  const res = await post(ev({
    type: "NON_RENEWING_PURCHASE",
    transaction_id: "GPA.1234-5678-9012-34567",
    product_id: "meet_boost_60", // the body's claim is never used
    price: 99,
  }));
  assertEquals(res.status, 200);
  assertEquals(asked, ["GPA.1234-5678-9012-34567"]);
  assertEquals(calls.filter((c) => c.startsWith("boost:")), [`boost:${REF}:rc-purchase-1:meet_boost_45:owned:evt-1`]);
  assertEquals(calls.at(-1), "processed:");
});

Deno.test("a purchase RevenueCat cannot find yet answers 500 so the retry looks again", async () => {
  const { post, calls } = harness();
  const res = await post(ev({ type: "NON_RENEWING_PURCHASE", transaction_id: "GPA.1" }));
  assertEquals(res.status, 500);
  assertEquals(calls.some((c) => c.startsWith("processed")), false);
});

Deno.test("a CANCELLATION applies the refunded record; one with no purchase behind it is a subscription's", async () => {
  const refunded = harness({ searchPurchases: () => Promise.resolve([{ ...PURCHASE, status: "refunded" }]) });
  assertEquals((await refunded.post(ev({ type: "CANCELLATION", transaction_id: "GPA.1" }))).status, 200);
  assertEquals(refunded.calls.some((c) => c.endsWith(":refunded:evt-1")), true);
  const sub = harness();
  assertEquals((await sub.post(ev({ type: "CANCELLATION", transaction_id: "GPA.2" }))).status, 200);
  assertEquals(sub.calls.at(-1), "processed:");
});

Deno.test("other event types never search purchases", async () => {
  let searched = 0;
  const { post } = harness({
    searchPurchases: () => {
      searched++;
      return Promise.resolve([PURCHASE]);
    },
  });
  await post(ev({ type: "RENEWAL", transaction_id: "GPA.1" }));
  await post(ev({ id: "evt-2", type: "NON_RENEWING_PURCHASE" })); // no transaction id
  assertEquals(searched, 0);
});

Deno.test("a purchase belonging to a customer we never minted is not credited to the event's customer", async () => {
  const { post, calls } = harness({
    searchPurchases: () =>
      Promise.resolve([{ ...PURCHASE, customer_id: "$RCAnonymousID:x", original_customer_id: "$RCAnonymousID:x" }]),
  });
  assertEquals((await post(ev({ type: "NON_RENEWING_PURCHASE", transaction_id: "GPA.1" }))).status, 200);
  assertEquals(calls.some((c) => c.startsWith("boost:")), false);
});

Deno.test("a purchases API outage answers 500", async () => {
  const { post } = harness({ searchPurchases: () => Promise.reject(new RevenueCatUnavailable(503)) });
  assertEquals((await post(ev({ type: "NON_RENEWING_PURCHASE", transaction_id: "GPA.1" }))).status, 500);
});

Deno.test("searchPurchases: the search path, encoded; 404 is empty; a bad id is never sent", async () => {
  const cfg = { projectId: "proj1", secretKey: "sk_test", baseUrl: "https://api.example" };
  const urls: string[] = [];
  const got = await searchPurchases(cfg, "GPA.1234-5678+9", (u) => {
    urls.push(u);
    return Promise.resolve(Response.json({ object: "list", items: [{ id: "p" }] }));
  });
  assertEquals(got, [{ id: "p" }]);
  assertEquals(urls, ["https://api.example/v2/projects/proj1/purchases?store_purchase_identifier=GPA.1234-5678%2B9"]);
  assertEquals(await searchPurchases(cfg, "x", () => Promise.resolve(new Response("", { status: 404 }))), []);
  let n = 0;
  assertEquals(
    await searchPurchases(cfg, "has space", () => {
      n++;
      return Promise.resolve(Response.json({}));
    }),
    [],
  );
  assertEquals(n, 0);
});

// The purchase's product_id is RevenueCat's own id (staging, 2026-12-09); the store id comes from
// RevenueCat's product record, never from the event body.
Deno.test("the minutes are mapped from the product's store identifier, looked up once per product", async () => {
  const lookups: string[] = [];
  const { post, calls } = harness({
    searchPurchases: () => Promise.resolve([PURCHASE, { ...PURCHASE, id: "rc-purchase-2" }]),
    productStoreIdentifier: (id) => {
      lookups.push(id);
      return Promise.resolve(id === "prodc17b09a4a9" ? "meet_boost_45" : null);
    },
  });
  const res = await post(ev({ type: "NON_RENEWING_PURCHASE", transaction_id: "GPA.1", product_id: "meet_boost_60" }));
  assertEquals(res.status, 200);
  assertEquals(lookups, ["prodc17b09a4a9"]);
  assertEquals(calls.filter((c) => c.startsWith("boost:")), [
    `boost:${REF}:rc-purchase-1:meet_boost_45:owned:evt-1`,
    `boost:${REF}:rc-purchase-2:meet_boost_45:owned:evt-1`,
  ]);
});

Deno.test("a product lookup that fails answers 500, and applies nothing", async () => {
  const { post, calls } = harness({
    searchPurchases: () => Promise.resolve([PURCHASE]),
    productStoreIdentifier: () => Promise.reject(new RevenueCatUnavailable(429)),
  });
  assertEquals((await post(ev({ type: "NON_RENEWING_PURCHASE", transaction_id: "GPA.1" }))).status, 500);
  assertEquals(calls.some((c) => c.startsWith("boost:") || c.startsWith("processed")), false);
});

Deno.test("a product RevenueCat does not know is not applied, whatever the event says", async () => {
  const { post, calls } = harness({
    searchPurchases: () => Promise.resolve([{ ...PURCHASE, product_id: "prod_gone" }]),
  });
  const res = await post(ev({ type: "NON_RENEWING_PURCHASE", transaction_id: "GPA.1", product_id: "meet_boost_30" }));
  assertEquals(res.status, 200);
  assertEquals(calls.some((c) => c.startsWith("boost:")), false);
});

Deno.test("no product lookup configured answers 500", async () => {
  const { post } = harness({ productStoreIdentifier: null });
  assertEquals((await post(ev({ type: "NON_RENEWING_PURCHASE", transaction_id: "GPA.1" }))).status, 500);
});

Deno.test("fetchProductStoreIdentifier: the product path, store_identifier, 404 null, errors throw", async () => {
  const cfg = { projectId: "proj1", secretKey: "sk_test", baseUrl: "https://api.example" };
  const urls: string[] = [];
  const got = await fetchProductStoreIdentifier(cfg, "prodc17b09a4a9", (u, init) => {
    urls.push(u);
    assertEquals((init?.headers as Record<string, string>).authorization, "Bearer sk_test");
    return Promise.resolve(Response.json({
      object: "product",
      id: "prodc17b09a4a9",
      store_identifier: "meet_boost_30",
      type: "consumable",
    }));
  });
  assertEquals(got, "meet_boost_30");
  assertEquals(urls, ["https://api.example/v2/projects/proj1/products/prodc17b09a4a9"]);
  assertEquals(
    await fetchProductStoreIdentifier(cfg, "p", () => Promise.resolve(new Response("", { status: 404 }))),
    null,
  );
  assertEquals(
    await fetchProductStoreIdentifier(cfg, "p", () => Promise.resolve(Response.json({ store_identifier: "" }))),
    null,
  );
  let status = 0;
  try {
    await fetchProductStoreIdentifier(cfg, "p", () => Promise.resolve(new Response("", { status: 403 })));
  } catch (e) {
    status = (e as RevenueCatUnavailable).status;
  }
  assertEquals(status, 403, "a key without project_configuration:products:read is an outage, not a 'no'");
  let called = 0;
  assertEquals(
    await fetchProductStoreIdentifier(cfg, "bad id", () => {
      called++;
      return Promise.resolve(Response.json({}));
    }),
    null,
  );
  assertEquals(called, 0);
});
