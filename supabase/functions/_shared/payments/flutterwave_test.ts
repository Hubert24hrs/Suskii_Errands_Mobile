import { assertEquals, assertThrows } from "@std/assert";
import {
  chargeVerification,
  failureReason,
  FlutterwavePaymentProvider,
  needsRelay,
  withTestDetail,
} from "./flutterwave.ts";
import { fromMajor, toMajor } from "./money.ts";
import { NIGERIAN_BANKS } from "./nigerian_banks.ts";
import { providersFromEnv } from "./registry.ts";

interface Seen {
  url: string;
  method: string;
  auth: string | null;
  body: Record<string, unknown> | null;
}

function provider(reply: (seen: Seen) => { status?: number; body: unknown }, secretKey = "FLWSECK_TEST-abc-X") {
  const seen: Seen[] = [];
  const p = new FlutterwavePaymentProvider({
    secretKey,
    secretHash: "hash",
    defaultRedirectUrl: "https://suskiierrand.com/pay/return",
    fetch: (input, init) => {
      const s: Seen = {
        url: String(input),
        method: init?.method ?? "GET",
        auth: new Headers(init?.headers).get("authorization"),
        body: init?.body ? JSON.parse(String(init.body)) : null,
      };
      seen.push(s);
      const r = reply(s);
      return Promise.resolve(new Response(JSON.stringify(r.body), { status: r.status ?? 200 }));
    },
  });
  return { p, seen };
}

const signal = () => AbortSignal.timeout(1000);

Deno.test("money: minor and major units, by the currency's own exponent", () => {
  assertEquals(toMajor(1250050, "NGN"), 12500.5);
  assertEquals(toMajor(5000, "RWF"), 5000);
  assertEquals(toMajor(5000, "XOF"), 5000);
  assertEquals(toMajor(5000, "UGX"), 5000);
  assertEquals(toMajor(250050, "KES"), 2500.5);
  assertEquals(fromMajor(12500.5, "NGN"), 1250050);
  assertEquals(fromMajor(1000.1, "NGN"), 100010);
  assertEquals(fromMajor(5000, "RWF"), 5000);
  assertEquals(fromMajor("10.75", "NGN"), 1075);
  assertEquals(fromMajor("x", "NGN"), undefined);
  assertThrows(() => toMajor(1, "XYZ"));
  assertThrows(() => toMajor(1.5, "NGN"));
});

Deno.test("checkout: major units, our reference, the payer's email, a bounded session", async () => {
  const { p, seen } = provider(() => ({
    body: { status: "success", data: { link: "https://checkout.flutterwave.com/v3/hosted/pay/abc" } },
  }));
  const r = await p.createCheckout({
    paymentId: "p1",
    amountMinor: 1250050,
    currency: "NGN",
    countryCode: "NG",
    reference: "suskii-p1",
    customerRef: "u1",
    customerEmail: "a@b.co",
    sessionMinutes: 30,
    paymentOptions: "card,banktransfer",
  }, signal());
  assertEquals(r, {
    ok: true,
    gatewayReference: "suskii-p1",
    checkoutUrl: "https://checkout.flutterwave.com/v3/hosted/pay/abc",
  });
  assertEquals(seen[0].url, "https://api.flutterwave.com/v3/payments");
  assertEquals(seen[0].method, "POST");
  assertEquals(seen[0].auth, "Bearer FLWSECK_TEST-abc-X");
  assertEquals(seen[0].body?.tx_ref, "suskii-p1");
  assertEquals(seen[0].body?.amount, 12500.5);
  assertEquals(seen[0].body?.currency, "NGN");
  assertEquals(seen[0].body?.session_duration, 30);
  assertEquals(seen[0].body?.payment_options, "card,banktransfer");
  assertEquals((seen[0].body?.customer as Record<string, string>).email, "a@b.co");
  assertEquals(seen[0].body?.redirect_url, "https://suskiierrand.com/pay/return");
});

Deno.test("checkout: Rwandan francs are sent unscaled", async () => {
  const { p, seen } = provider(() => ({ body: { status: "success", data: { link: "https://x.flutterwave.com/l" } } }));
  await p.createCheckout({
    paymentId: "p2",
    amountMinor: 5000,
    currency: "RWF",
    countryCode: "RW",
    reference: "suskii-p2",
    customerRef: "u1",
  }, signal());
  assertEquals(seen[0].body?.amount, 5000);
  // No email on the account: a non-deliverable address of ours, never a phone number.
  assertEquals((seen[0].body?.customer as Record<string, string>).email, "u1@customers.suskiierrand.com");
});

Deno.test("checkout: an error carries a status code and never the gateway's message", async () => {
  const { p } = provider(() => ({
    status: 400,
    body: { status: "error", message: "Invalid for Jane Doe 0123456789" },
  }));
  const r = await p.createCheckout({
    paymentId: "p3",
    amountMinor: 100,
    currency: "NGN",
    countryCode: "NG",
    reference: "suskii-p3",
    customerRef: "u",
  }, signal());
  assertEquals(r, { ok: false, reason: "gateway_http_400" });
});

