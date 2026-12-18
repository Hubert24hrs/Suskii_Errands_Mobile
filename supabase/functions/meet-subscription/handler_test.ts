import { assertEquals } from "@std/assert";
import { createMeetSubscriptionHandler, type MeetSubscriptionDeps } from "./handler.ts";

const START = Date.UTC(2026, 11, 8, 12, 0, 0);
const VIP = { is_vip: true, status: "active", store: "play_store", will_renew: true };
const NONE = { is_vip: false, status: null, store: null, will_renew: null };

/** `gateway_meet_claim_sync` as the database answers it: one claim in any ten seconds. */
function slot(clock: { now: number }) {
  let last: number | null = null;
  return () => {
    if (last !== null && clock.now - last < 10_000) return Promise.resolve(null);
    last = clock.now;
    return Promise.resolve("ref-1");
  };
}

function harness(over: Partial<MeetSubscriptionDeps> = {}) {
  const calls: string[] = [];
  const deps: MeetSubscriptionDeps = {
    claimSync: () => Promise.resolve("ref-1"),
    current: () => Promise.resolve(VIP),
    fetchSubscriptions: () => Promise.resolve([{ gives_access: true }]),
    apply: () => Promise.resolve("vip"),
    log: () => {},
    ...over,
  };
  const fetchImpl = deps.fetchSubscriptions;
  const handler = createMeetSubscriptionHandler({
    ...deps,
    claimSync: () => {
      calls.push("claim");
      return deps.claimSync();
    },
    fetchSubscriptions: fetchImpl && ((ref) => {
      calls.push(`fetch:${ref}`);
      return fetchImpl(ref);
    }),
    apply: (ref, subscriptions) => {
      calls.push(`apply:${ref}`);
      return deps.apply(ref, subscriptions);
    },
  });
  const post = (body: unknown) =>
    handler(new Request("http://x/meet-subscription", { method: "POST", body: JSON.stringify(body) }));
  const fetches = () => calls.filter((c) => c.startsWith("fetch:")).length;
  return { post, calls, fetches };
}

Deno.test("sync claims the slot, asks RevenueCat, applies, and returns the caller's state", async () => {
  const { post, calls } = harness();
  const res = await post({ action: "sync" });
  assertEquals(res.status, 200);
  assertEquals(await res.json(), VIP);
  assertEquals(calls, ["claim", "fetch:ref-1", "apply:ref-1"]);
});

Deno.test("a sync inside the window returns stored state without calling RevenueCat", async () => {
  const { post, calls } = harness({ claimSync: () => Promise.resolve(null) });
  const res = await post({ action: "sync" });
  assertEquals(res.status, 200);
  assertEquals(await res.json(), VIP);
  assertEquals(calls, ["claim"]);
});

Deno.test("a member RevenueCat lists nothing for is throttled like everyone else", async () => {
  // The throttle used to read the member's newest subscription row, and this member has none.
  const clock = { now: START };
  const { post, fetches } = harness({
    claimSync: slot(clock),
    current: () => Promise.resolve(NONE),
    fetchSubscriptions: () => Promise.resolve([]),
    apply: () => Promise.resolve("none"),
  });
  assertEquals((await post({ action: "sync" })).status, 200);
  clock.now += 9_999;
  const again = await post({ action: "sync" });
  assertEquals(again.status, 200);
  assertEquals(await again.json(), NONE);
  assertEquals(fetches(), 1);
  clock.now += 1;
  assertEquals((await post({ action: "sync" })).status, 200);
  assertEquals(fetches(), 2);
});

Deno.test("parallel syncs make one call to RevenueCat", async () => {
  const clock = { now: START };
  const claim = slot(clock);
  const { promise: allClaimed, resolve } = Promise.withResolvers<void>();
  let claims = 0;
  const { post, fetches } = harness({
    // RevenueCat answers only after every request has claimed, so all three are in flight at once.
    claimSync: () => {
      if (++claims === 3) resolve();
      return claim();
    },
    fetchSubscriptions: async () => {
      await allClaimed;
      return [];
    },
  });
  const responses = await Promise.all([1, 2, 3].map(() => post({ action: "sync" })));
  assertEquals(responses.map((r) => r.status), [200, 200, 200]);
  assertEquals(fetches(), 1);
});

Deno.test("a failed sync spends the slot too, so an outage is not retried in a loop", async () => {
  const clock = { now: START };
  const { post, fetches } = harness({
    claimSync: slot(clock),
    fetchSubscriptions: () => Promise.reject(new Error("revenuecat 429")),
  });
  assertEquals((await post({ action: "sync" })).status, 503);
  clock.now += 5_000;
  assertEquals((await post({ action: "sync" })).status, 200);
  assertEquals(fetches(), 1);
});

Deno.test("no RevenueCat configuration or an outage is ERR_SUBSCRIPTIONS_UNAVAILABLE", async () => {
  const unconfigured = harness({ fetchSubscriptions: null });
  const a = await unconfigured.post({ action: "sync" });
  assertEquals(a.status, 503);
  assertEquals((await a.json()).error.code, "ERR_SUBSCRIPTIONS_UNAVAILABLE");
  assertEquals(unconfigured.calls, [], "with nothing to call, no slot is taken");
  const b = await harness({ fetchSubscriptions: () => Promise.reject(new Error("down")) }).post({ action: "sync" });
  assertEquals(b.status, 503);
});

