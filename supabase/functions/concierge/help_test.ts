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

Deno.test("no fact describes paying the provider directly (in-app payment everywhere, owner 2026-12-09)", () => {
  for (const f of FACTS) {
    assert(!/providers? directly|direct[- ](jobs?|payment|hire)|cash or by transfer/i.test(f.s), f.s);
  }
});

// Direct payment is gone (owner 2026-12-15): no hire to confirm, no job that is not paid in the app.
// The source these facts are built from is outside the repository, so a rebuild could bring back
// what was reworded here; this is the check that would notice.
Deno.test("no fact speaks of confirming the hire or of a job not paid in the app", () => {
  const otherMode = new RegExp(
    [
      "confirm(?:s|ed|ing)? the hire",
      "where (?:in-app )?payment is",
      "in-app payment is (?:on|switched on)",
      "with in-app payment",
      "in-app jobs?\\b",
      "job paid in the app",
      // Paying the provider was fine as long as it was not early or more than agreed.
      "in advance or more than",
    ].join("|"),
    "i",
  );
  for (const f of FACTS) assert(!otherMode.test(f.s), f.s);
});

Deno.test("a question about paying the provider in cash finds the in-app rule", () => {
  const hits = searchHelp("can I pay the provider cash");
  assert(hits.some((h) => /^Pay only in the app\./.test(h.statement)), JSON.stringify(hits));
});

// From the 2026-12-15 release both apps handle the goods money: the provider files the receipt
// (submit_float_receipt) or asks for a top-up (request_float_top_up), and the customer approves the
// receipt (approve_float_receipt) or answers the top-up (respond_float_top_up). A "Not available
// yet" fact for any of it would have v3 tell people the feature does not exist, and a provider who
// never files the receipt is never paid for the job (recognise_earnings waits for its approval).
Deno.test("no fact says the goods receipt or a goods top-up is not available", () => {
  for (const f of FACTS) assert(!(/^Not available yet/.test(f.s) && /goods|top-?up|float/i.test(f.s)), f.s);
});

Deno.test("questions about the goods receipt and top-ups find the facts that answer them", () => {
  const approve = searchHelp("how do I approve the goods receipt")[0]?.statement ?? "";
  assert(/approve it on the job screen/.test(approve), approve);
  const topUp = searchHelp("goods top up")[0]?.statement ?? "";
  assert(/^If the goods cost more than the goods money you prepaid/.test(topUp), topUp);
  const file = searchHelp("submit receipt for goods money", "provider");
  const filing = /photo of the receipt.*before you mark the job done/;
  assert(file.some((h) => h.for_whom === "provider" && filing.test(h.statement)), JSON.stringify(file));
  const earnings = FACTS.find((f) => f.w === "provider" && /^Your earnings are held until/.test(f.s));
  assert(earnings && /goods receipt has been approved/.test(earnings.s), earnings?.s);
});

Deno.test('"cash out" as two words finds withdrawal facts', () => {
  assert(searchHelp("cash out").some((h) => /withdraw/i.test(h.statement)));
});
