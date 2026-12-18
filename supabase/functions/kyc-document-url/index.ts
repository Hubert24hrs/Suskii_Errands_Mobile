import "@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "@supabase/server";
import { withBrowserCors } from "../_shared/http.ts";
import { log } from "../_shared/log.ts";
import { instrument } from "../_shared/observability.ts";
import { sentryReporterFromEnv } from "../_shared/sentry.ts";
import { AccessRefusedError, createDocumentUrlHandler } from "./handler.ts";

const WIRE_CODE = /ERR_[A-Z0-9_]+/;

const instrumented = instrument(
  "kyc-document-url",
  withSupabase({ auth: "user" }, (req, ctx) =>
    createDocumentUrlHandler({
      async requestAccess(uploadRef, reasonCode) {
        // As the officer: the database checks aal2, the role and the folder, and audits.
        const { data, error } = await ctx.supabase.rpc("request_document_access", {
          p_upload_ref: uploadRef,
          p_reason_code: reasonCode,
        });
        if (error) {
          const code = error.message?.match(WIRE_CODE)?.[0];
          if (code) throw new AccessRefusedError(code);
          throw new Error(error.message);
        }
        return String(data);
      },
      async sign(path, ttlSeconds) {
        const { data, error } = await ctx.supabaseAdmin.storage.from("kyc-docs")
          .createSignedUrl(path, ttlSeconds);
        if (error || !data?.signedUrl) throw new Error(error?.message ?? "no signed url");
        return data.signedUrl;
      },
      async requestMeetVerificationAccess(verificationId, reasonCode) {
        // As the staff member: the database checks aal2, the TOTP code, role and scope, and audits.
        const { data, error } = await ctx.supabase.rpc("admin_meet_verification_access", {
          p_verification_id: verificationId,
          p_reason_code: reasonCode,
        });
        if (error) {
          const code = error.message?.match(WIRE_CODE)?.[0];
          if (code) throw new AccessRefusedError(code);
          throw new Error(error.message);
        }
        return String(data);
      },
      async signMeetVerify(path, ttlSeconds) {
        const { data, error } = await ctx.supabaseAdmin.storage.from("meet-verify")
          .createSignedUrl(path, ttlSeconds);
        if (error || !data?.signedUrl) throw new Error(error?.message ?? "no signed url");
        return data.signedUrl;
      },
      now: () => Date.now(),
      log,
    })(req)),
  { reporter: sentryReporterFromEnv() },
);

// The admin console calls this from the browser. CORS is outermost: the preflight carries no
// Authorization header, so it is answered before the session check, and the 500 an uncaught
// error becomes still reaches the page with the headers it needs to read it.
export default {
  fetch: (req: Request) => withBrowserCors(req, instrumented),
};
