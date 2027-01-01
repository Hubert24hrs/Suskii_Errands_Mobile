import { assert, assertEquals, assertRejects } from "@std/assert";
import { decodeJwt } from "jose";
import { FcmSender, parseServiceAccount, type ServiceAccount } from "./fcm.ts";
import { type NotificationMessage, payloadIsSafe } from "./sender.ts";

async function serviceAccount(): Promise<ServiceAccount> {
  const pair = await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"],
  );
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  const b64 = btoa(String.fromCharCode(...der)).replace(/(.{64})/g, "$1\n");
  return {
    project_id: "suskii-test",
    client_email: "fcm-sender@suskii-test.iam.gserviceaccount.com",
    private_key: `-----BEGIN PRIVATE KEY-----\n${b64}\n-----END PRIVATE KEY-----\n`,
    token_uri: "https://oauth2.example.test/token",
  };
}

const message: NotificationMessage = {
  notificationId: 42,
  userId: "11111111-1111-4111-8111-111111111111",
  kind: "job_status",
  titleKey: "notification.job.assigned.title",
  bodyKey: "notification.job.assigned.body",
  params: { request_id: "req-1", amount_minor: 10000, display_name: "Adaeze" },
  deepLink: "/jobs/req-1",
  urgent: true,
};

interface Recorded {
  url: string;
  headers: Headers;
  body: string;
}

function fakeFetch(sendResponses: Array<() => Response>) {
  const requests: Recorded[] = [];
  let sends = 0;
  const fn = (input: string | URL | Request, init?: RequestInit) => {
    const url = String(input);
    requests.push({ url, headers: new Headers(init?.headers), body: String(init?.body ?? "") });
    if (url.endsWith("/token")) {
      return Promise.resolve(Response.json({ access_token: "ya29.test", expires_in: 3600 }));
    }
    const next = sendResponses[Math.min(sends++, sendResponses.length - 1)];
    return Promise.resolve(next());
  };
  return { fn: fn as typeof fetch, requests };
}

const ok = () => Response.json({ name: "projects/suskii-test/messages/1" });
const signal = () => AbortSignal.timeout(5_000);

Deno.test("a push is sent per Android token, with the safe payload and a generic text", async () => {
  const { fn, requests } = fakeFetch([ok]);
  const dead: string[] = [];
  const sender = new FcmSender({
    serviceAccount: await serviceAccount(),
    onDeadToken: (id) => Promise.resolve(void dead.push(id)),
    fetch: fn,
  });
  const result = await sender.send(message, [
    { deviceId: "d1", platform: "android", pushToken: "tok-1" },
    { deviceId: "d2", platform: "android", pushToken: "tok-2" },
    { deviceId: "d3", platform: "ios", pushToken: "apns-tok" },
    { deviceId: "d4", platform: "android", pushToken: null },
  ], signal());

  assertEquals(result, { ok: true, provider: "fcm" });
  const sends = requests.filter((r) => r.url.includes("/messages:send"));
  assertEquals(sends.length, 2);
  assertEquals(sends[0].url, "https://fcm.googleapis.com/v1/projects/suskii-test/messages:send");
  assertEquals(sends[0].headers.get("authorization"), "Bearer ya29.test");

  const body = JSON.parse(sends[0].body).message;
  assertEquals(body.token, "tok-1");
  assertEquals(body.notification, {
    title: "Suskii : Errands & Meet",
    body: "You have a new update. Open the app to see it.",
  });
  assertEquals(body.android, { priority: "high", ttl: "3600s" });
  // FCM refuses non-string data values, and nothing personal may ride along.
  assert(Object.values(body.data).every((v) => typeof v === "string"));
  assert(payloadIsSafe(body.data));
  assertEquals(body.data.request_id, "req-1");
  assertEquals(body.data.notification_id, "42");
  assert(!JSON.stringify(body).includes("Adaeze"));
  assert(!JSON.stringify(body).includes("10000"));
  assertEquals(dead, []);
});

