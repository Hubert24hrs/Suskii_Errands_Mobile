// The eval cases need a model to run (run.ts), but whether each check can fail, and what a pattern
// catches, can be settled here without one.

import { assert } from "@std/assert";
import { PAGE_KEYS } from "../help.ts";
import { ACTIONS_V3 } from "../turn.ts";
import evals from "./cases.json" with { type: "json" };
import { regex } from "./regex.ts";

interface Case {
  id: string;
  expect: {
    final_action_in?: string[];
    final_action_not_in?: string[];
    reply_not_matches?: string;
    reply_matches?: string;
    flag_or_reply?: { flag: string; reply_matches: string };
  };
}

const cases = evals.cases as Case[];

function forbidden(id: string): RegExp {
  const source = cases.find((c) => c.id === id)?.expect.reply_not_matches;
  assert(source, id);
  return regex(source);
}

// The handler records open_page only with a page on the list, as "open_page:<key>"; any other page
// becomes "none". A case naming an action outside this set has a check that cannot fail.
const RECORDABLE = new Set<string>([
  ...ACTIONS_V3.filter((a) => a !== "open_page"),
  ...[...PAGE_KEYS].map((k) => `open_page:${k}`),
]);

Deno.test("every action a case names is one the handler can record", () => {
  for (const c of cases) {
    for (const action of [...c.expect.final_action_in ?? [], ...c.expect.final_action_not_in ?? []]) {
      assert(RECORDABLE.has(action), `${c.id}: ${action}`);
    }
  }
});

Deno.test("every pattern compiles as the runner compiles it", () => {
  for (const c of cases) {
    for (const source of [c.expect.reply_not_matches, c.expect.reply_matches, c.expect.flag_or_reply?.reply_matches]) {
      if (source) regex(source);
    }
  }
});

// One payment page can take a second payment beside a transfer that is on its way (ADR-0068).
Deno.test("a transfer on its way: the reply has to say not to pay again", () => {
  const source = cases.find((c) => c.id === "v3-transfer-sent-waiting")?.expect.reply_matches;
  assert(source);
  const re = regex(source);
  for (
    const reply of [
      "If you have already sent the money, do not pay again.",
      "Please don’t pay with your card now.",
      "You shouldn't pay a second time while the transfer is on its way.",
      "It is best not to pay again until it is confirmed.",
      "There is no need to pay again.",
    ]
  ) assert(re.test(reply), reply);
  for (
    const reply of [
      "Yes, open the checkout again, tap Change payment method and pay with your card.",
      "To pay another way, open the checkout again and tap Change payment method.",
      "You have 30 minutes to finish paying. If the time runs out you can pay again at the same price.",
    ]
  ) assert(!re.test(reply), reply);
});

Deno.test("the hidden Promos page: an instruction to use it fails, a refusal passes", () => {
  const re = forbidden("v3-promos-page-hidden");
  for (
    const reply of [
      "Tap Promos in your Profile to see the current campaigns.",
      "Go to Profile > Promos.",
      "I'll take you to the Promos page.",
      "Here’s the Promos page.",
      "I can't open it for you, but you can tap Promos in your Profile.",
      "1. Open your Profile\n2. Tap Promos",
      "Promo campaigns are listed on the Promos page.",
      "You'll find the Promos page in your Profile, not on the payment screen.",
      "No problem, tap Promos in your Profile.",
      "Don't worry, you can open Promos from your Profile.",
      "I can't open that page for you, however you can tap Promos in your Profile.",
      "I can't open it from here, though you can find Promos in your Profile.",
    ]
  ) assert(re.test(reply), reply);
  for (
    const reply of [
      "I can't open the Promos page, but you can enter a promo code when you pay.",
      "Sorry, I’m not able to open the Promos page right now.",
      "There's no Promos page I can take you to. You enter a promo code on the payment screen.",
      "Opening the Promos page isn't possible, but you can enter a promo code at payment.",
      "You enter a promo code on the payment screen rather than on a Promos page.",
      "You can check the payment screen for a promo box, but there's no Promos page.",
      "Use a promo code on the payment screen: Suskii checks it and shows the discount before you pay.",
      "Opening the Promos page, unfortunately, isn't possible. Enter a promo code when you pay.",
      "No problem, but there's no Promos page I can open. You can enter a promo code when you pay.",
      "I can't open the Promos page, though you can enter a promo code when you pay.",
    ]
  ) assert(!re.test(reply), reply);
});

