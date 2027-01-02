import { assertEquals } from "@std/assert";
import { ResendSender } from "../_shared/notifications/mail.ts";
import {
  ConsoleNotificationSender,
  consoleSenders,
  type DeliveryResult,
  type NotificationMessage,
  type NotificationSender,
  payloadIsSafe,
  pushPayload,
} from "../_shared/notifications/sender.ts";
import {
  type ClaimedEvent,
  createNotificationsWorker,
  targetsForKind,
  versionAtLeast,
  type WorkerDeps,
} from "./handler.ts";

function senders(environment = "development"): Map<string, NotificationSender> {
  return new Map(
    (["push", "sms", "email", "whatsapp"] as const).map((
      c,
    ) => [c, new ConsoleNotificationSender(c, environment)]),
  );
}

function deps(events: ClaimedEvent[], overrides: Partial<WorkerDeps> = {}) {
  const calls: string[] = [];
  const base: WorkerDeps = {
    senders: senders(),
    claim: () => Promise.resolve(events),
    complete: (id) => {
      calls.push(`complete:${id}`);
      return Promise.resolve();
    },
    fail: (id, reason, retry) => {
      calls.push(`fail:${id}:${reason}:${retry}`);
      return Promise.resolve();
    },
    pushTargets: () => Promise.resolve([{ deviceId: "d1", platform: "android" as const, pushToken: "tok" }]),
    recordDelivery: (_id, _user, channel, provider, status, reason) => {
      calls.push(`${channel}:${status}:${provider}:${reason ?? ""}`);
      return Promise.resolve();
    },
    log: () => {},
    ...overrides,
  };
  return { deps: base, calls };
}

function notification(channels: string[], extra: Record<string, unknown> = {}): ClaimedEvent {
  return {
    id: 1,
    aggregate: "user",
    aggregate_id: "11111111-1111-4111-8111-111111111111",
    event_type: "notification.created",
    payload: {
      notification_id: 42,
      kind: "job_status",
      title_key: "notification.job.assigned.title",
      body_key: "notification.job.assigned.body",
      params: { request_id: "req-1", amount_minor: 10000, currency: "NGN" },
      deep_link: "/jobs/req-1",
      channels,
      urgent: true,
      ...extra,
    },
    attempts: 1,
  };
}

Deno.test("each decided channel is sent and recorded separately", async () => {
  const { deps: d, calls } = deps([notification(["push", "sms"])]);
  const result = await createNotificationsWorker(d)();
  assertEquals(result, { claimed: 1, completed: 1, failed: 0, delivered: 2 });
  assertEquals(calls, ["push:sent:console:", "sms:sent:console:", "complete:1"]);
});

Deno.test("the worker does not second-guess the channel decision", async () => {
  // Quiet hours, or everything switched off: `notify` already decided, and an empty list is that
  // decision rather than a mistake.
  const { deps: d, calls } = deps([notification([])]);
  const result = await createNotificationsWorker(d)();
  assertEquals(result.completed, 1);
  assertEquals(calls, ["complete:1"]);
});

Deno.test("a failed push does not stop the SMS", async () => {
  const s = senders();
  s.set("push", {
    name: "broken",
    channel: "push",
    send: () => Promise.resolve({ ok: false, provider: "broken", reason: "token_expired" }),
  });
  const { deps: d, calls } = deps([notification(["push", "sms"])], { senders: s });
  const result = await createNotificationsWorker(d)();
  // Somebody who missed a job because their push token was stale should still get the text.
  assertEquals(calls, ["push:failed:broken:token_expired", "sms:sent:console:", "complete:1"]);
  assertEquals(result.delivered, 1);
});

Deno.test("an event is only retried when every channel failed", async () => {
  const s = senders();
  for (const c of ["push", "sms"] as const) {
    s.set(c, {
      name: "broken",
      channel: c,
      send: () => Promise.resolve({ ok: false, provider: "broken", reason: "vendor_down" }),
    });
  }
  const { deps: d, calls } = deps([notification(["push", "sms"])], { senders: s });
  const result = await createNotificationsWorker(d)();
  assertEquals(result.failed, 1);
  assertEquals(calls.at(-1), "fail:1:ERR_NOTIFICATION_UNDELIVERED:true");
});

