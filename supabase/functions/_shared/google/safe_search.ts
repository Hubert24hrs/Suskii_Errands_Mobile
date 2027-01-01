// Google Cloud Vision SafeSearch: how likely is it that a picture shows nudity or violence?
// (ADR-0065; the Meet photo worker asks it before anybody sees a photo.)
//
// Read 2026-12-22 from docs.cloud.google.com/vision/docs (reference/rest/v1/images/annotate,
// reference/rest/v1/AnnotateImageResponse, ocr, supported-files, data-usage):
//   POST https://eu-vision.googleapis.com/v1/projects/{project}/locations/eu/images:annotate, scope
//   cloud-vision, a list of pictures per request, at most 10 MB of JSON.
//   A picture Google could not handle comes back as an `error` inside an HTTP 200.
//   An immediate request is processed in memory, not stored, and not used for training.
// `eu` is a listed location of this method, but the OCR page says that choosing a region "currently
// only applies to the OCR feature". So the EU address is used, and nothing here promises that the
// work stays in the EU.
//
// The answer is Google's levels, or "not checked" and why. Whatever this file does not understand is
// "not checked", never clean; the database decides what may be published. No picture, address or
// path is ever in an answer or an error, and neither is Google's message, which names the project:
// `detail` holds the HTTP status and Google's constants, enough to tell a switched-off API from a
// missing permission (RB-17).

import { Buffer } from "node:buffer";
import { parseServiceAccount, type ServiceAccount, ServiceAccountTokens, TokenError } from "./access_token.ts";

const CATEGORIES = ["adult", "spoof", "medical", "violence", "racy"] as const;
export const LIKELIHOODS = ["UNKNOWN", "VERY_UNLIKELY", "UNLIKELY", "POSSIBLE", "LIKELY", "VERY_LIKELY"] as const;

export type Likelihood = typeof LIKELIHOODS[number];
export type SafeSearchLevels = Record<typeof CATEGORIES[number], Likelihood>;

/**
 * Why a picture was not checked. Trying again can help with `unavailable` (429, 5xx, no answer in
 * time) and `bad_answer`; it cannot with `not_configured` (no usable account) or `refused`.
 */
export type NotCheckedReason = "not_configured" | "refused" | "unavailable" | "bad_answer";

export type SafeSearchResult =
  | { checked: true; levels: SafeSearchLevels[] }
  /** `levels` is there when Google did rate some of the pictures; the others are null. */
  | { checked: false; reason: NotCheckedReason; detail: string; levels?: (SafeSearchLevels | null)[] };

/** Levels for each picture, in the order given. Never throws. */
export type SafeSearchCheck = (pictures: Uint8Array[], signal?: AbortSignal) => Promise<SafeSearchResult>;

const SCOPE = "https://www.googleapis.com/auth/cloud-vision";
const MAX_REQUEST_BYTES = 10_000_000;
/** One limit for the token, the call and reading the answer. */
export const CHECK_LIMIT_MS = 10_000;
/** google.rpc.Code: DEADLINE_EXCEEDED, RESOURCE_EXHAUSTED, INTERNAL and UNAVAILABLE. */
const TRANSIENT_CODES = [4, 8, 13, 14];
const CONSTANT = /^[A-Z][A-Z0-9_]{1,62}$/;

type NotChecked = Extract<SafeSearchResult, { checked: false }>;

const notChecked = (reason: NotCheckedReason, detail: string): NotChecked => ({ checked: false, reason, detail });

const reasonFor = (status: number): NotCheckedReason =>
  status === 408 || status === 429 || status >= 500 ? "unavailable" : "refused";

/** What is asked about every picture of a request. */
export type Feature = { type: "SAFE_SEARCH_DETECTION" } | { type: "FACE_DETECTION"; maxResults: number };

export type VisionOptions = { project?: string; fetch?: typeof fetch; timeoutMs?: number };

/** Google's entry for each picture, in the order given, or why there are none. Never throws. */
export type VisionCheck = (
  pictures: Uint8Array[],
  signal?: AbortSignal,
) => Promise<{ answers: PictureAnswer[] } | NotChecked>;

export function createSafeSearch(
  serviceAccountJson: string | undefined,
  options: VisionOptions = {},
): SafeSearchCheck {
  const ask = createVision(serviceAccountJson, { type: "SAFE_SEARCH_DETECTION" }, options);
  return async (pictures, signal) => {
    const result = await ask(pictures, signal);
    return "answers" in result ? rate(result.answers) : result;
  };
}

export function createVision(
  serviceAccountJson: string | undefined,
  feature: Feature,
  options: VisionOptions = {},
): VisionCheck {
  let account: ServiceAccount;
  try {
    account = parseServiceAccount(serviceAccountJson ?? "");
  } catch {
    // The parser's message can quote the secret, so it stops here.
    const detail = serviceAccountJson ? "SECRET_UNREADABLE" : "SECRET_MISSING";
    return () => Promise.resolve(notChecked("not_configured", detail));
  }
  const fetchFn = options.fetch ?? fetch;
  const tokens = new ServiceAccountTokens(account, SCOPE, { fetch: options.fetch });
  const project = options.project || account.project_id;
  const url = `https://eu-vision.googleapis.com/v1/projects/${project}/locations/eu/images:annotate`;

  return async (pictures, signal) => {
    if (requestSize(pictures, feature) > MAX_REQUEST_BYTES) return notChecked("refused", "REQUEST_TOO_LARGE");

    const timeout = AbortSignal.timeout(options.timeoutMs ?? CHECK_LIMIT_MS);
    const limit = signal ? AbortSignal.any([signal, timeout]) : timeout;
    let response: Response;
    let text: string;
    try {
      const token = await tokens.get(limit);
      response = await fetchFn(url, {
        method: "POST",
        headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
        body: requestBody(pictures, feature),
        signal: limit,
      });
      text = await response.text();
    } catch (error) {
      if (error instanceof TokenError) {
        return error.status === null
          ? notChecked("not_configured", "KEY_UNREADABLE")
          : notChecked(reasonFor(error.status), `TOKEN ${error.status}`);
      }
      return notChecked("unavailable", limit.aborted ? "TIMEOUT" : "NETWORK");
    }
    if (!response.ok) return notChecked(reasonFor(response.status), refusalDetail(response.status, text));
    return readAnswer(text, pictures.length);
  };
}

