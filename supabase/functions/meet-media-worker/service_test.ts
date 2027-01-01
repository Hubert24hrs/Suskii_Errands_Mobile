import { assert, assertEquals, assertRejects } from "@std/assert";
import { CallFailed, type Ingested, RUN_BUDGET_MS } from "./handler.ts";
import { CALL_LIMIT_MS, connect } from "./service.ts";

const env = { url: "https://project.example.test", secretKeys: { default: "test-key" } };

/** Supabase, as one answer to whatever is asked. */
function answering(answer: (signal: AbortSignal) => Response | Promise<Response>) {
  const asked: string[] = [];
  const fetchFn = (input: string | URL | Request, init?: RequestInit) => {
    asked.push(`${init?.method ?? "GET"} ${new URL(String(input)).pathname}`);
    return Promise.resolve(answer(init!.signal!));
  };
  return { asked, fetch: fetchFn as typeof fetch };
}

const ITEM: Ingested = {
  kind: "photo",
  id: "33333333-3333-4333-8333-333333333333",
  mediaPath: "a.jpg",
  thumbPath: "b.jpg",
  sha256: "0".repeat(64),
  width: 1080,
  height: 1350,
  mime: "image/jpeg",
  scan: { reason: "refused" },
};
type Service = ReturnType<typeof connect>;
/** Every call the worker makes: its name in a log, and the call. */
const CALLS: Record<keyof Service, [string, (s: Service) => Promise<unknown>]> = {
  claim: ["gateway_claim_outbox", (s) => s.claim(["meet_media"], 10)],
  complete: ["gateway_complete_outbox", (s) => s.complete(9)],
  fail: ["gateway_fail_outbox", (s) => s.fail(9, "WHY", true)],
  unanswered: ["gateway_meet_media_unanswered", (s) => s.unanswered(9)],
  download: ["download", (s) => s.download("meet-inbox", "a/b.jpg")],
  upload: ["upload", (s) => s.upload("meet-media", "a/p/b.jpg", new Uint8Array(3), "image/jpeg")],
  remove: ["remove", (s) => s.remove("meet-media", ["a/p/b.jpg"])],
  waiting: ["gateway_meet_media_waiting", (s) => s.waiting("photo", ITEM.id)],
  ingested: ["gateway_meet_media_ingested", (s) => s.ingested(ITEM)],
  failed: ["gateway_meet_media_failed", (s) => s.failed("photo", ITEM.id, "corrupt")],
};

Deno.test("no call outlasts its limit, so one that hangs does not hold up the photos behind it", async () => {
  const cut = (signal: AbortSignal) =>
    new Promise<never>((_, reject) => signal.addEventListener("abort", () => reject(signal.reason)));
  // Silent from the start, and silent after the headers.
  const silent = answering(cut);
  const stalled = answering((signal) =>
    new Response(new ReadableStream({ start: (c) => void cut(signal).catch((e) => c.error(e)) }))
  );
  for (const server of [silent, stalled]) {
    for (const [name, call] of Object.values(CALLS)) {
      const started = performance.now();
      const error = await assertRejects(() => call(connect({ env, fetch: server.fetch, limitMs: 20 })), CallFailed);
      assertEquals(error.message, `${name} NO_ANSWER`);
      assert(performance.now() - started < 2_000, name);
    }
  }
  assert(CALL_LIMIT_MS < RUN_BUDGET_MS, "and the limit they have when none is given is shorter than a run");
});

Deno.test("the worker's questions and reports go where the database expects them", async () => {
  const answers: [keyof Service, unknown, unknown][] = [
    ["claim", [], []],
    ["waiting", { waiting: true, stored: false, bytes: 9 }, { waiting: true, stored: false, bytes: 9 }],
    ["waiting", { waiting: true, measure: { light: true, blur: false } }, {
      waiting: true,
      measure: { light: true, blur: false },
    }],
    ["ingested", { accepted: true }, true],
    ["ingested", { accepted: false }, false],
    ["failed", { recorded: true }, true],
    ["failed", { recorded: false }, false],
  ];
  for (const [name, answer, result] of answers) {
    const server = answering(() => Response.json(answer));
    const [rpc, call] = CALLS[name];
    assertEquals(await call(connect({ env, fetch: server.fetch })), result, name);
    assertEquals(server.asked, [`POST /rest/v1/rpc/${rpc}`]);
  }
});

Deno.test("a failed call says which call, the status and the code, and nothing of the message", async () => {
  const address = `https://project.example.test/storage/v1/object/meet-inbox/${ITEM.id}/${ITEM.id}.jpg`;
  const cases: [() => Response | Promise<Response>, string][] = [
    [() => Promise.reject(new TypeError(`error sending request for url (${address})`)), "NO_ANSWER"],
    [() => new Response(`upstream of ${address} is down`, { status: 503 }), "503"],
    [() => Response.json({ code: "22023", message: `bad ${address}` }, { status: 400 }), "400 22023"],
    [() => Response.json({ code: `see ${address}`, message: "x" }, { status: 400 }), "400"],
  ];
  for (const [answer, detail] of cases) {
    for (const [name, call] of Object.values(CALLS)) {
      const error = await assertRejects(() => call(connect({ env, fetch: answering(answer).fetch })), CallFailed);
      assertEquals(error.message, `${name} ${detail}`);
    }
  }
});

Deno.test("a missing upload is null, whichever way Storage says so", async () => {
  const [, download] = CALLS.download;
  const missing = [
    () => Response.json({ statusCode: "404", error: "not_found", message: "Object not found" }, { status: 400 }),
    () => new Response("", { status: 404 }),
  ];
  for (const answer of missing) {
    assertEquals(await download(connect({ env, fetch: answering(answer).fetch })), null);
  }
  const bytes = new Uint8Array([255, 216, 255]);
  assertEquals(await download(connect({ env, fetch: answering(() => new Response(bytes)).fetch })), bytes);
});