Deno.test("verifyCharge: reference, status, amount and currency are all checked", () => {
  const ok = chargeVerification(
    { id: 9, tx_ref: "suskii-p1", status: "successful", amount: 5000, currency: "NGN", app_fee: 70 },
    "suskii-p1",
  );
  assertEquals(ok, {
    ok: true,
    settled: true,
    failed: false,
    amountMinor: 500000,
    currency: "NGN",
    feeMinor: 7000,
    chargedMinor: undefined,
    chargeId: "9",
  });
  assertEquals(chargeVerification({ tx_ref: "someone-else" }, "suskii-p1").ok, false);
  assertEquals(
    chargeVerification({ tx_ref: "suskii-p1", status: "pending", amount: 1, currency: "NGN" }, "suskii-p1").settled,
    false,
  );
  assertEquals(
    chargeVerification({ tx_ref: "suskii-p1", status: "failed", currency: "NGN" }, "suskii-p1").failed,
    true,
  );
});

Deno.test("verifyCharge asks about the transaction it is given, and still checks our reference", async () => {
  const { p, seen } = provider(() => ({
    body: {
      status: "success",
      data: { id: 285959875, tx_ref: "suskii-p1", status: "successful", amount: 5000, currency: "NGN", app_fee: 70 },
    },
  }));
  const r = await p.verifyCharge("suskii-p1", signal(), "285959875");
  assertEquals(seen[0].url, "https://api.flutterwave.com/v3/transactions/285959875/verify");
  assertEquals(seen[0].method, "GET");
  assertEquals([r.ok, r.settled, r.chargeId, r.amountMinor], [true, true, "285959875", 500000]);
  // A transaction from another checkout is not ours, whatever it says about itself.
  const other = await p.verifyCharge("suskii-p2", signal(), "285959875");
  assertEquals([other.ok, other.reason], [false, "reference_mismatch"]);
  // Something that is not a transaction id never becomes part of the path.
  await p.verifyCharge("suskii-p1", signal(), "../transfers");
  assertEquals(seen[2].url, "https://api.flutterwave.com/v3/transactions/verify_by_reference?tx_ref=suskii-p1");
});

Deno.test("verifyCharge asks by reference, URL-encoded", async () => {
  const { p, seen } = provider(() => ({
    body: { status: "success", data: { id: 1, tx_ref: "a b", status: "successful", amount: 1, currency: "RWF" } },
  }));
  const r = await p.verifyCharge("a b", signal());
  assertEquals(seen[0].url, "https://api.flutterwave.com/v3/transactions/verify_by_reference?tx_ref=a%20b");
  assertEquals(r.settled, true);
  assertEquals(r.amountMinor, 1);
});

Deno.test("webhook: verif-hash must match exactly; the event id names one state change", async () => {
  const { p } = provider(() => ({ body: {} }));
  const body = JSON.stringify({
    event: "charge.completed",
    data: { id: 42, tx_ref: "suskii-p1", status: "successful", amount: 100, currency: "NGN", app_fee: 1.4 },
  });
  assertEquals((await p.verifyWebhook(body, new Headers({ "verif-hash": "nope" }))).valid, false);
  assertEquals((await p.verifyWebhook(body, new Headers())).valid, false);
  const v = await p.verifyWebhook(body, new Headers({ "verif-hash": "hash" }));
  assertEquals(v, {
    valid: true,
    eventId: "charge.completed:42:successful",
    kind: "charge.succeeded",
    gatewayReference: "suskii-p1",
    externalId: "42",
    amountMinor: 10000,
    currency: "NGN",
    feeMinor: 140,
  });
});

Deno.test("webhook: the older flat charge shape reads as charge.completed with the same event id", async () => {
  const { p } = provider(() => ({ body: {} }));
  const body = JSON.stringify({
    id: 42,
    txRef: "suskii-p1",
    flwRef: "FLW-MOCK-1",
    status: "successful",
    amount: 100,
    currency: "NGN",
    appfee: 1.4,
    "event.type": "CARD_TRANSACTION",
  });
  assertEquals((await p.verifyWebhook(body, new Headers({ "verif-hash": "nope" }))).valid, false);
  const v = await p.verifyWebhook(body, new Headers({ "verif-hash": "hash" }));
  assertEquals(v, {
    valid: true,
    eventId: "charge.completed:42:successful",
    kind: "charge.succeeded",
    gatewayReference: "suskii-p1",
    externalId: "42",
    amountMinor: 10000,
    currency: "NGN",
    feeMinor: 140,
  });
});

Deno.test("webhook: no configured hash means nothing verifies", async () => {
  const p = new FlutterwavePaymentProvider({
    secretKey: "FLWSECK_TEST-x",
    secretHash: "",
    defaultRedirectUrl: "https://x",
    fetch: () => Promise.reject(new Error("unused")),
  });
  assertEquals((await p.verifyWebhook("{}", new Headers({ "verif-hash": "" }))).valid, false);
});

