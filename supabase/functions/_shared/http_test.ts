import { assertEquals } from "@std/assert";
import { withBrowserCors } from "./http.ts";

Deno.test("a preflight is answered without reaching the handler", async () => {
  let reached = false;
  const res = await withBrowserCors(new Request("http://x/f", { method: "OPTIONS" }), () => {
    reached = true;
    return Promise.resolve(new Response("no"));
  });
  assertEquals(res.status, 204);
  assertEquals(reached, false);
  assertEquals(res.headers.get("access-control-allow-origin"), "*");
  assertEquals(res.headers.get("access-control-allow-headers")?.includes("authorization"), true);
});

Deno.test("an answer keeps its status and body and gains the CORS headers", async () => {
  const res = await withBrowserCors(
    new Request("http://x/f", { method: "POST" }),
    () =>
      Promise.resolve(new Response('{"ok":true}', { status: 401, headers: { "content-type": "application/json" } })),
  );
  assertEquals(res.status, 401);
  assertEquals(await res.json(), { ok: true });
  assertEquals(res.headers.get("content-type"), "application/json");
  assertEquals(res.headers.get("access-control-allow-methods"), "POST, OPTIONS");
  assertEquals(res.headers.get("access-control-expose-headers"), "x-request-id");
});

Deno.test("a header an inner layer exposes stays exposed, alongside the request id", async () => {
  const res = await withBrowserCors(
    new Request("http://x/f", { method: "POST" }),
    () =>
      Promise.resolve(
        new Response(null, {
          status: 401,
          headers: { "access-control-expose-headers": "X-Supabase-Server-Error", "x-supabase-server-error": "x" },
        }),
      ),
  );
  assertEquals(res.headers.get("access-control-expose-headers"), "x-supabase-server-error, x-request-id");
});

Deno.test("the preflight allows every header Supabase's client libraries send", async () => {
  const res = await withBrowserCors(new Request("http://x/f", { method: "OPTIONS" }), () => Promise.reject());
  const allowed = (res.headers.get("access-control-allow-headers") ?? "").split(", ");
  for (const name of ["authorization", "x-client-info", "apikey", "content-type", "x-retry-count", "traceparent"]) {
    assertEquals(allowed.includes(name), true, name);
  }
});
