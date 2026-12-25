import { assertEquals } from "@std/assert";
import { FlutterwavePaymentProvider } from "../_shared/payments/flutterwave.ts";
import {
  type AvailableBalance,
  ConsolePaymentProvider,
  type TransferRequest,
  type TransferResult,
} from "../_shared/payments/provider.ts";
import {
  type ClaimedEvent,
  createPaymentsWorker,
  minutesUntil,
  type PayoutTarget,
  type WorkerDeps,
} from "./handler.ts";

const ROUTES = [{
  countryCode: "NG",
  providers: ["console"],
  byMethod: {},
  bands: [],
  payoutProviders: ["console"],
}];

const TARGET: PayoutTarget = {
  rail: "bank",
  institutionCode: "058",
  accountNumber: "0123456789",
  holderName: "A PROVIDER",
  countryCode: "NG",
};

function deps(events: ClaimedEvent[], overrides: Partial<WorkerDeps> = {}) {
  const calls: string[] = [];
  const base: WorkerDeps = {
    providers: new Map([["console", new ConsolePaymentProvider("development")]]),
    routes: () => Promise.resolve(ROUTES),
    claim: () => Promise.resolve(events),
    complete: (id) => {
      calls.push(`complete:${id}`);
      return Promise.resolve();
    },
    fail: (id, reason, retry) => {
      calls.push(`fail:${id}:${reason}:${retry}`);
      return Promise.resolve();
    },
    recordCheckout: (paymentId, gateway, ref) => {
      calls.push(`checkout:${paymentId}:${gateway}:${ref}`);
      return Promise.resolve();
    },
    recordPayoutResult: (payoutId, status) => {
      calls.push(`payout:${payoutId}:${status}`);
      return Promise.resolve();
    },
    recordAccountVerification: (id, verified, holder, nameCheck) => {
      calls.push(`verify:${id}:${verified}:${holder ?? ""}:${nameCheck ?? ""}`);
      return Promise.resolve();
    },
    resolvePayoutTarget: () => Promise.resolve(TARGET),
    resolveAccountTarget: () => Promise.resolve(TARGET),
    resolveRefund: () => Promise.resolve({ gatewayReference: "FLW-1", countryCode: "NG", gateway: "console" }),
    recordRefundResult: (id, ok, ref, reason) => {
      calls.push(`refund:${id}:${ok}:${ref}:${reason ?? ""}`);
      return Promise.resolve();
    },
    log: () => {},
    ...overrides,
  };
  return { deps: base, calls };
}

const paymentEvent: ClaimedEvent = {
  id: 1,
  aggregate: "payment",
  aggregate_id: "pay-1",
  event_type: "payment.requested",
  payload: {
    payment_id: "pay-1",
    amount_minor: 500000,
    currency: "NGN",
    country_code: "NG",
    payer_id: "cust-1",
  },
  attempts: 1,
};

Deno.test("a payment request becomes a checkout, written back", async () => {
  const { deps: d, calls } = deps([paymentEvent]);
  const result = await createPaymentsWorker(d)();
  assertEquals(result, { claimed: 1, completed: 1, failed: 0, reconciled: 0 });
  assertEquals(calls, ["checkout:pay-1:console:console-pay-1", "complete:1"]);
});

Deno.test("the worker's checkout opens on the method the customer chose", async () => {
  // 2026-12-10: only payments-client narrowed the options, and the worker's page won the race,
  // so a card payment still opened on bank transfer.
  const provider = new ConsolePaymentProvider("development");
  const seen: (string | undefined)[] = [];
  const original = provider.createCheckout.bind(provider);
  provider.createCheckout = (req) => {
    seen.push(req.paymentOptions);
    return original(req);
  };
  const routes = [{ ...ROUTES[0], paymentOptions: "card,banktransfer,ussd" }];
  for (const method of ["card", "bank_transfer"]) {
    const event = { ...paymentEvent, payload: { ...paymentEvent.payload, method } };
    const { deps: d } = deps([event], {
      providers: new Map([["console", provider]]),
      routes: () => Promise.resolve(routes),
    });
    await createPaymentsWorker(d)();
  }
  assertEquals(seen, ["card,ussd", "banktransfer,card,ussd"]);
});

Deno.test("a payment that already has a page, or is paid, gets no second checkout", async () => {
  for (const context of [{ pending: true, hasCheckout: true }, { pending: false, hasCheckout: false }]) {
    const { deps: d, calls } = deps([paymentEvent], { checkoutContext: () => Promise.resolve(context) });
    const result = await createPaymentsWorker(d)();
    assertEquals(result, { claimed: 1, completed: 1, failed: 0, reconciled: 0 });
    assertEquals(calls, ["complete:1"]);
  }
});

Deno.test("a payout request becomes a transfer that is pending, never successful", async () => {
  const { deps: d, calls } = deps([{
    id: 2,
    aggregate: "payout",
    aggregate_id: "po-1",
    event_type: "payout.requested",
    payload: { payout_id: "po-1", amount_minor: 8460, currency: "NGN" },
    attempts: 1,
  }]);
  await createPaymentsWorker(d)();
  // Asking for a transfer is not the same as one arriving; success comes by webhook.
  assertEquals(calls, ["payout:po-1:pending", "complete:2"]);
});

const payoutEvent: ClaimedEvent = {
  id: 2,
  aggregate: "payout",
  aggregate_id: "po-1",
  event_type: "payout.requested",
  payload: { payout_id: "po-1", amount_minor: 9000000, currency: "NGN" },
  attempts: 1,
};

Deno.test("a transfer is asked about at once, so one the gateway has finished is final now", async () => {
  const seen: string[] = [];
  const { deps: d, calls } = deps([payoutEvent], {
    recordPayoutFinal: (id, status, gateway, fee) => {
      seen.push(`final:${id}:${status}:${gateway}:${fee}`);
      return Promise.resolve();
    },
  });
  await createPaymentsWorker(d)();
  assertEquals(calls, ["payout:po-1:pending", "complete:2"]);
  assertEquals(seen, ["final:po-1:succeeded:console:0"]);
});

