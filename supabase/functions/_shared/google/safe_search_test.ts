import { assert, assertEquals } from "@std/assert";
import { decodeJwt } from "jose";
import images from "../media/testdata/images.json" with { type: "json" };
import { createSafeSearch, type Likelihood } from "./safe_search.ts";

const PROJECT = "suskii-test";
const VISION = `https://eu-vision.googleapis.com/v1/projects/${PROJECT}/locations/eu/images:annotate`;
const TOKEN_URI = "https://oauth2.example.test/token";
const MESSAGE = "Cloud Vision API has not been used in project 123456789 before";

// The only place that spells the markers: a second pair further down reads as one long real key to
// the secret scanner.
const pem = (b64: string) => `-----BEGIN PRIVATE KEY-----\n${b64}\n-----END PRIVATE KEY-----\n`;

async function privateKey(): Promise<string> {
  const pair = await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"],
  );
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  return pem(btoa(String.fromCharCode(...der)).replace(/(.{64})/g, "$1\n"));
}

const KEY = await privateKey();
const account = (extra: Record<string, unknown> = {}) =>
  JSON.stringify({
    project_id: PROJECT,
    client_email: "photo-check@suskii-test.iam.gserviceaccount.com",
    private_key: KEY,
    token_uri: TOKEN_URI,
    ...extra,
  });

const image = (name: keyof typeof images) => Uint8Array.from(atob(images[name]), (c) => c.charCodeAt(0));
const PICTURE = image("gps_exif.jpg");
const CLEAN = {
  adult: "VERY_UNLIKELY",
  spoof: "VERY_UNLIKELY",
  medical: "UNLIKELY",
  violence: "VERY_UNLIKELY",
  racy: "POSSIBLE",
} satisfies Record<string, Likelihood>;

type Sent = { url: string; headers: Headers; body: string };

/** Google, as two answers: the token endpoint's and the check's. */
function google(
  vision: (signal: AbortSignal | null | undefined) => Response | Promise<Response>,
  token: () => Response = () => Response.json({ access_token: "ya29.test", expires_in: 3600 }),
) {
  const sent: Sent[] = [];
  const fetchFn = async (input: string | URL | Request, init?: RequestInit) => {
    const url = String(input);
    sent.push({ url, headers: new Headers(init?.headers), body: await new Response(init?.body).text() });
    return url === TOKEN_URI ? token() : await vision(init?.signal);
  };
  return { fetch: fetchFn as typeof fetch, sent, asked: () => sent.filter((s) => s.url !== TOKEN_URI).length };
}

const answers = (...found: unknown[]) => () => Response.json({ responses: found });
const levels = (annotation: Record<string, unknown>) => ({ safeSearchAnnotation: annotation });
const refusal = (status: number, body: unknown) => () => Response.json(body, { status });

Deno.test("every picture goes to the EU address in one request, with a token for this one scope", async () => {
  const g = google(answers(levels(CLEAN), levels({ ...CLEAN, adult: "LIKELY" })));
  const pictures = [PICTURE, image("xmp_exif.webp")];
  const result = await createSafeSearch(account(), { fetch: g.fetch })(pictures);

  assertEquals(result, { checked: true, levels: [CLEAN, { ...CLEAN, adult: "LIKELY" }] });
  assertEquals(g.sent.map((s) => s.url), [TOKEN_URI, VISION]);
  const claims = decodeJwt(new URLSearchParams(g.sent[0].body).get("assertion")!);
  assertEquals(claims.scope, "https://www.googleapis.com/auth/cloud-vision");
  assertEquals(g.sent[1].headers.get("authorization"), "Bearer ya29.test");
  assertEquals(g.sent[1].headers.get("content-type"), "application/json");
  assertEquals(JSON.parse(g.sent[1].body), {
    requests: pictures.map((p) => ({
      image: { content: btoa(String.fromCharCode(...p)) },
      features: [{ type: "SAFE_SEARCH_DETECTION" }],
    })),
  });
});

Deno.test("the bytes sent are the bytes given, whatever their length", async () => {
  // Encoded in pieces of 3 KB: one and a bit, and exactly two.
  for (const length of [1, 2, 3, 4, 5, 256, 3073, 6144]) {
    const g = google(answers(levels(CLEAN)));
    // A part of a longer buffer, as the pictures without their metadata can be.
    const picture = Uint8Array.from({ length: length + 7 }, (_, i) => 255 - i).subarray(7);
    await createSafeSearch(account(), { fetch: g.fetch })([picture]);
    const { content } = JSON.parse(g.sent[1].body).requests[0].image;
    assertEquals(Uint8Array.from(atob(content), (c) => c.charCodeAt(0)), picture);
  }
});

Deno.test("another project can be billed", async () => {
  const g = google(answers(levels(CLEAN)));
  await createSafeSearch(account(), { project: "suskii-other", fetch: g.fetch })([PICTURE]);
  assertEquals(g.sent[1].url, VISION.replace(PROJECT, "suskii-other"));
});

