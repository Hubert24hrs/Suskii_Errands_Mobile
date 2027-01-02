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

// 2026-12-20, for the 1.6.0 release: in the app the promo code box is behind a switch that is off,
// Meet's Passport tile and Premium's "No ads" line are out of the app, a business member's account
// stays in the business's country, and the feed also lists what a provider was told about
// (20261220140000). The Referrals page and the Events page's invite card, off that day, are back:
// see the tests of 2026-12-22.
Deno.test("the facts match the app after the pre-release clean-up", () => {
  const stale =
    /(?:shown|shows|marked) as 'Soon'|is marked 'Soon'|Premium's '?no ads|'No ads' \(Premium\)|You enter a promo code on the payment screen|Not now is remembered until the app restarts|so tap Not now/i;
  for (const f of FACTS) assert(!stale.test(f.s), f.s);
  const expect = (query: string, pattern: RegExp, area?: string) => {
    const hits = searchHelp(query, area);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  expect("where do I enter a promo code", /not running promo codes at the moment/);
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
      // On in production since 2026-12-24 (OD-93).
      "Trip sharing is not switched on yet",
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
  expect("can the provider see my SOS", /The other person on the errand, customer or provider, is not told about it/);
  expect(
    "will the safety team call me after I send an SOS",
    /can call you after an SOS only once you have given Suskii a phone number/,
  );
  expect("can the provider see the phone number I gave Suskii", /providers and other members never see it/);
  expect("does the SOS send my location", /^An SOS never shares your live location/);
  expect("is there an SOS button for providers", /^Providers have the red SOS button too/);
  for (const f of FACTS) assert(!/no SOS button for providers|An SOS button for providers/i.test(f.s), f.s);
  expect("does the SOS send my location", /can be a few minutes old or only approximate/);
  expect("does tapping the emergency number call it", /opens your phone's dialler with the number filled in/);
  const share = /^To share your live trip, .* once a provider is assigned, tap Track .*, then Share live trip/;
  expect("how do I share my live trip", share);
  expect("can my sister follow my errand", share);
  // The model often looks for it among the errands, where the facts above are not.
  expect("share tracking follow errand", /Share live trip, on that page, makes a link/, "errands");
  expect("share tracking link sister friend", /Share live trip, on that page, makes a link/, "errands");
  expect("share errand link track", /Share live trip, on that page, makes a link/, "errands");
  expect("what does somebody see who opens my live trip link", /never names, phone numbers, address text or prices/);
  expect("how long does the trip link work", /^A live trip link works for up to 4 hours/);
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
  const built =
    /evidence|withdraw\w* (?:a|one|the) dispute|real photo|real location|proof photos|photos on a request|referral code|report or block|Help & support|Meet-ups v2/i;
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
  // 2027-01-01: the lists of `20261230210500` and `20261230210600`.
  expect(
    "which ID can I use in Rwanda",
    /foreign residents, the refugee ID card, the passport and the driver's licence/,
    "provider",
  );
  expect("which ID can I use to become a provider in Nigeria", /a BVN or a voter's card is not accepted/i, "provider");
  for (const f of FACTS) assert(!/can be your NIN, BVN|a BVN has exactly/i.test(f.s), f.s);
  expect("what checks must I pass to become a provider", /by default your government ID number and a photo/);
  expect("can I use my driver's licence in Rwanda", /passport and the driver's licence/);
});

// 2026-12-30 (ADR-0070): a provider sends the ID in one form. Installed apps go on showing one tile for the
// number and one for the photo, and everybody reads the same facts. So a fact goes by what is on the page,
// and gives the old word beside the new one.
Deno.test("the facts about an ID hold in front of the one form and in front of two tiles", () => {
  const stale = /the face check's result|the automated check|price and their trust level/i;
  for (const f of FACTS) {
    assert(!stale.test(f.s), f.s);
    // A button that newer versions do not have.
    if (/Submit for review/.test(f.s)) assert(/If your app shows a 'Submit for review' button/.test(f.s), f.s);
    // Whether the form asks for these is a switch (kyc.id_details), and no fact changes with it.
    if (/\byour surname\b/.test(f.s)) assert(/\bmay also ask\b.*If your form does not ask/.test(f.s), f.s);
    // Nobody has promised how long the check takes.
    if (/Verification Officer/.test(f.s)) assert(!/\b(?:minutes|hours|days)\b/.test(f.s), f.s);
    // The words that changed: the older ones only stand beside the new ones.
    if (/Awaiting approval|provider status, in your Profile|On your verification page, Pending/.test(f.s)) {
      for (const word of ["Pending", "Verified", "Rejected"]) assert(f.s.includes(word), f.s);
      assert(/older version/i.test(f.s), f.s);
    }
  }
  const expect = (query: string, pattern: RegExp, area?: string) => {
    const hits = searchHelp(query, area);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  const send = /^To get verified as a provider, .* one card called 'Your ID'.* 'Government ID' and 'ID document photo'/;
  expect("how do I send my ID", send);
  expect("how do I get verified as a provider", send);
  expect("how do I verify my identity", send, "provider");
  expect("where do I upload my ID to become a provider", send);
  expect("I see Government ID and ID document photo", send);
  const half = /^If you sent only the number of your ID, .* or only the photo, nobody can check it yet/;
  expect("I sent my ID number and nothing happens", half);
  expect("I sent my NIN but I am not verified", half);
  expect("it says your photo is missing", half);
  const photograph = /for a NIN your National ID card or NIN slip, .* not the document number/;
  expect("what do I take a photo of for my NIN", photograph);
  expect("is the document number on the card my NIN", photograph);
  expect("my passport was issued by another country", /tap Change beside 'Issued by'/);
  expect("can I still use my BVN", /one you sent before still counts/);
  expect("why does the ID form ask for my date of birth", /may also ask .* exactly as they are printed/, "provider");
  expect("what does Pending mean on my verification page", /Pending means that .* somebody will look at it/);
  for (const q of ["my ID was refused, what do I do now", "my ID was rejected"]) {
    expect(q, /asks only for what has to be sent again/);
  }
  expect("can I use another ID if mine was refused", /Where the page offers 'Use another ID'/);
  for (const q of ["why was my approval taken back", "I am no longer verified"]) {
    expect(q, /^If you were verified and no longer are, Suskii may have taken the approval of your ID back/);
  }
  const renewed = /has expired and your new one has another number, .* write to Help & support before you send it/;
  expect("my passport has expired and the new one has another number", renewed);
  expect("how often can I send my ID", /up to 10 times a day/);
  const badge = /^The green badge Verified, a shield with a check mark, .* Suskii has checked this provider's ID/;
  expect("what does Verified beside a provider's name mean", badge);
  expect("what is the green badge next to the provider", badge);
  for (const q of ["who sees my ID", "is my ID number safe"]) {
    expect(q, /^Who sees your ID: only the people at Suskii who check IDs/);
  }
  expect("how long does it take to check my ID", /does not promise how long the check takes/);
  expect("does a machine check my NIN", /A person at Suskii looks at every ID/);
});

// 2026-12-22, for build 39 of 1.6.0 (the last note at the top of knowledge.ts). Everything on
// this list was in a fact until then.
Deno.test("no fact says what build 39 changed", () => {
  const stale = new RegExp(
    [
      // The app opens on sign-in, Meet opens after the last sign-up steps, and a country where Suskii
      // is closed is said, not swapped for Nigeria.
      "welcome screen|intro slides|in the newest version also|opens Meet straight away",
      "falls back to Nigeria|Suskii is not live there",
      "unlocks after 30 seconds",
      // Signing out ends one sign-in only, and support can end all of them.
      "ends your sign-in on every device|the way to sign out a lost phone|signed out on every device straight away",
      // Help & support, Settings, Wallet and Referrals open in provider mode too.
      "takes you to the job feed|only open in customer mode|Provider mode has no working",
      "switch to customer mode (?:first|and open|on your Profile)",
      // Referral codes are back.
      "no Referrals page|no referral code|Entering someone's referral code",
      // The page with the code is called Invite friends.
      "the Referrals page|Wallet and Referrals",
      // Switches and forms that did nothing are gone, and the request form of the app takes photos.
      "switches for SMS and email|weekly availability|Availability hours|I need an invoice|invoice is needed",
      "has no place for photos yet|Nobody picks a country",
      // No time is promised for a report, and a call rings and says that it is one.
      "reports are reviewed within|an ordinary notification rather than",
      // A scheduled errand stays open until its own time, and a chat waits for the payment.
      "24-hour window|expires \\(24 hours after publishing\\)|won't connect",
      // A payout is not promised in minutes, and a failed one is listed.
      "leaves at once|sent immediately|within minutes|share is sent automatically|If a payout fails nothing",
      "'Instant payout' card",
      // Five wrong PINs are solved by the customer.
      "PIN is locked|a PIN locks|tells you to contact support|Too many wrong PIN attempts",
      // Meet is open to everyone 18 and over, joining is one sentence of terms, and an under-18 date
      // of birth blocks no phone.
      "\\bin stages\\b|\\btesters\\b|phone security check",
      "confirm you are 18|accept the community guidelines|You accept Meet's|must read and accept",
      "for a year|cannot enter Meet again|refused and that phone",
      // Meet's photos are checked by machine first, by a person when the machine cannot say.
      "photos are approved automatically|without waiting for a person|rather than waiting for a person",
      "named public venue|even when the rest of Meet is not|host approval of guests",
      // A block ends both people's places at each other's meet-ups, not only the blocker's.
      "for every meet-up they host\\.",
      // People can be reported and blocked on an errand.
      "no separate report button|no report or block buttons|blocking is only available inside",
      // A ticket takes any subject, and staff answer within a business day.
      "one of (?:these|the) words|as the subject for a report|gives no reply time",
      // The site's contact page has the real address now.
      "placeholder|suskii\\.example",
      "in international format",
    ].join("|"),
    "i",
  );
  for (const f of FACTS) assert(!stale.test(f.s), f.s);
  for (const f of FACTS) {
    for (const [address] of f.s.matchAll(/[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g)) {
      assert(address.endsWith("@suskiierrand.com"), f.s);
    }
  }
});

// The owner, 2026-12-22: people share and enter codes again, and nothing is paid for it while the
// rate is 0.
Deno.test("referral codes are back, and no fact or page promises money for one", () => {
  assert(PAGE_KEYS.has("referrals"));
  assert(/No reward is paid/.test(PAGES.find((p) => p.key === "referrals")!.about));
  assert(/invite friends/.test(PAGES.find((p) => p.key === "meet_events")!.about));
  const said = [...FACTS.map((f) => f.s), ...PAGES.map((p) => p.about)].filter((s) =>
    /referral (?:code|reward)/i.test(s)
  );
  assert(said.length > 4);
  for (const s of said) {
    assert(!/\b(?:bonus|cash|win)\b/i.test(s), s);
    if (/\b(?:earns?|rewards?|money|discount)\b/i.test(s)) {
      assert(/\b(?:not paid|no reward|earn nothing)\b/i.test(s), s);
    }
  }
  const expect = (query: string, pattern: RegExp) => {
    const hits = searchHelp(query);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  expect("where is my referral code", /^To invite a friend to Suskii, share your own referral code/);
  expect("how do I invite a friend to Suskii", /on the Invite friends page/);
  expect("where do I enter my friend's referral code", /^If a friend invited you, you can enter their referral code/);
  expect(
    "can I still add a referral code after I signed up",
    /or later on the Invite friends page under 'Have a friend's code\?'/,
  );
  expect("how much do I earn for referring someone", /you earn nothing for referring or inviting a friend/);
  expect("do I get a bonus for inviting friends", /^Referral rewards are not paid at the moment/);
});

Deno.test("questions about signing in, signing out and the account find what is true now", () => {
  const expect = (query: string, pattern: RegExp, area?: string) => {
    const hits = searchHelp(query, area);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  const lost = /^If your phone is lost or stolen, .* does not sign it out\. Write to support@suskiierrand\.com/;
  expect("I lost my phone, how do I sign it out", lost);
  expect("my phone was stolen", lost);
  expect("does signing out on the website sign out my phone", /in that browser only/);
  expect("sign out of all devices", /Support can sign your account out everywhere/);
  // Nobody has shown that a new password ends the other sign-ins, so no fact may say so.
  for (const f of FACTS) {
    assert(!/new password[^.]*\b(?:signs? (?:you )?out|ends|every device|other devices)\b/i.test(f.s), f.s);
  }
  expect("how do I set my home address", /on a map: search for the address/);
  expect("can I use Suskii in Kenya", /tells you so and lets you go on in a country where it is open/);
  expect("how do I choose my country when I sign up on the website", /it lists the countries where Suskii is open/);
  expect("I changed my mind about deleting my account", /Signing in alone does not stop the deletion/);
  expect("what happens to my meet-ups if I delete my account", /are cancelled at once and the people going are told/);
  expect("where is help and support in provider mode", /^In provider mode, Help & support, Settings, Wallet/, "safety");
});

Deno.test("questions about an errand, a PIN, a payout and a business find what is true now", () => {
  const expect = (query: string, pattern: RegExp, area?: string) => {
    const hits = searchHelp(query, area);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  expect("how long is my request open", /a scheduled errand stays open until the time you chose if that is later/);
  expect("when does my scheduled errand close", /a scheduled errand stays open until the time you chose/);
  expect("the provider says too many wrong PINs", /gives a new PIN and a fresh count/);
  expect("too many wrong tries for the PIN", /show you a new PIN, which starts a fresh count/, "provider");
  expect("can I add photos to my request", /^You can add photos to a request while you fill in the form/);
  expect("where is the errand", /about one kilometre around the pickup/, "provider");
  expect("when do I see the customer's address", /the exact pickup address once the customer has paid/, "provider");
  expect("which errand is my offer for", /^Each offer in My offers starts with the errand it is for/, "provider");
  expect("can I set my working hours", /There are no working hours to set/, "provider");
  expect("can my business get an invoice", /^Not available yet: Invoices from Suskii/);
  expect("someone is calling me about an errand", /'Someone is calling you about an errand\. Tap to answer\.'/);
  expect("why is there no sound when I get a call", /the channel 'Job alerts and calls'/);
  expect("how do I stop the beeping for new jobs", /the channel 'Job alerts and calls'/, "provider");
  expect("how do I report a provider", /tap 'Report or block' on the errand/);
  const otherWay = /^To pay another way after you picked bank transfer, USSD or mobile money, open the checkout again/;
  expect("how do I pay another way", otherWay);
  expect("I chose bank transfer but I want to pay with my card", otherWay);
  expect("can I change my payment method", otherWay);
  expect("I chose card in Rwanda, how do I change to mobile money", otherWay);
  expect("how far away are the new jobs in my feed", /within 30 km, nearest first and up to 50 at a time/, "provider");
  expect("how do I block a customer", /'Block this person' is on unless you switch it off/);
  expect("what can I write as the subject of a support ticket", /in your own words, up to 120 characters/);
  expect("how long does a withdrawal take", /usually within one working day/);
  expect("my payout failed", /the money is back in your balance/);
  expect("how do I get paid", /^Your earnings are held until .* Then you get paid/, "provider");
  expect("how do I add staff to my business", /type the person's email address and invite them/);
  expect("invite a worker to my business", /type the person's email address and invite them/);
  expect("how do I accept an invitation to a business", /^To accept an invitation to a business, sign in/);
  // An invitation sends no email, so no fact may tell somebody to wait for one.
  const invites = FACTS.filter((f) => /\binvitation|\binvite them\b/i.test(f.s));
  assert(invites.length > 1);
  for (const f of invites) assert(!/\b(?:emails? (?:them|you)|by email|(?<!not )send them an email)\b/i.test(f.s), f.s);
});

Deno.test("questions about Suskii Meet find what is true now", () => {
  const expect = (query: string, pattern: RegExp) => {
    const hits = searchHelp(query, "meet");
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  expect(
    "is Suskii Meet open to everyone",
    /^Suskii Meet is open to everyone aged 18 and over in Nigeria and Rwanda\./,
  );
  expect("how do I join Meet", /tap Continue\. By joining you agree to the Suskii Meet terms and community guidelines/);
  expect("what happens if I am under 18", /The phone is not blocked, and the account can try again after 30 days/);
  expect("why is my photo in review", /somebody on Suskii's team looks at the photo first/);
  expect("how do I report a meet-up", /tap 'Report this meet-up' or 'Block the host'/);
  expect("block someone hosting an event", /tap 'Report this meet-up' or 'Block the host'/);
  expect("how do I choose where my meet-up takes place", /marks it with a pin on the map/);
  expect("how do I choose the venue of my meet-up", /marks it with a pin on the map/);
  for (const q of ["how old do I have to be to use Meet", "can I use Meet if I am 17"]) {
    expect(q, /you have to be at least 18 years old to use it, and nobody aged 17 or younger can join/);
  }
  for (const q of ["my selfie was refused, what now", "I got a warning from Suskii Meet"]) {
    expect(q, /the top of the Account tab in Meet says so in words, in the app/);
  }
  expect(
    "do I need to give my date of birth to join a meet-up",
    /to host or join one you give your date of birth first/,
  );
  expect("where are the meet-ups I am going to", /My meet-ups lists the ones you host and the ones you are going to/);
  expect("how long does it take to look at my report", /Suskii does not promise how long a report takes/);
  expect("will I be told if a meet-up is taken down", /everyone going is told and the meet-up shows as cancelled/);
  expect("I blocked somebody who is coming to my meet-up", /they lose their place, and you lose yours at theirs/);
  expect(
    "does unblocking put me back on a meet-up",
    /Unblocking never brings back a match, a chat or a place at a meet-up/,
  );
  expect("what happens to my meet-ups if Meet is suspended", /The meet-ups you host are cancelled/);
});

// 2027-01-01 (ADR-0079): one email, about an ID that was approved or refused. It goes out only once its key is
// set, and nobody changes the facts on that day, so they have to be true before it and after it.
Deno.test("the facts about emails are true before the first one goes out and after it", () => {
  for (const f of FACTS) {
    // Told that there is none, people take a real one for a fraud.
    assert(!/by SMS or email|SMS, email|not by email|no emails?\b/i.test(f.s), f.s);
    // And nobody is promised one: it does not come with an alert, nor when the emails of the day are used up.
    if (/\bemail\b/i.test(f.s) && /\bID was\b|\babout your ID\b/i.test(f.s)) assert(/\bmay\b/.test(f.s), f.s);
  }
  const expect = (query: string, pattern: RegExp, area?: string) => {
    const hits = searchHelp(query, area);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  const real = /^Suskii never asks for your password or your ID number by email\./;
  expect("is the email about my ID real", real);
  expect("I got an email that says please send your ID again", real);
  expect("is this email from Suskii a scam", real, "safety");
  const answer = /Your verification page, in the app and on the website, always shows the answer/;
  expect("how do I know if my ID was approved", answer);
  expect("how will I be told that my ID was refused", answer, "provider");
  expect("will I get an email when my ID is approved", /Suskii may send you one short email instead/);
  expect("do you send notifications by email", /Only one may come by email/);
  expect("do you send SMS", /^Not available yet: Notifications by SMS or WhatsApp/);
});

// The same day, for the server parts of version 1.7: the tick follows the main photo (`20261230230000`), and
// an errand happens in the country of its account (`20261231110000`). Somebody who asks why has to be given
// the rule itself, so it has to be among the first three facts.
Deno.test("a lost tick and a place in another country are explained", () => {
  const expect = (query: string, pattern: RegExp, area?: string) => {
    const hits = searchHelp(query, area, 3);
    assert(hits.some((h) => pattern.test(h.statement)), `${query}: ${JSON.stringify(hits)}`);
  };
  // The apps that are out cannot put the photos in another order, so people remove one and send it again.
  const tick =
    /^Your blue tick belongs to the photos your selfie was compared with\. .* removed and sent again counts as a new one\. .* take a new selfie\.$/;
  expect("Why did my blue tick disappear?", tick);
  expect("I changed my main photo and lost the verified tick", tick);
  expect("How do I get my blue tick back?", tick, "meet");
  expect("I removed my photo and uploaded the same one again and the tick is gone", tick);
  const place = /have to be in the country your Suskii account is set to, .* one you saved keeps the country/;
  expect("Why can I not post my errand, the pin is in another country?", place);
  expect("I live in Rwanda and want an errand done in Nigeria", place);
  expect("can I order an errand in another country", place, "errands");
  // The apps that are out have no page where somebody picks the country, so no fact may send people to one.
  for (const f of FACTS) assert(!/(?:change|switch|pick)[^.]*country[^.]*\bin Settings\b/i.test(f.s), f.s);
});

// Facts are read out to members, so none may speak of our own papers, vendors or code.
Deno.test("no fact speaks of what only people inside the project know", () => {
  const inside =
    /\bPRD\b|\bbackend\b|the server supports|\bthrow\b|console sender|safety console|is contracted|\bPSTN\b|\bVoIP\b|legal pages|the terms promise|KYC vendor|\{\w+\}/i;
  for (const f of FACTS) assert(!inside.test(f.s), f.s);
});
