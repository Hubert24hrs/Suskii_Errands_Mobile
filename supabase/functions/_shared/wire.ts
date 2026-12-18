// A database function refuses with a stable `ERR_*` code in its message (contracts/v1/error-codes).
// That code is the answer a client can act on; anything else from the database is our failure and
// belongs to the error tracker, not to the client.

const WIRE_CODE = /ERR_[A-Z0-9_]+/;

export class WireError extends Error {
  constructor(readonly code: string) {
    super(code);
    this.name = "WireError";
  }
}

/** The error to throw for a PostgREST error: a WireError when it carries a code, else a plain Error. */
export function wireErrorFrom(error: { message?: string }): Error {
  const code = error.message?.match(WIRE_CODE)?.[0];
  return code ? new WireError(code) : new Error(error.message ?? "database call failed");
}

/** The status a refusal is answered with: the database refused the request as it stands. */
export function wireStatus(code: string): number {
  if (code.endsWith("_NOT_FOUND")) return 404;
  if (code === "ERR_RATE_LIMITED") return 429;
  if (code === "ERR_INVALID_ARGUMENT") return 400;
  if (code === "ERR_UNAUTHENTICATED" || code === "ERR_PERMISSION_DENIED") return 403;
  return 409;
}
