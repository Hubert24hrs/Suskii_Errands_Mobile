// What the worker asks of the database and of Storage. Apart from `index.ts` so that a test can run it
// against a server that keeps silent or refuses.

import { createAdminClient, type CreateAdminClientOptions } from "@supabase/server/core";
import { CallFailed, type ClaimedEvent, ingestedArgs, type MediaWorkerDeps } from "./handler.ts";

/**
 * For each call, reading its answer included. The client has no limit of its own, and one call that
 * hangs would hold up the photos behind it until the platform ends the run.
 */
export const CALL_LIMIT_MS = 15_000;

type Failure = { message?: string; status?: number; statusCode?: string; code?: string };
type Answer<T> = { data: T; error: Failure | null; status?: number };

function isNotFound(error: Failure | null): boolean {
  if (!error) return false;
  return error.status === 404 || error.statusCode === "404" || /not.?found/i.test(error.message ?? "");
}

/** The call's data. Storage puts the status on the error, the database on the answer. */
async function answered<T>(call: string, asked: PromiseLike<Answer<T>>): Promise<T> {
  let answer: Answer<T>;
  try {
    answer = await asked;
  } catch {
    throw new CallFailed(call, "NO_ANSWER");
  }
  if (!answer.error) return answer.data;
  const { status = answer.status, code = "" } = answer.error;
  throw new CallFailed(call, `${status || "NO_ANSWER"} ${/^\w{1,40}$/.test(code) ? code : ""}`.trim());
}

export function connect(
  options: { env?: CreateAdminClientOptions["env"]; fetch?: typeof fetch; limitMs?: number } = {},
): Omit<MediaWorkerDeps, "scan" | "log"> {
  const { fetch: fetchFn = fetch, limitMs = CALL_LIMIT_MS } = options;
  const limited: typeof fetch = (input, init) => {
    const limit = AbortSignal.timeout(limitMs);
    return fetchFn(input, { ...init, signal: init?.signal ? AbortSignal.any([init.signal, limit]) : limit });
  };
  const admin = createAdminClient({ env: options.env, supabaseOptions: { global: { fetch: limited } } });
  const rpc = (name: string, args: Record<string, unknown>) => answered(name, admin.rpc(name, args));

  return {
    async claim(aggregates, limit) {
      return (await rpc("gateway_claim_outbox", { p_aggregates: aggregates, p_limit: limit }) ?? []) as ClaimedEvent[];
    },
    async complete(id) {
      await rpc("gateway_complete_outbox", { p_id: id });
    },
    async fail(id, reasonKey, retry) {
      await rpc("gateway_fail_outbox", { p_id: id, p_reason_key: reasonKey, p_retry: retry });
    },
    async unanswered(id) {
      await rpc("gateway_meet_media_unanswered", { p_event_id: id });
    },
    async download(bucket, path) {
      const read = async () => {
        // A stream, because the client's Blob would hold the file a second time.
        const { data, error } = await admin.storage.from(bucket).download(path).asStream();
        if (isNotFound(error)) return { data: null, error: null };
        return { data: data && new Uint8Array(await new Response(data).arrayBuffer()), error };
      };
      return await answered("download", read());
    },
    async upload(bucket, path, bytes, contentType) {
      await answered("upload", admin.storage.from(bucket).upload(path, bytes, { contentType, upsert: true }));
    },
    async remove(bucket, paths) {
      await answered("remove", admin.storage.from(bucket).remove(paths));
    },
    async waiting(kind, id) {
      const data = await rpc("gateway_meet_media_waiting", { p_kind: kind, p_id: id });
      return data as { waiting: boolean; stored: boolean; bytes: number | null };
    },
    async ingested(item) {
      const data = await rpc("gateway_meet_media_ingested", ingestedArgs(item)) as { accepted?: boolean } | null;
      return data?.accepted === true;
    },
    async failed(kind, id, reason) {
      const data = await rpc("gateway_meet_media_failed", { p_kind: kind, p_id: id, p_reason: reason }) as {
        recorded?: boolean;
      } | null;
      return data?.recorded === true;
    },
  };
}
