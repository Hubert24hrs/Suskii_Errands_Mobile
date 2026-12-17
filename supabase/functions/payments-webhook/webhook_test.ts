import { assertEquals } from "@std/assert";
import { FlutterwavePaymentProvider } from "../_shared/payments/flutterwave.ts";
import { ConsolePaymentProvider, hmacSha256Hex } from "../_shared/payments/provider.ts";
import { createPaymentsWebhookHandler, type WebhookDeps } from "./handler.ts";

const SECRET = "test-secret";

function deps(overrides: Partial<WebhookDeps> = {}) {
  const calls: string[] = [];
  const seen = new Set<string>();
  const base: WebhookDeps = {
    providers: new Map([["console", new ConsolePaymentProvider("development", SECRET)]]),
    ingest(gateway, eventId, valid) {
      calls.push(`ingest:${gateway}:${eventId}:${valid}`);
      if (seen.has(eventId)) return Promise.resolve(null);
      seen.add(eventId);
      return Promise.resolve(1);
    },
    capturePayment(_g, reference, amount, currency, fee) {
      calls.push(`capture:${reference}:${amount}:${currency}:${fee}`);
      return Promise.resolve("held");
    },
    failPayment(_g, reference, reason) {
      calls.push(`fail:${reference}:${reason}`);
      return Promise.resolve();
    },
    recordPayoutResult(_g, reference, status) {
      calls.push(`payout:${reference}:${status}`);
      return Promise.resolve();
    },
    recordChargeback(_g, reference) {
      calls.push(`chargeback:${reference}`);
      return Promise.resolve();
    },
    log() {},
    ...overrides,
  };
  return { deps: base, calls };
}

async function post(handler: (r: Request) => Promise<Response>, body: string, signature?: string) {
  return await handler(
    new Request("https://x.invalid/payments-webhook/console", {
      method: "POST",
      body,
      headers: signature === undefined ? {} : { "x-console-signature": signature },
    }),
  );
}

function charge(eventId: string, amount = 500000, fee = 14500) {
  return JSON.stringify({
    event_id: eventId,
    kind: "charge.succeeded",
    reference: "console-1",
    amount_minor: amount,
    currency: "NGN",
    fee_minor: fee,
  });
}

Deno.test("a verified charge is stored, verified again, then captured — in that order", async () => {
  const { deps: d, calls } = deps();
  const body = charge("evt-1");
  const res = await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
  assertEquals(res.status, 200);
  assertEquals(calls, ["ingest:console:evt-1:true", "capture:console-1:500000:NGN:14500"]);
});

Deno.test("a forged signature is stored as evidence, acknowledged, and never acted on", async () => {
  const { deps: d, calls } = deps();
  const res = await post(createPaymentsWebhookHandler(d), charge("evt-2"), "deadbeef");
  // 200, because retrying a forged event helps nobody. Stored under a hash of its own body: the
  // provider never parsed it, so there is no id of theirs to trust.
  assertEquals(res.status, 200);
  assertEquals(calls.length, 1);
  assertEquals(calls[0].startsWith("ingest:console:sha256:"), true);
  assertEquals(calls[0].endsWith(":false"), true);
});

Deno.test("the gateway's retry of an event we have seen changes nothing", async () => {
  const { deps: d, calls } = deps();
  const handler = createPaymentsWebhookHandler(d);
  const body = charge("evt-3");
  const sig = await hmacSha256Hex(SECRET, body);
  await post(handler, body, sig);
  calls.length = 0;
  const res = await post(handler, body, sig);
  assertEquals(res.status, 200);
  assertEquals(calls, ["ingest:console:evt-3:true"]);
});

Deno.test("a charge the gateway will not confirm never reaches the ledger", async () => {
  const provider = new ConsolePaymentProvider("development", SECRET);
  // The webhook says it happened; the verify call says otherwise. The verify call wins.
  provider.verifyCharge = () => Promise.resolve({ ok: true, settled: false });
  const { deps: d, calls } = deps({ providers: new Map([["console", provider]]) });
  const body = charge("evt-4");
  const res = await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
  assertEquals(res.status, 200);
  assertEquals(calls, ["ingest:console:evt-4:true"]);
});

Deno.test("the amount the gateway confirms wins over the amount it announced", async () => {
  const provider = new ConsolePaymentProvider("development", SECRET);
  provider.verifyCharge = () => Promise.resolve({ ok: true, settled: true, amountMinor: 490000, feeMinor: 9000 });
  const { deps: d, calls } = deps({ providers: new Map([["console", provider]]) });
  const body = charge("evt-5", 500000, 14500);
  await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
  assertEquals(calls[1], "capture:console-1:490000:NGN:9000");
});