Deno.test("the access token is minted once and reused", async () => {
  const { fn, requests } = fakeFetch([ok]);
  const sa = await serviceAccount();
  const sender = new FcmSender({ serviceAccount: sa, onDeadToken: () => Promise.resolve(), fetch: fn });
  const target = [{ deviceId: "d1", platform: "android" as const, pushToken: "tok-1" }];
  await sender.send(message, target, signal());
  await sender.send(message, target, signal());

  const tokenCalls = requests.filter((r) => r.url === sa.token_uri);
  assertEquals(tokenCalls.length, 1);
  const form = new URLSearchParams(tokenCalls[0].body);
  assertEquals(form.get("grant_type"), "urn:ietf:params:oauth:grant-type:jwt-bearer");
  const claims = decodeJwt(form.get("assertion")!);
  assertEquals(claims.iss, sa.client_email);
  assertEquals(claims.aud, sa.token_uri);
  assertEquals(claims.scope, "https://www.googleapis.com/auth/firebase.messaging");
});

Deno.test("an unregistered token is reported dead and the push fails", async () => {
  const { fn } = fakeFetch([() =>
    Response.json({
      error: {
        code: 404,
        status: "NOT_FOUND",
        details: [{ "@type": "type.googleapis.com/google.firebase.fcm.v1.FcmError", errorCode: "UNREGISTERED" }],
      },
    }, { status: 404 })]);
  const dead: string[] = [];
  const sender = new FcmSender({
    serviceAccount: await serviceAccount(),
    onDeadToken: (id) => Promise.resolve(void dead.push(id)),
    fetch: fn,
  });
  const result = await sender.send(message, [{ deviceId: "d1", platform: "android", pushToken: "old" }], signal());
  assertEquals(result, { ok: false, provider: "fcm", reason: "fcm_dead_token" });
  assertEquals(dead, ["d1"]);
});

Deno.test("a bad request is our payload's fault, so the token is kept", async () => {
  const { fn } = fakeFetch([() =>
    Response.json({
      error: {
        code: 400,
        status: "INVALID_ARGUMENT",
        details: [
          { "@type": "type.googleapis.com/google.rpc.BadRequest" },
          { "@type": "type.googleapis.com/google.firebase.fcm.v1.FcmError", errorCode: "INVALID_ARGUMENT" },
        ],
      },
    }, { status: 400 })]);
  const dead: string[] = [];
  const sender = new FcmSender({
    serviceAccount: await serviceAccount(),
    onDeadToken: (id) => Promise.resolve(void dead.push(id)),
    fetch: fn,
  });
  const result = await sender.send(message, [{ deviceId: "d1", platform: "android", pushToken: "tok" }], signal());
  assertEquals(result.ok, false);
  assertEquals(result.reason, "fcm_invalid_argument");
  assertEquals(dead, []);
});

Deno.test("an invalid token reported by FCM itself is dropped", async () => {
  const { fn } = fakeFetch([() =>
    Response.json({
      error: {
        code: 400,
        status: "INVALID_ARGUMENT",
        details: [{ "@type": "type.googleapis.com/google.firebase.fcm.v1.FcmError", errorCode: "INVALID_ARGUMENT" }],
      },
    }, { status: 400 })]);
  const dead: string[] = [];
  const sender = new FcmSender({
    serviceAccount: await serviceAccount(),
    onDeadToken: (id) => Promise.resolve(void dead.push(id)),
    fetch: fn,
  });
  await sender.send(message, [{ deviceId: "d9", platform: "android", pushToken: "garbage" }], signal());
  assertEquals(dead, ["d9"]);
});

Deno.test("a vendor outage keeps the token and reports the status", async () => {
  const { fn } = fakeFetch([() => Response.json({ error: { code: 503, status: "UNAVAILABLE" } }, { status: 503 })]);
  const dead: string[] = [];
  const sender = new FcmSender({
    serviceAccount: await serviceAccount(),
    onDeadToken: (id) => Promise.resolve(void dead.push(id)),
    fetch: fn,
  });
  const result = await sender.send(message, [{ deviceId: "d1", platform: "android", pushToken: "tok" }], signal());
  assertEquals(result, { ok: false, provider: "fcm", reason: "fcm_unavailable" });
  assertEquals(dead, []);
});

// ---------------------------------------------------------------------------
// Several phones: what arrived on one has arrived. Counted as a failure, the alert went out again every minute,
// up to eight times, to the phone that had it, and the email of ADR-0079 went out beside it.
// ---------------------------------------------------------------------------
const broken = (): Response => {
  throw new TypeError("connection reset");
};
const unavailable = () => Response.json({ error: { code: 503, status: "UNAVAILABLE" } }, { status: 503 });
const unregistered = () =>
  Response.json({
    error: {
      code: 404,
      status: "NOT_FOUND",
      details: [{ "@type": "type.googleapis.com/google.firebase.fcm.v1.FcmError", errorCode: "UNREGISTERED" }],
    },
  }, { status: 404 });

