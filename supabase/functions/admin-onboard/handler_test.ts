import { assertEquals } from "@std/assert";
import { instrument } from "../_shared/observability.ts";
import { AccountExistsError, createOnboardHandler, type OnboardDeps, parsePayload, WireError } from "./handler.ts";

const ACTOR = "a1111111-1111-4111-8111-111111111111";
const NEW_USER = "b2222222-2222-4222-8222-222222222222";

function deps(overrides: Partial<OnboardDeps> = {}) {
  const calls: string[] = [];
  const d: OnboardDeps = {
    actorId: () => ACTOR,
    authorise(country) {
      calls.push(`authorise:${country}`);
      return Promise.resolve();
    },
    createUser(input) {
      calls.push(
        `create:${input.email ?? ""}:${input.phone ?? ""}:${input.country}`,
      );
      return Promise.resolve(NEW_USER);
    },
    complete(actor, userId, payload) {
      calls.push(
        `complete:${actor}:${userId}:${payload.account_kind}:${payload.purpose}`,
      );
      return Promise.resolve({
        organization_id: payload.account_kind === "business" ? "org-1" : null,
      });
    },
    deleteUser(userId) {
      calls.push(`delete:${userId}`);
      return Promise.resolve();
    },
    log: () => {},
    ...overrides,
  };
  return { d, calls };
}

function post(body: unknown): Request {
  return new Request("http://local/admin-onboard", {
    method: "POST",
    body: JSON.stringify(body),
  });
}

const INDIVIDUAL = {
  account_kind: "individual",
  purpose: "provider",
  country_code: "ng",
  full_name: "Chidi Okafor",
  email: "chidi@example.com",
  phone: "+2348012345678",
};
const BUSINESS = {
  account_kind: "business",
  purpose: "customer",
  country_code: "NG",
  full_name: "Ada Obi",
  email: "Ada@Example.com",
  legal_name: "Obi Logistics Ltd",
  registration_number: "RC-123456",
  business_type: "limited_company",
  tax_id: "12345678-0001",
  city: "Lagos",
};

Deno.test("an individual is authorised, created and completed, in that order", async () => {
  const { d, calls } = deps();
  const res = await createOnboardHandler(d)(post(INDIVIDUAL));
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { user_id: NEW_USER, organization_id: null });
  assertEquals(calls, [
    "authorise:NG",
    "create:chidi@example.com:+2348012345678:NG",
    `complete:${ACTOR}:${NEW_USER}:individual:provider`,
  ]);
});

Deno.test("a business returns its organisation and lower-cases the email", async () => {
  const { d, calls } = deps();
  const res = await createOnboardHandler(d)(post(BUSINESS));
  assertEquals(res.status, 200);
  assertEquals((await res.json()).organization_id, "org-1");
  assertEquals(calls[1], "create:ada@example.com::NG");
});

Deno.test("refused authorisation creates nothing", async () => {
  const { d, calls } = deps({
    authorise: () => Promise.reject(new WireError("ERR_PERMISSION_DENIED")),
  });
  const res = await createOnboardHandler(d)(post(INDIVIDUAL));
  assertEquals(res.status, 403);
  assertEquals(calls, []);
});

Deno.test("an existing sign-in is reported, not overwritten", async () => {
  const { d, calls } = deps({
    createUser: () => Promise.reject(new AccountExistsError()),
  });
  const res = await createOnboardHandler(d)(post(INDIVIDUAL));
  assertEquals(res.status, 409);
  assertEquals((await res.json()).error.code, "ERR_ACCOUNT_EXISTS");
  assertEquals(calls, ["authorise:NG"]);
});

Deno.test("a refused completion deletes the sign-in it just made", async () => {
  const { d, calls } = deps({
    complete: () => Promise.reject(new WireError("ERR_ORGANIZATION_ALREADY_REGISTERED")),
  });
  const res = await createOnboardHandler(d)(post(BUSINESS));
  assertEquals(res.status, 409);
  assertEquals(calls.at(-1), `delete:${NEW_USER}`);
});

Deno.test("our own failure is reported by name only, and cleans up after itself", async () => {
  const logged: Array<Record<string, unknown> | undefined> = [];
  const { d, calls } = deps({
    complete: () => Promise.reject(new Error("connection to a@example.invalid refused")),
    log: (_level, _message, fields) => logged.push(fields),
  });
  const res = await instrument("admin-onboard", createOnboardHandler(d))(post(INDIVIDUAL));
  assertEquals(res.status, 500);
  assertEquals((await res.json()).error.code, "ERR_INTERNAL");
  assertEquals(calls.at(-1), `delete:${NEW_USER}`);
  assertEquals(logged, [{ error_name: "Error" }]);

  const created = deps({ createUser: () => Promise.reject(new Error("a@example.invalid is invalid")) });
  const failed = await instrument("admin-onboard", createOnboardHandler(created.d))(post(INDIVIDUAL));
  assertEquals(failed.status, 500);
});

Deno.test("bad bodies are refused before anything happens", async () => {
  for (
    const body of [
      { ...INDIVIDUAL, email: undefined },
      { ...INDIVIDUAL, phone: "08012345678" },
      { ...INDIVIDUAL, account_kind: "robot" },
      { ...BUSINESS, registration_number: undefined },
      { ...BUSINESS, business_type: "cartel" },
      { ...INDIVIDUAL, full_name: "" },
    ]
  ) {
    const { d, calls } = deps();
    const res = await createOnboardHandler(d)(post(body));
    assertEquals(res.status, 400, JSON.stringify(body));
    assertEquals(calls, []);
  }
  const oversized = deps();
  const tooBig = await createOnboardHandler(oversized.d)(post({ ...INDIVIDUAL, pad: "x".repeat(20_000) }));
  assertEquals(tooBig.status, 413);
  assertEquals(oversized.calls, []);
  const { d } = deps();
  assertEquals(
    (await createOnboardHandler(d)(
      new Request("http://local", { method: "GET" }),
    )).status,
    405,
  );
});

Deno.test("parsePayload drops business fields from an individual", () => {
  const p = parsePayload({ ...INDIVIDUAL, legal_name: "Should Vanish" });
  assertEquals(p.legal_name, undefined);
});
