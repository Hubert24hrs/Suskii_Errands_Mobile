import { assertEquals, assertRejects } from "@std/assert";
import { ConsolePaymentProvider } from "../_shared/payments/provider.ts";
import { WireError } from "../_shared/wire.ts";
import {
  checkoutOptions,
  type ClientDeps,
  createPaymentsClientHandler,
  DIRECTORY_FRESH_MS,
  DIRECTORY_LOOKUPS_PER_WINDOW,
  DIRECTORY_RETRY_MS,
  DIRECTORY_WINDOW_MS,
  directoryOrder,
  type PaymentRow,
} from "./handler.ts";

const PAYMENT_ID = "11111111-1111-4111-8111-111111111111";
const NOW = Date.parse("2026-12-05T10:00:00Z");

const pending: PaymentRow = {
  id: PAYMENT_ID,
  payer_id: "payer",
  status: "pending",
  amount_minor: 500000,
  currency: "NGN",
  gateway: null,
  gateway_reference: null,
  checkout_url: null,
  expires_at: "2026-12-05T10:30:00Z",
  last_reconciled_at: null,
  country_code: "NG",
};

function setup(row: PaymentRow | null, overrides: Partial<ClientDeps> = {}) {
  const calls: string[] = [];
  const deps: ClientDeps = {
    providers: new Map([["console", new ConsolePaymentProvider("development")]]),
    routes: () =>
      Promise.resolve([
        {
          countryCode: "NG",
          providers: ["console"],
          byMethod: {},
          bands: [],
          payoutProviders: ["console"],
          mobileMoneyOperators: [],
        },
        {
          countryCode: "RW",
          providers: ["console"],
          byMethod: {},
          bands: [],
          payoutProviders: ["console"],
          mobileMoneyOperators: [{ id: "mtn", name: "MTN MoMo", code: "MTN" }, {
            id: "airtel",
            name: "Airtel Money",
            code: "MPS",
          }],
        },
      ]),
    loadPayment: () => Promise.resolve(row),
    userEmail: () => Promise.resolve("payer@example.com"),
    recordCheckout: (id, gateway, ref, url) => {
      calls.push(`checkout:${id}:${gateway}:${ref}:${url}`);
      return Promise.resolve();
    },
    capturePayment: (_g, ref, amount, currency) => {
      calls.push(`capture:${ref}:${amount}:${currency}`);
      return Promise.resolve("held");
    },
    failPayment: (_g, ref) => {
      calls.push(`fail:${ref}`);
      return Promise.resolve();
    },
    markReconciled: (id) => {
      calls.push(`asked:${id}`);
      return Promise.resolve();
    },
    now: () => NOW,
    log: () => {},
    ...overrides,
  };
  return { handle: createPaymentsClientHandler(deps), calls };
}

async function call(handle: (r: Request, u: string) => Promise<Response>, body: unknown, user = "payer") {
  const res = await handle(
    new Request("https://x.invalid/payments-client", { method: "POST", body: JSON.stringify(body) }),
    user,
  );
  return { status: res.status, body: await res.json() };
}

Deno.test("checkout: the payer gets a link now, and it is written back", async () => {
  const { handle, calls } = setup(pending);
  const r = await call(handle, { action: "checkout", payment_id: PAYMENT_ID });
  assertEquals(r.status, 200);
  assertEquals(r.body.checkout_url, `https://checkout.invalid/console-${PAYMENT_ID}`);
  assertEquals(calls, [
    `checkout:${PAYMENT_ID}:console:console-${PAYMENT_ID}:https://checkout.invalid/console-${PAYMENT_ID}`,
  ]);
});