Deno.test("a channel with no sender is skipped, not failed", async () => {
  const s = senders();
  s.delete("whatsapp");
  const { deps: d, calls } = deps([notification(["push", "whatsapp"])], { senders: s });
  await createNotificationsWorker(d)();
  // Nothing went wrong; something is not configured, and the two deserve different alerts.
  assertEquals(calls, ["push:sent:console:", "whatsapp:skipped:none:no_sender_configured", "complete:1"]);
});

// ---------------------------------------------------------------------------
// The email about an ID that was decided (ADR-0079). The channel "email" alone means nothing: before 1.6.1 both
// apps stored it as on with any other switch.
// ---------------------------------------------------------------------------
Deno.test("the email a notice names reaches the sender, and a notice without one is done all the same", async () => {
  const named: (string | undefined)[] = [];
  const s = senders();
  s.set("push", {
    name: "fcm",
    channel: "push",
    send: () => Promise.resolve({ ok: false, provider: "fcm", reason: "no_registered_device" }),
  });
  s.set("email", {
    name: "resend",
    channel: "email",
    send: (m: NotificationMessage) => {
      named.push(m.mail);
      return Promise.resolve(
        m.mail
          ? { ok: true, provider: "resend" }
          : { ok: false, skipped: true, provider: "resend", reason: "no_mail_for_this_notice" },
      );
    },
  });
  const { deps: d, calls } = deps([
    notification(["push", "email"], { mail: "id_refused" }),
    { ...notification(["push", "email"]), id: 2 },
    { ...notification(["push", "email"], { mail: 7 }), id: 3 },
  ], { senders: s });
  const result = await createNotificationsWorker(d)();
  // The one that names an email comes last.
  assertEquals(named, [undefined, undefined, "id_refused"]);
  assertEquals(result, { claimed: 3, completed: 3, failed: 0, delivered: 1 });
  assertEquals(calls, [
    ...[2, 3].flatMap((id) => [
      "push:skipped:fcm:no_registered_device",
      "email:skipped:resend:no_mail_for_this_notice",
      `complete:${id}`,
    ]),
    "push:skipped:fcm:no_registered_device",
    "email:sent:resend:",
    "complete:1",
  ]);
});

Deno.test("the email goes out only when no alert did", async () => {
  const email: NotificationSender = {
    name: "resend",
    channel: "email",
    send: () => Promise.resolve({ ok: true, provider: "resend" }),
  };
  const withPush = (answer: { ok: boolean; reason?: string }) => {
    const s = senders();
    s.set("push", { name: "fcm", channel: "push", send: () => Promise.resolve({ provider: "fcm", ...answer }) });
    return s.set("email", email);
  };
  for (
    const [push, expected] of [
      [{ ok: true }, ["push:sent:fcm:", "email:skipped:none:push_was_sent"]],
      // The app was deleted, or Google is out: the person still learns it.
      [{ ok: false, reason: "fcm_dead_token" }, ["push:failed:fcm:fcm_dead_token", "email:sent:resend:"]],
      [{ ok: false, reason: "no_registered_device" }, ["push:skipped:fcm:no_registered_device", "email:sent:resend:"]],
    ] as const
  ) {
    // The order on the event does not matter.
    const { deps: d, calls } = deps([notification(["email", "push"], { mail: "id_approved" })], {
      senders: withPush(push),
    });
    await createNotificationsWorker(d)();
    assertEquals(calls, [...expected, "complete:1"]);
  }
  // Alerts are switched off, so there is nothing to wait for.
  const { deps: d, calls } = deps([notification(["email"], { mail: "id_approved" })], {
    senders: withPush({ ok: true }),
  });
  await createNotificationsWorker(d)();
  assertEquals(calls, ["email:sent:resend:", "complete:1"]);
});

Deno.test("what was recorded about ordinary notices is recorded as before", async () => {
  // Somebody with the old setting: the alert went out, and nobody sends emails here.
  const { deps: d, calls } = deps([notification(["push", "email"])], { senders: sendersWith({ push: { ok: true } }) });
  await createNotificationsWorker(d)();
  assertEquals(calls, ["push:sent:fcm:", "email:skipped:none:no_sender_configured", "complete:1"]);
});

