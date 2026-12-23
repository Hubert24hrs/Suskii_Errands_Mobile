// A typed address on its way to the `geocode` function, within that function's own limits. The
// same as in the app: packages/suskii_domain/lib/src/entities/place.dart. Import-free, so
// `node --test` can load it.

export const MIN_ADDRESS_SEARCH = 3;
export const MAX_ADDRESS_SEARCH = 200;

/** One line, single spaces: the server refuses control characters, and an address pasted from a
 * message can carry line breaks. */
export function addressSearchText(typed: string): string {
  return typed.replace(/[\s\p{Cc}]+/gu, ' ').trim();
}