Deno.test("checkout: the page is asked to open on the chosen method and to offer the others", async () => {
  const gateway = new ConsolePaymentProvider("development");
  const original = gateway.createCheckout.bind(gateway);
  const sent: (string | undefined)[] = [];
  gateway.createCheckout = (request) => {
    sent.push(request.paymentOptions);
    return original(request);
  };
  const route = {
    countryCode: "NG",
    providers: ["console"],
    byMethod: {},
    bands: [],
    payoutProviders: ["console"],
    paymentOptions: "card,banktransfer,ussd",
  };
  for (const method of ["bank_transfer", "card", "ussd", null]) {
    const { handle } = setup({ ...pending, method }, {
      providers: new Map([["console", gateway]]),
      routes: () => Promise.resolve([route]),
    });
    assertEquals((await call(handle, { action: "checkout", payment_id: PAYMENT_ID })).status, 200);
  }
  assertEquals(sent, ["banktransfer,card,ussd", "card,ussd", "ussd,card", "card,banktransfer,ussd"]);
});

Deno.test("checkout: an existing link is returned, never replaced", async () => {
  const { handle, calls } = setup({
    ...pending,
    checkout_url: "https://existing",
    gateway: "console",
    gateway_reference: "r",
  });
  const r = await call(handle, { action: "checkout", payment_id: PAYMENT_ID });
  assertEquals(r.body.checkout_url, "https://existing");
  assertEquals(calls, []);
});

Deno.test("checkout: somebody else's payment does not exist", async () => {
  const { handle, calls } = setup(pending);
  const r = await call(handle, { action: "checkout", payment_id: PAYMENT_ID }, "intruder");
  assertEquals([r.status, r.body.error.code], [404, "ERR_PAYMENT_NOT_FOUND"]);
  assertEquals(calls, []);
});

Deno.test("checkout: only a pending, unexpired payment", async () => {
  assertEquals(
    (await call(setup({ ...pending, status: "held" }).handle, { action: "checkout", payment_id: PAYMENT_ID })).status,
    409,
  );
  const expired = await call(setup({ ...pending, expires_at: "2026-12-05T09:00:00Z" }).handle, {
    action: "checkout",
    payment_id: PAYMENT_ID,
  });
  assertEquals([expired.status, expired.body.error.code], [409, "ERR_PAYMENT_TTL_EXPIRED"]);
});

Deno.test("input is validated before anything is read", async () => {
  let read = false;
  const { handle } = setup(pending, {
    loadPayment: () => {
      read = true;
      return Promise.resolve(pending);
    },
  });
  assertEquals((await call(handle, { action: "checkout", payment_id: "1; drop" })).status, 400);
  assertEquals((await call(handle, { action: "refund", payment_id: PAYMENT_ID })).status, 400);
  assertEquals(read, false);
});

Deno.test("verify: the gateway's amount is captured; the client's never is", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.verifyCharge = () => Promise.resolve({ ok: true, settled: true, amountMinor: 500000, currency: "NGN" });
  const { handle, calls } = setup({ ...pending, gateway: "console", gateway_reference: "ref" }, {
    providers: new Map([["console", provider]]),
  });
  const r = await call(handle, { action: "verify", payment_id: PAYMENT_ID, amount_minor: 1, status: "held" });
  assertEquals(r.body, { status: "held" });
  assertEquals(calls, [`asked:${PAYMENT_ID}`, "capture:ref:500000:NGN"]);
});

Deno.test("verify: throttled per payment", async () => {
  let asked = 0;
  const provider = new ConsolePaymentProvider("development");
  provider.verifyCharge = () => {
    asked++;
    return Promise.resolve({ ok: true, settled: false });
  };
  const { handle } = setup({
    ...pending,
    gateway: "console",
    gateway_reference: "ref",
    last_reconciled_at: "2026-12-05T09:59:55Z",
  }, { providers: new Map([["console", provider]]) });
  const r = await call(handle, { action: "verify", payment_id: PAYMENT_ID });
  assertEquals(r.body, { status: "pending" });
  assertEquals(asked, 0);
});