Deno.test("a transfer still pending, or a question that fails, is left for reconcile", async () => {
  const answers: Array<() => Promise<{ ok: boolean; status?: "pending" }>> = [
    () => Promise.resolve({ ok: true, status: "pending" }),
    () => Promise.reject(new Error("timeout")),
  ];
  for (const answer of answers) {
    const provider = new ConsolePaymentProvider("development");
    provider.verifyTransfer = answer;
    const seen: string[] = [];
    const warnings: string[] = [];
    const { deps: d, calls } = deps([payoutEvent], {
      providers: new Map([["console", provider]]),
      recordPayoutFinal: (id, status) => {
        seen.push(`final:${id}:${status}`);
        return Promise.resolve();
      },
      log: (level, message) => {
        if (level === "warn") warnings.push(message);
      },
    });
    await createPaymentsWorker(d)();
    assertEquals(calls, ["payout:po-1:pending", "complete:2"]);
    assertEquals(seen, []);
    assertEquals(warnings.length, answer === answers[1] ? 1 : 0);
  }
});

Deno.test("a name enquiry records its answer, including a negative one", async () => {
  const { deps: d, calls } = deps([{
    id: 3,
    aggregate: "payout",
    aggregate_id: "acct-1",
    event_type: "payout_account.registered",
    payload: { payout_account_id: "acct-1" },
    attempts: 1,
  }], {
    resolveAccountTarget: () => Promise.resolve({ ...TARGET, accountNumber: "0123456780" }),
  });
  await createPaymentsWorker(d)();
  // The console provider refuses an account ending in 0, and the refusal is recorded rather than
  // leaving somebody waiting for an answer that already came.
  assertEquals(calls, ["verify:acct-1:false::failed", "complete:3"]);
});

Deno.test("without a decryption key there is no account number, so nothing is transferred", async () => {
  const { deps: d, calls } = deps([{
    id: 4,
    aggregate: "payout",
    aggregate_id: "po-2",
    event_type: "payout.requested",
    payload: { payout_id: "po-2", amount_minor: 100, currency: "NGN" },
    attempts: 1,
  }], { resolvePayoutTarget: undefined });
  const result = await createPaymentsWorker(d)();
  // Retryable: the key is a deployment concern and the event should still be here when it lands.
  assertEquals(calls, ["fail:4:ERR_PAYOUT_KEY_UNAVAILABLE:true"]);
  assertEquals(result.failed, 1);
});

Deno.test("a country nobody routes for fails permanently, not for ever", async () => {
  const { deps: d, calls } = deps([{
    ...paymentEvent,
    id: 5,
    payload: { ...paymentEvent.payload, country_code: "ZZ" },
  }]);
  await createPaymentsWorker(d)();
  assertEquals(calls, ["fail:5:ERR_COUNTRY_NOT_SUPPORTED:false"]);
});

Deno.test("a provider named by a country pack but not implemented looks like a mistake", async () => {
  const { deps: d, calls } = deps([paymentEvent], {
    routes: () => Promise.resolve([{ ...ROUTES[0], providers: ["flutterwave"], payoutProviders: [] }]),
  });
  await createPaymentsWorker(d)();
  assertEquals(calls, ["fail:1:ERR_NO_PROVIDER_CONFIGURED:false"]);
});

Deno.test("a gateway that refuses is retried", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.createCheckout = () => Promise.resolve({ ok: false, reason: "gateway_unavailable" });
  const { deps: d, calls } = deps([paymentEvent], {
    providers: new Map([["console", provider]]),
  });
  await createPaymentsWorker(d)();
  assertEquals(calls, ["fail:1:gateway_unavailable:true"]);
});

Deno.test("an event for somebody else's worker is completed, not retried for ever", async () => {
  const { deps: d, calls } = deps([{
    id: 6,
    aggregate: "payment",
    aggregate_id: "x",
    event_type: "payment.held",
    payload: {},
    attempts: 1,
  }]);
  await createPaymentsWorker(d)();
  assertEquals(calls, ["complete:6"]);
});

Deno.test("one event blowing up does not take the batch with it", async () => {
  const { deps: d, calls } = deps([
    { ...paymentEvent, id: 7 },
    { ...paymentEvent, id: 8 },
  ], {
    recordCheckout: (paymentId) => {
      if (paymentId === "pay-1" && calls.length === 0) {
        return Promise.reject(new Error("database down"));
      }
      calls.push("checkout:ok");
      return Promise.resolve();
    },
  });
  const result = await createPaymentsWorker(d)();
  assertEquals(result.claimed, 2);
  assertEquals(result.failed, 1);
  assertEquals(result.completed, 1);
});

const refundEvent: ClaimedEvent = {
  id: 20,
  aggregate: "payment",
  aggregate_id: "ref-1",
  event_type: "refund.requested",
  payload: {
    refund_id: "ref-1",
    payment_id: "pay-1",
    amount_minor: 4000,
    currency: "NGN",
    reason_code: "dispute_partial",
  },
  attempts: 1,
};

Deno.test("a refund is asked for, and the answer is written back", async () => {
  const { deps: d, calls } = deps([refundEvent]);
  const result = await createPaymentsWorker(d)();
  assertEquals(result, { claimed: 1, completed: 1, failed: 0, reconciled: 0 });
  assertEquals(calls, ["refund:ref-1:true:console-refund-ref-1:", "complete:20"]);
});

Deno.test("a refund the gateway refuses is recorded as failed, not left pending", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.createRefund = () => Promise.resolve({ ok: false, reason: "insufficient_balance" });
  const { deps: d, calls } = deps([refundEvent], {
    providers: new Map([["console", provider]]),
  });
  await createPaymentsWorker(d)();
  // The platform still owes the money, so the books have to say so (money-flows 5c). Leaving it
  // `pending` is how somebody waits for ever.
  assertEquals(calls, ["refund:ref-1:false::insufficient_balance", "complete:20"]);
});

Deno.test("a refund whose charge never reached a gateway is not retried for ever", async () => {
  const { deps: d, calls } = deps([refundEvent], { resolveRefund: () => Promise.resolve(null) });
  await createPaymentsWorker(d)();
  assertEquals(calls, ["refund:ref-1:false::ERR_REFUND_NOT_FOUND", "fail:20:ERR_REFUND_NOT_FOUND:false"]);
});

Deno.test("B1: a refund refused for something that can pass waits, unsent, and uses no try", async () => {
  for (
    const [reason, minutes] of [
      ["gateway_insufficient_balance", 60],
      ["gateway_not_enabled", 60],
      ["gateway_ip_not_allowed", 60],
      ["gateway_http_401", 60],
      ["gateway_http_429", 10],
    ] as const
  ) {
    const provider = new ConsolePaymentProvider("development");
    provider.createRefund = () => Promise.resolve({ ok: false, reason });
    const order: string[] = [];
    const { deps: d, calls } = deps([refundEvent], {
      providers: new Map([["console", provider]]),
      beginRefund: () => Promise.resolve("send"),
      refundUnsent: (id) => {
        order.push(`unsent:${id}`);
        return Promise.resolve();
      },
      holdRefund: () => Promise.reject(new Error("not held")),
      defer: (id, why, wait) => {
        order.push(`defer:${id}:${why}:${wait}`);
        return Promise.resolve();
      },
    });
    const result = await createPaymentsWorker(d)();
    // The attempt is forgotten before the event may come back, or its next try would be held.
    assertEquals(order, ["unsent:ref-1", `defer:20:${reason}:${minutes}`]);
    // Neither failed nor paid: the refund is still pending.
    assertEquals(calls, []);
    assertEquals(result, { claimed: 1, completed: 0, failed: 1, reconciled: 0 });
  }
});

