import "@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "@supabase/server";
import { createAdminClient } from "@supabase/server/core";
import { log } from "../_shared/log.ts";
import { instrument } from "../_shared/observability.ts";
import { sentryReporterFromEnv } from "../_shared/sentry.ts";
import { type ClaimedEvent, createStorageWorker } from "./handler.ts";

// Invoked on a schedule, like the other workers. Drains `private.outbox` for the `storage`
// aggregate: the folders account erasure could not delete from SQL (audit 2026-09-27 Y.30), and
// the Meet evidence copies a report or a moderator's decision asks for (M1-PR4).
const admin = createAdminClient();

async function objectExists(bucket: string, path: string): Promise<boolean> {
  const slash = path.lastIndexOf("/");
  const { data, error } = await admin.storage.from(bucket).list(path.slice(0, slash), {
    limit: 1,
    search: path.slice(slash + 1),
  });
  if (error) throw new Error(error.message);
  return (data ?? []).some((entry) => entry.name === path.slice(slash + 1) && entry.id !== null);
}

const run = createStorageWorker({
  async claim(aggregates, limit) {
    const { data, error } = await admin.rpc("gateway_claim_outbox", {
      p_aggregates: aggregates,
      p_limit: limit,
    });
    if (error) throw new Error(error.message);
    return (data ?? []) as ClaimedEvent[];
  },
  async complete(id) {
    const { error } = await admin.rpc("gateway_complete_outbox", { p_id: id });
    if (error) throw new Error(error.message);
  },
  async fail(id, reasonKey, retry) {
    const { error } = await admin.rpc("gateway_fail_outbox", {
      p_id: id,
      p_reason_key: reasonKey,
      p_retry: retry,
    });
    if (error) throw new Error(error.message);
  },
  async list(bucket, folder, limit, offset) {
    const { data, error } = await admin.storage.from(bucket).list(folder, { limit, offset });
    if (error) throw new Error(error.message);
    // The Storage API reports a folder as an entry without an id.
    return (data ?? []).map((entry) => ({ name: entry.name, isFolder: entry.id === null }));
  },
  async remove(bucket, paths) {
    const { error } = await admin.storage.from(bucket).remove(paths);
    if (error) throw new Error(error.message);
  },
  async copy(bucket, from, to) {
    const { error } = await admin.storage.from(bucket).copy(from, to);
    if (!error) return "copied";
    // A refused copy is a retry finding its own earlier copy, a source already erased, or an
    // outage; listing the two folders tells them apart without parsing error text.
    if (await objectExists(bucket, to)) return "exists";
    if (!(await objectExists(bucket, from))) return "missing";
    throw new Error(error.message);
  },
  log,
});

export default {
  fetch: instrument(
    "storage-worker",
    withSupabase({ auth: "secret:worker", cors: "disabled" }, async () => {
      const result = await run();
      return new Response(JSON.stringify(result), {
        status: 200,
        headers: { "content-type": "application/json" },
      });
    }),
    { reporter: sentryReporterFromEnv() },
  ),
};