Deno.test("webhook: transfer.completed maps both outcomes", async () => {
  const { p } = provider(() => ({ body: {} }));
  const h = new Headers({ "verif-hash": "hash" });
  const ok = await p.verifyWebhook(
    JSON.stringify({
      event: "transfer.completed",
      data: { id: 7, reference: "r", status: "SUCCESSFUL", amount: 50, fee: 10.75, currency: "NGN" },
    }),
    h,
  );
  assertEquals([ok.kind, ok.eventId, ok.feeMinor, ok.externalId], [
    "transfer.succeeded",
    "transfer.completed:7:successful",
    1075,
    "7",
  ]);
  const bad = await p.verifyWebhook(
    JSON.stringify({ event: "transfer.completed", data: { id: 7, reference: "r", status: "FAILED", currency: "NGN" } }),
    h,
  );
  assertEquals([bad.kind, bad.eventId], ["transfer.failed", "transfer.completed:7:failed"]);
});

Deno.test("transfer: test keys get the mock suffix; mobile money names the beneficiary", async () => {
  const { p, seen } = provider(() => ({ body: { status: "success", data: { id: 1933, status: "NEW", fee: 0 } } }));
  const r = await p.createTransfer({
    payoutId: "po1",
    amountMinor: 450000,
    currency: "RWF",
    countryCode: "RW",
    rail: "mobile_money",
    institutionCode: "MTN",
    accountNumber: "250781234567",
    holderName: "A PROVIDER",
    reference: "suskii-payout-po1",
  }, signal());
  assertEquals(r, {
    ok: true,
    gatewayReference: "suskii-payout-po1_PMCKDU_1",
    transferId: "1933",
    status: "pending",
    feeMinor: 0,
  });
  assertEquals(seen[0].url, "https://api.flutterwave.com/v3/transfers");
  assertEquals(seen[0].body, {
    account_bank: "MTN",
    account_number: "250781234567",
    amount: 450000,
    currency: "RWF",
    debit_currency: "RWF",
    narration: "Suskii payout",
    reference: "suskii-payout-po1_PMCKDU_1",
    beneficiary_name: "A PROVIDER",
  });
});

Deno.test("failureReason: the gateway's text becomes a key and never travels itself", () => {
  assertEquals(failureReason(400, "Insufficient funds in customer wallet"), "gateway_insufficient_balance");
  assertEquals(failureReason(400, "Please enable IP Whitelisting to access this service"), "gateway_ip_not_allowed");
  assertEquals(failureReason(400, "Duplicate reference"), "gateway_duplicate_reference");
  assertEquals(failureReason(400, "Account resolve failed for 0123456789"), "gateway_account_invalid");
  assertEquals(failureReason(400, "Invalid bank code"), "gateway_account_invalid");
  assertEquals(failureReason(400, "Amount is below the minimum"), "gateway_amount_limit");
  assertEquals(failureReason(400, "Transfers are not enabled for this merchant"), "gateway_not_enabled");
  assertEquals(failureReason(400, "Not approved to use this feature"), "gateway_not_enabled");
  assertEquals(failureReason(400, "This service needs a compliance approval"), "gateway_not_enabled");
  // Nothing recognisable: the status code alone, as before.
  assertEquals(failureReason(400, "Invalid for Jane Doe 0123456789"), "gateway_http_400");
  // A rejected key is a key problem whatever the text says.
  assertEquals(failureReason(401, "Insufficient permission"), "gateway_http_401");
  assertEquals(failureReason(502, undefined), "gateway_http_502");
  // Too many requests is that, although its text speaks of a limit.
  assertEquals(failureReason(429, "Rate limit exceeded"), "gateway_http_429");
});

Deno.test("transfer: a refusal says why, as a key", async () => {
  const { p } = provider(() => ({
    status: 400,
    body: { status: "error", message: "Insufficient funds in customer wallet", data: null },
  }));
  const r = await p.createTransfer({
    payoutId: "po9",
    amountMinor: 450000,
    currency: "NGN",
    countryCode: "NG",
    rail: "bank",
    institutionCode: "058",
    accountNumber: "0123456781",
    holderName: "A PROVIDER",
    reference: "suskii-payout-po9",
  }, signal());
  assertEquals(r, { ok: false, reason: "gateway_insufficient_balance" });
});

Deno.test("D1, V10: an error on the gateway's side proves nothing, whatever its text says", async () => {
  const transfer = (status: number, message: string) =>
    provider(() => ({ status, body: { status: "error", message } })).p.createTransfer({
      payoutId: "po9",
      amountMinor: 450000,
      currency: "NGN",
      countryCode: "NG",
      rail: "bank",
      institutionCode: "058",
      accountNumber: "0123456781",
      holderName: "A PROVIDER",
      reference: "suskii-payout-po9",
    }, signal());
  for (
    const [status, message, reason] of [
      [500, "Invalid account", "gateway_account_invalid"],
      [502, "Account resolve failed", "gateway_account_invalid"],
      [503, "Bank not found, please try again later", "gateway_account_invalid"],
      [408, "Beneficiary bank could not resolve the request in time", "gateway_account_invalid"],
      [500, "Insufficient funds", "gateway_insufficient_balance"],
    ] as const
  ) {
    assertEquals(await transfer(status, message), { ok: false, reason, unclear: true });
  }
  // The same words with a refusal are a refusal, and a duplicate is still told by its reference.
  assertEquals(await transfer(400, "Account resolve failed"), { ok: false, reason: "gateway_account_invalid" });
  assertEquals(await transfer(500, "Duplicate reference"), {
    ok: false,
    reason: "gateway_duplicate_reference",
    unclear: true,
    gatewayReference: "suskii-payout-po9_PMCKDU_1",
  });
});

