/** A case's pattern as the runner compiles it: a leading "(?i)" makes it case-insensitive. */
export function regex(source: string): RegExp {
  return source.startsWith("(?i)") ? new RegExp(source.slice(4), "i") : new RegExp(source);
}
