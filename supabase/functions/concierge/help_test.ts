import { assert, assertEquals } from "@std/assert";
import { PAGE_KEYS, searchHelp } from "./help.ts";
import { FACTS } from "./knowledge.ts";

Deno.test("finds withdrawal facts for a cash-out question", () => {
  const hits = searchHelp("how do I cash out my earnings to my bank");
  assert(hits.length > 0);
  assert(hits.some((h) => /withdraw/i.test(h.statement)), JSON.stringify(hits));
});

Deno.test("an area narrows the search", () => {
  const hits = searchHelp("events", "meet");
  assert(hits.length > 0);
  assert(hits.every((h) => /event|meet-up|meetup/i.test(h.statement)), JSON.stringify(hits));
  assert(searchHelp("events", "provider").every((h) => !/meet-up/i.test(h.statement)));
});

Deno.test("nothing for an empty or stop-word query", () => {
  assertEquals(searchHelp(""), []);
  assertEquals(searchHelp("the of and"), []);
});

Deno.test("no fact leaks an internal reference", () => {
  for (const f of FACTS) {
    assert(!/supabase\/|apps\/|\.dart\b|\.sql\b|ADR-|Evidence:/.test(f.s), f.s);
  }
});

Deno.test("the page list has no page that needs an id", () => {
  for (const k of ["request_detail", "request_pay", "provider_job", "meet_event_detail"]) {
    assert(!PAGE_KEYS.has(k), k);
  }
  assert(PAGE_KEYS.has("meet_vip") && PAGE_KEYS.has("wallet"));
});

Deno.test("the v3 prompt says which way of paying applies here", async () => {
  const { systemPromptV3 } = await import("./prompt.ts");
  const base = { countryCode: "NG", currencyCode: "NGN", categories: ["errands"] };
  const inApp = systemPromptV3({ ...base, paymentMode: "in_app" }, "");
  assert(inApp.includes("Here customers pay in the app"));
  assert(inApp.includes("do not apply here"));
  assert(!inApp.includes("Here customers pay the provider directly"));
  const direct = systemPromptV3({ ...base, paymentMode: "direct" }, "");
  assert(direct.includes("Here customers pay the provider directly"));
  // Before the database sends a mode, the prompt claims neither.
  const unknown = systemPromptV3(base, "");
  assert(!unknown.includes("Here customers pay"));
});

Deno.test("no fact describes paying the provider directly (in-app payment everywhere, owner 2026-12-09)", () => {
  for (const f of FACTS) {
    assert(!/providers? directly|direct[- ](jobs?|payment|hire)|cash or by transfer/i.test(f.s), f.s);
  }
});

Deno.test('"cash out" as two words finds withdrawal facts', () => {
  assert(searchHelp("cash out").some((h) => /withdraw/i.test(h.statement)));
});