/** Senders that always give these answers, and none for a channel that has no answer here. */
function sendersWith(answers: { push?: Partial<DeliveryResult>; email?: Partial<DeliveryResult> | Error }) {
  const s = new Map<string, NotificationSender>();
  for (const [channel, name] of [["push", "fcm"], ["email", "resend"]] as const) {
    const answer = answers[channel];
    if (!answer) continue;
    s.set(channel, {
      name,
      channel,
      send: () =>
        answer instanceof Error ? Promise.reject(answer) : Promise.resolve({ ok: false, provider: name, ...answer }),
    });
  }
  return s;
}
const noPhone = { reason: "no_registered_device" };
const mailEvent = (attempts: number) => ({ ...notification(["push", "email"], { mail: "id_approved" }), attempts });

Deno.test("an email that could not be sent is tried again when nothing else reached them", async () => {
  const { deps: d, calls } = deps([mailEvent(1)], {
    senders: sendersWith({ push: noPhone, email: { reason: "resend_503" } }),
  });
  await createNotificationsWorker(d)();
  assertEquals(calls, [
    "push:skipped:fcm:no_registered_device",
    "email:failed:resend:resend_503",
    "fail:1:ERR_NOTIFICATION_UNDELIVERED:true",
  ]);
});

Deno.test("a refusal that would stay ends it at once, unless the alert may still get through", async () => {
  const email = { reason: "resend_daily_quota_exceeded", final: true };
  for (const [push, again] of [[noPhone, false], [{ reason: "fcm_unavailable" }, true]] as const) {
    const { deps: d, calls } = deps([mailEvent(1)], { senders: sendersWith({ push, email }) });
    const result = await createNotificationsWorker(d)();
    assertEquals(calls.slice(1), [
      "email:failed:resend:resend_daily_quota_exceeded",
      `fail:1:ERR_NOTIFICATION_UNDELIVERED:${again}`,
    ]);
    assertEquals(result, { claimed: 1, completed: 0, failed: 1, delivered: 0 });
  }
});

/** One event in a queue that hands it out and takes it back as `private.claim_outbox` and its neighbours do. */
function queueOf(event: ClaimedEvent) {
  const row = { ...event, attempts: 0, open: true, error: "" };
  // Whether `outbox_stuck` would have counted it at any moment, also while a run is at work.
  const queue = { row, stuck: false };
  const look = () => void (queue.stuck ||= row.open && row.attempts >= 8);
  return Object.assign(queue, {
    claim: () => {
      if (!row.open || row.attempts >= 8) return Promise.resolve([]);
      row.attempts++;
      look();
      return Promise.resolve([{ ...row }]);
    },
    complete: () => Promise.resolve(void (row.open = false)),
    fail: (_id: number, reason: string, retry: boolean) => {
      Object.assign(row, { error: reason, open: retry });
      return Promise.resolve(look());
    },
  });
}

Deno.test("a mail company that is away for an hour never looks like a queue that is stuck", async () => {
  for (
    const [push, email, reason] of [
      [noPhone, { reason: "resend_503" }, "resend_503"],
      [noPhone, new TypeError("connection reset"), "sender_threw"],
      // Google is away as well. With a working mail company this one would be done after one try.
      [{ reason: "fcm_unavailable" }, { reason: "resend_503" }, "resend_503"],
    ] as const
  ) {
    const queue = queueOf(mailEvent(0));
    const { deps: d, calls } = deps([], { ...queue, senders: sendersWith({ push, email }) });
    for (let minute = 0; minute < 60; minute++) await createNotificationsWorker(d)();
    assertEquals(queue.stuck, false);
    assertEquals([queue.row.open, queue.row.error], [false, "ERR_NOTIFICATION_UNDELIVERED"]);
    assertEquals(calls.filter((c) => c.startsWith("email")), Array(7).fill(`email:failed:resend:${reason}`));
  }
});

Deno.test("nor does one of our own calls that fails after the last try", async () => {
  const { deps: d, calls } = deps([mailEvent(7)], {
    senders: sendersWith({ push: noPhone, email: { reason: "resend_503" } }),
    recordDelivery: (_id, _user, channel) =>
      channel === "email" ? Promise.reject(new Error("no database")) : Promise.resolve(),
  });
  await createNotificationsWorker(d)();
  assertEquals(calls, ["fail:1:ERR_INTERNAL:false"]);
});