Deno.test("transfer outcomes route to the payout seam", async () => {
  for (
    const [kind, expected] of [
      ["transfer.succeeded", "succeeded"],
      ["transfer.failed", "failed"],
      ["transfer.reversed", "reversed"],
    ]
  ) {
    const { deps: d, calls } = deps();
    const body = JSON.stringify({ event_id: `t-${kind}`, kind, reference: "console-payout-1" });
    await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
    assertEquals(calls[1], `payout:console-payout-1:${expected}`);
  }
});

Deno.test("an event we do not understand is recorded and left alone", async () => {
  const { deps: d, calls } = deps();
  const body = JSON.stringify({ event_id: "evt-6", kind: "vendor.invented", reference: "r" });
  const res = await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
  assertEquals(res.status, 200);
  assertEquals(calls, ["ingest:console:evt-6:true"]);
});

Deno.test("an event with no id is stored but not processed", async () => {
  const { deps: d, calls } = deps();
  const body = JSON.stringify({ kind: "charge.succeeded", reference: "r" });
  const res = await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
  assertEquals(res.status, 200);
  // Keyed by a hash of the body, because it still has to be recorded; not acted on, because an
  // event we cannot de-duplicate by its own id could be processed twice.
  assertEquals(calls.length, 1);
  assertEquals(calls[0].startsWith("ingest:console:sha256:"), true);
});

Deno.test("our own failure asks for a retry; a gateway's mistake does not", async () => {
  const { deps: d } = deps({
    capturePayment: () => Promise.reject(new Error("database down")),
  });
  const body = charge("evt-7");
  const res = await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
  assertEquals(res.status, 500);
});

Deno.test("an unknown gateway is a 404, not a guess", async () => {
  const { deps: d } = deps();
  const res = await createPaymentsWebhookHandler(d)(
    new Request("https://x.invalid/payments-webhook/paystack", { method: "POST", body: "{}" }),
  );
  assertEquals(res.status, 404);
});

Deno.test("only POST", async () => {
  const { deps: d } = deps();
  const res = await createPaymentsWebhookHandler(d)(
    new Request("https://x.invalid/payments-webhook/console", { method: "GET" }),
  );
  assertEquals(res.status, 405);
});

Deno.test("an event processed cleanly is marked processed; one that failed is left for the retry", async () => {
  const marked: Array<[number, string | undefined]> = [];
  let failNext = true;
  const { deps: d } = deps({
    // The database hands back an unprocessed event on retry, so ingest returns the row both times.
    ingest: () => Promise.resolve(7),
    capturePayment: () => failNext ? Promise.reject(new Error("database down")) : Promise.resolve("held"),
    markProcessed: (id, note) => {
      marked.push([id, note]);
      return Promise.resolve();
    },
  });
  const handler = createPaymentsWebhookHandler(d);
  const body = charge("evt-8");
  const sig = await hmacSha256Hex(SECRET, body);
  assertEquals((await post(handler, body, sig)).status, 500);
  assertEquals(marked, []);
  failNext = false;
  assertEquals((await post(handler, body, sig)).status, 200);
  assertEquals(marked, [[7, undefined]]);
});

Deno.test("a short or wrong-currency payment is acknowledged and noted, not retried", async () => {
  const marked: Array<string | undefined> = [];
  const { deps: d } = deps({
    capturePayment: () => Promise.resolve("exception:amount_mismatch"),
    markProcessed: (_id, note) => {
      marked.push(note);
      return Promise.resolve();
    },
  });
  const body = charge("evt-9");
  const res = await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
  assertEquals(res.status, 200);
  assertEquals(marked, ["exception:amount_mismatch"]);
});

Deno.test("a failed charge the gateway confirms as failed fails the payment", async () => {
  const provider = new ConsolePaymentProvider("development", SECRET);
  provider.verifyCharge = () => Promise.resolve({ ok: true, settled: false, failed: true });
  const { deps: d, calls } = deps({ providers: new Map([["console", provider]]) });
  const body = JSON.stringify({ event_id: "evt-10", kind: "charge.failed", reference: "console-1" });
  await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
  assertEquals(calls[1], "fail:console-1:gateway_declined");
});

// Flutterwave, end to end through the handler with its API mocked.
const HASH = "flw-dashboard-hash";