Deno.test("D1: a transfer taken and then failed is ours only when our balance was short", async () => {
  const cases: [string | undefined, string, string | undefined][] = [
    [
      "DISBURSE FAILED: Insufficient funds in customer wallet",
      "gateway_insufficient_balance",
      "gateway_insufficient_balance",
    ],
    ["Your balance is insufficient for this transfer", "gateway_insufficient_balance", "gateway_insufficient_balance"],
    // The beneficiary bank's own words, and one from Flutterwave's sample, are about the transfer.
    ["Transaction not permitted to beneficiary", "transfer_refused", undefined],
    ["beneficiary_name is required", "transfer_refused", undefined],
    [undefined, "transfer_refused", undefined],
  ];
  for (const [complete_message, sent, asked] of cases) {
    const { p } = provider(() => ({
      body: { status: "success", data: { id: 7, status: "FAILED", currency: "NGN", complete_message } },
    }));
    const r = await p.createTransfer({
      payoutId: "po9",
      amountMinor: 450000,
      currency: "NGN",
      countryCode: "NG",
      rail: "bank",
      institutionCode: "058",
      accountNumber: "0123456781",
      holderName: "A PROVIDER",
      reference: "suskii-payout-po9",
    }, signal());
    assertEquals(r, { ok: false, reason: sent });
    const checked = await p.verifyTransfer("7", signal());
    assertEquals([checked.status, checked.reason], ["failed", asked]);
  }
  // A transfer that is not over has not failed for anything, whatever the text says.
  const waiting = provider(() => ({
    body: { status: "success", data: { id: 7, status: "PENDING", complete_message: "Insufficient funds" } },
  }));
  assertEquals((await waiting.p.verifyTransfer("7", signal())).reason, undefined);
});

Deno.test("transfer: a live key sends the reference untouched", async () => {
  const { p, seen } = provider(
    () => ({ body: { status: "success", data: { id: 1, status: "NEW" } } }),
    "FLWSECK-live-X",
  );
  await p.createTransfer({
    payoutId: "po2",
    amountMinor: 100,
    currency: "NGN",
    countryCode: "NG",
    rail: "bank",
    institutionCode: "044",
    accountNumber: "0690000031",
    holderName: "X",
    reference: "suskii-payout-po2",
  }, signal());
  assertEquals(seen[0].body?.reference, "suskii-payout-po2");
  assertEquals(seen[0].body?.amount, 1);
});

Deno.test("verifyTransfer maps the gateway's status", async () => {
  for (
    const [status, expected] of [["SUCCESSFUL", "succeeded"], ["FAILED", "failed"], ["PENDING", "pending"], [
      "NEW",
      "pending",
    ]]
  ) {
    const { p, seen } = provider(() => ({
      body: { status: "success", data: { status, fee: 26.88, currency: "NGN" } },
    }));
    const r = await p.verifyTransfer("1933", signal());
    assertEquals(seen[0].url, "https://api.flutterwave.com/v3/transfers/1933");
    assertEquals(r.status, expected);
    // The gateway's own word travels too, for the reconcile log.
    assertEquals(r.gatewayStatus, status);
    assertEquals(r.feeMinor, 2688);
  }
});

Deno.test("verifyTransfer: a transfer with no status says so, and a failed lookup keeps its reason", async () => {
  const blank = provider(() => ({ body: { status: "success", data: { fee: 0, currency: "NGN" } } }));
  const r = await blank.p.verifyTransfer("1933", signal());
  assertEquals(r.status, "pending");
  assertEquals(r.gatewayStatus, undefined);

  const missing = provider(() => ({ status: 404, body: { status: "error", message: "Transfer not found" } }));
  const lost = await missing.p.verifyTransfer("1933", signal());
  assertEquals(lost.ok, false);
  assertEquals(lost.reason, "gateway_http_404");
  assertEquals(lost.gatewayStatus, undefined);
});

Deno.test("resolveAccount: Nigerian banks are checked; Rwanda and mobile money are not checkable", async () => {
  const { p, seen } = provider(() => ({ body: { status: "success", data: { account_name: "  ADA OBI " } } }));
  assertEquals(
    await p.resolveAccount(
      { countryCode: "NG", rail: "bank", institutionCode: "044", accountNumber: "0690000031" },
      signal(),
    ),
    { ok: true, holderName: "ADA OBI", nameCheck: "matched" },
  );
  assertEquals(seen[0].url, "https://api.flutterwave.com/v3/accounts/resolve");
  assertEquals(seen[0].body, { account_number: "0690000031", account_bank: "044" });

  const rw = await p.resolveAccount(
    { countryCode: "RW", rail: "mobile_money", institutionCode: "MTN", accountNumber: "250781234567" },
    signal(),
  );
  assertEquals(rw, { ok: true, nameCheck: "not_available" });
  assertEquals(seen.length, 1);
});