Deno.test("each level is passed on as Google gave it", async () => {
  const all: Likelihood[] = ["UNKNOWN", "VERY_UNLIKELY", "UNLIKELY", "POSSIBLE", "LIKELY", "VERY_LIKELY"];
  for (const level of all) {
    const same = { adult: level, spoof: level, medical: level, violence: level, racy: level };
    const g = google(answers(levels(same)));
    assertEquals(await createSafeSearch(account(), { fetch: g.fetch })([PICTURE]), { checked: true, levels: [same] });
  }
});

Deno.test("a category Google leaves out is UNKNOWN, never clean", async () => {
  const g = google(answers(levels({ adult: "VERY_UNLIKELY" })));
  assertEquals(await createSafeSearch(account(), { fetch: g.fetch })([PICTURE]), {
    checked: true,
    levels: [{ adult: "VERY_UNLIKELY", spoof: "UNKNOWN", medical: "UNKNOWN", violence: "UNKNOWN", racy: "UNKNOWN" }],
  });
});

Deno.test("an answer this file does not understand is not checked", async () => {
  const strange: [() => Response, string][] = [
    [() => new Response("<html>"), "NOT_JSON"],
    [() => new Response(""), "NOT_JSON"],
    [() => Response.json(null), "WRONG_SHAPE"],
    [() => Response.json({}), "WRONG_SHAPE"],
    [answers(), "WRONG_SHAPE"],
    [answers(levels(CLEAN), levels(CLEAN)), "WRONG_SHAPE"],
    [answers(null), "NO_ANNOTATION"],
    [answers({}), "NO_ANNOTATION"],
    [answers({ safeSearchAnnotation: "VERY_UNLIKELY" }), "NO_ANNOTATION"],
    [answers(levels({ ...CLEAN, racy: "EXTREMELY_LIKELY" })), "STRANGE_LEVEL"],
    [answers(levels({ ...CLEAN, adult: 1 })), "STRANGE_LEVEL"],
  ];
  for (const [answer, detail] of strange) {
    const g = google(answer);
    assertEquals(
      await createSafeSearch(account(), { fetch: g.fetch })([PICTURE]),
      { checked: false, reason: "bad_answer", detail },
    );
  }
});

Deno.test("an error inside HTTP 200 is a failure, even with levels of its own beside it", async () => {
  const cases: [Record<string, unknown>, string, string][] = [
    [{ error: { code: 3, message: "Bad image data." } }, "refused", "CODE 3"],
    [{ error: { code: 7, message: MESSAGE }, ...levels(CLEAN) }, "refused", "CODE 7"],
    [{ error: { code: 14, message: "Try again" }, ...levels(CLEAN) }, "unavailable", "CODE 14"],
    [{ error: { code: 4 } }, "unavailable", "CODE 4"],
    [{ error: { code: 8 } }, "unavailable", "CODE 8"],
    [{ error: { code: 13 } }, "unavailable", "CODE 13"],
    [{ error: { message: MESSAGE } }, "refused", "CODE NaN"],
  ];
  for (const [answer, reason, detail] of cases) {
    const g = google(answers(answer));
    const result = await createSafeSearch(account(), { fetch: g.fetch })([PICTURE]);
    assertEquals(result as unknown, { checked: false, reason, detail });
  }
});

Deno.test("what Google says of one picture is kept when it could not rate the other", async () => {
  const explicit = { ...CLEAN, adult: "VERY_LIKELY", racy: "VERY_LIKELY" };
  const damaged = { error: { code: 3, message: "Bad image data." } };
  const busy = { error: { code: 14, message: "Try again" } };
  const refused = { checked: false, reason: "refused", detail: "CODE 3" };
  const unavailable = { checked: false, reason: "unavailable", detail: "CODE 14" };
  const cases: [unknown[], unknown][] = [
    [[levels(explicit), damaged], { ...refused, levels: [explicit, null] }],
    [[damaged, levels(explicit)], { ...refused, levels: [null, explicit] }],
    [[levels(CLEAN), {}], { checked: false, reason: "bad_answer", detail: "NO_ANNOTATION", levels: [CLEAN, null] }],
    [[levels(CLEAN), busy], { ...unavailable, levels: [CLEAN, null] }],
    [[damaged, damaged], refused],
    // Asking again can still get an answer about the second one.
    [[damaged, busy], unavailable],
  ];
  for (const [found, expected] of cases) {
    const g = google(answers(...found));
    assertEquals(await createSafeSearch(account(), { fetch: g.fetch })([PICTURE, PICTURE]) as unknown, expected);
  }
});