Deno.test("verify: a declined charge fails the attempt", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.verifyCharge = () => Promise.resolve({ ok: true, settled: false, failed: true });
  const { handle, calls } = setup({ ...pending, gateway: "console", gateway_reference: "ref" }, {
    providers: new Map([["console", provider]]),
  });
  assertEquals((await call(handle, { action: "verify", payment_id: PAYMENT_ID })).body, { status: "failed" });
  assertEquals(calls.at(-1), "fail:ref");
});

Deno.test("verify: a mismatched payment goes to finance, not back to the payer as paid", async () => {
  const provider = new ConsolePaymentProvider("development");
  provider.verifyCharge = () => Promise.resolve({ ok: true, settled: true, amountMinor: 1, currency: "NGN" });
  const { handle } = setup({ ...pending, gateway: "console", gateway_reference: "ref" }, {
    providers: new Map([["console", provider]]),
    capturePayment: () => Promise.resolve("exception:amount_mismatch"),
  });
  assertEquals((await call(handle, { action: "verify", payment_id: PAYMENT_ID })).body, {
    status: "pending",
    under_review: true,
  });
});

Deno.test("verify: money that goes back by itself is a failed attempt, not one under review", async () => {
  for (const result of ["refunded", "already_refunded"]) {
    const provider = new ConsolePaymentProvider("development");
    provider.verifyCharge = () => Promise.resolve({ ok: true, settled: true, amountMinor: 500000, currency: "NGN" });
    const { handle } = setup({ ...pending, gateway: "console", gateway_reference: "ref" }, {
      providers: new Map([["console", provider]]),
      capturePayment: () => Promise.resolve(result),
    });
    assertEquals((await call(handle, { action: "verify", payment_id: PAYMENT_ID })).body, { status: "failed" });
  }
});

Deno.test("institutions: Rwanda lists MoMo and Airtel first, then banks", async () => {
  const { handle } = setup(null);
  const r = await call(handle, { action: "institutions", country_code: "rw" });
  assertEquals(r.body.institutions, [
    { code: "MTN", name: "MTN MoMo", rail: "mobile_money" },
    { code: "MPS", name: "Airtel Money", rail: "mobile_money" },
    { code: "CONSOLE", name: "Console Bank", rail: "bank" },
  ]);
  assertEquals((await call(handle, { action: "institutions", country_code: "ZZ" })).body.institutions, []);
});

Deno.test("institutions: a console payout still lists the collecting gateway's banks", async () => {
  // Staging Nigeria: Flutterwave collects and console pays out (ADR-0039). The provider still
  // sees the real banks, digital banks included, and no mobile money operator.
  const banks = [
    { code: "011", name: "First Bank of Nigeria", rail: "bank" as const },
    { code: "999992", name: "OPay", rail: "bank" as const },
  ];
  const gateway = new ConsolePaymentProvider("development");
  gateway.listBanks = () => Promise.resolve({ ok: true, banks });
  const { handle } = setup(null, {
    providers: new Map([["console", new ConsolePaymentProvider("development")], ["flutterwave", gateway]]),
    routes: () =>
      Promise.resolve([{
        countryCode: "NG",
        providers: ["flutterwave"],
        byMethod: {},
        bands: [],
        payoutProviders: ["console"],
        mobileMoneyOperators: [],
      }]),
  });
  const r = await call(handle, { action: "institutions", country_code: "NG" });
  assertEquals(r.body.institutions, banks);
});

