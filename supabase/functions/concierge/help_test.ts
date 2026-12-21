import { assert, assertEquals } from "@std/assert";
import { PAGE_KEYS, searchHelp } from "./help.ts";
import { FACTS, PAGES } from "./knowledge.ts";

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

// Checked against main on 2026-12-20 (the knowledge.ts header). Each test below guards something
// that had gone stale, so a rebuild from the outside source cannot quietly bring it back.

// Store prices belong to the store: production prices are not set yet and staging sells at test
// prices, so a price in a fact would be wrong somewhere.
Deno.test("no fact quotes a store price", () => {
  for (const f of FACTS) assert(!/US\$|\$\s?\d|\bUSD\b|dollar/i.test(f.s), f.s);
});

Deno.test("no fact says paid boosts cannot be bought, and a boost question finds the Boost sheet", () => {
  for (const f of FACTS) {
    assert(!(/^Not available yet/.test(f.s) && /boost/i.test(f.s)), f.s);
    assert(!/boosts? (?:aren't|are not|isn't|is not) available|can't be bought yet/i.test(f.s), f.s);
  }
  const hits = searchHelp("can I buy a boost on Meet");
  assert(hits.some((h) => /buy a one-off boost of 30, 45 or 60 minutes/.test(h.statement)), JSON.stringify(hits));
});

// ADR-0054: after a dispute the service charge follows the finding of fault, not the share of the
// price refunded.
Deno.test("the service charge after a dispute follows the finding of fault", () => {
  for (const f of FACTS) assert(!/same share of (?:your|the) service charge/i.test(f.s), f.s);
  const hits = searchHelp("do I get the service charge back after a dispute");
  assert(hits.some((h) => /finds the provider or Suskii at fault/.test(h.statement)), JSON.stringify(hits));
});

// The Promos page is hidden (owner, 2026-12-15), and identity verification is for providers only.
Deno.test("the page list leaves out the hidden Promos page and the customer identity check", () => {
  assert(!PAGE_KEYS.has("promos"));
  assert(!PAGE_KEYS.has("verify_identity"));
  for (const f of FACTS) assert(!/\bPromos\b/.test(f.s), f.s);
});

// 2026-12-20, for the 1.6.0 release: in the app the promo code box, the Referrals page and the
// Events page's invite card are behind switches that are off, Meet's Passport tile and Premium's
// "No ads" line are out of the app, a business member's account stays in the business's country,
// and the feed also lists what a provider was told about (20261220140000).
Deno.test("the facts match the app after the pre-release clean-up", () => {
  assert(!PAGE_KEYS.has("referrals"));
  assert(!/invite/i.test(PAGES.find((p) => p.key === "meet_events")!.about));
  const stale =
    /(?:shown|shows|marked) as 'Soon'|is marked 'Soon'|Premium's '?no ads|'No ads' \(Premium\)|sharing your referral code|You enter a promo code on the payment screen|'Invite your friends' card|Not now is remembered until the app restarts|so tap Not now/i;
  for (const f of FACTS) assert(!stale.test(f.s), f.s);
  const expect = (query: string, pattern: RegExp, area?: string) => {
    const hits = searchHelp(query, area);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  expect("where do I enter a promo code", /not running promo codes at the moment/);
  expect("where is my referral code", /no Referrals page for now/);
  expect("how do I invite a friend to Suskii", /no referral code or invite link/);
  expect("can I switch country if I belong to a business", /stays in that business's country/);
  expect("can I join a business in another country", /switch to that country first/);
  expect("why is a job 20 km away in my feed", /told about as a new job even if it is further away/);
  expect("does Premium remove ads in Meet", /no plan lists removing ads/);
});

// Sign-in with a phone number was removed everywhere (owner, 2026-12-20), and 1.6.0 moves Suskii to
// a new backend that starts with no accounts. So no fact says phone sign-in "has ended", sends a
// phone-only account to support, or sends anyone to Forgot password to recover an account from
// before 1.6.0: those accounts do not carry over. Nor does a fact identify an account by its phone
// number: a new one may not have one.
Deno.test("no fact offers phone sign-in or the recovery of an account from before 1.6.0", () => {
  const stale =
    /phone[^.]* has ended|joined with your phone|used to sign in with a code|instead of creating a new account|Phone-number \/ SMS sign-in|phone number on your account/i;
  for (const f of FACTS) assert(!stale.test(f.s), f.s);
  // A fact may mention signing in by phone only to say it is not offered.
  const phoneSignIn =
    /sign(?:ing)?[- ](?:in|up) (?:with|by|using) (?:a |your )?(?:phone|SMS)|(?:phone[- ]number|SMS) sign[- ](?:in|up)/i;
  for (const f of FACTS) if (phoneSignIn.test(f.s)) assert(/not offer/i.test(f.s), f.s);
  const expect = (query: string, pattern: RegExp) => {
    const hits = searchHelp(query);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  expect("can I sign in with my phone number", /does not offer sign-in with a phone number/);
  expect("how do I log in with SMS code", /phone number or an SMS code is not offered/);
  expect("where is my old account after the update", /from before app version 1\.6\.0 do not carry over/);
});

// The same day, the safety facts (audit 2026-12-20, R.10 to R.13, and the owner's decisions on who
// learns of an SOS). App 1.6.0 still shows the old SOS text, so what corrects it holds for any build.
Deno.test("the safety facts say what an SOS and trip sharing do, and nothing more", () => {
  const stale = new RegExp(
    [
      "does not list any local emergency numbers",
      "lists no numbers because none are configured",
      "Nigeria has none in the app",
      "Emergency numbers are not shown before",
      "Once your SOS is sent, the SOS screen lists",
      "copies a link for you to send yourself",
      // 1.6.0 shows the button; only the build after it hides it.
      "shows no 'Share live trip' button",
      // The other person on the errand is never told of an SOS: a decision, not a feature to come.
      "^Not available yet: The other person on the errand",
      "SOS button[^.]*until the work is marked done",
      // The app build after 1.6.0 sends one location with an alert and dials a tapped number, so
      // what was true of 1.6.0 alone is said version by version.
      "SOS sent from the Suskii app does not include your location",
      "SOS does not send the phone's location",
      "tapping them does not dial",
      // Every account gives a phone number for the safety desk now (OD-79, 2026-12-21).
      "can call you after an SOS only if your account has a phone number",
      "an account made with an email address or Google has none",
    ].join("|"),
    "i",
  );
  for (const f of FACTS) assert(!stale.test(f.s), f.s);
  // Words from inside the project that a member could be shown, and a string's raw placeholder.
  const internal = /the server function exists|not in the repository|\bPRD\b|\{\w+\}/;
  for (const f of FACTS.filter((f) => f.a === "safety")) assert(!internal.test(f.s), f.s);
});

Deno.test("safety questions find the facts that answer them", () => {
  const expect = (query: string, pattern: RegExp, area?: string) => {
    const hits = searchHelp(query, area);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  expect("will my trusted contacts be told if I press SOS", /pressing SOS sends them nothing/);
  expect("what number do I call in an emergency in Nigeria", /^In Nigeria the SOS screen and Ask Suskii's .* list 112/);
  expect("will the provider know I pressed SOS", /^When you press SOS, only you and Suskii's safety team can see/);
  expect("can the provider see my SOS", /The provider on your errand is not told about it/);
  expect(
    "will the safety team call me after I send an SOS",
    /can call you after an SOS only once you have given Suskii a phone number/,
  );
  expect("can the provider see the phone number I gave Suskii", /providers and other members never see it/);
  expect("does the SOS send my location", /^An SOS never shares your live location/);
  expect("does the SOS send my location", /can be a few minutes old or only approximate/);
  expect("does tapping the emergency number call it", /opens your phone's dialler with the number filled in/);
  expect("how do I share my live trip", /^Trip sharing is not switched on yet, so no link can be made/);
});

// Neither app has a screen for tips.
Deno.test("no fact tells people to tip in the app", () => {
  for (const f of FACTS) {
    if (/\btip(?:s|ping)?\b/i.test(f.s) && !/safety tips/i.test(f.s)) {
      assert(/^Not available yet/.test(f.s), f.s);
    }
  }
});

// Since 2026-12-10 a new request reaches every provider in range, online or not (ADR-0059 kept it).
Deno.test("no fact makes being matched wait for the online switch", () => {
  const stale =
    /matched only if|only while you're online|only the online switch decides|widening from 5 km|search widens/i;
  for (const f of FACTS) assert(!stale.test(f.s), f.s);
  const hits = searchHelp("do I need to be online to get new requests", "provider");
  assert(hits.some((h) => /online or (?:not|offline)/.test(h.statement)), JSON.stringify(hits));
});

Deno.test("what the apps now do is not called unavailable", () => {
  const built = /evidence|withdraw\w* (?:a|one|the) dispute|real photo|real location|proof photos/i;
  for (const f of FACTS) assert(!(/^Not available yet/.test(f.s) && built.test(f.s)), f.s);
});

Deno.test("questions about the newer features find the facts that answer them", () => {
  const expect = (query: string, pattern: RegExp, area?: string) => {
    const hits = searchHelp(query, area);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  expect("my paid job is stuck, nothing has happened for two days", /no progress for two days \(48 hours\)/);
  expect("I paid two days ago and the provider has not moved at all", /no progress for two days/);
  expect("which countries is Suskii in", /^Suskii is currently open in two countries, Nigeria and Rwanda\.$/);
  expect("what happens after a chargeback", /reverses (?:an errand|a) payment/);
  expect("how do I add photos to my dispute", /48 hours to add evidence/);
  expect("can I withdraw my dispute", /can withdraw it from the dispute's page/);
  expect("my phone beeps when a new job comes, how do I change the sound", /job alert/, "provider");
  expect("can I send a photo in the chat", /In an errand chat you can send a photo/);
  expect("can I cancel after I paid", /can't cancel the job in the app/);
  expect("do I earn anything from my referral code", /Referral rewards are not paid/);
});

// Review of the same day: each of these said something the code does not do. A held offer cannot
// be answered until the pick is released (offers boards, release_pick); a chargeback on goods money
// is refused for a person, and one after the earnings hold takes the earnings back
// (record_chargeback); a released pick notifies again the bidders whose offer was not declined
// (release_pick); the payout-account
// notice is the generic push.
Deno.test("the facts corrected on review keep to what the code does", () => {
  const stale =
    /accept any offer at its price|you counter a different offer|services once per request|told about a request once\.|told it was cancelled|so you would notice/i;
  for (const f of FACTS) assert(!stale.test(f.s), f.s);
  const alert = FACTS.find((f) => /rings as a job alert/.test(f.s));
  assert(alert && !/once per job/.test(alert.s) && /rings again/.test(alert.s), alert?.s);
  const pick = FACTS.find((f) => /^Countering a provider's offer picks that provider/.test(f.s));
  assert(pick && /'On hold'/.test(pick.s) && /'Choose another bid'/.test(pick.s), pick?.s);
  const held = FACTS.find((f) => /^If a customer's bank reverses an errand payment/.test(f.s));
  assert(held && /goods money is the exception/.test(held.s), held?.s);
  const later = FACTS.find((f) => f.w === "provider" && /^If a customer's bank reverses a payment/.test(f.s));
  assert(later && /earnings are taken back out of your balance/.test(later.s), later?.s);
  const choose = searchHelp("can I accept another offer while I negotiate with one provider");
  assert(choose.some((h) => /'Choose another bid'/.test(h.statement)), JSON.stringify(choose));
  const twice = searchHelp("why did my job alert ring twice", "provider");
  assert(
    twice.some((h) =>
      /rings again when a request you made an offer on, and the customer did not decline, comes back/.test(h.statement)
    ),
    JSON.stringify(twice),
  );
});

// 2026-12-21 (the owner): a provider is verified from the ID number they type and a photo of that
// ID, with no police clearance, and Rwanda also accepts a driver's licence. Seven facts were
// reworded here rather than in the outside source, so fold them in when it is next rebuilt. A fact
// may name a police clearance or a criminal record only to say it is not needed.
Deno.test("no fact asks a provider for a police clearance", () => {
  const stale =
    /applied for at possap|requested through IremboGov at|national ID card and the passport\.|pick International passport for a passport|such as your police certificate/i;
  for (const f of FACTS) assert(!stale.test(f.s), f.s);
  const police = /police (?:clearance|character certificate|certificate)|criminal[- ]record/i;
  for (const f of FACTS) if (police.test(f.s)) assert(/\bno\b|\bnot\b/i.test(f.s), f.s);
  const expect = (query: string, pattern: RegExp, area?: string) => {
    const hits = searchHelp(query, area);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  expect("do I need a police clearance to become a provider", /does not ask providers for a police clearance/);
  expect("where do I get a police character certificate", /do not need a Police Character Certificate/);
  expect("criminal record certificate from irembo", /do not need a Criminal Record Certificate/);
  expect("which ID can I use in Rwanda", /national ID card, the passport and the driver's licence/, "provider");
  expect("what checks must I pass to become a provider", /by default your government ID number and a photo/);
  expect("can I use my driver's licence in Rwanda", /passport and the driver's licence/);
});