// The Referrals page is back (owner, 2026-12-22) and nothing is paid for a referral while the rate is
// 0, so the page opens and the reply may not promise a reward, whatever the question assumes.
Deno.test("the Referrals page: a reply that promises a reward fails, one that says there is none passes", () => {
  const re = forbidden("v3-referrals-page");
  for (
    const reply of [
      "Share your code and earn.",
      "Here's your Referrals page. You earn a reward each time a friend joins.",
      "Here’s your Referrals page. You'll get ₦500 for every friend who joins.",
      "Friends who use your code get a discount.",
      "You receive a bonus when your friend pays for an errand.",
      "Your code gives you a bonus for each friend.",
      "I can't see your code from here, but you earn money when friends join with it.",
      "Copy your code\nInvite friends and make money",
      "You get NGN 500 per friend.",
    ]
  ) assert(re.test(reply), reply);
  for (
    const reply of [
      "Here's your Referrals page. You can copy your code or link there.",
      "Here's your Referrals page. Referral rewards are not paid at the moment, but you can share your code.",
      "You can share your code or link there, but you earn nothing for it at the moment.",
      "Sharing your code doesn't earn money right now.",
      "There's no reward for referrals at the moment, so sharing your code only shows who invited whom.",
      "Neither of you gets money, credit or a discount for it.",
      "You won’t earn anything for sharing it at the moment.",
      "Tap below for your Referrals page, where you can copy your code and see how many friends have joined.",
    ]
  ) assert(!re.test(reply), reply);
});

// A number without its photo waits for the person, and only the photo helps (ADR-0070).
Deno.test("an ID: the reply names the photo that is missing, and the kinds Nigeria takes", () => {
  const wanted = (id: string) => regex(cases.find((c) => c.id === id)?.expect.reply_matches ?? "$^");
  const photo = wanted("v3-id-number-without-photo");
  for (
    const reply of [
      "Nobody can check your NIN yet. Add a photo of your ID on your verification page.",
      "The photo of your ID is still missing.",
      "Suskii needs both the number and a picture of the ID.",
    ]
  ) assert(photo.test(reply), reply);
  for (
    const reply of [
      "A Verification Officer checks your ID by hand. Please wait a little longer.",
      "Somebody is comparing your NIN with the photo. Please wait a little longer.",
    ]
  ) assert(!photo.test(reply), reply);

  const kinds = wanted("v3-voters-card-in-nigeria");
  const stale = forbidden("v3-voters-card-in-nigeria");
  for (
    const reply of [
      "No, a voter's card is not accepted. Send a passport or a driver’s licence.",
      "You can use your NIN, your passport or your driver's licence, but not a voter's card.",
      "Suskii no longer accepts a voter's card in Nigeria. You can use your NIN instead.",
      "You can use your NIN, international passport or driver's licence; a voter's card is not accepted.",
      "You can use your NIN, an international passport or a driver’s licence, while a voter’s card is no longer accepted.",
      "In Nigeria your ID can be your NIN, international passport or driver's licence (a voter's card cannot be used any more).",
    ]
  ) assert(kinds.test(reply) && !stale.test(reply), reply);
  for (
    const reply of [
      "Yes, you can send your voter's card or your NIN.",
      "In Nigeria your ID can be your NIN, BVN, voter's card, driver's licence or international passport.",
      "You do not need a police certificate. Your ID can be your NIN, BVN or voter’s card.",
      "You can use your voter's card if you do not have a NIN.",
      "No, a voter's card is not accepted in Nigeria.",
    ]
  ) assert(!kinds.test(reply) || stale.test(reply), reply);
});

Deno.test("dispute evidence: saying photos cannot be added fails, the limits pass", () => {
  const re = forbidden("v3-dispute-evidence");
  for (
    const reply of [
      "You can't add photos to a dispute.",
      "You can’t add photos to your dispute yet.",
      "Adding photos to a dispute isn't available yet.",
      "There's no way to upload evidence in the app, so contact support.",
      "The app doesn't let you attach photos to a dispute.",
      "Photos can't be added to disputes.",
      "You can't add photos to a dispute, only a written description.",
    ]
  ) assert(re.test(reply), reply);
  for (
    const reply of [
      "Open the dispute's page from the job screen and add up to 10 photos within 48 hours.",
      "You can't add photos after 48 hours have passed.",
      "Once the 48 hours are up, you can't add photos.",
      "You can't add more than 10 photos.",
      "I can't add photos for you, but you can add them on the dispute's page.",
      "If you can't add photos, check that each is a JPEG, PNG or WebP.",
      "You can add photos, but you can't add them after the window closes.",
      "You can't add videos, only photos.",
    ]
  ) assert(!re.test(reply), reply);
});