Deno.test("B1: with nothing to put an event off, such a refund is tried again, never failed", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.createRefund = () => Promise.resolve({ ok: false, reason: "gateway_insufficient_balance" });
  const { deps: d, calls } = deps([refundEvent], { providers: new Map([["console", provider]]) });
  await createPaymentsWorker(d)();
  assertEquals(calls, ["fail:20:gateway_insufficient_balance:true"]);
});

Deno.test("B1: an unclear answer is held for a person, whatever it sounds like", async () => {
  for (const reason of ["gateway_http_502", "gateway_insufficient_balance", "gateway_http_200", undefined]) {
    const provider = new ConsolePaymentProvider("development");
    provider.createRefund = () => Promise.resolve({ ok: false, reason, unclear: true as const });
    const seen: string[] = [];
    const { deps: d, calls } = deps([refundEvent], {
      providers: new Map([["console", provider]]),
      beginRefund: () => Promise.resolve("send"),
      refundUnsent: (id) => {
        seen.push(`unsent:${id}`);
        return Promise.resolve();
      },
      holdRefund: (id, why) => {
        seen.push(`hold:${id}:${why}`);
        return Promise.resolve();
      },
      defer: (id) => {
        seen.push(`defer:${id}`);
        return Promise.resolve();
      },
    });
    await createPaymentsWorker(d)();
    assertEquals(seen, [`hold:ref-1:${reason ?? "gateway_unreachable"}`]);
    assertEquals(calls, ["fail:20:refund_outcome_unknown:false"]);
  }
});

Deno.test("B1: a refund no gateway can make is failed, so that finance sees it", async () => {
  const cases: [string, ClaimedEvent, Partial<WorkerDeps>][] = [
    ["ERR_NO_PROVIDER_CONFIGURED", refundEvent, {
      providers: new Map(),
      routes: () => Promise.resolve([{ ...ROUTES[0], providers: ["flutterwave"] }]),
    }],
    ["ERR_COUNTRY_NOT_SUPPORTED", refundEvent, { providers: new Map(), routes: () => Promise.resolve([]) }],
    ["ERR_INVALID_AMOUNT", { ...refundEvent, payload: { ...refundEvent.payload, amount_minor: 0 } }, {}],
  ];
  for (const [reason, event, overrides] of cases) {
    const { deps: d, calls } = deps([event], {
      ...overrides,
      beginRefund: () => Promise.reject(new Error("nothing is sent, so nothing is begun")),
    });
    await createPaymentsWorker(d)();
    assertEquals(calls, [`refund:ref-1:false::${reason}`, `fail:20:${reason}:false`]);
  }
});

Deno.test("B1: a refund that somebody has ended meanwhile is left as they recorded it", async () => {
  const ended = deps([refundEvent], {
    resolveRefund: () => Promise.resolve(null),
    recordRefundResult: () => Promise.reject(new Error("ERR_REFUND_NOT_FOUND")),
  });
  await createPaymentsWorker(ended.deps)();
  assertEquals(ended.calls, ["fail:20:ERR_REFUND_NOT_FOUND:false"]);

  // Any other trouble in recording it is ours, and the event comes back.
  const down = deps([refundEvent], {
    resolveRefund: () => Promise.resolve(null),
    recordRefundResult: () => Promise.reject(new Error("db down")),
  });
  await createPaymentsWorker(down.deps)();
  assertEquals(down.calls, ["fail:20:ERR_INTERNAL:true"]);
});

Deno.test("a refund goes back through the gateway that took the charge", async () => {
  const other = new ConsolePaymentProvider("development");
  let seen = "";
  other.createRefund = (r) => {
    seen = r.gatewayReference;
    return Promise.resolve({ ok: true, gatewayReference: "x" });
  };
  const { deps: d } = deps([refundEvent], {
    providers: new Map([["console", other]]),
    // The country pack now routes elsewhere; the charge does not care.
    routes: () => Promise.resolve([{ ...ROUTES[0], providers: ["flutterwave"] }]),
  });
  await createPaymentsWorker(d)();
  assertEquals(seen, "FLW-1");
});

Deno.test("an event on an aggregate we claim but do not handle is completed, and said out loud", async () => {
  const seen: string[] = [];
  const { deps: d } = deps([{
    id: 21,
    aggregate: "payment",
    aggregate_id: "x",
    event_type: "payment.vendor_invented",
    payload: {},
    attempts: 1,
  }], { log: (level, event) => seen.push(`${level}:${event}`) });
  const result = await createPaymentsWorker(d)();
  assertEquals(result.completed, 1);
  // A refund spent a release being silently completed here (audit T.2), so it is a warning now.
  assertEquals(seen, ["warn:payments.worker.unhandled_event"]);
});

Deno.test("a name enquiry opens the account by its own id, not as if it were a payout", async () => {
  const opened: string[] = [];
  const { deps: d, calls } = deps([{
    id: 20,
    aggregate: "payout",
    aggregate_id: "acct-9",
    event_type: "payout_account.registered",
    payload: { payout_account_id: "acct-9" },
    attempts: 1,
  }], {
    resolvePayoutTarget: () => Promise.reject(new Error("wrong door")),
    resolveAccountTarget: (id) => {
      opened.push(id);
      return Promise.resolve(TARGET);
    },
  });
  await createPaymentsWorker(d)();
  assertEquals(opened, ["acct-9"]);
  assertEquals(calls, ["verify:acct-9:true:CONSOLE ACCOUNT:matched", "complete:20"]);
});

Deno.test("a gateway that cannot be reached is retried, not recorded as a wrong account", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.resolveAccount = () => Promise.resolve({ ok: false, reason: "gateway_timeout" });
  const { deps: d, calls } = deps([{
    id: 21,
    aggregate: "payout",
    aggregate_id: "acct-10",
    event_type: "payout_account.registered",
    payload: { payout_account_id: "acct-10" },
    attempts: 1,
  }], { providers: new Map([["console", provider]]) });
  await createPaymentsWorker(d)();
  assertEquals(calls, ["fail:21:gateway_timeout:true"]);
});

