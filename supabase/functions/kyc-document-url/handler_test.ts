import { assertEquals } from "@std/assert";
import { withBrowserCors } from "../_shared/http.ts";
import { instrument } from "../_shared/observability.ts";
import { AccessRefusedError, createDocumentUrlHandler, type DocumentUrlDeps } from "./handler.ts";

console.log = () => {};
console.error = () => {};

const NOW = Date.UTC(2026, 9, 13, 12, 0, 0);
const REF = "a1111111-1111-4111-8111-111111111111/id-front.jpg";
const SUBJECT = "b2222222-2222-4222-8222-222222222222";
const ATTEMPT = "c3333333-3333-4333-8333-333333333333";

function deps(overrides: Partial<DocumentUrlDeps> = {}) {
  const calls: string[] = [];
  const d: DocumentUrlDeps = {
    requestAccess(ref, reason) {
      calls.push(`access:${ref}:${reason}`);
      return Promise.resolve(ref);
    },
    sign(path, ttl) {
      calls.push(`sign:${path}:${ttl}`);
      return Promise.resolve(`https://storage.test/kyc-docs/${path}?token=t`);
    },
    requestMeetVerificationAccess(id, reason) {
      calls.push(`meet_access:${id}:${reason}`);
      return Promise.resolve(`${SUBJECT}/${id}.jpg`);
    },
    signMeetVerify(path, ttl) {
      calls.push(`meet_sign:${path}:${ttl}`);
      return Promise.resolve(`https://storage.test/meet-verify/${path}?token=t`);
    },
    now: () => NOW,
    log: () => {},
    ...overrides,
  };
  return { d, calls };
}