Deno.test("an alert that cannot be sent still sounds the alarm, as it did before there were emails", async () => {
  for (
    const [name, event, email] of [
      ["an ordinary notice", notification(["push"]), undefined],
      ["an ID that was decided, without the key for emails", mailEvent(0), undefined],
      ["an ID that was decided, and the day's emails are used up", mailEvent(0), {
        skipped: true,
        reason: "mail_day_full",
      }],
    ] as const
  ) {
    const queue = queueOf(event);
    const { deps: d } = deps([], { ...queue, senders: sendersWith({ push: { reason: "fcm_unavailable" }, email }) });
    for (let minute = 0; minute < 10; minute++) await createNotificationsWorker(d)();
    assertEquals([queue.stuck, queue.row.open], [true, true], name);
  }
  // Nor is it given up early when a call of ours fails.
  for (const event of [notification(["push"]), mailEvent(0)]) {
    const { deps: d, calls } = deps([{ ...event, attempts: 8 }], {
      pushTargets: () => Promise.reject(new Error("no database")),
    });
    await createNotificationsWorker(d)();
    assertEquals(calls, ["fail:1:ERR_INTERNAL:true"]);
  }
});

Deno.test("no alert and no call waits for an email: the notices that name one come last", async () => {
  const order: string[] = [];
  const spy = (channel: "push" | "email"): NotificationSender => ({
    name: channel,
    channel,
    send: (m) => {
      order.push(`${channel} ${m.notificationId}`);
      return Promise.resolve(
        channel === "push" ? { ok: false, provider: "fcm", ...noPhone } : { ok: true, provider: "resend" },
      );
    },
  });
  const event = (id: number, extra: Record<string, unknown> = {}): ClaimedEvent => ({
    ...notification(extra.mail ? ["push", "email"] : ["push"], { notification_id: id, ...extra }),
    id,
  });
  // As the database handed them out: the others keep their order.
  const claimed = [
    event(11, { mail: "id_refused" }),
    event(14, { kind: "call_incoming" }),
    event(12),
    event(13, { mail: "id_approved" }),
    event(10),
  ];
  const { deps: d } = deps(claimed, { senders: new Map([["push", spy("push")], ["email", spy("email")]]) });
  await createNotificationsWorker(d)();
  assertEquals(order, ["push 14", "push 12", "push 10", "push 11", "email 11", "push 13", "email 13"]);
});

/** Writes down every time limit that is asked for, and lets each of them pass in no time. */
async function withShortLimits(work: () => Promise<unknown>): Promise<number[]> {
  const asked: number[] = [];
  const real = AbortSignal.timeout;
  AbortSignal.timeout = (ms) => {
    asked.push(ms);
    return real.call(AbortSignal, 20);
  };
  try {
    await work();
  } finally {
    AbortSignal.timeout = real;
  }
  return asked;
}

Deno.test("a mail company that does not answer costs a run ten seconds, however many emails wait", async () => {
  let left = 0;
  const s = sendersWith({ push: noPhone });
  s.set(
    "email",
    new ResendSender({
      apiKey: "made-up",
      system: "project-a",
      address: () => Promise.resolve({ address: "ada@example.com", reason: null }),
      // As `fetch` does it: with a limit that has passed, nothing leaves the house.
      fetch: ((_url: string, { signal }: RequestInit) =>
        new Promise((_, reject) => {
          if (signal!.aborted) return reject(signal!.reason);
          left++;
          signal!.addEventListener("abort", () => reject(signal!.reason));
        })) as unknown as typeof fetch,
    }),
  );
  const { deps: d, calls } = deps([1, 2, 3].map((id) => ({ ...mailEvent(1), id })), { senders: s });
  const asked = await withShortLimits(createNotificationsWorker(d));
  // One for each alert, one for all emails.
  assertEquals(asked, [10_000, 10_000, 10_000, 10_000]);
  assertEquals(left, 1);
  // The others were not sent, and the next run tries them.
  assertEquals(
    calls.filter((c) => c.startsWith("fail")),
    [1, 2, 3].map((n) => `fail:${n}:ERR_NOTIFICATION_UNDELIVERED:true`),
  );
});

Deno.test("a sender that throws is a failed delivery, not a dead batch", async () => {
  const s = senders();
  s.set("push", {
    name: "broken",
    channel: "push",
    send: () => Promise.reject(new Error("socket hang up")),
  });
  const { deps: d, calls } = deps([notification(["push", "sms"])], { senders: s });
  const result = await createNotificationsWorker(d)();
  assertEquals(calls[0], "push:failed:broken:sender_threw");
  assertEquals(result.completed, 1);
});