Deno.test("a transfer's own id is written back so it can be looked up later", async () => {
  const ids: string[] = [];
  const { deps: d } = deps([{
    id: 22,
    aggregate: "payout",
    aggregate_id: "po-9",
    event_type: "payout.requested",
    payload: { payout_id: "po-9", amount_minor: 100, currency: "NGN" },
    attempts: 1,
  }], {
    recordTransferId: (payoutId, transferId) => {
      ids.push(`${payoutId}:${transferId}`);
      return Promise.resolve();
    },
  });
  await createPaymentsWorker(d)();
  assertEquals(ids, ["po-9:console-transfer-po-9"]);
});

Deno.test("expected notifications on our aggregates are completed quietly", async () => {
  const warnings: string[] = [];
  const types = [
    "payout_account.verification_recorded",
    "payout.succeeded",
    "payout.failed",
    "payout.reversed",
    "payout.deferred",
    "refund.succeeded",
    "refund.failed",
  ];
  const { deps: d, calls } = deps(
    types.map((event_type, i) => ({
      id: 23 + i,
      aggregate: "payout",
      aggregate_id: "acct-1",
      event_type,
      payload: {},
      attempts: 1,
    })),
    { log: (level, event) => level === "warn" && warnings.push(event) },
  );
  await createPaymentsWorker(d)();
  assertEquals(calls, types.map((_, i) => `complete:${23 + i}`));
  assertEquals(warnings, []);
});

Deno.test("reconcile: a pending payment the gateway says is paid is captured; asked once either way", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.verifyCharge = (ref) =>
    Promise.resolve(
      ref === "paid"
        ? { ok: true, settled: true, amountMinor: 500000, currency: "NGN", feeMinor: 7000, chargeId: "99" }
        : ref === "declined"
        ? { ok: true, settled: false, failed: true }
        : { ok: true, settled: false },
    );
  const calls: string[] = [];
  const { deps: d } = deps([], {
    providers: new Map([["console", provider]]),
    reconcileCandidates: () =>
      Promise.resolve([
        { kind: "payment", id: "p1", gateway: "console", reference: "paid", external_id: null, country_code: "NG" },
        { kind: "payment", id: "p2", gateway: "console", reference: "declined", external_id: null, country_code: "NG" },
        { kind: "payment", id: "p3", gateway: "console", reference: "waiting", external_id: null, country_code: "NG" },
        { kind: "payout", id: "o1", gateway: "console", reference: "r", external_id: "t1", country_code: "NG" },
        { kind: "payout", id: "o2", gateway: "console", reference: "r", external_id: null, country_code: "NG" },
      ]),
    markReconciled: (kind, id) => {
      calls.push(`asked:${kind}:${id}`);
      return Promise.resolve();
    },
    capturePayment: (_g, ref, amount, currency, fee, charge) => {
      calls.push(`capture:${ref}:${amount}:${currency}:${fee}:${charge}`);
      return Promise.resolve("held");
    },
    failPayment: (_g, ref, reason) => {
      calls.push(`fail:${ref}:${reason}`);
      return Promise.resolve();
    },
    recordPayoutFinal: (id, status, _g, fee) => {
      calls.push(`final:${id}:${status}:${fee}`);
      return Promise.resolve();
    },
  });
  const result = await createPaymentsWorker(d)();
  assertEquals(result.reconciled, 3);
  assertEquals(calls, [
    "capture:paid:500000:NGN:7000:99",
    "asked:payment:p1",
    "fail:declined:gateway_declined",
    "asked:payment:p2",
    "asked:payment:p3",
    "final:o1:succeeded:0",
    "asked:payout:o1",
    // No transfer id: nothing to look up, but still marked so it is not asked every minute.
    "asked:payout:o2",
  ]);
});

Deno.test("reconcile: one candidate failing does not stop the rest", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.verifyCharge = (ref) =>
    ref === "boom"
      ? Promise.reject(new Error("network"))
      : Promise.resolve({ ok: true, settled: true, amountMinor: 1, currency: "RWF" });
  const captured: string[] = [];
  const { deps: d } = deps([], {
    providers: new Map([["console", provider]]),
    reconcileCandidates: () =>
      Promise.resolve([
        { kind: "payment", id: "a", gateway: "console", reference: "boom", external_id: null, country_code: "RW" },
        { kind: "payment", id: "b", gateway: "console", reference: "ok", external_id: null, country_code: "RW" },
      ]),
    markReconciled: () => Promise.resolve(),
    capturePayment: (_g, ref) => {
      captured.push(ref);
      return Promise.resolve("held");
    },
    failPayment: () => Promise.resolve(),
  });
  await createPaymentsWorker(d)();
  assertEquals(captured, ["ok"]);
});

Deno.test("reconcile: a candidate left unchanged is logged with why, and still marked asked", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.verifyCharge = (ref) =>
    Promise.resolve(
      ref === "refused" ? { ok: false, settled: false, reason: "gateway_http_401" } : { ok: true, settled: false },
    );
  provider.verifyTransfer = (id) =>
    Promise.resolve(
      id === "t-lost"
        ? { ok: false, reason: "gateway_http_404" }
        : { ok: true, status: "pending", gatewayStatus: "NEW" },
    );
  const calls: string[] = [];
  const logs: string[] = [];
  const { deps: d } = deps([], {
    providers: new Map([["console", provider]]),
    reconcileCandidates: () =>
      Promise.resolve([
        { kind: "payment", id: "p1", gateway: "console", reference: "refused", external_id: null, country_code: "NG" },
        { kind: "payment", id: "p2", gateway: "console", reference: "unpaid", external_id: null, country_code: "NG" },
        { kind: "payout", id: "o1", gateway: "console", reference: "r1", external_id: "t-lost", country_code: "NG" },
        { kind: "payout", id: "o2", gateway: "console", reference: "r2", external_id: "t-new", country_code: "NG" },
        { kind: "payout", id: "o3", gateway: "console", reference: "r3", external_id: null, country_code: "NG" },
        { kind: "payout", id: "o4", gateway: "paystack", reference: "r4", external_id: "t-4", country_code: "NG" },
      ]),
    markReconciled: (kind, id) => {
      calls.push(`asked:${kind}:${id}`);
      return Promise.resolve();
    },
    capturePayment: () => {
      calls.push("capture");
      return Promise.resolve("held");
    },
    failPayment: () => {
      calls.push("fail");
      return Promise.resolve();
    },
    recordPayoutFinal: () => {
      calls.push("final");
      return Promise.resolve();
    },
    log: (level, event, fields) => {
      if (event.startsWith("payments.worker.reconcile")) logs.push(`${level} ${event} ${JSON.stringify(fields)}`);
    },
  });
  const result = await createPaymentsWorker(d)();
  // Nothing is decided on any of them, and each is still asked again only in five minutes.
  assertEquals(result.reconciled, 0);
  assertEquals(calls, [
    "asked:payment:p1",
    "asked:payment:p2",
    "asked:payout:o1",
    "asked:payout:o2",
    "asked:payout:o3",
    "asked:payout:o4",
  ]);
  // An unpaid checkout (p2) is the normal case and is not logged.
  assertEquals(logs, [
    'info payments.worker.reconcile_payment_unanswered {"kind":"payment","id":"p1","gateway":"console","reason":"gateway_http_401"}',
    'warn payments.worker.reconcile_lookup_failed {"kind":"payout","id":"o1","gateway":"console","transfer_id":"t-lost","reason":"gateway_http_404"}',
    'info payments.worker.reconcile_not_final {"kind":"payout","id":"o2","gateway":"console","transfer_id":"t-new","gateway_status":"NEW"}',
    'warn payments.worker.reconcile_no_transfer_id {"kind":"payout","id":"o3","gateway":"console"}',
    'warn payments.worker.reconcile_no_provider {"kind":"payout","id":"o4","gateway":"paystack"}',
  ]);
});