Deno.test("anything but action sync is refused; the body cannot name a customer", async () => {
  const { post, calls } = harness();
  assertEquals((await post({ action: "grant" })).status, 400);
  assertEquals((await post(null)).status, 400);
  assertEquals((await post({ action: "sync", pad: "x".repeat(20_000) })).status, 413);
  assertEquals((await post({ action: "sync", customer_ref: "someone-else" })).status, 200);
  assertEquals(calls, ["claim", "fetch:ref-1", "apply:ref-1"]);
});

// Paid boosts (ADR-0047): `boost_sync`.
const BOOSTED = { has_perk: false, active_until: "2026-12-09T13:00:00Z", paid_enabled: true };
const purchase = (over: Record<string, unknown> = {}) => ({
  id: "rc-p-1",
  customer_id: "ref-1",
  original_customer_id: "ref-1",
  product_id: "prodc17b09a4a9",
  status: "owned",
  store: "play_store",
  store_purchase_identifier: "GPA.1",
  ...over,
});

function boostHarness(over: Partial<MeetSubscriptionDeps> = {}) {
  const applied: string[] = [];
  const searched: string[] = [];
  const h = harness({
    searchPurchases: (tx) => {
      searched.push(tx);
      return Promise.resolve([purchase()]);
    },
    applyBoost: (ref, p) => {
      applied.push(`${ref}:${p.id}:${p.product_id}`);
      return Promise.resolve("credited");
    },
    productStoreIdentifier: (id) => Promise.resolve(id === "prodc17b09a4a9" ? "meet_boost_30" : null),
    boostStatus: () => Promise.resolve(BOOSTED),
    ...over,
  });
  return { ...h, applied, searched };
}

Deno.test("boost_sync credits RevenueCat's record of the caller's transaction and answers the boost state", async () => {
  const { post, applied, searched } = boostHarness();
  const res = await post({ action: "boost_sync", transaction_id: "GPA.1", minutes: 240 });
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { outcome: "credited", boost: BOOSTED });
  assertEquals(searched, ["GPA.1"]);
  assertEquals(applied, ["ref-1:rc-p-1:meet_boost_30"]);
});

Deno.test("boost_sync never credits somebody else's purchase to the caller", async () => {
  const { post, applied } = boostHarness({
    searchPurchases: () => Promise.resolve([purchase({ customer_id: "ref-2", original_customer_id: "ref-2" })]),
  });
  const res = await post({ action: "boost_sync", transaction_id: "GPA.1" });
  assertEquals(await res.json(), { outcome: "pending", boost: BOOSTED });
  assertEquals(applied, []);
});

Deno.test("boost_sync inside the window, or before RevenueCat has the purchase, is pending", async () => {
  const throttled = boostHarness({ claimSync: () => Promise.resolve(null) });
  assertEquals(await (await throttled.post({ action: "boost_sync", transaction_id: "GPA.1" })).json(), {
    outcome: "pending",
    boost: BOOSTED,
  });
  assertEquals(throttled.searched, []);
  const early = boostHarness({ searchPurchases: () => Promise.resolve([]) });
  assertEquals((await (await early.post({ action: "boost_sync", transaction_id: "GPA.1" })).json()).outcome, "pending");
});

Deno.test("boost_sync refuses a missing or malformed transaction id and reports an outage", async () => {
  const { post, calls } = boostHarness();
  assertEquals((await post({ action: "boost_sync" })).status, 400);
  assertEquals((await post({ action: "boost_sync", transaction_id: "a b" })).status, 400);
  assertEquals(calls, [], "nothing is claimed for a bad request");
  const unconfigured = boostHarness({ searchPurchases: null });
  assertEquals((await unconfigured.post({ action: "boost_sync", transaction_id: "GPA.1" })).status, 503);
  const down = boostHarness({ searchPurchases: () => Promise.reject(new Error("revenuecat 503")) });
  assertEquals((await down.post({ action: "boost_sync", transaction_id: "GPA.1" })).status, 503);
});

Deno.test("boost_sync maps RevenueCat's product id to the store's; a failed lookup is unavailable", async () => {
  const unknown = boostHarness({ productStoreIdentifier: () => Promise.resolve(null) });
  assertEquals(
    (await (await unknown.post({ action: "boost_sync", transaction_id: "GPA.1" })).json()).outcome,
    "pending",
  );
  assertEquals(unknown.applied, []);
  const down = boostHarness({ productStoreIdentifier: () => Promise.reject(new Error("revenuecat 429")) });
  const res = await down.post({ action: "boost_sync", transaction_id: "GPA.1" });
  assertEquals(res.status, 503);
  assertEquals((await res.json()).error.code, "ERR_SUBSCRIPTIONS_UNAVAILABLE");
  assertEquals(down.applied, []);
  const none = boostHarness({ productStoreIdentifier: null });
  assertEquals((await none.post({ action: "boost_sync", transaction_id: "GPA.1" })).status, 503);
});
