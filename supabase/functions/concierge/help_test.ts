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