Deno.test("reconcile (A.4): a failed attempt found paid is handed to capture, which funds or refunds it", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.verifyCharge = (ref) =>
    Promise.resolve(
      ref === "paid"
        ? { ok: true, settled: true, amountMinor: 525000, currency: "NGN", feeMinor: 7000, chargeId: "91" }
        : { ok: true, settled: false, failed: true },
    );
  const calls: string[] = [];
  const { deps: d } = deps([], {
    providers: new Map([["console", provider]]),
    reconcileCandidates: () =>
      Promise.resolve([
        { kind: "payment", id: "f1", gateway: "console", reference: "paid", external_id: null, country_code: "NG" },
        { kind: "payment", id: "f2", gateway: "console", reference: "declined", external_id: null, country_code: "NG" },
      ]),
    markReconciled: (kind, id) => {
      calls.push(`asked:${kind}:${id}`);
      return Promise.resolve();
    },
    capturePayment: (_g, ref, amount, currency, fee, charge) => {
      calls.push(`capture:${ref}:${amount}:${currency}:${fee}:${charge}`);
      // The database decides: here the job had moved on, so the money goes back.
      return Promise.resolve("refunded");
    },
    failPayment: (_g, ref, reason) => {
      calls.push(`fail:${ref}:${reason}`);
      // A payment that is no longer pending is not failed again.
      return Promise.resolve();
    },
  });
  const result = await createPaymentsWorker(d)();
  assertEquals(result.reconciled, 2);
  assertEquals(calls, [
    "capture:paid:525000:NGN:7000:91",
    "asked:payment:f1",
    "fail:declined:gateway_declined",
    "asked:payment:f2",
  ]);
});

Deno.test("minutesUntil keeps a gateway session inside our own expiry", () => {
  const now = Date.parse("2026-12-05T10:00:00Z");
  assertEquals(minutesUntil("2026-12-05T10:30:00Z", now), 30);
  assertEquals(minutesUntil("2026-12-05T10:00:20Z", now), 1);
  assertEquals(minutesUntil("2026-12-05T09:59:00Z", now), undefined);
  assertEquals(minutesUntil(undefined, now), undefined);
});

Deno.test("audit A.1: a transfer refused for a bad account fails the payout, so the money is released", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.createTransfer = () => Promise.resolve({ ok: false, reason: "gateway_account_invalid" });
  const seen: string[] = [];
  const { deps: d, calls } = deps([payoutEvent], {
    providers: new Map([["console", provider]]),
    recordPayoutFinal: (id, status, gateway, fee, reason) => {
      seen.push(`final:${id}:${status}:${gateway}:${fee}:${reason}`);
      return Promise.resolve();
    },
  });
  await createPaymentsWorker(d)();
  assertEquals(seen, ["final:po-1:failed:console:0:gateway_account_invalid"]);
  assertEquals(calls, ["fail:2:gateway_account_invalid:false"]);
});

Deno.test("D1, V10: only a clear refusal of the account ends the payout; an error on their side is asked again", async () => {
  const ended = ["final:po-1:failed:flutterwave:0:gateway_account_invalid", "fail:2:gateway_account_invalid:false"];
  const askedAgain = ["fail:2:gateway_account_invalid:true"];
  for (
    const [status, message, expected] of [
      [400, "Account resolve failed", ended],
      // The transfer may have been made all the same, and a payout that is ended can be paid again.
      [502, "Account resolve failed", askedAgain],
      [500, "Invalid account", askedAgain],
      [503, "Bank not found, please try again later", askedAgain],
      [408, "Beneficiary bank could not resolve the request in time", askedAgain],
    ] as const
  ) {
    const { deps: d, calls } = deps([payoutEvent], {
      providers: new Map([[
        "flutterwave",
        new FlutterwavePaymentProvider({
          secretKey: "FLWSECK_TEST-x",
          secretHash: "h",
          defaultRedirectUrl: "https://x",
          fetch: () => Promise.resolve(Response.json({ status: "error", message }, { status })),
        }),
      ]]),
      routes: () => Promise.resolve([{ ...ROUTES[0], payoutProviders: ["flutterwave"] }]),
      recordPayoutFinal: (id, result, gateway, fee, reason) => {
        calls.push(`final:${id}:${result}:${gateway}:${fee}:${reason}`);
        return Promise.resolve();
      },
    });
    await createPaymentsWorker(d)();
    assertEquals(calls, expected);
  }
});

Deno.test("D1: a refusal of the platform's own is handed back, never recorded as the payout's failure", async () => {
  for (
    const reason of [
      "gateway_insufficient_balance",
      "gateway_not_enabled",
      "gateway_ip_not_allowed",
      "gateway_http_401: a key that was changed",
    ]
  ) {
    const provider = new ConsolePaymentProvider("development");
    provider.createTransfer = () => Promise.resolve({ ok: false, reason });
    const seen: string[] = [];
    const { deps: d, calls } = deps([payoutEvent], {
      providers: new Map([["console", provider]]),
      recordPayoutFinal: (id, status) => {
        seen.push(`final:${id}:${status}`);
        return Promise.resolve();
      },
    });
    await createPaymentsWorker(d)();
    assertEquals(seen, []);
    // `gateway_fail_outbox` holds the payout and closes the event on such a reason (pgTAP 149).
    assertEquals(calls, [`fail:2:${reason}:true`]);
  }
});

