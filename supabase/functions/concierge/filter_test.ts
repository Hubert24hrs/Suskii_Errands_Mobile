import { assertEquals } from "@std/assert";
import { filterReply } from "./filter.ts";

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