// 2026-12-23: Flutterwave refused its bank list for every country, and a provider was told that
// payouts are not available in Nigeria.
Deno.test("institutions: a gateway that will not list its banks leaves the ones we keep of it", async () => {
  const kept = [
    { code: "100004", name: "Opay", rail: "bank" as const },
    { code: "057", name: "Zenith Bank", rail: "bank" as const },
  ];
  const listed = [{ code: "058", name: "GTBank Plc", rail: "bank" as const }];
  const clock = { now: NOW };
  const logged: Array<[string, Record<string, unknown> | undefined]> = [];
  let up = false;
  const gateway = new ConsolePaymentProvider("development");
  gateway.listBanks = () =>
    Promise.resolve(
      up ? { ok: true, banks: listed } : { ok: false, reason: "gateway_http_400", published: kept },
    );
  const { handle } = setup(null, {
    providers: new Map([["console", gateway]]),
    now: () => clock.now,
    log: (_level, event, fields) => logged.push([event, fields]),
  });
  const ask = async (country: string) =>
    (await call(handle, { action: "institutions", country_code: country })).body.institutions;
  assertEquals(await ask("NG"), kept);
  // Mobile money stays first where a country has it.
  assertEquals((await ask("RW")).map((i: { code: string }) => i.code), ["MTN", "MPS", "100004", "057"]);
  assertEquals(logged[0], ["payments.client.banks_not_listed", {
    gateway: "console",
    country: "NG",
    reason: "gateway_http_400",
  }]);
  // What we keep is not mistaken for an answer: the gateway is asked again a minute later.
  up = true;
  clock.now += DIRECTORY_RETRY_MS;
  assertEquals(await ask("NG"), listed);
});

Deno.test("institutions: a gateway that pays out answers before one that only collects", () => {
  assertEquals(
    directoryOrder({
      countryCode: "NG",
      providers: ["flutterwave", "console"],
      byMethod: {},
      bands: [],
      payoutProviders: ["console", "paystack"],
    }),
    ["paystack", "flutterwave", "console"],
  );
});

Deno.test("checkout opens on the method the customer chose, with a way to change it", () => {
  // The page opens on bank transfer or mobile money whatever else is listed, so everything may be.
  assertEquals(checkoutOptions("bank_transfer", "card,banktransfer,ussd"), "banktransfer,card,ussd");
  assertEquals(checkoutOptions("mobile_money", "mobilemoneyrwanda,card"), "mobilemoneyrwanda,card");
  // So neither stands beside a chosen card or USSD. Of these two it opens on the first in the list.
  assertEquals(checkoutOptions("card", "card,banktransfer,ussd"), "card,ussd");
  assertEquals(checkoutOptions("ussd", "card,banktransfer,ussd"), "ussd,card");
  assertEquals(checkoutOptions("card", "mobilemoneyrwanda,card"), "card");
  // However the pack is ordered, and only what it allows.
  assertEquals(checkoutOptions("bank_transfer", "ussd, card, banktransfer"), "banktransfer,card,ussd");
  assertEquals(checkoutOptions("bank_transfer", "banktransfer,card"), "banktransfer,card");
  assertEquals(checkoutOptions("card", "card"), "card");
  // Bank transfer and mobile money, whose order on the page nobody has tried, are not put together.
  assertEquals(checkoutOptions("mobile_money", "banktransfer,mobilemoneyghana,card"), "mobilemoneyghana,card");
  assertEquals(checkoutOptions("bank_transfer", "banktransfer,mobilemoneyghana,card"), "banktransfer,card");
  // No choice, an unknown one, or one the pack does not allow: the pack's list, unchanged.
  assertEquals(checkoutOptions(null, "card,banktransfer,ussd"), "card,banktransfer,ussd");
  assertEquals(checkoutOptions("crypto", "card,ussd"), "card,ussd");
  assertEquals(checkoutOptions("constructor", "card,ussd"), "card,ussd");
  assertEquals(checkoutOptions("mobile_money", "card,banktransfer,ussd"), "card,banktransfer,ussd");
  assertEquals(checkoutOptions("card", undefined), undefined);
});

