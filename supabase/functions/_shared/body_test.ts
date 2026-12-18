import { assertEquals, assertRejects } from "@std/assert";
import { BodyTooLargeError, readBody, readBodyBytes, readJsonObject } from "./body.ts";

function post(body: BodyInit | null, headers: HeadersInit = {}) {
  return new Request("https://x.invalid/fn", { method: "POST", body, headers });
}

/** A body streamed in chunks, with no Content-Length, as a chunked upload arrives. */
function streamed(chunks: number, size: number): ReadableStream<Uint8Array> {
  let sent = 0;
  return new ReadableStream({
    pull(controller) {
      if (sent === chunks) return controller.close();
      sent++;
      controller.enqueue(new Uint8Array(size).fill(0x61));
    },
  });
}

Deno.test("a body within the cap is read whole", async () => {
  assertEquals(await readBody(post('{"a":1}'), 16), '{"a":1}');
  assertEquals((await readBodyBytes(post(null), 16)).byteLength, 0);
});

Deno.test("a declared length over the cap is refused before anything is read", async () => {
  const req = post(streamed(1, 4), { "content-length": "1000000" });
  await assertRejects(() => readBody(req, 1024), BodyTooLargeError);
  assertEquals(req.bodyUsed, false);
});

Deno.test("a streamed body is abandoned at the first byte past the cap", async () => {
  await assertRejects(() => readBody(post(streamed(10, 1024)), 4096), BodyTooLargeError);
  assertEquals((await readBody(post(streamed(4, 1024)), 4096)).length, 4096);
});

Deno.test("a JSON object body: 413 past the cap, 400 for anything that is not an object", async () => {
  const big = await readJsonObject(post(JSON.stringify({ x: "y".repeat(20_000) })), 16 * 1024);
  assertEquals(big.ok ? 200 : big.response.status, 413);
  if (!big.ok) assertEquals(await big.response.json(), { error: { code: "ERR_INVALID_ARGUMENT" } });
  for (const body of ["not json", "null", "[1,2]", '"text"', "7"]) {
    const result = await readJsonObject(post(body), 1024);
    assertEquals(result.ok ? 200 : result.response.status, 400, body);
  }
  const good = await readJsonObject<{ a: number }>(post('{"a":1}'), 1024);
  assertEquals(good.ok ? good.value.a : 0, 1);
});
