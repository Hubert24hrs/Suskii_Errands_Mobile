import { assertEquals } from "@std/assert";
import { instrument } from "../_shared/observability.ts";
import { FlutterwavePaymentProvider } from "../_shared/payments/flutterwave.ts";
import {
  ConsolePaymentProvider,
  hmacSha256Hex,
  type PaymentProvider,
  sha256Hex,
} from "../_shared/payments/provider.ts";
import {
  createPaymentsWebhookHandler,
  type PayoutRecord,
  storedPayload,
  transferBelongsToPayout,
  type WebhookDeps,
} from "./handler.ts";

const SECRET = "test-secret";

function deps(overrides: Partial<WebhookDeps> = {}) {
  const calls: string[] = [];
  const stored: unknown[] = [];
  const seen = new Set<string>();
  const base: WebhookDeps = {
    providers: new Map([["console", new ConsolePaymentProvider("development", SECRET)]]),
    ingest(gateway, eventId, valid, payload) {
      calls.push(`ingest:${gateway}:${eventId}:${valid}`);
      stored.push(payload);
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
    // The payout the reference was recorded on, with no transfer id yet.
    findPayout(gateway, reference) {
      return Promise.resolve({ id: "payout-1", gateway, gatewayReference: reference, gatewayTransferId: null });
    },
    recordPayoutResult(_payoutId, _g, reference, status) {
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
  return { deps: base, calls, stored };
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

Deno.test("a forged signature is refused with 401, never stored or acted on, and counted", async () => {
  const noted: string[] = [];
  const logged: Array<Record<string, unknown> | undefined> = [];
  const { deps: d, calls } = deps({
    noteInvalidSignature(gateway) {
      noted.push(gateway);
      return Promise.resolve();
    },
    log: (_level, event, fields) => {
      if (event === "payments.webhook.signature_invalid") logged.push(fields);
    },
  });
  const body = charge("evt-2");
  const res = await post(createPaymentsWebhookHandler(d), body, "deadbeef");
  assertEquals(res.status, 401);
  assertEquals(await res.json(), { error: { code: "ERR_UNAUTHENTICATED" } });
  assertEquals(calls, []);
  assertEquals(noted, ["console"]);
  // Only its size and a hash: nothing whoever sent it chose.
  assertEquals(logged, [{
    gateway: "console",
    length: body.length,
    sha256: await sha256Hex(body),
    reason: "signature_mismatch",
  }]);
});

Deno.test("counting a refused signature can fail or hang without changing the 401", async () => {
  for (
    const note of [
      () => Promise.reject(new Error("function does not exist")),
      () => {
        throw new Error("thrown before any promise");
      },
      () => new Promise<void>(() => {}),
    ]
  ) {
    const { deps: d, calls } = deps({ noteInvalidSignature: note });
    const res = await post(createPaymentsWebhookHandler(d), charge("evt-2b"), "deadbeef");
    assertEquals(res.status, 401);
    assertEquals(calls, []);
  }
});

Deno.test("a body over 64 KiB is refused with 413 before it is verified or stored", async () => {
  let verified = false;
  const provider = new ConsolePaymentProvider("development", SECRET);
  const verify = provider.verifyWebhook.bind(provider);
  provider.verifyWebhook = (raw, headers) => {
    verified = true;
    return verify(raw, headers);
  };
  const { deps: d, calls } = deps({ providers: new Map([["console", provider]]) });
  const body = JSON.stringify({ event_id: "evt-big", kind: "charge.succeeded", pad: "x".repeat(70_000) });
  const res = await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
  assertEquals(res.status, 413);
  assertEquals(verified, false);
  assertEquals(calls, []);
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
  const marked: Array<string | undefined> = [];
  const { deps: d, calls } = deps({
    providers: new Map([["console", provider]]),
    markProcessed: (_id, note) => {
      marked.push(note);
      return Promise.resolve();
    },
  });
  const body = charge("evt-4");
  const handler = instrument("payments-webhook", createPaymentsWebhookHandler(d));
  const res = await post(handler, body, await hmacSha256Hex(SECRET, body));
  // Reported as paid and not answered for, so it is asked about again and not closed.
  assertEquals(res.status, 500);
  assertEquals(calls, ["ingest:console:evt-4:true"]);
  assertEquals(marked, []);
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

Deno.test("a transfer that is not one of our payouts is noted and left alone", async () => {
  const marked: Array<string | undefined> = [];
  const { deps: d, calls } = deps({
    findPayout: () => Promise.resolve(null),
    markProcessed: (_id, note) => {
      marked.push(note);
      return Promise.resolve();
    },
  });
  const body = JSON.stringify({ event_id: "t-manual", kind: "transfer.succeeded", reference: "manual-1" });
  const res = await post(createPaymentsWebhookHandler(d), body, await hmacSha256Hex(SECRET, body));
  assertEquals(res.status, 200);
  assertEquals(calls, ["ingest:console:t-manual:true"]);
  assertEquals(marked, ["not_ours"]);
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
  assertEquals(calls, [`ingest:console:sha256:${await sha256Hex(body)}:true`]);
});

Deno.test("our own failure asks for a retry; a gateway's mistake does not", async () => {
  const { deps: d } = deps({
    capturePayment: () => Promise.reject(new Error("database down")),
  });
  const body = charge("evt-7");
  const handler = instrument("payments-webhook", createPaymentsWebhookHandler(d));
  const res = await post(handler, body, await hmacSha256Hex(SECRET, body));
  assertEquals(res.status, 500);
  assertEquals((await res.json()).error.code, "ERR_INTERNAL");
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
  const handler = instrument("payments-webhook", createPaymentsWebhookHandler(d));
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

Deno.test("a reversal or chargeback is acted on only from the development provider", async () => {
  // A gateway whose events are signed but cannot be verified this way: the claim is not enough.
  const unused = () => Promise.reject(new Error("not called"));
  const signedOnly: PaymentProvider = {
    name: "signed-only",
    createCheckout: unused,
    createTransfer: unused,
    createRefund: unused,
    resolveAccount: unused,
    verifyCharge: unused,
    verifyTransfer: unused,
    listBanks: unused,
    verifyWebhook: (raw: string) => {
      const parsed = JSON.parse(raw);
      return Promise.resolve({ valid: true, eventId: parsed.event_id, kind: parsed.kind, gatewayReference: "ref-1" });
    },
  };
  for (const kind of ["transfer.reversed", "chargeback"]) {
    const { deps: d, calls } = deps({ providers: new Map([["signed-only", signedOnly]]) });
    const res = await createPaymentsWebhookHandler(d)(
      new Request("https://x.invalid/payments-webhook/signed-only", {
        method: "POST",
        body: JSON.stringify({ event_id: `x-${kind}`, kind }),
      }),
    );
    assertEquals(res.status, 200);
    assertEquals(calls, [`ingest:signed-only:x-${kind}:true`]);
  }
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

Deno.test("flutterwave: only what identifies the event and its money is stored, with a hash of the bytes", async () => {
  const provider = flutterwave(() => ({
    status: "success",
    data: { id: 285959875, tx_ref: "suskii-p1", status: "successful", amount: 5000, currency: "NGN", app_fee: 70 },
  }));
  const { deps: d, stored } = deps({ providers: new Map([["flutterwave", provider]]) });
  const event = {
    event: "charge.completed",
    data: {
      ...flwCharge.data,
      flw_ref: "FLW-MOCK-1",
      merchant_fee: 0,
      ip: "203.0.113.9",
      device_fingerprint: "abc123",
      narration: "CARD Transaction",
      customer: { id: 1, name: "A Customer", phone_number: "08000000000", email: "a@example.invalid" },
      card: { first_6digits: "553188", last_4digits: "2950", issuer: "MASTERCARD", token: "flw-t1", expiry: "09/32" },
    },
    meta_data: { originatorname: "A Customer" },
    "event.type": "CARD_TRANSACTION",
  };
  await flwPost(createPaymentsWebhookHandler(d), event);
  // ADR-0053's fields and nothing else: no customer, card, IP, fingerprint or narration.
  assertEquals(stored, [{
    event: "charge.completed",
    data: {
      id: 285959875,
      tx_ref: "suskii-p1",
      flw_ref: "FLW-MOCK-1",
      status: "successful",
      amount: 5000,
      currency: "NGN",
      app_fee: 70,
    },
    _raw_sha256: await sha256Hex(JSON.stringify(event)),
  }]);
});

Deno.test("flutterwave: a transfer event keeps its reference and fee, never the account it paid", async () => {
  const provider = flutterwave(() => ({
    status: "success",
    data: { id: 1933, reference: "suskii-payout-x", status: "SUCCESSFUL", fee: 10.75, currency: "NGN" },
  }));
  const { deps: d, stored } = deps({ providers: new Map([["flutterwave", provider]]) });
  const event = {
    event: "transfer.completed",
    "event.type": "Transfer",
    data: {
      id: 1933,
      account_number: "0690000040",
      bank_name: "ACCESS BANK NIGERIA",
      full_name: "A Provider",
      amount: 5000,
      fee: 10.75,
      currency: "NGN",
      status: "SUCCESSFUL",
      reference: "suskii-payout-x",
      narration: "Suskii payout",
      meta: { note: "x" },
    },
  };
  await flwPost(createPaymentsWebhookHandler(d), event);
  assertEquals(stored, [{
    event: "transfer.completed",
    data: { id: 1933, reference: "suskii-payout-x", status: "SUCCESSFUL", amount: 5000, currency: "NGN", fee: 10.75 },
    _raw_sha256: await sha256Hex(JSON.stringify(event)),
  }]);
});

Deno.test("the stored shape: older flat events and the console's land in the same fields", () => {
  // Flutterwave's older flat charge, as 20261218160200 rewrites the stored ones.
  assertEquals(
    storedPayload(
      {
        "event.type": "CARD_TRANSACTION",
        txRef: "suskii-p1",
        flwRef: "FLW-MOCK-2",
        id: 7,
        status: "successful",
        amount: 50,
        currency: "NGN",
        appfee: 1,
        merchantfee: 0,
        IP: "203.0.113.9",
        customer: { email: "a@example.invalid" },
        entity: { card6: "553188", card_last4: "2950" },
      },
      "h",
    ),
    {
      event: "CARD_TRANSACTION",
      data: {
        id: 7,
        tx_ref: "suskii-p1",
        flw_ref: "FLW-MOCK-2",
        status: "successful",
        amount: 50,
        currency: "NGN",
        app_fee: 1,
      },
      _raw_sha256: "h",
    },
  );
  // Flutterwave's older transfer shape.
  assertEquals(
    storedPayload(
      {
        "event.type": "Transfer",
        transfer: {
          id: 9,
          reference: "suskii-payout-y",
          status: "FAILED",
          amount: 10,
          currency: "NGN",
          fee: 0,
          fullname: "A",
        },
      },
      "h",
    ),
    {
      event: "Transfer",
      data: { id: 9, reference: "suskii-payout-y", status: "FAILED", amount: 10, currency: "NGN", fee: 0 },
      _raw_sha256: "h",
    },
  );
  // The development provider's own event.
  assertEquals(storedPayload(JSON.parse(charge("evt-s")), "h"), {
    event: "charge.succeeded",
    data: { reference: "console-1", currency: "NGN", amount_minor: 500000, fee_minor: 14500 },
    _raw_sha256: "h",
  });
  // Nothing from a body that is not an object; objects are never kept; strings are bounded.
  assertEquals(storedPayload([1, 2], "h"), { _raw_sha256: "h" });
  assertEquals(storedPayload(null, "h"), { _raw_sha256: "h" });
  assertEquals(
    storedPayload({ data: { id: { nested: 1 }, card: { token: "t" } }, id: 1, status: "x".repeat(500) }, "h"),
    { data: { id: 1, status: "x".repeat(200) }, _raw_sha256: "h" },
  );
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

// A transfer and then a card on one page (ADR-0068): two paid transactions under one of our references.
// Asked by the reference, the gateway may answer with the first, and the second would leave no trace.
Deno.test("flutterwave: two payments on one page are captured each under its own transaction", async () => {
  const urls: string[] = [];
  const captured: string[] = [];
  const paid = (id: number) => ({ ...flwCharge.data, id });
  const provider = flutterwave((url) => {
    urls.push(url);
    const id = /\/transactions\/(\d+)\/verify$/.exec(url)?.[1];
    return { status: "success", data: paid(Number(id ?? 285959875)) };
  });
  const { deps: d } = deps({
    providers: new Map([["flutterwave", provider]]),
    capturePayment(_g, reference, _amount, _currency, _fee, chargeId) {
      captured.push(`${reference}:${chargeId}`);
      return Promise.resolve(captured.length === 1 ? "held" : "exception:late_capture");
    },
  });
  const handler = createPaymentsWebhookHandler(d);
  assertEquals((await flwPost(handler, flwCharge)).status, 200);
  assertEquals((await flwPost(handler, { ...flwCharge, data: paid(285959876) })).status, 200);
  assertEquals(captured, ["suskii-p1:285959875", "suskii-p1:285959876"]);
  assertEquals(urls, [
    "https://api.flutterwave.com/v3/transactions/285959875/verify",
    "https://api.flutterwave.com/v3/transactions/285959876/verify",
  ]);
});

// One page can take two payments (ADR-0068). The second belongs to a payment that is already held, which
// nothing but its own webhook ever asks about, so a lookup without a final answer must not close the event.
for (
  const [what, silence] of [
    ["no answer", () => Promise.reject(new TypeError("connection reset"))],
    ["a gateway that is down", () => Promise.resolve(new Response("<html>", { status: 503 }))],
    ["too many requests", () => Promise.resolve(new Response("{}", { status: 429 }))],
    [
      "an answer that still says pending",
      () => Promise.resolve(Response.json({ status: "success", data: { ...flwCharge.data, status: "pending" } })),
    ],
  ] as Array<[string, () => Promise<Response>]>
) {
  Deno.test(`flutterwave: a paid charge met by ${what} stays open, and the next delivery is captured`, async () => {
    let up = false;
    const marked: Array<string | undefined> = [];
    const captured: string[] = [];
    const provider = new FlutterwavePaymentProvider({
      secretKey: "FLWSECK_TEST-abc-X",
      secretHash: HASH,
      defaultRedirectUrl: "https://suskiierrand.com/pay/return",
      fetch: () => up ? Promise.resolve(Response.json({ status: "success", data: flwCharge.data })) : silence(),
    });
    const { deps: d } = deps({
      providers: new Map([["flutterwave", provider]]),
      // The database hands an unfinished event back, so ingest returns the row both times.
      ingest: () => Promise.resolve(7),
      capturePayment(_g, reference, _amount, _currency, _fee, chargeId) {
        captured.push(`${reference}:${chargeId}`);
        return Promise.resolve("exception:late_capture");
      },
      markProcessed: (_id, note) => {
        marked.push(note);
        return Promise.resolve();
      },
    });
    const handler = instrument("payments-webhook", createPaymentsWebhookHandler(d));
    assertEquals((await flwPost(handler, flwCharge)).status, 500);
    assertEquals([marked, captured], [[], []]);
    up = true;
    assertEquals((await flwPost(handler, flwCharge)).status, 200);
    assertEquals([marked, captured], [["exception:late_capture"], ["suskii-p1:285959875"]]);
  });
}

Deno.test("flutterwave: a declined charge that could not be looked up is closed; our own passes ask again", async () => {
  const marked: Array<string | undefined> = [];
  const provider = new FlutterwavePaymentProvider({
    secretKey: "FLWSECK_TEST-abc-X",
    secretHash: HASH,
    defaultRedirectUrl: "https://suskiierrand.com/pay/return",
    fetch: () => Promise.resolve(new Response("<html>", { status: 503 })),
  });
  const { deps: d, calls } = deps({
    providers: new Map([["flutterwave", provider]]),
    markProcessed: (_id, note) => {
      marked.push(note);
      return Promise.resolve();
    },
  });
  const declined = { ...flwCharge, data: { ...flwCharge.data, status: "failed" } };
  assertEquals((await flwPost(createPaymentsWebhookHandler(d), declined)).status, 200);
  assertEquals(calls.length, 1);
  assertEquals(marked, ["verify_failed:gateway_http_503"]);
});

Deno.test("flutterwave: a declined charge whose lookup is not final yet is closed as before", async () => {
  const marked: Array<string | undefined> = [];
  const provider = flutterwave(() => ({ status: "success", data: { ...flwCharge.data, status: "pending" } }));
  const { deps: d, calls } = deps({
    providers: new Map([["flutterwave", provider]]),
    markProcessed: (_id, note) => {
      marked.push(note);
      return Promise.resolve();
    },
  });
  const declined = { ...flwCharge, data: { ...flwCharge.data, status: "failed" } };
  assertEquals((await flwPost(createPaymentsWebhookHandler(d), declined)).status, 200);
  assertEquals(calls.length, 1);
  assertEquals(marked, ["not_final"]);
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

Deno.test("flutterwave: a wrong verif-hash is refused unstored and never verified", async () => {
  let asked = false;
  const provider = flutterwave(() => {
    asked = true;
    return {};
  });
  const { deps: d, calls } = deps({ providers: new Map([["flutterwave", provider]]) });
  const res = await flwPost(createPaymentsWebhookHandler(d), flwCharge, "wrong");
  assertEquals(res.status, 401);
  assertEquals(asked, false);
  assertEquals(calls, []);
});

Deno.test("flutterwave: a transfer webhook is checked against the transfer itself", async () => {
  const provider = flutterwave((url) => {
    assertEquals(url, "https://api.flutterwave.com/v3/transfers/1933");
    return {
      status: "success",
      data: { id: 1933, reference: "suskii-payout-x_PMCKDU_1", status: "FAILED", fee: 10.75, currency: "NGN" },
    };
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

// A transfer outcome is recorded on a payout only when the transfer is shown to be that payout's.
const PAYOUT_ID = "0b9c2f61-7c1e-4a51-9a4e-2f3a1c5d6e7f";
const PAYOUT_REF = `suskii-payout-${PAYOUT_ID}`;

function transferEvent(id: number, status = "FAILED") {
  return { event: "transfer.completed", data: { id, reference: `${PAYOUT_REF}_PMCKDU_1`, status, currency: "NGN" } };
}

function transferGateway(record: Record<string, unknown>) {
  return flutterwave(() => ({ status: "success", data: { currency: "NGN", fee: 10, ...record } }));
}

async function transferOutcome(payout: PayoutRecord, gatewayRecord: Record<string, unknown>, event: unknown) {
  const marked: Array<string | undefined> = [];
  const { deps: d, calls } = deps({
    providers: new Map([["flutterwave", transferGateway(gatewayRecord)]]),
    findPayout: () => Promise.resolve(payout),
    markProcessed: (_id, note) => {
      marked.push(note);
      return Promise.resolve();
    },
  });
  const res = await flwPost(createPaymentsWebhookHandler(d), event);
  assertEquals(res.status, 200);
  return { recorded: calls.slice(1), note: marked[0] };
}

Deno.test("flutterwave: a transfer whose id differs from the payout's recorded transfer is not recorded", async () => {
  const payout = { id: PAYOUT_ID, gateway: "flutterwave", gatewayReference: PAYOUT_REF, gatewayTransferId: "1933" };
  const other = await transferOutcome(payout, { id: 2044, status: "FAILED" }, transferEvent(2044));
  assertEquals(other, { recorded: [], note: "transfer_mismatch" });
  const same = await transferOutcome(payout, { id: 1933, status: "FAILED" }, transferEvent(1933));
  assertEquals(same.recorded, [`payout:${PAYOUT_REF}_PMCKDU_1:failed`]);
});

Deno.test("D1: a transfer that failed because our balance was short is recorded with that reason", async () => {
  const payout = { id: PAYOUT_ID, gateway: "flutterwave", gatewayReference: PAYOUT_REF, gatewayTransferId: "1933" };
  const reasons: (string | undefined)[] = [];
  for (const complete_message of ["Insufficient funds in customer wallet", "Do not honour"]) {
    const { deps: d } = deps({
      providers: new Map([["flutterwave", transferGateway({ id: 1933, status: "FAILED", complete_message })]]),
      findPayout: () => Promise.resolve(payout),
      recordPayoutResult: (_id, _gateway, _reference, _status, _fee, reason) => {
        reasons.push(reason);
        return Promise.resolve();
      },
    });
    assertEquals((await flwPost(createPaymentsWebhookHandler(d), transferEvent(1933))).status, 200);
  }
  assertEquals(reasons, ["gateway_insufficient_balance", "transfer_failed"]);
});

Deno.test("flutterwave: before a transfer id is recorded, the gateway's own reference must name the payout", async () => {
  const payout = { id: PAYOUT_ID, gateway: null, gatewayReference: null, gatewayTransferId: null };
  // The test-mode suffix is allowed for.
  const ours = await transferOutcome(
    payout,
    { id: 1933, status: "FAILED", reference: `${PAYOUT_REF}_PMCKDU_1` },
    transferEvent(1933),
  );
  assertEquals(ours.recorded, [`payout:${PAYOUT_REF}_PMCKDU_1:failed`]);
  // A real transfer of somebody else's, presented under this payout's reference.
  const theirs = await transferOutcome(
    payout,
    { id: 1933, status: "FAILED", reference: "suskii-payout-11111111-2222-4333-8444-555555555555" },
    transferEvent(1933),
  );
  assertEquals(theirs, { recorded: [], note: "transfer_mismatch" });
});

Deno.test("flutterwave: when the gateway states no reference, a failure is not believed and a success is", async () => {
  const payout = { id: PAYOUT_ID, gateway: null, gatewayReference: null, gatewayTransferId: null };
  const failed = await transferOutcome(payout, { id: 1933, status: "FAILED" }, transferEvent(1933));
  assertEquals(failed, { recorded: [], note: "transfer_unproven" });
  const succeeded = await transferOutcome(
    payout,
    { id: 1933, status: "SUCCESSFUL" },
    transferEvent(1933, "SUCCESSFUL"),
  );
  assertEquals(succeeded.recorded, [`payout:${PAYOUT_REF}_PMCKDU_1:succeeded`]);
});

Deno.test("transferBelongsToPayout, case by case", () => {
  const recorded = { id: PAYOUT_ID, gateway: "flutterwave", gatewayReference: PAYOUT_REF, gatewayTransferId: "1" };
  assertEquals(transferBelongsToPayout(recorded, "1", undefined, "failed"), "match");
  assertEquals(transferBelongsToPayout(recorded, "2", PAYOUT_REF, "succeeded"), "mismatch");
  const fresh = { ...recorded, gatewayTransferId: null };
  assertEquals(transferBelongsToPayout(fresh, "2", PAYOUT_REF, "failed"), "match");
  assertEquals(transferBelongsToPayout(fresh, "2", `${PAYOUT_REF}_PMCKDU_3`, "failed"), "match");
  assertEquals(transferBelongsToPayout(fresh, "2", "suskii-payout-other", "succeeded"), "mismatch");
  assertEquals(transferBelongsToPayout(fresh, "2", undefined, "failed"), "unproven");
  assertEquals(transferBelongsToPayout(fresh, "2", undefined, "succeeded"), "match");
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