Deno.test("resolveAccount: a refusal is a wrong account; an outage or a refusal of ours is not", async () => {
  const account = { countryCode: "NG", rail: "bank" as const, institutionCode: "044", accountNumber: "1" };
  const answered = (status: number, message: string) =>
    provider(() => ({ status, body: { status: "error", message } })).p.resolveAccount(account, signal());
  for (
    const [status, message] of [
      [400, "Sorry, recipient account could not be validated"],
      [404, "Account not found"],
      [422, "Invalid account"],
    ] as const
  ) {
    assertEquals(await answered(status, message), { ok: false, nameCheck: "failed", reason: "account_not_found" });
  }
  // Telling the provider that their account is wrong would have them change a right one.
  for (
    const [status, message, reason] of [
      [401, "Invalid authorization key", "gateway_http_401"],
      [400, "This feature is not enabled for your account", "gateway_not_enabled"],
      [400, "Please enable IP Whitelisting to access this service", "gateway_ip_not_allowed"],
      [403, "Forbidden", "gateway_http_403"],
      [429, "Too many requests", "gateway_http_429"],
      [502, "Bad gateway", "gateway_http_502"],
      [502, "Account could not be resolved", "gateway_account_invalid"],
    ] as const
  ) {
    assertEquals(await answered(status, message), { ok: false, reason });
  }
  const down = new FlutterwavePaymentProvider({
    secretKey: "FLWSECK_TEST-x",
    secretHash: "h",
    defaultRedirectUrl: "https://x",
    fetch: () => Promise.reject(new TypeError("network")),
  });
  assertEquals(
    await down.resolveAccount(
      { countryCode: "NG", rail: "bank", institutionCode: "044", accountNumber: "1" },
      signal(),
    ),
    { ok: false, reason: "gateway_unreachable" },
  );
});

Deno.test("refund: by the charge's numeric id, in major units", async () => {
  const { p, seen } = provider(() => ({ body: { status: "success", data: { id: 75923, status: "completed" } } }));
  const r = await p.createRefund({
    refundId: "rf1",
    gatewayReference: "suskii-p1",
    gatewayChargeId: "1234",
    amountMinor: 250000,
    currency: "NGN",
    reasonCode: "cancel",
  }, signal());
  assertEquals(r, { ok: true, gatewayReference: "75923" });
  assertEquals(seen[0].url, "https://api.flutterwave.com/v3/transactions/1234/refund");
  assertEquals(seen[0].body, { amount: 2500 });
  const none = await p.createRefund({
    refundId: "x",
    gatewayReference: "r",
    amountMinor: 1,
    currency: "NGN",
    reasonCode: "c",
  }, signal());
  assertEquals(none, { ok: false, reason: "charge_id_unknown" });
});

const refundWith = (fetch: () => Promise<Response>) =>
  new FlutterwavePaymentProvider({
    secretKey: "FLWSECK_TEST-abc-X",
    secretHash: "hash",
    defaultRedirectUrl: "https://suskiierrand.com/pay/return",
    fetch,
  }).createRefund({
    refundId: "rf1",
    gatewayReference: "suskii-p1",
    gatewayChargeId: "1234",
    amountMinor: 250000,
    currency: "NGN",
    reasonCode: "cancel",
  }, signal());
const answer = (status: number, body: unknown) => () =>
  Promise.resolve(new Response(typeof body === "string" ? body : JSON.stringify(body), { status }));

Deno.test("B1: a refund is refused only by an answer that says so", async () => {
  const no = (message?: string) => ({ status: "error", message, data: null });
  const refused: [number, unknown, string][] = [
    [400, no("Insufficient funds in customer wallet"), "gateway_insufficient_balance"],
    [400, no("Transfers are not enabled for this merchant"), "gateway_not_enabled"],
    [403, no("Please enable IP Whitelisting to access this service"), "gateway_ip_not_allowed"],
    [404, no("No transaction was found for this id"), "gateway_http_404"],
    [200, no("Refund failed"), "gateway_http_200"],
    [200, { status: "success", data: { id: 1, status: "failed" } }, "refund_refused"],
    // Turned away at the door, whatever the body is.
    [401, no("Invalid authorization key"), "gateway_http_401"],
    [401, "<html>", "gateway_http_401"],
    [429, no("Rate limit exceeded"), "gateway_http_429"],
    [429, "slow down", "gateway_http_429"],
  ];
  for (const [status, body, reason] of refused) {
    assertEquals(await refundWith(answer(status, body)), { ok: false, reason }, `${status} ${JSON.stringify(body)}`);
  }
});

