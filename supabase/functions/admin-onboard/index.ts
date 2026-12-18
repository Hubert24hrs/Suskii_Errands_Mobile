import "@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "@supabase/server";
import { withBrowserCors } from "../_shared/http.ts";
import { log } from "../_shared/log.ts";
import { instrument } from "../_shared/observability.ts";
import { sentryReporterFromEnv } from "../_shared/sentry.ts";
import { AccountExistsError, createOnboardHandler, WireError } from "./handler.ts";

const WIRE_CODE = /ERR_[A-Z0-9_]+/;

function wire(error: { message?: string }): Error {
  const code = error.message?.match(WIRE_CODE)?.[0];
  return code ? new WireError(code) : new Error(error.message ?? "rpc failed");
}

const instrumented = instrument(
  "admin-onboard",
  withSupabase({ auth: "user" }, (req, ctx) =>
    createOnboardHandler({
      actorId: () => ctx.userClaims!.id,
      async authorise(country) {
        // As the admin: the database checks aal2, the role and the country.
        const { error } = await ctx.supabase.rpc(
          "admin_onboarding_authorise",
          { p_country: country },
        );
        if (error) throw wire(error);
      },
      async createUser({ email, phone, country }) {
        const { data, error } = await ctx.supabaseAdmin.auth.admin.createUser(
          {
            email,
            phone,
            email_confirm: email ? true : undefined,
            phone_confirm: phone ? true : undefined,
            user_metadata: { country_code: country },
          },
        );
        if (error || !data?.user) {
          const msg = String(error?.message ?? "").toLowerCase();
          if (
            msg.includes("already") || msg.includes("exists") ||
            (error as { status?: number })?.status === 422
          ) {
            throw new AccountExistsError();
          }
          throw new Error(error?.message ?? "no user");
        }
        return data.user.id;
      },
      async complete(actor, userId, payload) {
        const { data, error } = await ctx.supabaseAdmin.rpc(
          "gateway_complete_onboarding",
          {
            p_actor: actor,
            p_user_id: userId,
            p_payload: payload,
          },
        );
        if (error) throw wire(error);
        return {
          organization_id: (data as { organization_id?: string } | null)?.organization_id ??
            null,
        };
      },
      async deleteUser(userId) {
        const { error } = await ctx.supabaseAdmin.auth.admin.deleteUser(
          userId,
        );
        if (error) throw new Error(error.message);
      },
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
