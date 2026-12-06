import { assertEquals } from "@std/assert";
import { createRevenueCatWebhookHandler, type RevenueCatWebhookDeps } from "./handler.ts";
import { fetchSubscriptions, RevenueCatUnavailable, timingSafeEqual } from "../_shared/revenuecat/client.ts";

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
