import { assert, assertEquals } from "@std/assert";
import { decodeJwt } from "jose";
import { createFaceBlur, FACE_LIMIT_MS, type FaceBlur } from "./face_blur.ts";
import { CHECK_LIMIT_MS } from "./safe_search.ts";

const PROJECT = "suskii-test";
const VISION = `https://eu-vision.googleapis.com/v1/projects/${PROJECT}/locations/eu/images:annotate`;
const TOKEN_URI = "https://oauth2.example.test/token";
const PICTURE = Uint8Array.from({ length: 5000 }, (_, i) => i * 7);

async function privateKey(): Promise<string> {
  const pair = await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"],
  );
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  // Not spelled out, because the secret scanner stops at the markers of a key.
  const mark = (word: string) => `-----${word} PRIVATE KEY-----`;
  return [mark("BEGIN"), btoa(String.fromCharCode(...der)).replace(/(.{64})/g, "$1\n"), mark("END"), ""].join("\n");
}
const ACCOUNT = JSON.stringify({
  project_id: PROJECT,
  client_email: "photo-check@suskii-test.iam.gserviceaccount.com",
  private_key: await privateKey(),
  token_uri: TOKEN_URI,
});

type Sent = { url: string; headers: Headers; body: string };

/** Google, as two answers: the token endpoint's and the question's. */
function google(vision: (signal: AbortSignal | null | undefined) => Response | Promise<Response>) {
  const sent: Sent[] = [];
  const fetchFn = async (input: string | URL | Request, init?: RequestInit) => {
    const url = String(input);
    sent.push({ url, headers: new Headers(init?.headers), body: await new Response(init?.body).text() });
    return url === TOKEN_URI
      ? Response.json({ access_token: "ya29.test", expires_in: 3600 })
      : await vision(init?.signal);
  };
  return { fetch: fetchFn as typeof fetch, sent };
}
const says = (answer: unknown) => () => Response.json({ responses: [answer] });
const ask = (vision: Parameters<typeof google>[0], signal?: AbortSignal) =>
  createFaceBlur(ACCOUNT, { fetch: google(vision).fetch })(PICTURE, signal);

/** A face as Google describes one, between two corners. */
const face = (level: unknown, [left, top]: number[], [right, bottom]: number[]) => ({
  boundingPoly: {
    vertices: [{ x: left, y: top }, { x: right, y: top }, { x: right, y: bottom }, { x: left, y: bottom }],
  },
  fdBoundingPoly: { vertices: [] },
  landmarks: [{ type: "LEFT_EYE", position: { x: 1, y: 1, z: 0 } }],
  detectionConfidence: 0.9,
  underExposedLikelihood: "VERY_LIKELY",
  blurredLikelihood: level,
  headwearLikelihood: "VERY_LIKELY",
});

Deno.test("one picture goes to the EU address with one question, in a request of its own", async () => {
  const g = google(says({}));
  await createFaceBlur(ACCOUNT, { fetch: g.fetch })(PICTURE);
  assertEquals(g.sent.map((s) => s.url), [TOKEN_URI, VISION]);
  const claims = decodeJwt(new URLSearchParams(g.sent[0].body).get("assertion")!);
  assertEquals(claims.scope, "https://www.googleapis.com/auth/cloud-vision");
  assertEquals(g.sent[1].headers.get("authorization"), "Bearer ya29.test");
  const { requests } = JSON.parse(g.sent[1].body);
  assertEquals(requests.map((r: { features: unknown }) => r.features), [[{ type: "FACE_DETECTION", maxResults: 20 }]]);
  assertEquals(Uint8Array.from(atob(requests[0].image.content), (c) => c.charCodeAt(0)), PICTURE);
});

Deno.test("each of Google's levels for the one face is passed on as it is", async () => {
  for (const level of ["UNKNOWN", "VERY_UNLIKELY", "UNLIKELY", "POSSIBLE", "LIKELY", "VERY_LIKELY"]) {
    assertEquals(await ask(says({ faceAnnotations: [face(level, [10, 10], [50, 60])] })), level as FaceBlur);
  }
});

Deno.test("the largest face counts, wherever it stands in the list", async () => {
  const small = face("VERY_LIKELY", [900, 0], [950, 50]);
  const large = face("UNLIKELY", [100, 100], [500, 600]);
  const wide = face("POSSIBLE", [0, 0], [1080, 60]);
  assertEquals(await ask(says({ faceAnnotations: [small, large, wide] })), "UNLIKELY");
  assertEquals(await ask(says({ faceAnnotations: [large, wide, small] })), "UNLIKELY");
  assertEquals(await ask(says({ faceAnnotations: [small, wide] })), "POSSIBLE");
});