function post(body: unknown): Request {
  return new Request("http://local/kyc-document-url", {
    method: "POST",
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

Deno.test("access is requested, as the officer, before anything is signed", async () => {
  const { d, calls } = deps();
  const res = await createDocumentUrlHandler(d)(post({ upload_ref: REF, reason_code: "kyc_review" }));
  assertEquals(res.status, 200);
  assertEquals(calls, [`access:${REF}:kyc_review`, `sign:${REF}:60`]);
  assertEquals(await res.json(), {
    url: `https://storage.test/kyc-docs/${REF}?token=t`,
    expires_at: "2026-10-13T12:01:00.000Z",
  });
  assertEquals(res.headers.get("cache-control"), "no-store");
});

Deno.test("a refusal from the database signs nothing and keeps its code", async () => {
  const { d, calls } = deps({
    requestAccess: () => Promise.reject(new AccessRefusedError("ERR_PERMISSION_DENIED")),
  });
  const res = await createDocumentUrlHandler(d)(post({ upload_ref: REF, reason_code: "kyc_review" }));
  assertEquals(res.status, 403);
  assertEquals(await res.json(), { error: { code: "ERR_PERMISSION_DENIED" } });
  assertEquals(calls.filter((c) => c.startsWith("sign")), []);
});

Deno.test("a stale second factor is a 401 the console answers with a fresh code", async () => {
  const { d, calls } = deps({
    requestAccess: () => Promise.reject(new AccessRefusedError("ERR_REAUTH_REQUIRED")),
  });
  const res = await createDocumentUrlHandler(d)(post({ upload_ref: REF, reason_code: "kyc_review" }));
  assertEquals(res.status, 401);
  assertEquals(await res.json(), { error: { code: "ERR_REAUTH_REQUIRED" } });
  assertEquals(calls.filter((c) => c.startsWith("sign")), []);
});

Deno.test("a path that is not one file in one user's folder is refused before the database", async () => {
  const bad = [
    { upload_ref: "../a1111111-1111-4111-8111-111111111111/x.jpg", reason_code: "kyc_review" },
    { upload_ref: "a1111111-1111-4111-8111-111111111111/../b/x.jpg", reason_code: "kyc_review" },
    { upload_ref: "a1111111-1111-4111-8111-111111111111/", reason_code: "kyc_review" },
    { upload_ref: "not-a-user/x.jpg", reason_code: "kyc_review" },
    { upload_ref: REF, reason_code: "Because I want to" },
    { upload_ref: REF },
  ];
  for (const body of bad) {
    const { d, calls } = deps();
    const res = await createDocumentUrlHandler(d)(post(body));
    assertEquals(res.status, 400, JSON.stringify(body));
    assertEquals(calls, []);
  }
});

Deno.test("only POST, and only JSON", async () => {
  const { d } = deps();
  assertEquals((await createDocumentUrlHandler(d)(new Request("http://local/", { method: "GET" }))).status, 405);
  assertEquals((await createDocumentUrlHandler(d)(post("{not json"))).status, 400);
});

Deno.test("the database must answer with the path it audited", async () => {
  const { d, calls } = deps({ requestAccess: () => Promise.resolve("a1111111-1111-4111-8111-111111111111/other.jpg") });
  const res = await createDocumentUrlHandler(d)(post({ upload_ref: REF, reason_code: "kyc_review" }));
  assertEquals(res.status, 500);
  assertEquals(calls.filter((c) => c.startsWith("sign")), []);
});

Deno.test("a signing failure is an internal error, not a partial answer", async () => {
  const { d } = deps({ sign: () => Promise.reject(new Error("storage down")) });
  // Thrown to instrument(), which reports it and answers 500 with a request id; CORS outside it,
  // as index.ts wires it, so the admin console can still read that answer.
  const instrumented = instrument("kyc-document-url", createDocumentUrlHandler(d));
  const res = await withBrowserCors(post({ upload_ref: REF, reason_code: "kyc_review" }), instrumented);
  assertEquals(res.status, 500);
  const body = await res.json();
  assertEquals(body.error.code, "ERR_INTERNAL");
  assertEquals(res.headers.get("access-control-allow-origin"), "*");
  assertEquals(res.headers.get("x-request-id"), body.error.request_id);
  assertEquals(res.headers.get("access-control-expose-headers")?.includes("x-request-id"), true);
});

Deno.test("a body over the cap is refused before anything is asked", async () => {
  const { d, calls } = deps();
  const res = await createDocumentUrlHandler(d)(
    post({ upload_ref: REF, reason_code: "kyc_review", pad: "x".repeat(20_000) }),
  );
  assertEquals(res.status, 413);
  assertEquals(calls, []);
});

// Meet v5 M1-PR9: a verification selfie.
const meet = (extra: Record<string, unknown> = {}) =>
  post({ subject: "meet_verification", verification_id: ATTEMPT, reason_code: "meet_verification_review", ...extra });

Deno.test("a Meet selfie: access is requested as the staff member before anything is signed, for 300 s", async () => {
  const { d, calls } = deps();
  const res = await createDocumentUrlHandler(d)(meet());
  assertEquals(res.status, 200);
  assertEquals(calls, [
    `meet_access:${ATTEMPT}:meet_verification_review`,
    `meet_sign:${SUBJECT}/${ATTEMPT}.jpg:300`,
  ]);
  assertEquals(await res.json(), {
    url: `https://storage.test/meet-verify/${SUBJECT}/${ATTEMPT}.jpg?token=t`,
    expires_at: "2026-10-13T12:05:00.000Z",
  });
  assertEquals(res.headers.get("cache-control"), "no-store");
});

Deno.test("a Meet selfie is never signed from kyc-docs, nor a KYC document from meet-verify", async () => {
  const meetCall = deps();
  await createDocumentUrlHandler(meetCall.d)(meet());
  assertEquals(meetCall.calls.filter((c) => c.startsWith("sign:") || c.startsWith("access:")), []);
  const kyc = deps();
  await createDocumentUrlHandler(kyc.d)(post({ upload_ref: REF, reason_code: "kyc_review" }));
  assertEquals(kyc.calls.filter((c) => c.startsWith("meet_")), []);
});

Deno.test("a refused Meet selfie signs nothing and keeps its code", async () => {
  const refusals: [string, number][] = [
    ["ERR_REAUTH_REQUIRED", 401],
    ["ERR_PERMISSION_DENIED", 403],
    ["ERR_MEET_VERIFICATION_NOT_FOUND", 400],
  ];
  for (const [code, status] of refusals) {
    const { d, calls } = deps({
      requestMeetVerificationAccess: () => Promise.reject(new AccessRefusedError(code)),
    });
    const res = await createDocumentUrlHandler(d)(meet());
    assertEquals(res.status, status, code);
    assertEquals(await res.json(), { error: { code } });
    assertEquals(calls.filter((c) => c.includes("sign")), [], code);
  }
});

Deno.test("a Meet request that is not one attempt id and a reason code never reaches the database", async () => {
  const bad = [
    { verification_id: "../x" },
    { verification_id: `${SUBJECT}/${ATTEMPT}.jpg` },
    { verification_id: undefined },
    { reason_code: "Because I want to" },
    { subject: "kyc_docs" },
  ];
  for (const extra of bad) {
    const { d, calls } = deps();
    const res = await createDocumentUrlHandler(d)(meet(extra));
    assertEquals(res.status, 400, JSON.stringify(extra));
    assertEquals(calls, []);
  }
});

Deno.test("the database must answer with the selfie of the attempt asked for", async () => {
  for (
    const answer of [`${SUBJECT}/other.jpg`, `${SUBJECT}/${ATTEMPT}.png`, `x/${ATTEMPT}.jpg`, "", `${ATTEMPT}.jpg`]
  ) {
    const { d, calls } = deps({ requestMeetVerificationAccess: () => Promise.resolve(answer) });
    const res = await createDocumentUrlHandler(d)(meet());
    assertEquals(res.status, 500, answer);
    assertEquals(calls.filter((c) => c.includes("sign")), [], answer);
  }
});
