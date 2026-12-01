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
});
