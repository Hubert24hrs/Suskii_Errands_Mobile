import { assertEquals } from "@std/assert";

// The worker as it is deployed: the real `index.ts`, with a made-up database, Google and Resend on the line.
// It holds what no other test sees: the names of the settings, and of the database's functions and arguments.

const PERSON = "11111111-1111-4111-8111-111111111111";
const WORKER_KEY = "sb_secret_worker";

async function googleAccount(): Promise<string> {
  const pair = await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"],
  );
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  const kind = "PRIVATE KEY";
  return JSON.stringify({
    project_id: "made-up",
    client_email: "sender@google.test",
    private_key: `-----BEGIN ${kind}-----\n${btoa(String.fromCharCode(...der))}\n-----END ${kind}-----\n`,
    token_uri: "https://token.google.test/token",
  });
}

let account: string | undefined;
// The senders keep the `fetch` they were made with, so it stays the same one and is connected anew.
let connected: typeof fetch;
const line = ((input, init) => connected(input, init)) as typeof fetch;

/** One notice about an ID that was refused, for somebody with these phones. `breaks`: the lines that break. */
async function play(phones: string[], minutes: number, breaks: string[] = []) {
  const event = {
    id: 7,
    aggregate: "user",
    aggregate_id: PERSON,
    event_type: "notification.created",
    payload: {
      notification_id: 42,
      kind: "system",
      title_key: "notifKycRejectedTitle",
      body_key: "notifKycRejectedBody",
      params: { kind: "government_id", reason_key: "document_unreadable" },
      deep_link: "/verify",
      channels: ["push", "email"],
      urgent: false,
      mail: "id_refused",
    },
    attempts: 0,
  };
  let open = true;
  const database: [string, unknown][] = [];
  const alerts: string[] = [];
  // `once`: what makes a second request for the same email harmless.
  const emails: { to: string[]; as: string | null; once: string | null }[] = [];

  connected = async (input, init) => {
    const request = new Request(input, init);
    const { host, pathname } = new URL(request.url);
    const text = await request.text();
    if (host === "token.google.test") return Response.json({ access_token: "made-up", expires_in: 3600 });
    const body = JSON.parse(text);
    if (host === "fcm.googleapis.com") {
      if (breaks.includes(body.message.token)) throw new TypeError("connection reset");
      alerts.push(body.message.token);
      return Response.json({ name: "projects/made-up/messages/1" });
    }
    if (host === "api.resend.com") {
      const { headers } = request;
      emails.push({ to: body.to, as: headers.get("authorization"), once: headers.get("idempotency-key") });
      return Response.json({ id: "made-up" });
    }
    assertEquals(host, "made-up-project.supabase.co");
    const name = pathname.replace("/rest/v1/rpc/", "");
    database.push([name, body]);
    switch (name) {
      case "gateway_claim_outbox":
        event.attempts++;
        return Response.json(open ? [event] : []);
      case "dispatch_push_targets_for_kind":
        return Response.json(phones.map((token) => ({
          device_id: `phone-${token}`,
          platform: "android",
          push_token: token,
          voip_token: null,
          app_version: "1.6.1",
        })));
      case "dispatch_mail_address":
        return Response.json([{ address: "ada@example.com", reason: null }]);
      case "gateway_complete_outbox":
        open = false;
        return Response.json(true);
      default:
        return Response.json(1);
    }
  };

  const settings = {
    SUPABASE_URL: "https://made-up-project.supabase.co",
    SUPABASE_SECRET_KEYS: JSON.stringify({ default: "sb_secret_made_up", worker: WORKER_KEY }),
    SUPABASE_PUBLISHABLE_KEYS: JSON.stringify({ default: "sb_publishable_made_up" }),
    SUSKII_ENV: "production",
    FCM_SERVICE_ACCOUNT_JSON: account ??= await googleAccount(),
    RESEND_API_KEY: "made-up-mail",
  };
  // Every test file shares the one environment.
  const before = Object.keys(settings).map((name) => [name, Deno.env.get(name)] as const);
  const fetchBefore = globalThis.fetch;
  for (const [name, value] of Object.entries(settings)) Deno.env.set(name, value);
  globalThis.fetch = line;
  try {
    const { default: worker } = await import("./index.ts");
    for (let minute = 0; minute < minutes; minute++) {
      const response = await worker.fetch(
        new Request("https://worker.test/", { method: "POST", headers: { apikey: WORKER_KEY } }),
      );
      assertEquals(response.status, 200);
      await response.body?.cancel();
    }
  } finally {
    globalThis.fetch = fetchBefore;
    for (const [name, value] of before) value === undefined ? Deno.env.delete(name) : Deno.env.set(name, value);
  }
  return { database, alerts, emails };
}

const recorded = (channel: string, provider: string, status: string, reason: string | null): [string, unknown] => [
  "dispatch_record_notification",
  {
    p_notification_id: 42,
    p_user_id: PERSON,
    p_channel: channel,
    p_provider: provider,
    p_status: status,
    p_reason_key: reason,
  },
];

Deno.test("nobody's phone: the email goes to the address the database gives, once", async () => {
  const { database, alerts, emails } = await play([], 1);
  assertEquals(alerts, []);
  // It names the project, because two of our systems may send through one Resend account.
  const once = "made-up-project-notification-42";
  assertEquals(emails, [{ to: ["ada@example.com"], as: "Bearer made-up-mail", once }]);
  assertEquals(database, [
    ["gateway_claim_outbox", { p_aggregates: ["user"], p_limit: 50 }],
    ["dispatch_push_targets_for_kind", { p_user_id: PERSON, p_kind: "system" }],
    recorded("push", "fcm", "skipped", "no_registered_device"),
    ["dispatch_mail_address", { p_user_id: PERSON }],
    recorded("email", "resend", "sent", null),
    ["gateway_complete_outbox", { p_id: 7 }],
  ]);
});

Deno.test("two phones, and the line to the second one breaks: one alert, no second one later, and no email", async () => {
  const { database, alerts, emails } = await play(["first", "second"], 3, ["second"]);
  assertEquals(alerts, ["first"]);
  assertEquals(emails, []);
  assertEquals(database.slice(2, 5), [
    recorded("push", "fcm", "sent", null),
    recorded("email", "none", "skipped", "push_was_sent"),
    ["gateway_complete_outbox", { p_id: 7 }],
  ]);
});

Deno.test("the line to the phone seen last breaks: no alert to the older one, the email instead, once", async () => {
  const { database, alerts, emails } = await play(["first", "second"], 3, ["first"]);
  assertEquals([alerts, emails.length], [[], 1]);
  assertEquals(database.filter(([name]) => name === "dispatch_record_notification"), [
    recorded("push", "fcm", "failed", "sender_threw"),
    recorded("email", "resend", "sent", null),
  ]);
});