Deno.test("D1: a payout that is finished or held is not sent, and its event is closed", async () => {
  const provider = new ConsolePaymentProvider("development");
  let sent = 0;
  provider.createTransfer = () => {
    sent++;
    return Promise.resolve({ ok: false, reason: "never" });
  };
  const { deps: d, calls } = deps([payoutEvent], {
    providers: new Map([["console", provider]]),
    resolvePayoutTarget: () => Promise.reject(new Error("ERR_ILLEGAL_TRANSITION")),
  });
  const result = await createPaymentsWorker(d)();
  assertEquals(result.failed, 0);
  assertEquals(sent, 0);
  assertEquals(calls, ["complete:2"]);
  // Any other failure to open it is a fault, and is tried again.
  const broken = deps([payoutEvent], { resolvePayoutTarget: () => Promise.reject(new Error("database down")) });
  await createPaymentsWorker(broken.deps)();
  assertEquals(broken.calls, ["fail:2:ERR_INTERNAL:true"]);
});

Deno.test("D1: a transfer that fails later keeps the gateway's reason when it is ours", async () => {
  const seen: string[] = [];
  const outcome = (reason?: string) => {
    const provider = new ConsolePaymentProvider("development");
    provider.verifyTransfer = () => Promise.resolve({ ok: true, status: "failed", reason });
    return {
      providers: new Map([["console", provider]]),
      recordTransferId: () => Promise.resolve(),
      recordPayoutFinal: (id: string, status: string, _gateway: string, _fee: number, why?: string) => {
        seen.push(`${id}:${status}:${why}`);
        return Promise.resolve();
      },
    };
  };
  // Asked straight after sending, and again by the reconcile pass.
  await createPaymentsWorker(deps([payoutEvent], outcome("gateway_insufficient_balance")).deps)();
  await createPaymentsWorker(deps([payoutEvent], outcome()).deps)();
  const waiting = {
    reconcileCandidates: () =>
      Promise.resolve([{
        kind: "payout" as const,
        id: "po-2",
        gateway: "console",
        reference: "r",
        external_id: "9",
        country_code: "NG",
      }]),
    markReconciled: () => Promise.resolve(),
  };
  await createPaymentsWorker(deps([], { ...outcome("gateway_insufficient_balance"), ...waiting }).deps)();
  await createPaymentsWorker(deps([], { ...outcome(), ...waiting }).deps)();
  assertEquals(seen, [
    "po-1:failed:gateway_insufficient_balance",
    "po-1:failed:transfer_failed",
    "po-2:failed:gateway_insufficient_balance",
    "po-2:failed:transfer_failed",
  ]);
});

Deno.test("audit A.1: a timed-out transfer is not failed, because it may exist", async () => {
  // Too many requests is no fault of the payout either: it keeps its tries (B1).
  for (const reason of ["gateway_timeout", "gateway_http_429"]) {
    const provider = new ConsolePaymentProvider("development");
    provider.createTransfer = () => Promise.resolve({ ok: false, reason });
    const seen: string[] = [];
    const { deps: d, calls } = deps([payoutEvent], {
      providers: new Map([["console", provider]]),
      recordPayoutFinal: (id, status) => {
        seen.push(`final:${id}:${status}`);
        return Promise.resolve();
      },
    });
    await createPaymentsWorker(d)();
    assertEquals(seen, []);
    assertEquals(calls, [`fail:2:${reason}:true`]);
  }
});

Deno.test("audit A.3: a refund with no answer is retried, never recorded as failed", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.createRefund = () => Promise.resolve({ ok: false, reason: "gateway_timeout" });
  const { deps: d, calls } = deps([refundEvent], { providers: new Map([["console", provider]]) });
  await createPaymentsWorker(d)();
  assertEquals(calls, ["fail:20:gateway_timeout:true"]);
});

Deno.test("audit P.1: a refund with no answer is held for a person, never sent twice", async () => {
  const provider = new ConsolePaymentProvider("development");
  let sent = 0;
  provider.createRefund = () => {
    sent++;
    return Promise.resolve({ ok: false, reason: "gateway_timeout" });
  };
  const held: string[] = [];
  const { deps: d, calls } = deps([refundEvent], {
    providers: new Map([["console", provider]]),
    holdRefund: (id, reason) => {
      held.push(`${id}:${reason}`);
      return Promise.resolve();
    },
  });
  await createPaymentsWorker(d)();
  assertEquals(sent, 1);
  assertEquals(held.length, 1);
  assertEquals(held[0].endsWith(":gateway_timeout"), true);
  // Not retried, and not recorded as refunded or failed: the refund stays pending.
  assertEquals(calls.filter((c) => c.startsWith("refund:")), []);
  assertEquals(calls.at(-1), "fail:20:refund_outcome_unknown:false");
});

Deno.test("audit P.1: a refund sent before whose answer was lost is held, not sent again", async () => {
  const provider = new ConsolePaymentProvider("development");
  let sent = 0;
  provider.createRefund = () => {
    sent++;
    return Promise.resolve({ ok: true, gatewayReference: "rf-x" });
  };
  const held: string[] = [];
  const { deps: d, calls } = deps([refundEvent], {
    providers: new Map([["console", provider]]),
    beginRefund: () => Promise.resolve("hold"),
    holdRefund: (id, reason) => {
      held.push(`${id}:${reason}`);
      return Promise.reject(new Error("db down"));
    },
  });
  await createPaymentsWorker(d)();
  // Not sent, and even a failure to record the hold does not hand the event back for a retry.
  assertEquals(sent, 0);
  assertEquals(held.length, 1);
  assertEquals(calls.at(-1), "fail:20:refund_outcome_unknown:false");
});

Deno.test("audit A.8: a refund on a payment the bank took back waits for finance, unsent", async () => {
  const provider = new ConsolePaymentProvider("development");
  let sent = 0;
  provider.createRefund = () => {
    sent++;
    return Promise.resolve({ ok: true, gatewayReference: "rf-x" });
  };
  const { deps: d, calls } = deps([refundEvent], {
    providers: new Map([["console", provider]]),
    beginRefund: () => Promise.reject(new Error("ERR_CHARGEBACK_NEEDS_REVIEW")),
  });
  await createPaymentsWorker(d)();
  // Never sent, nothing recorded, and not retried: only finance can release it.
  assertEquals(sent, 0);
  assertEquals(calls.filter((c) => c.startsWith("refund:")), []);
  assertEquals(calls.at(-1), "fail:20:ERR_CHARGEBACK_NEEDS_REVIEW:false");
});

