import { assertEquals } from "@std/assert";
import { filterReply, filterSlot } from "./filter.ts";

Deno.test("an RWF amount the model made up is caught, a quoted one passes", () => {
  assertEquals(filterReply("About RWF 5,000.", ["RWF 5,000"]).unknownAmounts, []);
  assertEquals(filterReply("About FRw 9,000.", ["RWF 5,000"]).unknownAmounts, ["FRw 9,000"]);
  assertEquals(filterReply("Maybe 7000 francs.", []).unknownAmounts, ["7000 francs"]);
});

Deno.test("a CFA franc amount the model made up is caught, a quoted one passes", () => {
  assertEquals(filterReply("About CFA 5,000.", ["CFA 5,000"]).unknownAmounts, []);
  assertEquals(filterReply("About XOF 9,000.", ["CFA 5,000"]).unknownAmounts, ["XOF 9,000"]);
  assertEquals(filterReply("About FCFA 9,000.", []).unknownAmounts, ["FCFA 9,000"]);
});

Deno.test("dashes used as punctuation are rewritten, hyphens inside words stay", () => {
  assertEquals(
    filterReply("Got it — groceries from Spar. Where should they go?", []).reply,
    "Got it, groceries from Spar. Where should they go?",
  );
  assertEquals(
    filterReply("Usually ₦2,000–₦5,000 for this.", ["₦2,000", "₦5,000"]).reply,
    "Usually ₦2,000 to ₦5,000 for this.",
  );
  assertEquals(filterReply("It takes 2 – 3 hours.", []).reply, "It takes 2 to 3 hours.");
  assertEquals(filterReply("Sure - tap the card.", []).reply, "Sure, tap the card.");
  assertEquals(
    filterReply("Send the e-mail and the drop-off point —", []).reply,
    "Send the e-mail and the drop-off point",
  );
  assertEquals(filterReply("Done—tap Post.", []).reply, "Done, tap Post.");
});

Deno.test("a range stays a range whichever dash the model used", () => {
  assertEquals(
    filterReply("Usually ₦2,000 - ₦5,000 for this.", ["₦2,000", "₦5,000"]).reply,
    "Usually ₦2,000 to ₦5,000 for this.",
  );
  assertEquals(filterReply("It takes 2 - 3 hours.", []).reply, "It takes 2 to 3 hours.");
  assertEquals(filterReply("Open 9am – 5pm.", []).reply, "Open 9am to 5pm.");
  assertEquals(filterReply("Open 9am-5pm.", []).reply, "Open 9am-5pm.");
  assertEquals(filterReply("Mon – Fri works.", []).reply, "Mon to Fri works.");
  assertEquals(filterReply("Monday - Friday works.", []).reply, "Monday to Friday works.");
  assertEquals(filterReply("Jan–Mar is busy.", []).reply, "Jan to Mar is busy.");
  assertEquals(filterReply("Step 2 - tap Post.", []).reply, "Step 2, tap Post.");
  assertEquals(filterReply("On Monday - tap Post.", []).reply, "On Monday, tap Post.");
});

// Security pass 2026-12-18 (AI.5): a link written without "https://" or "www." is still a link.

Deno.test("a bare host is removed from a reply, with or without a path", () => {
  for (
    const [reply, expected] of [
      ["Pay at pay-me.ng today.", "Pay at today."],
      ["Message them on wa.me/2348031234567 instead.", "Message them on instead."],
      ["Join t.me/deals for more.", "Join for more."],
      ["Read bit.ly/3xYz first.", "Read first."],
      ["Book at fast-errands.com.ng or fast-errands.co.uk.", "Book at or ."],
      ["See suskiierrand.com.evil.ng now.", "See now."],
      ["See evilsuskiierrand.com now.", "See now."],
      ["Go to SCAM.XYZ/pay now.", "Go to now."],
    ]
  ) {
    const f = filterReply(reply, []);
    assertEquals(f.reply, expected, reply);
    assertEquals(f.removedLinks > 0, true, reply);
  }
});

Deno.test("the app's own links, numbers and ordinary words are not links", () => {
  for (
    const reply of [
      "Open suskiierrand.com/help for the guide.",
      "Open app.suskiierrand.com or www.suskiierrand.com/help.",
      "It is 2.5km away and costs ₦3,500.50.",
      "Meet at St.Mary church, then tap Done.Tap again.",
      "Send photo.jpg, e.g. the receipt, by 5 p.m. today.",
      "Use https://suskiierrand.com/help to read more.",
    ]
  ) {
    const f = filterReply(reply, ["₦3,500.50"]);
    assertEquals(f.reply, reply);
    assertEquals(f.removedLinks, 0, reply);
  }
});

Deno.test("an email address is still the redaction's, not a link", () => {
  const f = filterReply("Write to help@pay-me.ng today.", []);
  assertEquals(f.reply, "Write to [removed] today.");
  assertEquals(f.removedLinks, 0);
});

Deno.test("an errand field loses links and contact details, and keeps everything else", () => {
  assertEquals(filterSlot("Blue gate, call 08031234567 or visit pay-me.ng"), "Blue gate, call [removed] or visit");
  assertEquals(filterSlot("Opposite <PHONE_1>, by the bus stop"), "Opposite [removed], by the bus stop");
  assertEquals(filterSlot("Shop 12, Ikeja City Mall - 2nd floor"), "Shop 12, Ikeja City Mall - 2nd floor");
  assertEquals(filterSlot("Buy 2 bags of rice, about 50kg each"), "Buy 2 bags of rice, about 50kg each");
});
