import { assertEquals } from "@std/assert";
import { scrubEvent, scrubMessage } from "./scrub.ts";

Deno.test("quoted values in a message are replaced, its shape is kept", () => {
  assertEquals(
    scrubMessage('invalid input syntax for type uuid: "not-a-uuid"'),
    'invalid input syntax for type uuid: "…"',
  );
  assertEquals(scrubMessage("value 'a@b.example' and `x`"), 'value "…" and "…"');
  assertEquals(
    scrubMessage("Key (phone)=(+2348000000000) already exists."),
    "Key (phone)=(…) already exists.",
  );
  assertEquals(scrubMessage("database down"), "database down");
});

Deno.test("an unquoted email or phone number is replaced; ids, counts and times are kept", () => {
  assertEquals(
    scrubMessage("A user with email someone.else+tag@mail.example.ng already exists"),
    "A user with email <email> already exists",
  );
  assertEquals(scrubMessage("Invalid phone number +234 803 000 0000 for SMS"), "Invalid phone number <phone> for SMS");
  assertEquals(scrubMessage("phone +250788000000 is not allowed"), "phone <phone> is not allowed");
  const kept = "job 0b8d7c6e-1234-5678-9abc-def012345678 retried 3 times after 1734520000000 ms (+5)";
  assertEquals(scrubMessage(kept), kept);
});

Deno.test("an event's message and every exception value are scrubbed", () => {
  const event = {
    message: 'saw "secret"',
    exception: { values: [{ type: "Error", value: 'failed for "someone"' }, { type: "TypeError" }] },
  };
  scrubEvent(event);
  assertEquals(event.message, 'saw "…"');
  assertEquals(event.exception.values[0].value, 'failed for "…"');
  assertEquals(event.exception.values[1], { type: "TypeError" });
  assertEquals(scrubEvent({}), {});
});