Deno.test("audit A.8: any other failure to begin a refund is retried, unsent", async () => {
  const provider = new ConsolePaymentProvider("development");
  let sent = 0;
  provider.createRefund = () => {
    sent++;
    return Promise.resolve({ ok: true, gatewayReference: "rf-x" });
  };
  const { deps: d, calls } = deps([refundEvent], {
    providers: new Map([["console", provider]]),
    beginRefund: () => Promise.reject(new Error("db down")),
  });
  await createPaymentsWorker(d)();
  assertEquals(sent, 0);
  assertEquals(calls.at(-1), "fail:20:ERR_INTERNAL:true");
});

Deno.test("audit P.1: a refund our relay refused forgets its attempt so the retry may send", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.createRefund = () => Promise.resolve({ ok: false, reason: "gateway_relay_path_not_allowed" });
  const unsent: string[] = [];
  const { deps: d, calls } = deps([refundEvent], {
    providers: new Map([["console", provider]]),
    beginRefund: () => Promise.resolve("send"),
    refundUnsent: (id) => {
      unsent.push(id);
      return Promise.resolve();
    },
  });
  await createPaymentsWorker(d)();
  assertEquals(unsent.length, 1);
  assertEquals(calls.at(-1), "fail:20:gateway_relay_path_not_allowed:true");
});

Deno.test("audit A.1: a duplicate reference waits for the existing transfer instead of retrying", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.createTransfer = () =>
    Promise.resolve({ ok: false, reason: "gateway_duplicate_reference", gatewayReference: "suskii-payout-po-1" });
  const finals: string[] = [];
  const { deps: d, calls } = deps([payoutEvent], {
    providers: new Map([["console", provider]]),
    recordPayoutFinal: (id, status) => {
      finals.push(`final:${id}:${status}`);
      return Promise.resolve();
    },
  });
  await createPaymentsWorker(d)();
  // Not failed (the transfer may succeed), not retried (the refusal would repeat): submitted.
  assertEquals(finals, []);
  assertEquals(calls, ["payout:po-1:submitted", "complete:2"]);
});

Deno.test("audit A.1: a duplicate with no reference to wait on still retries", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.createTransfer = () => Promise.resolve({ ok: false, reason: "gateway_duplicate_reference" });
  const { deps: d, calls } = deps([payoutEvent], { providers: new Map([["console", provider]]) });
  await createPaymentsWorker(d)();
  assertEquals(calls, ["fail:2:gateway_duplicate_reference:true"]);
});

Deno.test("a refund our relay refused is retried, never recorded as failed", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.createRefund = () => Promise.resolve({ ok: false, reason: "gateway_relay_path_not_allowed" });
  const { deps: d, calls } = deps([refundEvent], { providers: new Map([["console", provider]]) });
  await createPaymentsWorker(d)();
  assertEquals(calls, ["fail:20:gateway_relay_path_not_allowed:true"]);
});

const payoutOf = (id: string, amountMinor: number, currency = "NGN", attempts = 1): ClaimedEvent => ({
  id: Number(id),
  aggregate: "payout",
  aggregate_id: `po-${id}`,
  event_type: "payout.requested",
  payload: {
    payout_id: `po-${id}`,
    amount_minor: amountMinor,
    currency,
    country_code: currency === "RWF" ? "RW" : "NG",
  },
  attempts,
});

const has = (availableMinor: number, highestFeeMinor = 10375): AvailableBalance => ({
  ok: true,
  availableMinor,
  highestFeeMinor,
});

/** One run against a gateway that answers for its balance, and everything that it led to, in order. */
async function runWithBalance(
  events: ClaimedEvent[],
  balance: (currency: string) => Promise<AvailableBalance>,
  overrides: Partial<WorkerDeps> = {},
  transfer?: (request: TransferRequest) => Promise<TransferResult>,
) {
  const trail: string[] = [];
  const logged: string[] = [];
  const provider = Object.assign(new ConsolePaymentProvider("development"), {
    availableBalance: (currency: string) => {
      trail.push(`balance:${currency}`);
      return balance(currency);
    },
  });
  const send = provider.createTransfer.bind(provider);
  provider.createTransfer = (request) => {
    trail.push(`send:${request.payoutId}`);
    return (transfer ?? send)(request);
  };
  const { deps: d, calls } = deps(events, {
    providers: new Map([["console", provider]]),
    routes: () => Promise.resolve([ROUTES[0], { ...ROUTES[0], countryCode: "RW" }]),
    resolvePayoutTarget: (id) => {
      trail.push(`open:${id}`);
      return Promise.resolve(TARGET);
    },
    defer: (id, reason, minutes) => {
      trail.push(`wait:${id}:${reason}:${minutes}`);
      return Promise.resolve();
    },
    log: (_level, event, fields) => {
      logged.push(`${event} ${JSON.stringify(fields)}`);
    },
    ...overrides,
  });
  const result = await createPaymentsWorker(d)();
  return { trail, calls, logged, result };
}

Deno.test("D16: a payout the balance covers is sent, and the balance is asked for once in a run", async () => {
  const { trail, calls } = await runWithBalance(
    [payoutOf("1", 1_000_000), payoutOf("2", 1_000_000)],
    () => Promise.resolve(has(5_000_000)),
  );
  assertEquals(trail, ["balance:NGN", "open:po-1", "send:po-1", "open:po-2", "send:po-2"]);
  assertEquals(calls, ["payout:po-1:pending", "complete:1", "payout:po-2:pending", "complete:2"]);
});

Deno.test("D16: with too little in the balance a payout waits: no account opened, nothing sent", async () => {
  // Amount and dearest fee together: one kobo short waits, the exact sum is sent.
  for (const available of [1_010_374, 0, -500]) {
    const { trail, calls, logged, result } = await runWithBalance(
      [payoutOf("1", 1_000_000)],
      () => Promise.resolve(has(available)),
    );
    assertEquals(trail, ["balance:NGN", "wait:1:waiting_for_balance:15"]);
    assertEquals(calls, []);
    assertEquals(logged, ['payments.worker.payout_waits {"payout_id":"po-1","currency":"NGN"}']);
    assertEquals(result, { claimed: 1, completed: 0, failed: 1, reconciled: 0 });
  }
  const { trail } = await runWithBalance([payoutOf("1", 1_000_000)], () => Promise.resolve(has(1_010_375)));
  assertEquals(trail, ["balance:NGN", "open:po-1", "send:po-1"]);
});