Deno.test("B1: any other answer to a refund is unclear, because it may have been made", async () => {
  const unclear: [number, unknown, string][] = [
    [500, { status: "error", message: "Something went wrong" }, "gateway_http_500"],
    // The status decides, not the text.
    [502, { status: "error", message: "Insufficient funds" }, "gateway_insufficient_balance"],
    [408, { status: "error" }, "gateway_http_408"],
    [504, "<html>Gateway time-out</html>", "gateway_http_504"],
    [403, "<html>Checking your browser</html>", "gateway_http_403"],
    [200, "not json", "gateway_http_200"],
    [200, "null", "gateway_http_200"],
    [200, '"ok"', "gateway_http_200"],
    [200, {}, "gateway_http_200"],
    [200, { status: "success" }, "gateway_http_200"],
    [200, { status: "success", data: null }, "gateway_http_200"],
  ];
  for (const [status, body, reason] of unclear) {
    assertEquals(
      await refundWith(answer(status, body)),
      { ok: false, reason, unclear: true },
      `${status} ${JSON.stringify(body)}`,
    );
  }
  const timeout = () => new DOMException("late", "TimeoutError");
  assertEquals(await refundWith(() => Promise.reject(timeout())), {
    ok: false,
    reason: "gateway_timeout",
    unclear: true,
  });
  assertEquals(await refundWith(() => Promise.reject(new TypeError("connection reset"))), {
    ok: false,
    reason: "gateway_unreachable",
    unclear: true,
  });
  // The headers came and the body did not.
  const cut = new ReadableStream({ start: (controller) => controller.error(timeout()) });
  assertEquals(await refundWith(() => Promise.resolve(new Response(cut, { status: 200 }))), {
    ok: false,
    reason: "gateway_timeout",
    unclear: true,
  });
});

Deno.test("listBanks: sorted, bank rail, malformed rows dropped", async () => {
  const { p, seen } = provider(() => ({
    body: {
      status: "success",
      data: [{ id: 1, code: "058", name: "GTBank" }, { id: 2, code: "044", name: "Access Bank" }, { id: 3 }],
    },
  }));
  assertEquals(await p.listBanks("rw", signal()), {
    ok: true,
    banks: [
      { code: "044", name: "Access Bank", rail: "bank" },
      { code: "058", name: "GTBank", rail: "bank" },
    ],
  });
  assertEquals(seen[0].url, "https://api.flutterwave.com/v3/banks/RW");
});

// The answer every country got on 2026-12-23, word for word.
Deno.test("listBanks: a refusal says why, and Nigeria keeps the banks Flutterwave publishes", async () => {
  const { p } = provider(() => ({
    status: 400,
    body: { status: "error", message: "An error occurred", data: null },
  }));
  assertEquals(await p.listBanks("NG", signal()), {
    ok: false,
    reason: "gateway_http_400",
    published: NIGERIAN_BANKS,
  });
  // The kept list is Nigeria's: no other country is offered a Nigerian bank.
  assertEquals(await p.listBanks("RW", signal()), { ok: false, reason: "gateway_http_400" });
});

Deno.test("listBanks: an answer without a single bank in it is no answer", async () => {
  for (const data of [[], [{ id: 1 }], { code: "044", name: "Access Bank" }]) {
    const { p } = provider(() => ({ body: { status: "success", data } }));
    const listed = await p.listBanks("NG", signal());
    assertEquals([listed.ok, !listed.ok && listed.reason], [false, "gateway_no_banks"]);
  }
});

Deno.test("the banks we keep: the large ones with Flutterwave's codes, each code once", () => {
  const byCode = new Map(NIGERIAN_BANKS.map((b) => [b.code, b.name]));
  assertEquals(byCode.size, NIGERIAN_BANKS.length);
  assertEquals(NIGERIAN_BANKS.length, 593);
  assertEquals(
    ["044", "011", "058", "033", "057", "100004", "090267", "090405", "100033"].map((code) => byCode.get(code)),
    [
      "Access Bank",
      "First Bank of Nigeria",
      "GTBank Plc",
      "United Bank for Africa",
      "Zenith Bank",
      "Opay",
      "Kuda",
      "Moniepoint Microfinance Bank",
      "PALMPAY",
    ],
  );
  for (const bank of NIGERIAN_BANKS) {
    assertEquals(/^[0-9A-Z]{3,9}$/.test(bank.code) && bank.name === bank.name.trim() && bank.rail === "bank", true);
  }
});

Deno.test("registry: no key, no flutterwave; a live key needs explicit permission", () => {
  const env = (vars: Record<string, string>) => (name: string) => vars[name];
  assertEquals(providersFromEnv(env({})).has("flutterwave"), false);
  assertEquals(
    providersFromEnv(env({ FLW_SECRET_KEY: "FLWSECK_TEST-x", SUSKII_ENV: "staging" })).has("flutterwave"),
    true,
  );
  assertThrows(() => providersFromEnv(env({ FLW_SECRET_KEY: "FLWSECK-live" })));
  assertEquals(
    providersFromEnv(env({ FLW_SECRET_KEY: "FLWSECK-live", FLW_ALLOW_LIVE: "true" })).has("flutterwave"),
    true,
  );
  assertThrows(() => providersFromEnv(env({ FLW_SECRET_KEY: "FLWSECK_TEST-x", SUSKII_ENV: "production" })));
  // An environment that is unset or misspelt is production, so a test key is refused there too.
  assertThrows(() => providersFromEnv(env({ FLW_SECRET_KEY: "FLWSECK_TEST-x" })));
  assertThrows(() => providersFromEnv(env({ FLW_SECRET_KEY: "FLWSECK_TEST-x", SUSKII_ENV: "Staging" })));
});