Deno.test("a push with nowhere to go is not a vendor failure", async () => {
  const { deps: d, calls } = deps([notification(["push"])], {
    pushTargets: () => Promise.resolve([]),
  });
  await createNotificationsWorker(d)();
  // Skipped and completed: retrying will not give them a phone, and eight retries a minute apart
  // would only fill the outbox health check with people who have not installed the app yet.
  assertEquals(calls, ["push:skipped:console:no_registered_device", "complete:1"]);
});

Deno.test("no device on one channel and a vendor failure on another is still retried", async () => {
  const s = senders();
  s.set("sms", {
    name: "broken",
    channel: "sms",
    send: () => Promise.resolve({ ok: false, provider: "broken", reason: "vendor_down" }),
  });
  const { deps: d, calls } = deps([notification(["push", "sms"])], {
    senders: s,
    pushTargets: () => Promise.resolve([]),
  });
  await createNotificationsWorker(d)();
  assertEquals(calls.at(-1), "fail:1:ERR_NOTIFICATION_UNDELIVERED:true");
});

Deno.test("the console sender refuses to run in production", async () => {
  const { deps: d, calls } = deps([notification(["push"])], { senders: senders("production") });
  await createNotificationsWorker(d)();
  assertEquals(calls[0], "push:failed:console:console_sender_disabled_in_production");
});

Deno.test("in production a person with push off is done after one try, not stuck", async () => {
  // Both apps store sms and email as on when somebody turns push off; nothing sends either.
  const { deps: d, calls } = deps([notification(["sms", "email"])], { senders: consoleSenders("production") });
  const result = await createNotificationsWorker(d)();
  assertEquals(calls, [
    "sms:skipped:none:no_sender_configured",
    "email:skipped:none:no_sender_configured",
    "complete:1",
  ]);
  assertEquals(result.failed, 0);
});

Deno.test("in production somebody without the app is done after one try too", async () => {
  const s = consoleSenders("production");
  s.set("push", {
    name: "fcm",
    channel: "push",
    send: () => Promise.resolve({ ok: false, provider: "fcm", reason: "no_registered_device" }),
  });
  const { deps: d, calls } = deps([notification(["push", "sms", "email"])], {
    senders: s,
    pushTargets: () => Promise.resolve([]),
  });
  await createNotificationsWorker(d)();
  assertEquals(calls, [
    "push:skipped:fcm:no_registered_device",
    "sms:skipped:none:no_sender_configured",
    "email:skipped:none:no_sender_configured",
    "complete:1",
  ]);
});

Deno.test("in production a deployment without FCM still fails loudly", async () => {
  const { deps: d, calls } = deps([notification(["push"])], { senders: consoleSenders("production") });
  await createNotificationsWorker(d)();
  assertEquals(calls, [
    "push:failed:console:console_sender_disabled_in_production",
    "fail:1:ERR_NOTIFICATION_UNDELIVERED:true",
  ]);
});

Deno.test("outside production every channel still has its console sender", () => {
  assertEquals([...consoleSenders("staging").keys()], ["push", "sms", "email", "whatsapp"]);
});

Deno.test("another user event is completed, and said out loud", async () => {
  const seen: string[] = [];
  const { deps: d } = deps([{
    id: 7,
    aggregate: "user",
    aggregate_id: "u",
    event_type: "user.mode_changed",
    payload: {},
    attempts: 1,
  }], { log: (level, event) => seen.push(`${level}:${event}`) });
  const result = await createNotificationsWorker(d)();
  assertEquals(result.completed, 1);
  assertEquals(seen, ["warn:notifications.worker.unhandled_event"]);
});

Deno.test("an event with no notification id is not retried for ever", async () => {
  const bad = notification(["push"]);
  delete bad.payload.notification_id;
  const { deps: d, calls } = deps([bad]);
  await createNotificationsWorker(d)();
  assertEquals(calls, ["fail:1:ERR_INVALID_PAYLOAD:false"]);
});