let account: ServiceAccount | undefined;
async function toPhones(answers: Array<() => Response>, onDeadToken: () => Promise<void> = () => Promise.resolve()) {
  const { fn, requests } = fakeFetch(answers);
  const sender = new FcmSender({ serviceAccount: account ??= await serviceAccount(), onDeadToken, fetch: fn });
  const phones = answers.map((_, i) => ({ deviceId: `d${i}`, platform: "android" as const, pushToken: `tok-${i}` }));
  return {
    send: () => sender.send(message, phones, signal()),
    asked: () =>
      requests.filter((r) => r.url.includes("/messages:send")).map((r) => JSON.parse(r.body).message.token as string),
  };
}

Deno.test("an alert that reached one phone has arrived, though the line to another one breaks", async () => {
  for (const answers of [[ok, broken], [ok, broken, ok]]) {
    const { send, asked } = await toPhones(answers);
    assertEquals(await send(), { ok: true, provider: "fcm" });
    // And each of the others had its turn.
    assertEquals(asked(), answers.map((_, i) => `tok-${i}`));
  }
});

Deno.test("until one phone has it, a broken line ends the try, and no older address takes the alert", async () => {
  for (const answers of [[broken, ok], [unavailable, broken, ok]]) {
    const { send, asked } = await toPhones(answers);
    await assertRejects(send, TypeError, "connection reset");
    assertEquals(asked(), answers.slice(0, -1).map((_, i) => `tok-${i}`));
  }
});

Deno.test("nor does an address that could not be cleared undo it", async () => {
  const { send } = await toPhones([ok, unregistered], () => Promise.reject(new Error("no database")));
  assertEquals(await send(), { ok: true, provider: "fcm" });
});

Deno.test("when it reached no phone, a broken line is still the worker's to count", async () => {
  for (const answers of [[broken], [broken, broken], [unavailable, broken], [broken, unavailable]]) {
    const { send } = await toPhones(answers);
    await assertRejects(send, TypeError, "connection reset");
  }
});

Deno.test("no Android token means no registered device, without calling Google", async () => {
  const { fn, requests } = fakeFetch([ok]);
  const sender = new FcmSender({
    serviceAccount: await serviceAccount(),
    onDeadToken: () => Promise.resolve(),
    fetch: fn,
  });
  const result = await sender.send(message, [{ deviceId: "d1", platform: "ios", pushToken: "apns" }], signal());
  assertEquals(result, { ok: false, provider: "fcm", reason: "no_registered_device" });
  assertEquals(requests.length, 0);
});

Deno.test("a service account missing a field is refused before anything is sent", () => {
  let threw = false;
  try {
    parseServiceAccount(JSON.stringify({ project_id: "p", client_email: "e", token_uri: "t" }));
  } catch {
    threw = true;
  }
  assert(threw);
});

// ---------------------------------------------------------------------------
// Job alerts (ADR-0059): only the server's `alert` decision makes a push ring; every other push
// goes out exactly as it did before, byte for byte.
// ---------------------------------------------------------------------------
async function sentBody(m: NotificationMessage): Promise<string> {
  const { fn, requests } = fakeFetch([ok]);
  const sender = new FcmSender({
    serviceAccount: await serviceAccount(),
    onDeadToken: () => Promise.resolve(),
    fetch: fn,
  });
  await sender.send(m, [{ deviceId: "d1", platform: "android", pushToken: "tok-1" }], signal());
  return requests.filter((r) => r.url.includes("/messages:send"))[0].body;
}

const GENERIC =
  '"notification":{"title":"Suskii : Errands & Meet","body":"You have a new update. Open the app to see it."}';

Deno.test("an ordinary push is byte-identical to the one sent before job alerts existed", async () => {
  // Captured from the sender as it was before ADR-0059, and compared as a string, not a shape:
  // an added key, a reordered one or a null would all show up here.
  assertEquals(
    await sentBody(message),
    `{"message":{"token":"tok-1",${GENERIC},` +
      '"data":{"notification_id":"42","kind":"job_status","title_key":"notification.job.assigned.title",' +
      '"request_id":"req-1","deep_link":"/jobs/req-1"},' +
      '"android":{"priority":"high","ttl":"3600s"}}}',
  );
  assertEquals(
    await sentBody({
      notificationId: 7,
      userId: "u",
      kind: "chat_message",
      titleKey: "notification.chat.title",
      bodyKey: "notification.chat.body",
      params: { request_id: "req-2" },
      deepLink: "/chat/req-2",
      urgent: false,
    }),
    `{"message":{"token":"tok-1",${GENERIC},` +
      '"data":{"notification_id":"7","kind":"chat_message","title_key":"notification.chat.title",' +
      '"request_id":"req-2","deep_link":"/chat/req-2"},' +
      '"android":{"priority":"normal","ttl":"3600s"}}}',
  );
});