function readAnswer(text: string, pictures: number): { answers: PictureAnswer[] } | NotChecked {
  let responses;
  try {
    responses = JSON.parse(text)?.responses;
  } catch {
    return notChecked("bad_answer", "NOT_JSON");
  }
  if (!Array.isArray(responses) || responses.length !== pictures) return notChecked("bad_answer", "WRONG_SHAPE");
  return { answers: responses };
}

function rate(answers: PictureAnswer[]): SafeSearchResult {
  const levels: (SafeSearchLevels | null)[] = [];
  const failures: NotChecked[] = [];
  for (const answer of answers) {
    const read = readPicture(answer);
    levels.push("reason" in read ? null : read);
    if ("reason" in read) failures.push(read);
  }
  if (failures.length === 0) return { checked: true, levels: levels as SafeSearchLevels[] };
  // A refusal is final for its picture, so another failure decides whether to ask again.
  const failure = failures.find((f) => f.reason !== "refused") ?? failures[0];
  return failures.length < answers.length ? { ...failure, levels } : failure;
}

/** An entry of Google's `responses`, as far as anything here looks at it. Any part can be missing. */
export type PictureAnswer = {
  error?: { code?: unknown };
  safeSearchAnnotation?: Record<string, unknown>;
  faceAnnotations?: unknown;
} | null;

/** Why Google could not handle this one picture, or null when it says nothing of the kind. */
export function pictureError(answer: PictureAnswer): NotChecked | null {
  if (!answer?.error) return null;
  const code = Number(answer.error.code);
  return notChecked(TRANSIENT_CODES.includes(code) ? "unavailable" : "refused", `CODE ${code}`);
}

function readPicture(answer: PictureAnswer): SafeSearchLevels | NotChecked {
  const error = pictureError(answer);
  if (error) return error;
  const annotation = answer?.safeSearchAnnotation;
  if (typeof annotation !== "object" || annotation === null) return notChecked("bad_answer", "NO_ANNOTATION");
  // A category that is left out is UNKNOWN, which the database holds.
  const found = CATEGORIES.map((category) => [category, annotation[category] ?? "UNKNOWN"]);
  if (!found.every(([, level]) => LIKELIHOODS.includes(level as Likelihood))) {
    return notChecked("bad_answer", "STRANGE_LEVEL");
  }
  return Object.fromEntries(found) as SafeSearchLevels;
}

/** "403 PERMISSION_DENIED SERVICE_DISABLED": the status and the constants of Google's error, nothing else of it. */
function refusalDetail(status: number, text: string): string {
  let constants: unknown[] = [];
  try {
    const error = JSON.parse(text)?.error;
    constants = [error?.status, ...(error?.details ?? []).map((d: { reason?: unknown }) => d?.reason)];
  } catch {
    // Not Google's error format: the status has to do.
  }
  return [status, ...constants.filter((c) => typeof c === "string" && CONSTANT.test(c))].join(" ");
}

const ascii = new TextEncoder();
const HEAD = ascii.encode('{"requests":[');
const BEFORE = ascii.encode('{"image":{"content":"');
const after = (feature: Feature) => ascii.encode(`"},"features":[${JSON.stringify(feature)}]}`);
const COMMA = ascii.encode(",");
const TAIL = ascii.encode("]}");
/** A multiple of three, so that only a picture's last piece ends in padding. Larger ones pile up in memory. */
const PIECE = 3 * 1024;

function requestSize(pictures: Uint8Array[], feature: Feature): number {
  const each = pictures.map((p) => BEFORE.length + 4 * Math.ceil(p.length / 3) + after(feature).length);
  return HEAD.length + each.reduce((sum, n) => sum + n, 0) + COMMA.length * (pictures.length - 1) + TAIL.length;
}

/**
 * The JSON, written piece by piece into one buffer. The usual `btoa(String.fromCharCode(...))` inside
 * `JSON.stringify` took a second or more of processor time for a 5 MB photo, against a few hundredths
 * of a second here (measured 2026-12-22), and kept four copies of it in memory; an Edge Function has
 * little of either, and the worker asks about several photos at once.
 */
function requestBody(pictures: Uint8Array[], feature: Feature): Uint8Array<ArrayBuffer> {
  const body = new Uint8Array(requestSize(pictures, feature));
  let at = 0;
  const put = (piece: Uint8Array) => {
    body.set(piece, at);
    at += piece.length;
  };
  put(HEAD);
  pictures.forEach((picture, n) => {
    if (n > 0) put(COMMA);
    put(BEFORE);
    const content = Buffer.from(picture.buffer, picture.byteOffset, picture.length);
    for (let i = 0; i < content.length; i += PIECE) {
      at += ascii.encodeInto(content.toString("base64", i, i + PIECE), body.subarray(at)).written;
    }
    put(after(feature));
  });
  put(TAIL);
  return body;
}