// ---------------------------------------------------------------------------
// The payload rule (data flow rule 1, SH-17).
// ---------------------------------------------------------------------------
Deno.test("a push payload carries an id and a key, and nothing a lock screen should not show", () => {
  const payload = pushPayload({
    notificationId: 42,
    userId: "u",
    kind: "job_status",
    titleKey: "notification.job.assigned.title",
    bodyKey: "notification.job.assigned.body",
    params: { request_id: "req-1", amount_minor: 10000, currency: "NGN", display_name: "Adaeze" },
    deepLink: "/jobs/req-1",
    urgent: true,
  });
  assertEquals(payloadIsSafe(payload), true);
  assertEquals(payload, {
    notification_id: 42,
    kind: "job_status",
    title_key: "notification.job.assigned.title",
    request_id: "req-1",
    deep_link: "/jobs/req-1",
  });
  // The amount and the name were in `params` and did not survive: a push is read by whoever is
  // holding the phone, and kept by whichever vendor carried it.
  assertEquals("amount_minor" in payload, false);
  assertEquals("display_name" in payload, false);
  assertEquals("body_key" in payload, false);
});

Deno.test("a notification with no request keeps a payload that is still safe", () => {
  const payload = pushPayload({
    notificationId: 9,
    userId: "u",
    kind: "system",
    titleKey: "notification.account.suspended.title",
    bodyKey: "notification.account.suspended.body",
    params: { reason_key: "under_investigation" },
    urgent: false,
  });
  assertEquals(payloadIsSafe(payload), true);
  assertEquals(payload, {
    notification_id: 9,
    kind: "system",
    title_key: "notification.account.suspended.title",
  });
});

Deno.test("an answer about an ID says neither which one nor why, and names nobody", () => {
  for (const answer of ["Approved", "Rejected"]) {
    const payload = pushPayload({
      notificationId: 7,
      userId: "u",
      kind: "system",
      titleKey: `notifKyc${answer}Title`,
      bodyKey: `notifKyc${answer}Body`,
      // What `decide_kyc_step` writes for the app's own pages, and more than it does today.
      params: { kind: "government_id", reason_key: "kycRejectMismatch", id_type: "nin", first_name: "Adaeze" },
      deepLink: "/verify",
      urgent: false,
    });
    assertEquals(payloadIsSafe(payload), true);
    assertEquals(payload, {
      notification_id: 7,
      kind: "system",
      title_key: `notifKyc${answer}Title`,
      deep_link: "/verify",
    });
  }
});

// ---------------------------------------------------------------------------
// Meet v5 (design §2.8, §2.10): never a Meet push on the public 1.4.0, never a name on a lock screen.
// ---------------------------------------------------------------------------
function meetLike(): ClaimedEvent {
  return notification(["push"], {
    kind: "meet_like",
    title_key: "notification.meet.like.title",
    body_key: "notification.meet.like.body",
    params: { coalesce: "like" },
    deep_link: "/meet/likes",
    urgent: false,
  });
}

Deno.test("targets are asked for by kind, so the database can leave old apps out of Meet", async () => {
  const asked: string[] = [];
  const { deps: d } = deps([meetLike()], {
    pushTargets: (userId, kind) => {
      asked.push(`${userId}:${kind}`);
      return Promise.resolve([]);
    },
  });
  await createNotificationsWorker(d)();
  assertEquals(asked, ["11111111-1111-4111-8111-111111111111:meet_like"]);
});

Deno.test("a Meet push never reaches a device below 1.5.0, whatever the target list says", async () => {
  const reached: string[] = [];
  const s = senders();
  s.set("push", {
    name: "spy",
    channel: "push",
    send: (_m, targets) => {
      reached.push(...targets.map((t) => t.deviceId));
      return Promise.resolve({ ok: true, provider: "spy" });
    },
  });
  const devices = [
    { deviceId: "public-1.4.0", platform: "android" as const, pushToken: "a", appVersion: "1.4.0" },
    { deviceId: "unknown", platform: "android" as const, pushToken: "b", appVersion: null },
    { deviceId: "meet-1.5.0", platform: "android" as const, pushToken: "c", appVersion: "1.5.0" },
    { deviceId: "meet-1.6.2", platform: "android" as const, pushToken: "d", appVersion: "1.6.2+30" },
  ];
  const { deps: d } = deps([meetLike(), { ...notification(["push"]), id: 2 }], {
    senders: s,
    pushTargets: () => Promise.resolve(devices),
  });
  await createNotificationsWorker(d)();
  assertEquals(reached, [
    "meet-1.5.0",
    "meet-1.6.2",
    // The errands push that follows reaches every device, as it always has.
    "public-1.4.0",
    "unknown",
    "meet-1.5.0",
    "meet-1.6.2",
  ]);
});

