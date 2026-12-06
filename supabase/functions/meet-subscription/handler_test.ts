import { assertEquals } from "@std/assert";
import { createMeetSubscriptionHandler, type MeetSubscriptionDeps, THROTTLE_MS } from "./handler.ts";

const NOW = Date.UTC(2026, 11, 6, 12, 0, 0);
const VIP = { is_vip: true, status: "active", store: "play_store", will_renew: true };

function harness(over: Partial<MeetSubscriptionDeps> = {}) {
  const calls: string[] = [];
  const handler = createMeetSubscriptionHandler({
    customerRef: () => Promise.resolve("ref-1"),
    lastCheckedAt: () => Promise.resolve(null),
    current: () => Promise.resolve(VIP),
    fetchSubscriptions: (ref) => {
      calls.push(`fetch:${ref}`);
      return Promise.resolve([{ gives_access: true }]);
    },
    apply: (ref) => {
      calls.push(`apply:${ref}`);
      return Promise.resolve("vip");
    },
    now: () => NOW,
    log: () => {},
    ...over,
  });
  const post = (body: unknown) =>
    handler(new Request("http://x/meet-subscription", { method: "POST", body: JSON.stringify(body) }));
  return { post, calls };
}

Deno.test("sync asks RevenueCat, applies, and returns the caller's state", async () => {
  const { post, calls } = harness();
  const res = await post({ action: "sync" });
  assertEquals(res.status, 200);
  assertEquals(await res.json(), VIP);
  assertEquals(calls, ["fetch:ref-1", "apply:ref-1"]);
});

Deno.test("a sync inside the throttle window returns stored state without calling RevenueCat", async () => {
  const { post, calls } = harness({ lastCheckedAt: () => Promise.resolve(new Date(NOW - THROTTLE_MS + 1)) });
  assertEquals((await post({ action: "sync" })).status, 200);
  assertEquals(calls, []);
});

Deno.test("no RevenueCat configuration or an outage is ERR_SUBSCRIPTIONS_UNAVAILABLE", async () => {
  const a = await harness({ fetchSubscriptions: null }).post({ action: "sync" });
  assertEquals(a.status, 503);
  assertEquals((await a.json()).error.code, "ERR_SUBSCRIPTIONS_UNAVAILABLE");
  const b = await harness({ fetchSubscriptions: () => Promise.reject(new Error("down")) }).post({ action: "sync" });
  assertEquals(b.status, 503);
});

Deno.test("anything but action sync is refused; the body cannot name a customer", async () => {
  const { post, calls } = harness();
  assertEquals((await post({ action: "grant" })).status, 400);
  assertEquals((await post({ action: "sync", customer_ref: "someone-else" })).status, 200);
  assertEquals(calls, ["fetch:ref-1", "apply:ref-1"]);
});
