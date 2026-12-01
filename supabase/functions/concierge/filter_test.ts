import { assertEquals } from "@std/assert";
import { filterReply } from "./filter.ts";

Deno.test("an RWF amount the model made up is caught, a quoted one passes", () => {
  assertEquals(filterReply("About RWF 5,000.", ["RWF 5,000"]).unknownAmounts, []);
  assertEquals(filterReply("About FRw 9,000.", ["RWF 5,000"]).unknownAmounts, ["FRw 9,000"]);
  assertEquals(filterReply("Maybe 7000 francs.", []).unknownAmounts, ["7000 francs"]);
});
