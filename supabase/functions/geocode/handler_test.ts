import { assertEquals } from "@std/assert";
import { withBrowserCors } from "../_shared/http.ts";
import { createGeocodeHandler, pickAddress } from "./handler.ts";

function harness(
  answer: () => Promise<Response>,
  apiKey: string | null = "test-key",
  allow: () => Promise<boolean> = () => Promise.resolve(true),
) {
  const urls: string[] = [];
  const events: string[] = [];
  const handler = createGeocodeHandler({
    apiKey,
    allow,
    fetch(url) {
      urls.push(url);
      return answer();
    },
    log: (_level, event, fields) => events.push(`${event}${fields ? JSON.stringify(fields) : ""}`),
  });
  const post = (body: unknown) =>
    handler(new Request("http://x/geocode", { method: "POST", body: JSON.stringify(body) }));
  return { post, urls, events };
}

const google = (body: unknown, status = 200) => () => Promise.resolve(new Response(JSON.stringify(body), { status }));

const LEKKI = {
  status: "OK",
  results: [
    { formatted_address: "8Q9X+2C Lekki, Nigeria", types: ["plus_code"] },
    {
      formatted_address: "12 Admiralty Way, Lekki Phase 1, Lagos, Nigeria",
      types: ["street_address"],
      address_components: [{ long_name: "Nigeria", types: ["country", "political"] }],
    },
  ],
};

Deno.test("an address, without the plus code result and without the country", async () => {
  const { post, urls } = harness(google(LEKKI));
  const res = await post({ lat: 6.4459, lng: 3.475, language: "pcm" });
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { label: "12 Admiralty Way, Lekki Phase 1, Lagos" });
  const sent = new URL(urls[0]);
  assertEquals(sent.origin + sent.pathname, "https://maps.googleapis.com/maps/api/geocode/json");
  assertEquals(sent.searchParams.get("latlng"), "6.445900,3.475000");
  assertEquals(sent.searchParams.get("language"), "pcm");
  assertEquals(sent.searchParams.get("key"), "test-key");
});

Deno.test("no key: 503 before Google is called", async () => {
  const { post, urls } = harness(google(LEKKI), null);
  const res = await post({ lat: 6.4, lng: 3.4 });
  assertEquals(res.status, 503);
  assertEquals(await res.json(), { error: { code: "ERR_FEATURE_UNAVAILABLE" } });
  assertEquals(urls.length, 0);
});

Deno.test("past the hourly allowance: 429 and Google is not called", async () => {
  const { post, urls } = harness(google(LEKKI), "test-key", () => Promise.resolve(false));
  const res = await post({ lat: 6.4, lng: 3.4 });
  assertEquals(res.status, 429);
  assertEquals(await res.json(), { error: { code: "ERR_RATE_LIMITED" } });
  assertEquals(urls.length, 0);
});

Deno.test("an allowance that cannot be checked is unavailable, never unmetered", async () => {
  const { post, urls } = harness(google(LEKKI), "test-key", () => Promise.reject(new Error("db")));
  const res = await post({ lat: 6.4, lng: 3.4 });
  assertEquals(res.status, 503);
  assertEquals(urls.length, 0);
});

Deno.test("no key: the allowance is not spent", async () => {
  let spent = 0;
  const { post } = harness(google(LEKKI), null, () => {
    spent++;
    return Promise.resolve(true);
  });
  await post({ lat: 6.4, lng: 3.4 });
  assertEquals(spent, 0);
});

Deno.test("a position off the planet or not a number is refused", async () => {
  const { post, urls } = harness(google(LEKKI));
  for (const body of [{ lat: 91, lng: 0 }, { lat: 0, lng: -181 }, { lat: "6.4", lng: 3.4 }, {}]) {
    assertEquals((await post(body)).status, 400);
  }
  assertEquals(urls.length, 0);
});

Deno.test("an unexpected language falls back to English", async () => {
  const { post, urls } = harness(google(LEKKI));
  await post({ lat: 6.4, lng: 3.4, language: "en&key=other" });
  assertEquals(new URL(urls[0]).searchParams.get("language"), "en");
});

Deno.test("nowhere with an address is a null label, not an error", async () => {
  const { post } = harness(google({ status: "ZERO_RESULTS", results: [] }));
  const res = await post({ lat: 0, lng: 0 });
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { label: null });
});

Deno.test("a refused key or an outage is unavailable, and the position is never logged", async () => {
  for (
    const [answer, status] of [
      [google({ status: "REQUEST_DENIED" }), 503],
      [google({ status: "OVER_QUERY_LIMIT" }), 502],
      [google({}, 500), 502],
      [() => Promise.reject(new TypeError("network")), 502],
    ] as const
  ) {
    const { post, events } = harness(answer);
    const res = await post({ lat: 6.4459, lng: 3.475 });
    assertEquals(res.status, status);
    assertEquals((await res.json()).error.code, "ERR_FEATURE_UNAVAILABLE");
    assertEquals(events.some((e) => e.includes("6.44") || e.includes("3.47")), false);
  }
});

Deno.test("only POST", async () => {
  const handler = createGeocodeHandler({
    apiKey: "k",
    allow: () => Promise.resolve(true),
    fetch: google(LEKKI),
    log: () => {},
  });
  assertEquals((await handler(new Request("http://x/geocode"))).status, 405);
});

Deno.test("pickAddress keeps a short label and drops a leading plus code", () => {
  assertEquals(pickAddress([]), null);
  assertEquals(pickAddress([{ formatted_address: "6PHG+2C, Kigali, Rwanda" }]), "Kigali, Rwanda");
  assertEquals(pickAddress([{ formatted_address: "x".repeat(300) }])?.length, 200);
});

Deno.test("CORS headers on every answer, the preflight and our own failure included", async () => {
  const failing = () => Promise.resolve(new Response(null, { status: 500 }));
  for (const method of ["OPTIONS", "POST"]) {
    const res = await withBrowserCors(new Request("http://x/geocode", { method }), failing);
    assertEquals(res.status, method === "OPTIONS" ? 204 : 500);
    assertEquals(res.headers.get("access-control-allow-origin"), "*");
    assertEquals(res.headers.get("access-control-allow-methods"), "POST, OPTIONS");
    assertEquals(res.headers.get("access-control-expose-headers"), "x-request-id");
  }
});

Deno.test("a body over the cap is refused before the allowance is spent", async () => {
  let spent = false;
  const handler = createGeocodeHandler({
    apiKey: "k",
    allow: () => {
      spent = true;
      return Promise.resolve(true);
    },
    fetch: () => Promise.reject(new Error("not called")),
    log: () => {},
  });
  const res = await handler(
    new Request("http://x/geocode", {
      method: "POST",
      body: JSON.stringify({ lat: 6, lng: 3, pad: "x".repeat(20_000) }),
    }),
  );
  assertEquals(res.status, 413);
  assertEquals(spent, false);
});
