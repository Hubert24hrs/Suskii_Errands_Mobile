// Payment provider abstraction (spec phase 5, "PaymentProvider abstraction; Flutterwave and
// Stripe Connect integrations with per-country routing").
//
// The Flutterwave adapter is `flutterwave.ts` (ADR-0034, 2026-12-05), written from the official
// v3 documentation and recorded with its sources in `docs/research/flutterwave-api.md`. Paystack is
// still unwritten: nothing routes to it, and an adapter nobody has run against a sandbox is
// rewritten the first time somebody does.
//
// What is here is everything that is ours rather than theirs: the interface each adapter fills
// in, the console provider that lets the whole path be exercised, and the rules the adapters must
// obey — verify the signature, store the raw event, de-duplicate on the gateway's own event id,
// and verify server-side before any ledger movement (spec; REPORT §3.1).

/** A charge, from our side. Amounts are integer minor units, never floats (spec money_rules). */
export interface CheckoutRequest {
  paymentId: string;
  amountMinor: number;
  currency: string;
  countryCode: string;
  /** `card`, `bank_transfer`, `mobile_money`… whatever the country pack routes to. */
  method?: string;
  /** Our own reference, which must survive into the gateway's records. */
  reference: string;
  /** Opaque to the adapter: a customer identifier that is not a phone number or an email. */
  customerRef: string;
  /**
   * Flutterwave's hosted checkout requires an email (it sends the receipt there). The account's
   * own address when it has one; otherwise a non-deliverable address on our domain.
   */
  customerEmail?: string;
  customerName?: string;
  /** Where the gateway sends the customer back to. Never trusted: the server verifies. */
  redirectUrl?: string;
  /**
   * What is left of our own payment window. Flutterwave ignores it where we send it: its page counts
   * 15 minutes from each opening, so it can outlive the attempt it pays (ADR-0068).
   */
  sessionMinutes?: number;
  /** The gateway's own method names, from the country pack (`config.server.payment_options`). */
  paymentOptions?: string;
  description?: string;
}

export interface CheckoutResult {
  ok: boolean;
  gatewayReference?: string;
  checkoutUrl?: string;
  /** Stable, non-personal failure reason for logs and metrics. */
  reason?: string;
}

/**
 * A transfer out. The account number arrives **decrypted by the caller**, never by the adapter:
 * `payout_accounts.account_ciphertext` is envelope-encrypted (ADR-0007) and the key lives in the
 * worker's KMS, so decryption is a boundary concern and not a vendor one.
 */
export interface TransferRequest {
  payoutId: string;
  amountMinor: number;
  currency: string;
  countryCode: string;
  rail: "bank" | "mobile_money";
  institutionCode: string;
  accountNumber: string;
  holderName: string;
  reference: string;
}

export interface TransferResult {
  ok: boolean;
  gatewayReference?: string;
  /** The gateway's own id for the transfer, which is what a status lookup takes. */
  transferId?: string;
  /** Transfers start pending and resolve by webhook hours later (REPORT §3.1). */
  status?: "submitted" | "pending" | "succeeded" | "failed";
  feeMinor?: number;
  reason?: string;
  /** As in `RefundResult`: the transfer may have been made, so nothing may end its payout. */
  unclear?: true;
}

/** A bank name enquiry: does this account exist, and whose is it? */
export interface AccountResolveRequest {
  countryCode: string;
  rail: "bank" | "mobile_money";
  institutionCode: string;
  accountNumber: string;
}

export interface AccountResolveResult {
  ok: boolean;
  holderName?: string;
  /**
   * `not_available` when the gateway has no name enquiry for this country or rail: the account is
   * not known to be wrong, it is just not checkable, and the caller decides what that means.
   */
  nameCheck?: "matched" | "not_available" | "failed";
  reason?: string;
}

/**
 * A refund, from our side. The gateway is told which charge to reverse and by how much; a partial
 * refund is the normal case, because a dispute can end in one.
 */
export interface RefundRequest {
  refundId: string;
  /** The charge being reversed, as the gateway knows it. */
  gatewayReference: string;
  /** The gateway's numeric charge id, where its refund endpoint takes that instead. */
  gatewayChargeId?: string;
  amountMinor: number;
  currency: string;
  /** Stable, non-personal reason for the gateway's own records. */
  reasonCode: string;
}

export interface RefundResult {
  ok: boolean;
  gatewayReference?: string;
  reason?: string;
  /**
   * Set when the answer does not say that the refund was refused: a lost connection, an error on the
   * gateway's side, an answer nobody can read. It may have been made all the same, so nothing may
   * send it again.
   */
  unclear?: true;
}