Deno.test("a refusal carries Google's constants and none of its message", async () => {
  const disabled = {
    error: {
      code: 403,
      message: MESSAGE,
      status: "PERMISSION_DENIED",
      details: [{ "@type": "type.googleapis.com/google.rpc.ErrorInfo", reason: "SERVICE_DISABLED" }, { "@type": "x" }],
    },
  };
  const cases: [number, unknown, string][] = [
    [403, disabled, "403 PERMISSION_DENIED SERVICE_DISABLED"],
    [403, { error: { code: 403, message: MESSAGE, status: "PERMISSION_DENIED" } }, "403 PERMISSION_DENIED"],
    [401, { error: { status: "UNAUTHENTICATED" } }, "401 UNAUTHENTICATED"],
    [400, { error: { status: MESSAGE, details: [{ reason: "has spaces" }, null] } }, "400"],
    [404, "not Google's format", "404"],
    [413, { error: { details: "odd" } }, "413"],
  ];
  for (const [status, body, detail] of cases) {
    const g = google(refusal(status, body));
    assertEquals(
      await createSafeSearch(account(), { fetch: g.fetch })([PICTURE]),
      { checked: false, reason: "refused", detail },
    );
  }
});

Deno.test("429, 408 and 5xx are worth another try", async () => {
  for (const status of [408, 429, 500, 502, 503, 504]) {
    const g = google(refusal(status, { error: { status: "UNAVAILABLE", message: MESSAGE } }));
    assertEquals(
      await createSafeSearch(account(), { fetch: g.fetch })([PICTURE]),
      { checked: false, reason: "unavailable", detail: `${status} UNAVAILABLE` },
    );
    assertEquals(g.asked(), 1, "one call: the worker decides when to try again");
  }
});

/** A call, or an answer's body, that ends only when it is cut off. */
const never = (signal: AbortSignal | null | undefined) =>
  new Promise<never>((_, reject) => {
    if (signal?.aborted) reject(signal.reason);
    signal?.addEventListener("abort", () => reject(signal.reason));
  });

Deno.test("no answer in time is unavailable, whether the limit is this file's or the caller's", async () => {
  const silent = google(never);
  const slowBody = google((signal) =>
    new Response(new ReadableStream({ start: (c) => void never(signal).catch((e) => c.error(e)) }))
  );
  for (const g of [silent, slowBody]) {
    const own = await createSafeSearch(account(), { fetch: g.fetch, timeoutMs: 20 })([PICTURE]);
    assertEquals(own, { checked: false, reason: "unavailable", detail: "TIMEOUT" });
    const started = performance.now();
    const callers = await createSafeSearch(account(), { fetch: g.fetch })([PICTURE], AbortSignal.timeout(20));
    assertEquals(callers, { checked: false, reason: "unavailable", detail: "TIMEOUT" });
    // This file's own limit would say the same, only ten seconds later.
    assert(performance.now() - started < 5_000);
  }
});

Deno.test("a dropped connection is unavailable, and its message goes nowhere", async () => {
  const g = google(() => Promise.reject(new TypeError(`error sending request for url (${VISION})`)));
  assertEquals(
    await createSafeSearch(account(), { fetch: g.fetch })([PICTURE]),
    { checked: false, reason: "unavailable", detail: "NETWORK" },
  );
});

Deno.test("without a usable account nothing is sent, and the secret is never quoted", async () => {
  const cases: [string | undefined, string][] = [
    [undefined, "SECRET_MISSING"],
    ["", "SECRET_MISSING"],
    ["{ private: SECRET", "SECRET_UNREADABLE"],
    ["null", "SECRET_UNREADABLE"],
    [account({ client_email: "" }), "SECRET_UNREADABLE"],
    [account({ private_key: "SECRET" }), "KEY_UNREADABLE"],
    [account({ private_key: pem("U0VDUkVU") }), "KEY_UNREADABLE"],
  ];
  for (const [secret, detail] of cases) {
    const g = google(answers(levels(CLEAN)));
    const result = await createSafeSearch(secret, { fetch: g.fetch })([PICTURE]);
    assertEquals(result, { checked: false, reason: "not_configured", detail });
    assertEquals(g.sent, []);
  }
});

Deno.test("an account Google refuses is refused; a busy token endpoint is unavailable", async () => {
  for (const [status, reason] of [[400, "refused"], [401, "refused"], [429, "unavailable"], [503, "unavailable"]]) {
    const g = google(answers(levels(CLEAN)), refusal(status as number, { error: "invalid_grant" }));
    const result = await createSafeSearch(account(), { fetch: g.fetch })([PICTURE]);
    assertEquals(result as unknown, { checked: false, reason, detail: `TOKEN ${status}` });
    assertEquals(g.asked(), 0);
  }
});

Deno.test("pictures over Google's 10 MB of JSON are not sent", async () => {
  const g = google(answers(levels(CLEAN), levels(CLEAN)));
  const check = createSafeSearch(account(), { fetch: g.fetch });
  const big = new Uint8Array(5 * 1024 * 1024);
  assertEquals(await check([big, big]), { checked: false, reason: "refused", detail: "REQUEST_TOO_LARGE" });
  assertEquals(g.sent, []);
  // The largest photo the worker keeps does fit, with a thumbnail beside it.
  const fits = await check([big, new Uint8Array(1024 * 1024)]);
  assert(fits.checked);
  assertEquals(g.sent[1].body.length <= 10_000_000, true);
});
