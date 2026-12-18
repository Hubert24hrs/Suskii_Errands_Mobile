import { assertEquals, assertInstanceOf } from "@std/assert";
import { WireError, wireErrorFrom, wireStatus } from "./wire.ts";

Deno.test("a database refusal carrying a code becomes a WireError; anything else stays ours", () => {
  const refused = wireErrorFrom({ message: "ERR_PAYMENT_NOT_FOUND: no such payment" });
  assertInstanceOf(refused, WireError);
  assertEquals((refused as WireError).code, "ERR_PAYMENT_NOT_FOUND");
  const ours = wireErrorFrom({ message: 'relation "payments" does not exist' });
  assertEquals(ours instanceof WireError, false);
  assertEquals(wireErrorFrom({}) instanceof WireError, false);
});

Deno.test("a refusal is answered with the status its code implies", () => {
  assertEquals(wireStatus("ERR_PAYMENT_NOT_FOUND"), 404);
  assertEquals(wireStatus("ERR_RATE_LIMITED"), 429);
  assertEquals(wireStatus("ERR_INVALID_ARGUMENT"), 400);
  assertEquals(wireStatus("ERR_PERMISSION_DENIED"), 403);
  assertEquals(wireStatus("ERR_ILLEGAL_TRANSITION"), 409);
});