export interface WebhookVerification {
  /** False means the signature did not check out, and the event is refused unstored. */
  valid: boolean;
  /** The gateway's own event id, which is what de-duplication is keyed on. */
  eventId?: string;
  /** What happened, normalised: our side does not branch on vendor vocabulary. */
  kind?:
    | "charge.succeeded"
    | "charge.failed"
    | "transfer.succeeded"
    | "transfer.failed"
    | "transfer.reversed"
    | "refund.succeeded"
    | "chargeback"
    | "other";
  gatewayReference?: string;
  /** The gateway's own id for the charge or transfer this event is about. */
  externalId?: string;
  amountMinor?: number;
  currency?: string;
  feeMinor?: number;
  reason?: string;
}

/**
 * The server-side verify the spec requires after a webhook and before any ledger movement. A
 * webhook says what happened; this asks the gateway whether it really did.
 */
export interface ChargeVerification {
  /** False when the gateway could not be asked or did not know the charge. */
  ok: boolean;
  settled: boolean;
  /** The gateway says this charge is over and did not succeed. */
  failed?: boolean;
  amountMinor?: number;
  /** What the customer was actually charged, when the gateway says; may exceed `amountMinor`. */
  chargedMinor?: number;
  currency?: string;
  feeMinor?: number;
  chargeId?: string;
  reason?: string;
}

export interface TransferVerification {
  ok: boolean;
  status?: "pending" | "succeeded" | "failed";
  /**
   * The gateway's own word for the transfer's state (Flutterwave: NEW, PENDING, SUCCESSFUL,
   * FAILED). For logs only: `status` is what the code acts on.
   */
  gatewayStatus?: string;
  feeMinor?: number;
  /** The transfer's id and our reference for it, as the gateway's own record states them. */
  transferId?: string;
  reference?: string;
  reason?: string;
}

/** A bank or mobile money operator a provider can be paid through. */
export interface PayoutInstitution {
  code: string;
  name: string;
  rail: "bank" | "mobile_money";
}

/** What transfers in one currency can be paid from now, and the most one of them costs on top. */
export type AvailableBalance =
  | { ok: true; availableMinor: number; highestFeeMinor: number }
  | { ok: false; reason: string };

/**
 * The banks a gateway can pay into. `published` is what we keep of its list for the times when it
 * does not say: good enough to pick a bank from, never newer than the gateway's own answer.
 */
export type BankDirectory =
  | { ok: true; banks: PayoutInstitution[] }
  | { ok: false; reason: string; published?: readonly PayoutInstitution[] };

export interface PaymentProvider {
  readonly name: string;
  createCheckout(request: CheckoutRequest, signal: AbortSignal): Promise<CheckoutResult>;
  createTransfer(request: TransferRequest, signal: AbortSignal): Promise<TransferResult>;
  createRefund(request: RefundRequest, signal: AbortSignal): Promise<RefundResult>;
  resolveAccount(
    request: AccountResolveRequest,
    signal: AbortSignal,
  ): Promise<AccountResolveResult>;
  /** Synchronous where the algorithm allows it; the raw body must not be parsed first. */
  verifyWebhook(rawBody: string, headers: Headers): Promise<WebhookVerification>;
  /**
   * `chargeId`, when the caller has one (a webhook names its transaction), asks about that
   * transaction rather than whichever one the reference leads to: a hosted checkout stays open
   * after a declined card, so one reference can carry a failed attempt and then a paid one (audit
   * 2026-12-14, A.4). The reference is still checked either way.
   */
  verifyCharge(gatewayReference: string, signal: AbortSignal, chargeId?: string): Promise<ChargeVerification>;
  verifyTransfer(transferId: string, signal: AbortSignal): Promise<TransferVerification>;
  listBanks(countryCode: string, signal: AbortSignal): Promise<BankDirectory>;
  /**
   * Whether there is enough to pay with, asked before a transfer is sent. An answer that is not `ok`,
   * and a gateway that has no such question, mean that nobody knows; never that there is nothing.
   */
  availableBalance?(currency: string, signal: AbortSignal): Promise<AvailableBalance>;
}

/**
 * Development provider. Accepts everything, moves nothing, and **refuses to run in production**,
 * so a country pack that still routes to `console` fails loudly instead of silently telling us a
 * customer paid when nobody did.
 *
 * Its webhook signature is a plain HMAC-SHA256 of the body in an `x-console-signature` header —
 * our own scheme, so that the whole path from webhook to ledger can be tested end to end without
 * pretending to know anybody else's.
 */
export class ConsolePaymentProvider implements PaymentProvider {
  readonly name = "console";

  /**
   * `environment` is `deploymentEnvironment()`'s answer, so anything but development or staging
   * is production. With no webhook secret no console webhook is trusted: a default would be a
   * value anybody can read in this file.
   */
  constructor(
    private readonly environment: string,
    private readonly webhookSecret: string = "",
  ) {}

  private disabled(): { ok: false; reason: string } | null {
    return this.environment === "production" ? { ok: false, reason: "console_provider_disabled_in_production" } : null;
  }

  createCheckout(request: CheckoutRequest): Promise<CheckoutResult> {
    const off = this.disabled();
    if (off) return Promise.resolve(off);
    const ref = `console-${request.paymentId}`;
    return Promise.resolve({
      ok: true,
      gatewayReference: ref,
      // Deliberately not a real URL: nothing should try to open it.
      checkoutUrl: `https://checkout.invalid/${ref}`,
    });
  }