function flutterwave(api: (url: string, init?: RequestInit) => unknown) {
  return new FlutterwavePaymentProvider({
    secretKey: "FLWSECK_TEST-abc-X",
    secretHash: HASH,
    defaultRedirectUrl: "https://suskiierrand.com/pay/return",
    fetch: (input, init) => Promise.resolve(new Response(JSON.stringify(api(String(input), init)), { status: 200 })),
  });
}

function flwPost(handler: (r: Request) => Promise<Response>, body: unknown, hash = HASH) {
  return handler(
    new Request("https://x.invalid/functions/v1/payments-webhook/flutterwave", {
      method: "POST",
      body: JSON.stringify(body),
      headers: { "verif-hash": hash },
    }),
  );
}

const flwCharge = {
  event: "charge.completed",
  data: { id: 285959875, tx_ref: "suskii-p1", amount: 5000, currency: "NGN", app_fee: 70, status: "successful" },
};

Deno.test("flutterwave: a charge is verified as the transaction the webhook names, at the verified amount", async () => {
  const urls: string[] = [];
  const provider = flutterwave((url) => {
    urls.push(url);
    return {
      status: "success",
      data: { id: 285959875, tx_ref: "suskii-p1", status: "successful", amount: 4999.5, currency: "NGN", app_fee: 70 },
    };
  });
  const { deps: d, calls } = deps({ providers: new Map([["flutterwave", provider]]) });
  const res = await flwPost(createPaymentsWebhookHandler(d), flwCharge);
  assertEquals(res.status, 200);
  assertEquals(urls, ["https://api.flutterwave.com/v3/transactions/285959875/verify"]);
  assertEquals(calls, [
    "ingest:flutterwave:charge.completed:285959875:successful:true",
    "capture:suskii-p1:499950:NGN:7000",
  ]);
});

// Audit A.4: the hosted checkout stays open after a declined card, so our one tx_ref can carry a
// failed transaction and then a successful one. Which of them the reference lookup describes is
// not documented, so the webhook's own transaction is the one asked about.
function retriedCheckout(urls: string[]) {
  return flutterwave((url) => {
    urls.push(url);
    if (url.includes("verify_by_reference")) {
      return {
        status: "success",
        data: { id: 285959874, tx_ref: "suskii-p1", status: "failed", amount: 5000, currency: "NGN", app_fee: 0 },
      };
    }
    const id = /\/transactions\/(\d+)\/verify$/.exec(url)?.[1];
    return {
      status: "success",
      data: id === "285959874"
        ? { id: 285959874, tx_ref: "suskii-p1", status: "failed", amount: 5000, currency: "NGN", app_fee: 0 }
        : { id: 285959875, tx_ref: "suskii-p1", status: "successful", amount: 5000, currency: "NGN", app_fee: 70 },
    };
  });
}

Deno.test("flutterwave: a success after a declined attempt on the same tx_ref is captured, not failed (A.4)", async () => {
  const urls: string[] = [];
  const captured: string[] = [];
  const { deps: d, calls } = deps({
    providers: new Map([["flutterwave", retriedCheckout(urls)]]),
    capturePayment(_g, reference, amount, currency, fee, chargeId) {
      captured.push(`${reference}:${amount}:${currency}:${fee}:${chargeId}`);
      return Promise.resolve("held");
    },
  });
  const res = await flwPost(createPaymentsWebhookHandler(d), flwCharge);
  assertEquals(res.status, 200);
  // Nothing failed the payment on the way, and the success was captured.
  assertEquals(calls, ["ingest:flutterwave:charge.completed:285959875:successful:true"]);
  assertEquals(captured, ["suskii-p1:500000:NGN:7000:285959875"]);
  assertEquals(urls, ["https://api.flutterwave.com/v3/transactions/285959875/verify"]);
});

Deno.test("flutterwave: the declined attempt's own webhook is checked against that attempt", async () => {
  const urls: string[] = [];
  const { deps: d, calls } = deps({ providers: new Map([["flutterwave", retriedCheckout(urls)]]) });
  await flwPost(createPaymentsWebhookHandler(d), {
    event: "charge.completed",
    data: { id: 285959874, tx_ref: "suskii-p1", amount: 5000, currency: "NGN", status: "failed" },
  });
  assertEquals(urls, ["https://api.flutterwave.com/v3/transactions/285959874/verify"]);
  assertEquals(calls[1], "fail:suskii-p1:gateway_declined");
});

