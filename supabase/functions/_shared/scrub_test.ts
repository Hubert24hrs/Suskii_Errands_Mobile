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