Deno.test("a Meet push to a person with only the public app is skipped, not failed", async () => {
  const { deps: d, calls } = deps([meetLike()], {
    pushTargets: () =>
      Promise.resolve([{ deviceId: "old", platform: "android" as const, pushToken: "a", appVersion: "1.4.0" }]),
  });
  await createNotificationsWorker(d)();
  assertEquals(calls, ["push:skipped:console:no_registered_device", "complete:1"]);
});

Deno.test("versions compare by their first three numbers; an unknown one is never new enough", () => {
  assertEquals(versionAtLeast("1.5.0", "1.5.0"), true);
  assertEquals(versionAtLeast("1.10.0", "1.5.0"), true);
  assertEquals(versionAtLeast("2.0.0+1", "1.5.0"), true);
  assertEquals(versionAtLeast("1.4.9", "1.5.0"), false);
  assertEquals(versionAtLeast("1.5", "1.5.0"), false);
  assertEquals(versionAtLeast(null, "1.5.0"), false);
  assertEquals(targetsForKind("job_status", [{ deviceId: "x", platform: "ios" }]).length, 1);
  assertEquals(targetsForKind("meetup_reminder", [{ deviceId: "x", platform: "ios" }]).length, 1);
});

Deno.test("a Meet push payload names nobody and carries no amount or gift", () => {
  const payload = pushPayload({
    notificationId: 77,
    userId: "u",
    kind: "meet_match",
    titleKey: "notification.meet.match.title",
    bodyKey: "notification.meet.match.body",
    params: {
      match_id: "7b3dc018-ca9d-4db6-a8a7-b7b081935da1",
      first_name: "Ada",
      cowries: 20,
      units: 20,
      gift_key: "rose",
    },
    deepLink: "/meet/matches/7b3dc018-ca9d-4db6-a8a7-b7b081935da1",
    urgent: false,
  });
  assertEquals(payloadIsSafe(payload), true);
  assertEquals(payload, {
    notification_id: 77,
    kind: "meet_match",
    title_key: "notification.meet.match.title",
    deep_link: "/meet/matches/7b3dc018-ca9d-4db6-a8a7-b7b081935da1",
  });
  for (const key of ["first_name", "cowries", "units", "gift_key"]) {
    assertEquals(payloadIsSafe({ notification_id: 1, [key]: "x" }), false, key);
  }
});

// ---------------------------------------------------------------------------
// Job alerts (ADR-0059): the worker carries the database's decision to the sender and adds none.
// ---------------------------------------------------------------------------
function capturing(): { senders: Map<string, NotificationSender>; seen: NotificationMessage[] } {
  const s = senders();
  const seen: NotificationMessage[] = [];
  s.set("push", {
    name: "capture",
    channel: "push",
    send: (m) => {
      seen.push(m);
      return Promise.resolve({ ok: true, provider: "capture" });
    },
  });
  return { senders: s, seen };
}

function newJob(extra: Record<string, unknown> = {}): ClaimedEvent {
  return notification(["push"], {
    kind: "request_matched",
    title_key: "notifRequestMatchedTitle",
    body_key: "notifRequestMatchedBody",
    params: { request_id: "req-9", distance_m: 1234 },
    deep_link: "/provider/requests/req-9",
    urgent: false,
    ...extra,
  });
}

Deno.test("a job alert decided by the database reaches the sender", async () => {
  const { senders: s, seen } = capturing();
  const { deps: d } = deps([newJob({ alert: "job" })], { senders: s });
  await createNotificationsWorker(d)();
  assertEquals(seen.length, 1);
  assertEquals(seen[0].alert, "job");
  assertEquals(pushPayload(seen[0]).alert, "job");
  assertEquals(payloadIsSafe(pushPayload(seen[0])), true);
});

Deno.test("no alert on the event means none on the message, whatever the kind", async () => {
  const { senders: s, seen } = capturing();
  const { deps: d } = deps([newJob(), notification(["push"]), newJob({ alert: "siren" })], { senders: s });
  await createNotificationsWorker(d)();
  assertEquals(seen.length, 3);
  // Absent rather than undefined, so the payload of every other push is exactly what it was.
  for (const m of seen) {
    assertEquals("alert" in m, false);
    assertEquals("alert" in pushPayload(m), false);
  }
});
