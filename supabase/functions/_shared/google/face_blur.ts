// Google Cloud Vision face detection, asked for one word: how likely is it that the largest face on
// a photo is blurred? (ADR-0073. The Meet photo worker asks it where `meet.photos.quality_checks`
// says so.)
//
// Read 2026-12-31 from docs.cloud.google.com/vision/docs (reference/rest/v1/Feature,
// reference/rest/v1/AnnotateImageResponse, detecting-faces): each face has `blurredLikelihood`, one
// of Google's levels, and a box around it. The order of the faces is not promised. Neither is it that
// this feature is answered at the EU address, so it is tried on staging before it is switched on.
//
// It is a request of its own and not a second question in the safety check's request. There an `error`
// about one picture makes the whole answer "not checked", and a photo would wait for a person because
// something could not be measured. For the same reason it has less time than that check, which runs
// beside it.
//
// Of the answer only the level and the box are read, and the box only to find the largest face.
// Nothing about a face leaves this file but that one word.

import { createVision, type Likelihood, LIKELIHOODS, pictureError, type VisionOptions } from "./safe_search.ts";

/** `NO_ANSWER` is everything from no account to an answer this file does not understand. */
export type FaceBlur = Likelihood | "NO_FACE" | "NO_ANSWER";

/** Never throws. */
export type FaceBlurCheck = (picture: Uint8Array, signal?: AbortSignal) => Promise<FaceBlur>;

/** For the token, the call and reading the answer. */
export const FACE_LIMIT_MS = 3_000;
/** Google sends ten unless told otherwise, and does not say that the largest come first. */
const MOST_FACES = 20;

type Corner = { x?: number; y?: number } | null;
type Face = { blurredLikelihood?: Likelihood; boundingPoly?: { vertices?: Corner[] } } | null;

export function createFaceBlur(
  serviceAccountJson: string | undefined,
  options: VisionOptions = {},
): FaceBlurCheck {
  const ask = createVision(serviceAccountJson, { type: "FACE_DETECTION", maxResults: MOST_FACES }, {
    ...options,
    timeoutMs: options.timeoutMs ?? FACE_LIMIT_MS,
  });
  return async (picture, signal) => {
    const result = await ask([picture], signal);
    if (!("answers" in result)) return "NO_ANSWER";
    const [answer] = result.answers;
    if (!answer || pictureError(answer)) return "NO_ANSWER";
    const faces = answer.faceAnnotations ?? [];
    if (!Array.isArray(faces)) return "NO_ANSWER";
    if (faces.length === 0) return "NO_FACE";
    const largest: Face = faces.reduce((a, b) => sizeOf(b) > sizeOf(a) ? b : a);
    const level = largest?.blurredLikelihood ?? "UNKNOWN";
    return LIKELIHOODS.includes(level) ? level : "NO_ANSWER";
  };
}

/** The area of a face's box. A corner that lies on an edge of the picture comes without its zero. */
function sizeOf(face: Face): number {
  const corners = face?.boundingPoly?.vertices;
  if (!Array.isArray(corners) || corners.length === 0) return 0;
  const [xs, ys] = [corners.map((c) => c?.x ?? 0), corners.map((c) => c?.y ?? 0)];
  return (Math.max(...xs) - Math.min(...xs)) * (Math.max(...ys) - Math.min(...ys)) || 0;
}
