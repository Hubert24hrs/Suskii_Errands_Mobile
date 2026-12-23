// Private storage objects shown on a screen: a float receipt, a request's own photos. Read with
// the signed-in session so the bucket's policy decides on every fetch and no shareable link is
// ever minted, the way the app reads proof photos (proofPhotoProvider in
// apps/mobile/lib/app/providers.dart).

import { supabaseGateway } from './repositories';

/** A float receipt: `receipts/<request id>/<file>`, the folder submit_float_receipt checks. */
export const RECEIPT_BUCKETS = ['receipts'] as const;

/** A request's photos: `request-media/<customer id>/<file>`. */
export const REQUEST_MEDIA_BUCKETS = ['request-media'] as const;

/** What the provider adds to show the work is done: `job-proofs/<request id>/<file>`, a photo or
 * a PDF, readable by both sides of the job. */
export const JOB_PROOF_BUCKETS = ['job-proofs'] as const;

/** A photo in a job's chat: `chat-media/<request id>/<file>`, the folder send_message checks. */
export const CHAT_MEDIA_BUCKETS = ['chat-media'] as const;

/**
 * The object's bytes from the first bucket that has it, or undefined on the mock backend,
 * which has no storage. Throws the last bucket's error when none of them answers.
 */
export async function readPrivateObject(
  buckets: readonly string[],
  path: string,
): Promise<Blob | undefined> {
  if (!supabaseGateway) return undefined;
  let failure: unknown;
  for (const bucket of buckets) {
    try {
      return await supabaseGateway.downloadObject(bucket, path);
    } catch (error) {
      failure = error;
    }
  }
  throw failure;
}
