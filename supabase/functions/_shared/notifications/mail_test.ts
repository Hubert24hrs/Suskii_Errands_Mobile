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
  answer: (init: RequestInit) => Response | Promise<Response>,
  address: string | null = "ada@example.com",
  reason: string | null = null,
  system = "project-a",
) {
  const requests: { url: string; init: RequestInit }[] = [];
  const asked: string[] = [];
  return {
    requests,
    asked,
    sender: new ResendSender({
      apiKey: "made-up",
      system,
      address: (userId) => {
        asked.push(userId);
        return Promise.resolve({ address, reason });
      },
      fetch: ((url: string, init: RequestInit) => {
        requests.push({ url, init });
        return Promise.resolve(answer(init));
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
  assertEquals(headers.get("idempotency-key"), "project-a-notification-42");
  const body = JSON.parse(String(init.body));
  assertEquals(body.to, ["ada@example.com"]);
  assertEquals(body.from, "Suskii <no-reply@suskiierrand.com>");
  assertEquals(body.reply_to, "support@suskiierrand.com");
  assertEquals(body.subject, "Please send your ID again");
  for (const part of [body.text, body.html]) assert(part.includes("could not approve it"), part);
});

Deno.test("notice 42 of one of our systems is not notice 42 of another", async () => {
  const keys = new Set<string | null>();
  for (const system of ["project-a", "project-b"]) {
    const s = sender(ok, "ada@example.com", null, system);
    await s.sender.send(message(), [], signal());
    keys.add(new Headers(s.requests[0].init.headers).get("idempotency-key"));
  }
  assertEquals(keys.size, 2);
});

Deno.test("each email leads to one page, and to the right one", async () => {
  const pages = {
    id_approved: "https://app.suskiierrand.com/en/provider",
    id_refused: "https://app.suskiierrand.com/en/provider/verification",
  };
  assertEquals(Object.keys(MAILS).sort(), Object.keys(pages).sort());
  for (const [mail, page] of Object.entries(pages)) {
    const s = sender(ok);
    await s.sender.send(message({ mail }), [], signal());
    const body = JSON.parse(String(s.requests[0].init.body));
    assertEquals([...body.html.matchAll(/href="([^"]*)"/g)].map((m: RegExpMatchArray) => m[1]), [page]);
    assertEquals(body.text.match(/https?:\/\/\S+/g), [page]);
  }
});

// It also goes to somebody who is suspended, has asked for their account to be deleted, or has not filled in
// the provider form yet.
Deno.test("an ID that was approved: no word about what the person may do now", async () => {
  const s = sender(ok);
  await s.sender.send(message({ mail: "id_approved", titleKey: "notifKycApprovedTitle" }), [], signal());
  const body = JSON.parse(String(s.requests[0].init.body));
  assertEquals(body.subject, "Your ID is approved");
  assert(body.text.startsWith("We checked your ID and approved it.\n\nOpen Suskii to go on: https://"), body.text);
  for (const promise of [/you can/i, /\boffers?\b/i, /near you/i, /\brings?\b/i, /\bearn/i]) {
    assert(!promise.test(body.text), `${promise}: ${body.text}`);
  }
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

Deno.test("a refusal that would stay is final, and its name fits `reason_key`", async () => {
  for (
    const [answer, reason] of [
      [refused(429, "daily_quota_exceeded"), "resend_daily_quota_exceeded"],
      [refused(429, "monthly_quota_exceeded"), "resend_monthly_quota_exceeded"],
      [refused(401, "restricted_api_key"), "resend_restricted_api_key"],
      [refused(403, "invalid_api_key"), "resend_invalid_api_key"],
      [refused(422, "validation_error"), "resend_validation_error"],
      // The key was used before, for another text or another address. That is no proof that this one went out.
      [refused(409, "invalid_idempotent_request"), "resend_invalid_idempotent_request"],
    ] as const
  ) {
    const result = await sender(answer).sender.send(message(), [], signal());
    assertEquals(result, { ok: false, final: true, provider: "resend", reason });
    assert(/^[a-z0-9_]{3,60}$/.test(reason));
  }
});

Deno.test("one that passes by itself, and a fault of Resend's, is tried again", async () => {
  for (
    const [answer, reason] of [
      [refused(429, "rate_limit_exceeded"), "resend_rate_limit_exceeded"],
      // Without a name it may come from something between us and Resend.
      [refused(429), "resend_429"],
      [refused(404), "resend_404"],
      // The first try is still being answered.
      [refused(409, "concurrent_idempotent_requests"), "resend_concurrent_idempotent_requests"],
      [refused(503), "resend_503"],
      [refused(500, "Weird Näme; DROP"), "resend_weirdnmedrop"],
      [refused(500, "x".repeat(200)), `resend_${"x".repeat(40)}`],
    ] as const
  ) {
    const result = await sender(answer).sender.send(message(), [], signal());
    assertEquals(result, { ok: false, final: false, provider: "resend", reason });
    assert(/^[a-z0-9_]{3,60}$/.test(reason));
  }
});

Deno.test("a line that breaks is the worker's to count", async () => {
  const s = sender(() => Promise.reject(new TypeError("socket hang up")));
  await assertRejects(() => s.sender.send(message(), [], signal()), TypeError);
});

Deno.test("an answer that never comes is not waited for longer than the worker says", async () => {
  const s = sender((init) =>
    new Promise((_, reject) => init.signal?.addEventListener("abort", () => reject(init.signal?.reason)))
  );
  await assertRejects(() => s.sender.send(message(), [], AbortSignal.timeout(50)), DOMException);
});
