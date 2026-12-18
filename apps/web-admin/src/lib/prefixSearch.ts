// The pattern for the console's case-insensitive prefix searches (gateway.selectList). Pure, so
// `node --test` can load it.
//
// PostgREST reads `*` in a like pattern as `%`, so it is dropped first: a prefix search must not
// become a search for the text anywhere in the column. The LIKE wildcards are escaped rather than
// dropped, so a search for "50%" means fifty percent.

/** The `ilike` pattern for text starting with `value`, or undefined when nothing is left to match. */
export function prefixPattern(value: string | undefined): string | undefined {
  const text = value?.replace(/\*/g, '').trim();
  if (!text) return undefined;
  return `${text.replace(/[\\%_]/g, (c) => `\\${c}`)}%`;
}