Deno.test("flutterwave: a transaction from another checkout is never captured under ours", async () => {
  const marked: Array<string | undefined> = [];
  const provider = flutterwave(() => ({
    status: "success",
    data: { id: 285959875, tx_ref: "suskii-p2", status: "successful", amount: 5000, currency: "NGN", app_fee: 70 },
  }));
  const { deps: d, calls } = deps({
    providers: new Map([["flutterwave", provider]]),
    markProcessed: (_id, note) => {
      marked.push(note);
      return Promise.resolve();
    },
  });
  const res = await flwPost(createPaymentsWebhookHandler(d), flwCharge);
  assertEquals(res.status, 200);
  assertEquals(calls.length, 1);
  assertEquals(marked, ["verify_failed:reference_mismatch"]);
});

Deno.test("a success the database gave back is acknowledged and noted on the event", async () => {
  const marked: Array<string | undefined> = [];
  const { deps: d } = deps({
    capturePayment: () => Promise.resolve("refunded"),
    markProcessed: (_id, note) => {
      marked.push(note);
      return Promise.resolve();
    },
  });
  const body = charge("evt-11");
  const res = await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
  assertEquals(res.status, 200);
  assertEquals(marked, ["refunded"]);
});

Deno.test("flutterwave: a wrong verif-hash is stored and never verified", async () => {
  let asked = false;
  const provider = flutterwave(() => {
    asked = true;
    return {};
  });
  const { deps: d, calls } = deps({ providers: new Map([["flutterwave", provider]]) });
  const res = await flwPost(createPaymentsWebhookHandler(d), flwCharge, "wrong");
  assertEquals(res.status, 200);
  assertEquals(asked, false);
  assertEquals(calls.length, 1);
  assertEquals(calls[0].endsWith(":false"), true);
});

Deno.test("flutterwave: a transfer webhook is checked against the transfer itself", async () => {
  const provider = flutterwave((url) => {
    assertEquals(url, "https://api.flutterwave.com/v3/transfers/1933");
    return { status: "success", data: { id: 1933, status: "FAILED", fee: 10.75, currency: "NGN" } };
  });
  const { deps: d, calls } = deps({ providers: new Map([["flutterwave", provider]]) });
  // The webhook claims success; the gateway's own record says it failed. The record wins.
  await flwPost(createPaymentsWebhookHandler(d), {
    event: "transfer.completed",
    data: {
      id: 1933,
      reference: "suskii-payout-x_PMCKDU_1",
      status: "SUCCESSFUL",
      amount: 50,
      fee: 10.75,
      currency: "NGN",
    },
  });
  assertEquals(calls[1], "payout:suskii-payout-x_PMCKDU_1:failed");
});

Deno.test("flutterwave: a card charged more than the price is captured at the price and noted for finance", async () => {
  const provider = flutterwave(() => ({
    status: "success",
    data: {
      id: 285959875,
      tx_ref: "suskii-p1",
      status: "successful",
      amount: 5000,
      charged_amount: 5070,
      currency: "NGN",
      app_fee: 70,
    },
  }));
  const noted: string[] = [];
  const { deps: d, calls } = deps({
    providers: new Map([["flutterwave", provider]]),
    recordOvercharge(_g, reference, charged, currency, chargeId) {
      noted.push(`${reference}:${charged}:${currency}:${chargeId}`);
      return Promise.resolve(true);
    },
  });
  const res = await flwPost(createPaymentsWebhookHandler(d), flwCharge);
  assertEquals(res.status, 200);
  assertEquals(calls[1], "capture:suskii-p1:500000:NGN:7000");
  assertEquals(noted, ["suskii-p1:507000:NGN:285959875"]);
});

Deno.test("flutterwave: a charge at the price notes nothing, and a failed note never fails the webhook", async () => {
  const at = (charged: number) =>
    flutterwave(() => ({
      status: "success",
      data: {
        id: 285959875,
        tx_ref: "suskii-p1",
        status: "successful",
        amount: 5000,
        charged_amount: charged,
        currency: "NGN",
      },
    }));
  let asked = 0;
  const quiet = deps({
    providers: new Map([["flutterwave", at(5000)]]),
    recordOvercharge: () => {
      asked++;
      return Promise.resolve(true);
    },
  });
  assertEquals((await flwPost(createPaymentsWebhookHandler(quiet.deps), flwCharge)).status, 200);
  assertEquals(asked, 0);
  const broken = deps({
    providers: new Map([["flutterwave", at(5100)]]),
    recordOvercharge: () => Promise.reject(new Error("database down")),
  });
  assertEquals((await flwPost(createPaymentsWebhookHandler(broken.deps), flwCharge)).status, 200);
  assertEquals(broken.calls[1], "capture:suskii-p1:500000:NGN:0");
});
