// Error messages travel to the error tracker, and the values in them are what a database or a
// vendor quoted back: an input that failed a cast, a key that already exists. The shape of the
// message is what helps; the value is somebody's data. So anything quoted is replaced before an
// event leaves the function, whatever the call site remembered to do.

const QUOTED = /"[^"\n]*"|'[^'\n]*'|`[^`\n]*`/g;
// Postgres states a conflicting key as `Key (column)=(value)`.
const KEY_VALUE = /=\([^)\n]*\)/g;
// A vendor can also name the address or the number it refused without quoting it.
const EMAIL = /[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}/g;
const PHONE = /\+\d[\d ().-]{5,}\d/g;

export function scrubMessage(message: string): string {
  return message
    .replace(QUOTED, '"…"')
    .replace(KEY_VALUE, "=(…)")
    .replace(EMAIL, "<email>")
    .replace(PHONE, "<phone>");
}

export interface ScrubbableEvent {
  message?: string;
  exception?: { values?: Array<{ value?: string }> };
}

/** Scrubs an event's message and every exception value, in place. */
export function scrubEvent<T extends ScrubbableEvent>(event: T): T {
  if (typeof event.message === "string") event.message = scrubMessage(event.message);
  for (const exception of event.exception?.values ?? []) {
    if (typeof exception.value === "string") exception.value = scrubMessage(exception.value);
  }
  return event;
}
