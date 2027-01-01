import { assert, assertEquals, assertRejects } from "@std/assert";
import { MAILS, ResendSender } from "./mail.ts";
import type { NotificationMessage } from "./sender.ts";

const message = (extra: Partial<NotificationMessage> = {}): NotificationMessage => ({
  notificationId: 42,
  userId: "11111111-1111-4111-8111-111111111111",
  kind: "system",
  titleKey: "notifKycRejectedTitle",
  bodyKey: "notifKycRejectedBody",
  params: { kind: "government_id", reason_key: "document_unreadable", display_name: "Ada" },
  deepLink: "/verify",
  urgent: false,
  mail: "id_refused",
  ...extra,
});

function sender(
  answer: () => Response | Promise<Response>,
  address: string | null = "ada@example.com",
  reason: string | null = null,
) {
  const requests: { url: string; init: RequestInit }[] = [];
  const asked: string[] = [];
  return {
    requests,
    asked,
    sender: new ResendSender({
      apiKey: "made-up",
      address: (userId) => {
        asked.push(userId);
        return Promise.resolve({ address, reason });
      },
      fetch: ((url: string, init: RequestInit) => {
        requests.push({ url, init });
        return Promise.resolve(answer());
      }) as unknown as typeof fetch,
    }),
  };
}
const ok = () => Response.json({ id: "49a3999c" });
const refused = (status: number, name?: string) => () =>
  name === undefined ? new Response("oops", { status }) : Response.json({ name, message: "..." }, { status });
const signal = () => AbortSignal.timeout(1_000);

Deno.test("an ID that was refused: one email, to the confirmed address, with a way to send it again", async () => {
  const s = sender(ok);
  assertEquals(await s.sender.send(message(), [], signal()), { ok: true, provider: "resend" });
  assertEquals(s.asked, ["11111111-1111-4111-8111-111111111111"]);
  assertEquals(s.requests.length, 1);
  const { url, init } = s.requests[0];
  assertEquals([url, init.method], ["https://api.resend.com/emails", "POST"]);
  const headers = new Headers(init.headers);
  assertEquals(headers.get("authorization"), "Bearer made-up");
  // Without one Resend refuses the request, and with one a lost answer does not become a second email.
  assert(headers.get("user-agent"));
  assertEquals(headers.get("idempotency-key"), "notification-42");
  const body = JSON.parse(String(init.body));
  assertEquals(body.to, ["ada@example.com"]);
  assertEquals(body.from, "Suskii <no-reply@suskiierrand.com>");
  assertEquals(body.reply_to, "support@suskiierrand.com");
  assertEquals(body.subject, "Please send your ID again");
  for (const part of [body.text, body.html]) {
    assert(part.includes("https://app.suskiierrand.com/en/provider/verification"), part);
    assert(part.includes("could not approve it"), part);
  }
});

Deno.test("an ID that was approved says what comes next", async () => {
  const s = sender(ok);
  await s.sender.send(message({ mail: "id_approved", titleKey: "notifKycApprovedTitle" }), [], signal());
  const body = JSON.parse(String(s.requests[0].init.body));
  assertEquals(body.subject, "Your ID is approved");
  assert(body.text.includes("You can now send offers for errands near you."));
  assert(body.html.includes('<a href="https://app.suskiierrand.com/en/provider">Open Suskii</a>'));
});

Deno.test("no email names the person, the ID, the step or the reason", async () => {
  for (const mail of Object.keys(MAILS)) {
    const s = sender(ok);
    await s.sender.send(message({ mail }), [], signal());
    const body = JSON.parse(String(s.requests[0].init.body));
    const words = `${body.subject} ${body.text} ${body.html}`;
    for (const word of ["Ada", "government", "passport", "NIN", "unreadable", "11111111"]) {
      assert(!words.includes(word), `${mail} says ${word}`);
    }
    // Both forms say the same.
    for (const line of body.text.split("\n\n").filter((l: string) => !l.includes("https://"))) {
      assert(body.html.includes(line), `${mail}: only the plain form says "${line}"`);
    }
  }
});

Deno.test("a notice without an email asks for no address and sends nothing", async () => {
  for (const mail of [undefined, "", "toString", "job_status"]) {
    const s = sender(ok);
    assertEquals(await s.sender.send(message({ mail }), [], signal()), {
      ok: false,
      skipped: true,
      provider: "resend",
      reason: "no_mail_for_this_notice",
    });
    assertEquals([s.asked.length, s.requests.length], [0, 0]);
  }
});

Deno.test("no confirmed address, or enough for today: nothing is sent, and nothing failed", async () => {
  for (const [reason, expected] of [["mail_day_full", "mail_day_full"], [null, "mail_no_address"]] as const) {
    const s = sender(ok, null, reason);
    assertEquals(await s.sender.send(message(), [], signal()), {
      ok: false,
      skipped: true,
      provider: "resend",
      reason: expected,
    });
    assertEquals(s.requests.length, 0);
  }
});

Deno.test("what Resend refuses is a failure with its name, which fits `reason_key`", async () => {
  for (
    const [answer, reason] of [
      [refused(429, "daily_quota_exceeded"), "resend_daily_quota_exceeded"],
      [refused(401, "validation_error"), "resend_validation_error"],
      [refused(503), "resend_503"],
      [refused(500, "Weird Näme; DROP"), "resend_weirdnmedrop"],
      [refused(500, "x".repeat(200)), `resend_${"x".repeat(40)}`],
    ] as const
  ) {
    const result = await sender(answer).sender.send(message(), [], signal());
    assertEquals(result, { ok: false, provider: "resend", reason });
    assert(/^[a-z0-9_]{3,60}$/.test(reason));
  }
});

Deno.test("an email that went out before is not a failure, one that is going out is tried again", async () => {
  assertEquals(
    (await sender(refused(409, "invalid_idempotent_request")).sender.send(message(), [], signal())).ok,
    true,
  );
  assertEquals(
    (await sender(refused(409, "concurrent_idempotent_requests")).sender.send(message(), [], signal())).ok,
    false,
  );
});

Deno.test("a line that breaks is the worker's to count", async () => {
  const s = sender(() => Promise.reject(new TypeError("socket hang up")));
  await assertRejects(() => s.sender.send(message(), [], signal()), TypeError);
});
