import { errorResponse } from "./http.ts";

// Request bodies are read with a ceiling. Every client body here is a few hundred bytes of JSON and
// a vendor's event a few kilobytes, so the caps are generous for honest callers and stop anybody
// else from making a function buffer whatever they care to send.

/** JSON from an app or the website. */
export const MAX_CLIENT_JSON_BYTES = 16 * 1024;
/** A device-integrity call carries an attestation, which is larger than ordinary JSON. */
export const MAX_INTEGRITY_BYTES = 32 * 1024;
/** A payment gateway's or a store's event. */
export const MAX_WEBHOOK_BYTES = 64 * 1024;

export class BodyTooLargeError extends Error {
  constructor(readonly limit: number) {
    super(`request body over ${limit} bytes`);
    this.name = "BodyTooLargeError";
  }
}

/**
 * The raw request body, refused past `maxBytes` without holding more than that in memory. A
 * declared Content-Length over the cap is refused unread; a body without one, or one that lies
 * about it, is counted as it streams in and abandoned at the first byte past the cap.
 */
export async function readBodyBytes(req: Request, maxBytes: number): Promise<Uint8Array<ArrayBuffer>> {
  const declared = req.headers.get("content-length")?.trim();
  if (declared && /^\d+$/.test(declared) && Number(declared) > maxBytes) throw new BodyTooLargeError(maxBytes);
  if (!req.body) return new Uint8Array(0);
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > maxBytes) {
      await reader.cancel().catch(() => {});
      throw new BodyTooLargeError(maxBytes);
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return bytes;
}

/** `readBodyBytes` decoded as UTF-8, the way `Request.text()` would. */
export async function readBody(req: Request, maxBytes: number): Promise<string> {
  return new TextDecoder().decode(await readBodyBytes(req, maxBytes));
}

export type JsonObjectBody<T> = { ok: true; value: T } | { ok: false; response: Response };

/**
 * A JSON object body for a client-facing function: 413 past the cap, 400 for anything that is not
 * a JSON object. The caller still validates every field it reads.
 */
export async function readJsonObject<T = Record<string, unknown>>(
  req: Request,
  maxBytes: number,
): Promise<JsonObjectBody<T>> {
  let text: string;
  try {
    text = await readBody(req, maxBytes);
  } catch (err) {
    return { ok: false, response: errorResponse(err instanceof BodyTooLargeError ? 413 : 400, "ERR_INVALID_ARGUMENT") };
  }
  let value: unknown;
  try {
    value = JSON.parse(text);
  } catch {
    return { ok: false, response: errorResponse(400, "ERR_INVALID_ARGUMENT") };
  }
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    return { ok: false, response: errorResponse(400, "ERR_INVALID_ARGUMENT") };
  }
  return { ok: true, value: value as T };
}