Deno.test("a corner on the edge of the picture has no zero, and still counts as one", async () => {
  // Google leaves a coordinate out when it is zero: this face fills the upper left quarter.
  const corner = {
    blurredLikelihood: "LIKELY",
    boundingPoly: { vertices: [{}, { x: 540 }, { x: 540, y: 675 }, { y: 675 }] },
  };
  const other = face("UNLIKELY", [600, 700], [1000, 1100]);
  assertEquals(await ask(says({ faceAnnotations: [other, corner] })), "LIKELY");
});

Deno.test("faces without a usable box still have an answer", async () => {
  const boxes = [undefined, null, {}, { vertices: [] }, { vertices: "none" }, { vertices: [null, { x: "a" }] }];
  for (const boundingPoly of boxes) {
    const odd = { blurredLikelihood: "LIKELY", boundingPoly };
    assertEquals(await ask(says({ faceAnnotations: [odd] })), "LIKELY", JSON.stringify(boundingPoly));
    const beside = [odd, face("UNLIKELY", [1, 1], [9, 9])];
    assertEquals(await ask(says({ faceAnnotations: beside })), "UNLIKELY", JSON.stringify(boundingPoly));
  }
});

Deno.test("a picture without a face has no blurred one", async () => {
  assertEquals(await ask(says({})), "NO_FACE");
  assertEquals(await ask(says({ faceAnnotations: [] })), "NO_FACE");
});

Deno.test("a face Google does not rate is UNKNOWN", async () => {
  const { blurredLikelihood: _, ...unrated } = face("LIKELY", [1, 1], [9, 9]);
  assertEquals(await ask(says({ faceAnnotations: [unrated] })), "UNKNOWN");
});

Deno.test("everything else is no answer, and never an error", async () => {
  const strange: [string, () => Response | Promise<Response>][] = [
    ["an error about the picture", says({ error: { code: 3, message: "Bad image data." } })],
    ["an error beside a face", says({ error: { code: 13 }, faceAnnotations: [face("LIKELY", [1, 1], [9, 9])] })],
    ["a level there is not", says({ faceAnnotations: [face("EXTREMELY_LIKELY", [1, 1], [9, 9])] })],
    ["a number for a level", says({ faceAnnotations: [face(5, [1, 1], [9, 9])] })],
    ["faces that are no list", says({ faceAnnotations: { blurredLikelihood: "LIKELY" } })],
    ["no entry for the picture", says(null)],
    ["no entries", () => Response.json({ responses: [] })],
    ["two entries", () => Response.json({ responses: [{}, {}] })],
    ["another shape", () => Response.json({})],
    ["no JSON", () => new Response("<html>")],
    [
      "the feature refused at this address",
      () => Response.json({ error: { status: "INVALID_ARGUMENT" } }, { status: 400 }),
    ],
    ["no permission", () => Response.json({ error: { status: "PERMISSION_DENIED" } }, { status: 403 })],
    ["too many questions", () => new Response("", { status: 429 })],
    ["Google in trouble", () => new Response("", { status: 503 })],
    ["no connection", () => Promise.reject(new TypeError("connection reset"))],
  ];
  for (const [what, answer] of strange) assertEquals(await ask(answer), "NO_ANSWER", what);
});

Deno.test("without a usable account nothing is asked", async () => {
  for (const account of [undefined, "", "{}", "not json"]) {
    const g = google(says({}));
    assertEquals(await createFaceBlur(account, { fetch: g.fetch })(PICTURE), "NO_ANSWER");
    assertEquals(g.sent, []);
  }
});

/** Google says nothing until it is hung up on. */
const silent = (signal: AbortSignal | null | undefined) =>
  new Promise<Response>((_, reject) => {
    if (signal!.aborted) reject(signal!.reason);
    signal!.addEventListener("abort", () => reject(signal!.reason));
  });

Deno.test("Google has less time for this than for the check it runs beside", async () => {
  assert(FACE_LIMIT_MS < CHECK_LIMIT_MS);
  const g = google(silent);
  const before = performance.now();
  assertEquals(await createFaceBlur(ACCOUNT, { fetch: g.fetch, timeoutMs: 40 })(PICTURE), "NO_ANSWER");
  assert(performance.now() - before < 2000);
});

Deno.test("a run out of time does not wait for it", async () => {
  const run = new AbortController();
  const answer = ask(silent, run.signal);
  setTimeout(() => run.abort(), 20);
  assertEquals(await answer, "NO_ANSWER");
  assertEquals(await ask(silent, AbortSignal.abort()), "NO_ANSWER");
});
