import "@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "@supabase/server";
import { createFaceBlur } from "../_shared/google/face_blur.ts";
import { createSafeSearch } from "../_shared/google/safe_search.ts";
import { log } from "../_shared/log.ts";
import { instrument } from "../_shared/observability.ts";
import { sentryReporterFromEnv } from "../_shared/sentry.ts";
import { createMeetMediaWorker } from "./handler.ts";
import { connect } from "./service.ts";

// Invoked every minute by `meet-media-dispatch` through `private.invoke_edge_worker`, with the
// same named secret API key as the other workers. Drains `private.outbox` for the `meet_media`
// aggregate: photos `meet_submit_photo` queued (Meet v5 design §2.7).
//
// Google's check (ADR-0065) uses the concierge's service account, with a token for Cloud Vision
// only. Without a usable VERTEX_SERVICE_ACCOUNT_JSON the worker still runs: every photo goes on as
// "not checked" and waits for a person. The question about blur (ADR-0073) uses the same account,
// and is asked only where the database says so.
const account = Deno.env.get("VERTEX_SERVICE_ACCOUNT_JSON");
const project = Deno.env.get("VERTEX_PROJECT");
const run = createMeetMediaWorker({
  ...connect(),
  scan: createSafeSearch(account, { project }),
  blur: createFaceBlur(account, { project }),
  log,
});

export default {
  fetch: instrument(
    "meet-media-worker",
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