Deno.test("relay (ADR-0039): only the whitelisted calls go through it, with its secret", async () => {
  const seen: Array<{ url: string; relaySecret: string | null; auth: string | null }> = [];
  const p = new FlutterwavePaymentProvider({
    secretKey: "FLWSECK_TEST-abc-X",
    secretHash: "hash",
    defaultRedirectUrl: "https://suskiierrand.com/pay/return",
    relay: { url: "https://relay.example/", secret: "relay-secret" },
    fetch: (input, init) => {
      const h = new Headers(init?.headers);
      seen.push({ url: String(input), relaySecret: h.get("x-relay-secret"), auth: h.get("authorization") });
      const body = String(input).includes("/transfers/")
        ? { status: "success", data: { status: "SUCCESSFUL", fee: 0, currency: "RWF" } }
        : { status: "success", data: { id: 7, status: "NEW", fee: 0, link: "https://checkout.example/x" } };
      return Promise.resolve(new Response(JSON.stringify(body)));
    },
  });
  await p.createTransfer({
    payoutId: "po1",
    amountMinor: 4500,
    currency: "RWF",
    countryCode: "RW",
    rail: "mobile_money",
    institutionCode: "MTN",
    accountNumber: "250781234567",
    holderName: "A PROVIDER",
    reference: "suskii-payout-po1",
  }, signal());
  await p.verifyTransfer("7", signal());
  assertEquals(seen[0].url, "https://relay.example/v3/transfers");
  assertEquals(seen[0].relaySecret, "relay-secret");
  // The Flutterwave key still travels per request; the relay holds no copy of it.
  assertEquals(seen[0].auth, "Bearer FLWSECK_TEST-abc-X");
  assertEquals(seen[1].url, "https://relay.example/v3/transfers/7");
  assertEquals(needsRelay("POST", "/payments"), false);
  assertEquals(needsRelay("GET", "/transactions/1/verify"), false);
  assertEquals(needsRelay("POST", "/accounts/resolve"), true);
  assertEquals(needsRelay("POST", "/transactions/285959875/refund"), true);
  assertEquals(needsRelay("GET", "/transactions/285959875/refund"), false);
});

Deno.test("test-mode detail: unrecognised refusals keep a digit-masked message; mapped ones do not", () => {
  assertEquals(
    withTestDetail("gateway_http_400", "Account 0123456789 is   weird"),
    "gateway_http_400: Account ########## is weird",
  );
  assertEquals(withTestDetail("gateway_not_enabled", "Transfers disabled"), "gateway_not_enabled");
  assertEquals(withTestDetail("gateway_http_400", undefined), "gateway_http_400");
});

Deno.test("transfer: a duplicate reference says which reference Flutterwave already holds", async () => {
  const { p } = provider(() => ({
    status: 400,
    body: { status: "error", message: "Duplicate reference", data: null },
  }));
  const r = await p.createTransfer({
    payoutId: "po7",
    amountMinor: 100000,
    currency: "NGN",
    countryCode: "NG",
    rail: "bank",
    institutionCode: "044",
    accountNumber: "0690000031",
    holderName: "A PROVIDER",
    reference: "suskii-payout-po7",
  }, signal());
  assertEquals(r, {
    ok: false,
    reason: "gateway_duplicate_reference",
    gatewayReference: "suskii-payout-po7_PMCKDU_1",
  });
});

Deno.test("verifyCharge: what the card was charged travels with the price, not instead of it", () => {
  const v = chargeVerification(
    { id: 9, tx_ref: "suskii-p1", status: "successful", amount: 5000, charged_amount: 5070, currency: "NGN" },
    "suskii-p1",
  );
  assertEquals(v.amountMinor, 500000);
  assertEquals(v.chargedMinor, 507000);
});

Deno.test("relay: its own refusal is our setup, not Flutterwave's answer", async () => {
  const p = new FlutterwavePaymentProvider({
    secretKey: "FLWSECK_TEST-abc-X",
    secretHash: "hash",
    defaultRedirectUrl: "https://suskiierrand.com/pay/return",
    relay: { url: "https://relay.example/", secret: "relay-secret" },
    fetch: () =>
      Promise.resolve(
        new Response(JSON.stringify({ status: "error", message: "relay_path_not_allowed" }), { status: 404 }),
      ),
  });
  const r = await p.createRefund({
    refundId: "rf1",
    gatewayReference: "suskii-p1",
    gatewayChargeId: "10678343",
    amountMinor: 40000,
    currency: "NGN",
    reasonCode: "item_float_unused",
  }, signal());
  assertEquals(r, { ok: false, reason: "gateway_relay_path_not_allowed" });
});

Deno.test("relay: an upstream timeout was forwarded, so it is ambiguous, not a refusal", async () => {
  for (
    const [message, reason] of [["relay_upstream_timeout", "gateway_timeout"], [
      "relay_upstream_unreachable",
      "gateway_unreachable",
    ]]
  ) {
    const p = new FlutterwavePaymentProvider({
      secretKey: "FLWSECK_TEST-abc-X",
      secretHash: "hash",
      defaultRedirectUrl: "https://suskiierrand.com/pay/return",
      relay: { url: "https://relay.example/", secret: "relay-secret" },
      fetch: () => Promise.resolve(new Response(JSON.stringify({ status: "error", message }), { status: 502 })),
    });
    const r = await p.createRefund({
      refundId: "rf1",
      gatewayReference: "suskii-p1",
      gatewayChargeId: "10678343",
      amountMinor: 40000,
      currency: "NGN",
      reasonCode: "item_float_unused",
    }, signal());
    assertEquals(r, { ok: false, reason, unclear: true });
  }
});