// RL.9: a directory costs a gateway call and changes rarely, and anyone signed in can ask.
function countingDirectory(answer: () => Promise<Array<{ code: string; name: string; rail: "bank" }>>) {
  const clock = { now: NOW };
  let asked = 0;
  const gateway = new ConsolePaymentProvider("development");
  gateway.listBanks = async () => {
    asked++;
    const banks = await answer();
    return banks.length > 0 ? { ok: true, banks } : { ok: false, reason: "gateway_no_banks" };
  };
  const { handle } = setup(null, { providers: new Map([["console", gateway]]), now: () => clock.now });
  return { handle, clock, asked: () => asked };
}

const BANKS = [{ code: "011", name: "First Bank of Nigeria", rail: "bank" as const }];

Deno.test("institutions: a country's directory is fetched once and kept, however many ask", async () => {
  const { handle, clock, asked } = countingDirectory(() => Promise.resolve(BANKS));
  const answers = await Promise.all(
    ["a", "b", "c"].map((user) => call(handle, { action: "institutions", country_code: "NG" }, user)),
  );
  assertEquals(answers.map((a) => a.body.institutions), [BANKS, BANKS, BANKS]);
  assertEquals(asked(), 1);
  clock.now += DIRECTORY_FRESH_MS - 1;
  await call(handle, { action: "institutions", country_code: "NG" });
  assertEquals(asked(), 1);
  clock.now += 1;
  await call(handle, { action: "institutions", country_code: "NG" });
  assertEquals(asked(), 2);
});

Deno.test("institutions: a gateway that gave no banks is asked again soon, not an hour later", async () => {
  let banks: typeof BANKS = [];
  const { handle, clock, asked } = countingDirectory(() => Promise.resolve(banks));
  assertEquals((await call(handle, { action: "institutions", country_code: "NG" })).body.institutions, []);
  banks = BANKS;
  await call(handle, { action: "institutions", country_code: "NG" });
  assertEquals(asked(), 1);
  clock.now += DIRECTORY_RETRY_MS;
  assertEquals((await call(handle, { action: "institutions", country_code: "NG" })).body.institutions, BANKS);
  assertEquals(asked(), 2);
});

Deno.test("institutions: each person may ask a bounded number of times a window", async () => {
  const { handle, clock } = countingDirectory(() => Promise.resolve(BANKS));
  for (let i = 0; i < DIRECTORY_LOOKUPS_PER_WINDOW; i++) {
    assertEquals((await call(handle, { action: "institutions", country_code: "NG" })).status, 200);
  }
  const limited = await call(handle, { action: "institutions", country_code: "NG" });
  assertEquals([limited.status, limited.body.error.code], [429, "ERR_RATE_LIMITED"]);
  // Somebody else is not held to the first person's count.
  assertEquals((await call(handle, { action: "institutions", country_code: "NG" }, "other")).status, 200);
  clock.now += DIRECTORY_WINDOW_MS;
  assertEquals((await call(handle, { action: "institutions", country_code: "NG" })).status, 200);
});

Deno.test("a database refusal keeps its code; our own failure is rethrown for instrument()", async () => {
  const refused = setup(pending, { recordCheckout: () => Promise.reject(new WireError("ERR_PAYMENT_NOT_FOUND")) });
  const r = await call(refused.handle, { action: "checkout", payment_id: PAYMENT_ID });
  assertEquals([r.status, r.body.error.code], [404, "ERR_PAYMENT_NOT_FOUND"]);

  const broken = setup(pending, { recordCheckout: () => Promise.reject(new Error("database down")) });
  await assertRejects(
    () => call(broken.handle, { action: "checkout", payment_id: PAYMENT_ID }),
    Error,
    "database down",
  );
});

Deno.test("a body over the cap is refused before anything is read", async () => {
  let loaded = false;
  const { handle } = setup(pending, {
    loadPayment: () => {
      loaded = true;
      return Promise.resolve(pending);
    },
  });
  const r = await call(handle, { action: "verify", payment_id: PAYMENT_ID, pad: "x".repeat(20_000) });
  assertEquals(r.status, 413);
  assertEquals(loaded, false);
});