Deno.test("D16: each payout has what the ones before it left, and a large one stops no small one", async () => {
  const { trail } = await runWithBalance(
    // 3,000,000: the first cannot be paid, the second leaves 989,625, the third needs more than that.
    [payoutOf("1", 9_000_000), payoutOf("2", 2_000_000), payoutOf("3", 1_000_000), payoutOf("4", 500_000)],
    () => Promise.resolve(has(3_000_000)),
  );
  assertEquals(trail, [
    "balance:NGN",
    "wait:1:waiting_for_balance:15",
    "open:po-2",
    "send:po-2",
    "wait:3:waiting_for_balance:15",
    "open:po-4",
    "send:po-4",
  ]);
});

Deno.test("D16: a transfer with no answer may have taken the money, so it counts for the rest of the run", async () => {
  const { trail, calls } = await runWithBalance(
    [payoutOf("1", 1_000_000), payoutOf("2", 1_000_000)],
    () => Promise.resolve(has(1_500_000)),
    {},
    () => Promise.resolve({ ok: false, reason: "gateway_timeout" }),
  );
  assertEquals(trail, ["balance:NGN", "open:po-1", "send:po-1", "wait:2:waiting_for_balance:15"]);
  assertEquals(calls, ["fail:1:gateway_timeout:true"]);
});

Deno.test("D16: every currency has its own balance, and francs have no decimals", async () => {
  const { trail } = await runWithBalance(
    [payoutOf("1", 5_000, "RWF"), payoutOf("2", 1_000_000), payoutOf("3", 5_001, "RWF")],
    (currency) => Promise.resolve(currency === "RWF" ? has(14_720, 2_360) : has(0)),
  );
  assertEquals(trail, [
    "balance:RWF",
    "open:po-1",
    "send:po-1",
    "balance:NGN",
    "wait:2:waiting_for_balance:15",
    "wait:3:waiting_for_balance:15",
  ]);
});

Deno.test("D16: a balance that nobody knows stops nothing, and is asked for once", async () => {
  const two = [payoutOf("1", 1_000_000), payoutOf("2", 1_000_000)];
  const sent = ["open:po-1", "send:po-1", "open:po-2", "send:po-2"];
  for (
    const [answer, reason] of [
      [() => Promise.resolve({ ok: false, reason: "gateway_timeout" }), "gateway_timeout"],
      [() => Promise.reject(new Error("socket closed")), "socket closed"],
    ] as Array<[() => Promise<AvailableBalance>, string]>
  ) {
    const { trail, calls, logged } = await runWithBalance(two, answer);
    assertEquals(trail, ["balance:NGN", ...sent]);
    assertEquals(calls, ["payout:po-1:pending", "complete:1", "payout:po-2:pending", "complete:2"]);
    assertEquals(logged, [
      `payments.worker.balance_unknown {"gateway":"console","currency":"NGN","reason":"${reason}"}`,
    ]);
  }
  // An older instruction without a country: nobody knows yet which gateway will be asked to pay it.
  const { country_code: _, ...payload } = payoutOf("1", 1_000_000).payload;
  const old = await runWithBalance([{ ...payoutOf("1", 1_000_000), payload }], () => Promise.resolve(has(0)));
  assertEquals(old.trail, ["open:po-1", "send:po-1"]);
  // A gateway without the question.
  const plain = await runWithBalance(two, () => Promise.resolve(has(0)), {
    providers: new Map([["console", new ConsolePaymentProvider("development")]]),
  });
  assertEquals(plain.calls, ["payout:po-1:pending", "complete:1", "payout:po-2:pending", "complete:2"]);
});

Deno.test("D16: only a first try waits; a later one may be for a transfer the gateway already has", async () => {
  const { trail, calls } = await runWithBalance(
    [payoutOf("1", 1_000_000, "NGN", 2)],
    () => Promise.resolve(has(0)),
  );
  assertEquals(trail, ["balance:NGN", "open:po-1", "send:po-1"]);
  assertEquals(calls, ["payout:po-1:pending", "complete:1"]);
});

Deno.test("D16: with nothing to put an event off, a payout is sent as before", async () => {
  const { trail } = await runWithBalance([payoutOf("1", 1_000_000)], () => Promise.resolve(has(0)), {
    defer: undefined,
  });
  assertEquals(trail, ["balance:NGN", "open:po-1", "send:po-1"]);
});

Deno.test("D16: a payout the database will not let wait is not sent in that run either", async () => {
  const { trail, calls } = await runWithBalance([payoutOf("1", 1_000_000)], () => Promise.resolve(has(0)), {
    defer: () => Promise.reject(new Error("ERR_ILLEGAL_TRANSITION")),
  });
  assertEquals(trail, ["balance:NGN"]);
  assertEquals(calls, ["fail:1:ERR_INTERNAL:true"]);
});

Deno.test("D16: a payout the database took back has no account, so nothing is sent", async () => {
  const ended: string[] = [];
  const { trail, calls } = await runWithBalance([payoutOf("1", 1_000_000)], () => Promise.resolve(has(5_000_000)), {
    resolvePayoutTarget: () => Promise.resolve(null),
    recordPayoutFinal: (id, status, gateway, _fee, reason) => {
      ended.push(`${id}:${status}:${gateway}:${reason}`);
      return Promise.resolve();
    },
  });
  assertEquals(trail, ["balance:NGN"]);
  assertEquals(ended, ["po-1:failed::ERR_PAYOUT_ACCOUNT_NOT_FOUND"]);
  assertEquals(calls, ["fail:1:ERR_PAYOUT_ACCOUNT_NOT_FOUND:false"]);
});

Deno.test("D16: the next run asks again", async () => {
  let asked = 0;
  const provider = Object.assign(new ConsolePaymentProvider("development"), {
    availableBalance: () => Promise.resolve(has(asked++ === 0 ? 0 : 5_000_000)),
  });
  const waits: number[] = [];
  const { deps: d, calls } = deps([payoutOf("1", 1_000_000)], {
    providers: new Map([["console", provider]]),
    defer: (id) => {
      waits.push(id);
      return Promise.resolve();
    },
  });
  const run = createPaymentsWorker(d);
  await run();
  assertEquals([waits, calls], [[1], []]);
  await run();
  assertEquals([waits, calls], [[1], ["payout:po-1:pending", "complete:1"]]);
});