  createTransfer(request: TransferRequest): Promise<TransferResult> {
    const off = this.disabled();
    if (off) return Promise.resolve(off);
    return Promise.resolve({
      ok: true,
      gatewayReference: `console-payout-${request.payoutId}`,
      transferId: `console-transfer-${request.payoutId}`,
      status: "pending",
      feeMinor: 0,
    });
  }

  createRefund(request: RefundRequest): Promise<RefundResult> {
    const off = this.disabled();
    if (off) return Promise.resolve(off);
    return Promise.resolve({
      ok: true,
      gatewayReference: `console-refund-${request.refundId}`,
    });
  }

  resolveAccount(request: AccountResolveRequest): Promise<AccountResolveResult> {
    const off = this.disabled();
    if (off) return Promise.resolve(off);
    // An account number ending in 0 does not resolve, so the failure path has something to test.
    if (request.accountNumber.endsWith("0")) {
      return Promise.resolve({ ok: false, nameCheck: "failed", reason: "account_not_found" });
    }
    return Promise.resolve({ ok: true, holderName: "CONSOLE ACCOUNT", nameCheck: "matched" });
  }

  async verifyWebhook(rawBody: string, headers: Headers): Promise<WebhookVerification> {
    if (this.environment === "production") {
      return { valid: false, reason: "console_provider_disabled_in_production" };
    }
    // No secret configured means no console webhook is trusted at all: a default secret would be
    // public, and the console's events move money (audit 2026-12-14, A.2).
    if (this.webhookSecret === "") return { valid: false, reason: "webhook_secret_not_configured" };
    const provided = headers.get("x-console-signature") ?? "";
    const expected = await hmacSha256Hex(this.webhookSecret, rawBody);
    if (!timingSafeEqual(provided, expected)) {
      return { valid: false, reason: "signature_mismatch" };
    }
    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(rawBody) as Record<string, unknown>;
    } catch {
      return { valid: false, reason: "body_not_json" };
    }
    return {
      valid: true,
      eventId: typeof parsed.event_id === "string" ? parsed.event_id : undefined,
      kind: normaliseKind(parsed.kind),
      gatewayReference: typeof parsed.reference === "string" ? parsed.reference : undefined,
      amountMinor: typeof parsed.amount_minor === "number" ? parsed.amount_minor : undefined,
      currency: typeof parsed.currency === "string" ? parsed.currency : undefined,
      feeMinor: typeof parsed.fee_minor === "number" ? parsed.fee_minor : undefined,
    };
  }

  verifyCharge(_gatewayReference: string): Promise<ChargeVerification> {
    const off = this.disabled();
    if (off) return Promise.resolve({ ok: false, settled: false, reason: off.reason });
    return Promise.resolve({ ok: true, settled: true });
  }

  verifyTransfer(_transferId: string): Promise<TransferVerification> {
    const off = this.disabled();
    if (off) return Promise.resolve({ ok: false, reason: off.reason });
    return Promise.resolve({ ok: true, status: "succeeded", feeMinor: 0 });
  }

  listBanks(_countryCode: string): Promise<BankDirectory> {
    const off = this.disabled();
    if (off) return Promise.resolve({ ok: false, reason: off.reason });
    return Promise.resolve({ ok: true, banks: [{ code: "CONSOLE", name: "Console Bank", rail: "bank" }] });
  }
}

const KINDS: ReadonlySet<string> = new Set([
  "charge.succeeded",
  "charge.failed",
  "transfer.succeeded",
  "transfer.failed",
  "transfer.reversed",
  "refund.succeeded",
  "chargeback",
]);

function normaliseKind(value: unknown): WebhookVerification["kind"] {
  return typeof value === "string" && KINDS.has(value) ? value as WebhookVerification["kind"] : "other";
}

/** Used to key an event whose id we could not read, so it is still stored and de-duplicated. */
export async function sha256Hex(body: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(body));
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

export async function hmacSha256Hex(secret: string, body: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body));
  return Array.from(new Uint8Array(signature))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

/** Constant time in the length-equal case, which is the one an attacker controls. */
export function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

export type PaymentProviderRegistry = ReadonlyMap<string, PaymentProvider>;

/** The reference a payout's transfer is sent under. It names the payout, so it can be traced back. */
export function payoutReference(payoutId: string): string {
  return `suskii-payout-${payoutId}`;
}

/**
 * The payout a transfer reference names, or null. Accepts the reference as sent and as a gateway
 * echoes it, including Flutterwave's test-mode `_PMCKDU_<n>` suffix.
 */
export function payoutIdFromReference(reference: string): string | null {
  const m = /^suskii-payout-([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?:_PMCKDU_\d+)?$/i
    .exec(reference);
  return m ? m[1].toLowerCase() : null;
}