const jobAlert: NotificationMessage = {
  notificationId: 77,
  userId: "22222222-2222-4222-8222-222222222222",
  kind: "request_matched",
  titleKey: "notifRequestMatchedTitle",
  bodyKey: "notifRequestMatchedBody",
  params: {
    request_id: "b5999999-9999-4999-8999-aaaaaaaaaaaa",
    distance_m: 1234,
    category_id: "c0ffee00-0000-4000-8000-000000000000",
    urgency: "now",
  },
  deepLink: "/provider/requests/b5999999-9999-4999-8999-aaaaaaaaaaaa",
  urgent: false,
  alert: "job",
};

Deno.test("a job alert rings on the job_alerts channel, at high priority, with the vibration pattern", async () => {
  const body = JSON.parse(await sentBody(jobAlert)).message;
  assertEquals(body.android, {
    // High delivery priority wakes a dozing phone; `request_matched` is not urgent, so without the
    // alert this would have been "normal".
    priority: "high",
    ttl: "3600s",
    notification: {
      channel_id: "job_alerts",
      sound: "job_alert",
      notification_priority: "PRIORITY_MAX",
      default_vibrate_timings: false,
      vibrate_timings: ["0s", "0.6s", "0.2s", "0.6s", "0.2s", "0.6s"],
    },
  });
  // SH-17 holds: the lock screen learns that an errand arrived, not what or where.
  assertEquals(body.notification, {
    title: "Suskii : Errands & Meet",
    body: "New errand near you. Open the app to see it.",
  });
  assertEquals(body.data.alert, "job");
  assertEquals(body.data.deep_link, "/provider/requests/b5999999-9999-4999-8999-aaaaaaaaaaaa");
  assert(Object.values(body.data).every((v) => typeof v === "string"));
  assert(payloadIsSafe(body.data));
  const raw = JSON.stringify(body);
  assert(!raw.includes("1234") && !raw.includes("c0ffee00") && !raw.includes("urgency"));
});

const call: NotificationMessage = {
  notificationId: 78,
  userId: "22222222-2222-4222-8222-222222222222",
  kind: "call_incoming",
  titleKey: "notification.call.incoming.title",
  bodyKey: "notification.call.incoming.body",
  params: {
    request_id: "b5999999-9999-4999-8999-aaaaaaaaaaaa",
    call_id: "b5777777-7777-4777-8777-aaaaaaaaaaaa",
    room_name: "job-b599-0123456789ab",
  },
  deepLink: "/calls/b5777777-7777-4777-8777-aaaaaaaaaaaa",
  urgent: true,
  alert: "job",
};

Deno.test("a call says it is a call, rings, and is dropped with the call", async () => {
  const body = JSON.parse(await sentBody(call)).message;
  assertEquals(body.notification, {
    title: "Suskii : Errands & Meet",
    body: "Someone is calling you about an errand. Tap to answer.",
  });
  assertEquals(body.android.priority, "high");
  assertEquals(body.android.ttl, "60s");
  assertEquals(body.android.notification.channel_id, "job_alerts");
  // What the app needs to open the call, and nothing that lets somebody else into the room.
  assertEquals(body.data.request_id, "b5999999-9999-4999-8999-aaaaaaaaaaaa");
  assertEquals(body.data.deep_link, "/calls/b5777777-7777-4777-8777-aaaaaaaaaaaa");
  assert(payloadIsSafe(body.data));
  assert(!JSON.stringify(body).includes("0123456789ab"));
});

Deno.test("the kind alone never rings: a new job without the server's alert is an ordinary push", async () => {
  const { alert: _alert, ...ordinary } = jobAlert;
  const body = JSON.parse(await sentBody(ordinary)).message;
  assertEquals(body.android, { priority: "normal", ttl: "3600s" });
  assertEquals("alert" in body.data, false);
});