Deno.test("D16: what transfers can be paid from, in minor units and never rounded up", async () => {
  for (
    const [available, currency, expected] of [
      [2168880, "NGN", 216888000],
      [12500.5, "NGN", 1250050],
      [0.29, "NGN", 29],
      [100.005, "NGN", 10000],
      [100.0099, "NGN", 10000],
      [0, "NGN", 0],
      [-5.505, "NGN", -551],
      [5000, "RWF", 5000],
      [4999.99, "RWF", 4999],
    ] as const
  ) {
    const { p, seen } = provider(() => ({
      body: {
        status: "success",
        message: "Wallet balance fetched",
        data: { currency, available_balance: available, ledger_balance: 99999999.99 },
      },
    }));
    assertEquals(await p.availableBalance(currency, signal()), {
      ok: true,
      availableMinor: expected,
      highestFeeMinor: currency === "NGN" ? 10375 : 2360,
    });
    assertEquals(seen.map((s) => [s.method, s.url, s.body]), [
      ["GET", `https://api.flutterwave.com/v3/balances/${currency}`, null],
    ]);
  }
});

Deno.test("D16: the balance is asked for directly, not through the relay", async () => {
  const seen: Array<[string, string | null]> = [];
  const p = new FlutterwavePaymentProvider({
    secretKey: "FLWSECK-abc-X",
    secretHash: "hash",
    defaultRedirectUrl: "https://suskiierrand.com/pay/return",
    relay: { url: "https://relay.example/", secret: "relay-secret" },
    fetch: (input, init) => {
      seen.push([String(input), new Headers(init?.headers).get("x-relay-secret")]);
      const body = { status: "success", data: { currency: "RWF", available_balance: 7360 } };
      return Promise.resolve(new Response(JSON.stringify(body)));
    },
  });
  assertEquals(await p.availableBalance("RWF", signal()), { ok: true, availableMinor: 7360, highestFeeMinor: 2360 });
  assertEquals(seen, [["https://api.flutterwave.com/v3/balances/RWF", null]]);
});

Deno.test("D16: no wallet for the currency yet means that there is nothing to pay from", async () => {
  const body = { status: "error", message: "No wallet found for specified currency", data: null };
  for (const status of [200, 400, 404]) {
    const { p } = provider(() => ({ status, body }));
    assertEquals(await p.availableBalance("RWF", signal()), { ok: true, availableMinor: 0, highestFeeMinor: 2360 });
  }
  // The same words with an error of theirs, a rejected key or too many requests prove nothing.
  for (const [status, reason] of [[500, "gateway_no_wallet"], [401, "gateway_http_401"], [429, "gateway_http_429"]]) {
    const { p } = provider(() => ({ status: Number(status), body }));
    assertEquals(await p.availableBalance("RWF", signal()), { ok: false, reason: String(reason) });
  }
});

Deno.test("D16: a balance that cannot be read is unknown, never empty", async () => {
  const success = (data: unknown) => ({ body: { status: "success", data } });
  for (
    const [reply, reason] of [
      [success({ currency: "USD", available_balance: 5 }), "gateway_balance_unreadable"],
      [success({ available_balance: 5 }), "gateway_balance_unreadable"],
      [success({ currency: "NGN", ledger_balance: 5 }), "gateway_balance_unreadable"],
      [success({ currency: "NGN", available_balance: "" }), "gateway_balance_unreadable"],
      [success({ currency: "NGN", available_balance: null }), "gateway_balance_unreadable"],
      [success({ currency: "NGN", available_balance: 1e30 }), "gateway_balance_unreadable"],
      [success([{ currency: "NGN", available_balance: 5 }]), "gateway_balance_unreadable"],
      [success(null), "gateway_http_200"],
      [{ status: 503, body: { status: "error", message: "Try again later" } }, "gateway_http_503"],
      // Only sounds like an empty balance.
      [{ status: 403, body: { status: "error", message: "Insufficient permission" } }, "gateway_insufficient_balance"],
    ] as Array<[{ status?: number; body: unknown }, string]>
  ) {
    const { p } = provider(() => reply);
    assertEquals(await p.availableBalance("NGN", signal()), { ok: false, reason });
  }
  const failing = (error: Error) =>
    new FlutterwavePaymentProvider({
      secretKey: "FLWSECK-abc-X",
      secretHash: "hash",
      defaultRedirectUrl: "https://suskiierrand.com/pay/return",
      fetch: () => Promise.reject(error),
    });
  assertEquals(await failing(new DOMException("late", "TimeoutError")).availableBalance("NGN", signal()), {
    ok: false,
    reason: "gateway_timeout",
  });
  // No price known for a transfer in that currency, so no telling what is enough.
  const { p, seen } = provider(() => success({ currency: "KES", available_balance: 5 }));
  assertEquals(await p.availableBalance("KES", signal()), { ok: false, reason: "unsupported_currency" });
  assertEquals(seen, []);
});
