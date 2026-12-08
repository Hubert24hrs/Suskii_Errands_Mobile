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
  assertEquals((await post({ action: "sync", customer_ref: "someone-else" })).status, 200);
  assertEquals(calls, ["claim", "fetch:ref-1", "apply:ref-1"]);
});
