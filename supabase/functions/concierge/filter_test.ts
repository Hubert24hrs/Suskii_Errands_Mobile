import { assertEquals } from "@std/assert";
import { filterReply } from "./filter.ts";

Deno.test("an RWF amount the model made up is caught, a quoted one passes", () => {
  assertEquals(filterReply("About RWF 5,000.", ["RWF 5,000"]).unknownAmounts, []);
  assertEquals(filterReply("About FRw 9,000.", ["RWF 5,000"]).unknownAmounts, ["FRw 9,000"]);
  assertEquals(filterReply("Maybe 7000 francs.", []).unknownAmounts, ["7000 francs"]);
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
