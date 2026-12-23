// Flutterwave v3, as documented on developer.flutterwave.com and in its OpenAPI specification
// (`/api/v3/openapi.json`), read 2026-12-05. Every endpoint, field and status value below is in
// `docs/research/flutterwave-api.md` with its source; nothing here is from memory.
//
// The rules the seam already imposes still hold: the adapter computes no money, decides nothing,
// and never trusts what a webhook says without asking the API again. It returns stable, non-
// personal reason codes — Flutterwave's `message` text can carry a customer's name or account
// number, so it is never logged or passed on; `failureReason` reduces it to a key first.

import { fromMajor, toMajor } from "./money.ts";
import { NIGERIAN_BANKS } from "./nigerian_banks.ts";
import {
  type AccountResolveRequest,
  type AccountResolveResult,
  type AvailableBalance,
  type BankDirectory,
  type ChargeVerification,
  type CheckoutRequest,
  type CheckoutResult,
  type PaymentProvider,
  type RefundRequest,
  type RefundResult,
  timingSafeEqual,
  type TransferRequest,
  type TransferResult,
  type TransferVerification,
  type WebhookVerification,
} from "./provider.ts";

export interface FlutterwaveConfig {
  /** `FLWSECK_TEST-…` or `FLWSECK-…`. Server-side only; never logged. */
  secretKey: string;
  /** The "secret hash" set on the dashboard, echoed in every webhook's `verif-hash` header. */
  secretHash: string;
  /** Where checkout returns the customer when the caller does not say. */
  defaultRedirectUrl: string;
  logoUrl?: string;
  baseUrl?: string;
  /**
   * The fixed-address relay (ADR-0039) that transfer calls go through, because Flutterwave only
   * accepts them from a whitelisted IP and Edge Functions have none. Absent: direct, as before.
   */
  relay?: { url: string; secret: string };
  /** Injected by tests. */
  fetch?: typeof fetch;
}

const DEFAULT_BASE = "https://api.flutterwave.com/v3";

/**
 * The most one transfer takes from the balance on top of its amount, in minor units: the highest fee
 * on the price page ([V], read 2026-12-22: NGN 50 and RWF 2,000) and its VAT, which Nigeria's fees
 * carry (the API reports 26.875 for a fee of 25 [V]) and Rwanda's may [A]. In naira also the 50 of
 * stamp duty, in case it is ours to pay [A]. Too much only makes a payout wait a little longer; too
 * little lets one be refused. A currency that is not here is not asked about.
 */
const HIGHEST_TRANSFER_COST_MINOR: ReadonlyMap<string, number> = new Map([
  ["NGN", 10_375],
  ["RWF", 2_360],
]);

/** The calls Flutterwave checks against the IP whitelist; the relay forwards these and no others. */
export function needsRelay(method: "GET" | "POST", path: string): boolean {
  if (method === "POST" && (path === "/transfers" || path === "/accounts/resolve")) return true;
  // A refund moves money out of the balance as a transfer does, so it goes the same way.
  if (method === "POST" && /^\/transactions\/[^/]+\/refund$/.test(path)) return true;
  return method === "GET" && /^\/transfers\/[^/]+$/.test(path);
}

interface FlwEnvelope<T> {
  status?: string;
  message?: string;
  data?: T;
}

/** `unclear`: nothing in the answer says that the call was refused, so it may have been carried out. */
type Outcome<T> = { ok: true; data: T } | { ok: false; reason: string; unclear?: true };

export class FlutterwavePaymentProvider implements PaymentProvider {
  readonly name = "flutterwave";
  private readonly base: string;
  private readonly http: typeof fetch;
  /**
   * Test mode decides one thing: a transfer reference gets Flutterwave's `_PMCKDU_1` suffix, so a
   * test transfer resolves in a minute (docs `/docs/testing`). Derived from the key, so a live key
   * can never send a mock reference.
   */
  readonly testMode: boolean;

  constructor(private readonly config: FlutterwaveConfig) {
    if (!config.secretKey) throw new Error("FLW_SECRET_KEY is not set");
    this.base = (config.baseUrl ?? DEFAULT_BASE).replace(/\/$/, "");
    this.http = config.fetch ?? fetch;
    this.testMode = config.secretKey.startsWith("FLWSECK_TEST");
  }

  private async call<T>(
    method: "GET" | "POST",
    path: string,
    body: unknown,
    signal: AbortSignal,
  ): Promise<Outcome<T>> {
    let response: Response;
    const relayed = Boolean(this.config.relay && needsRelay(method, path));
    try {
      const relay = relayed ? this.config.relay : undefined;
      const headers: Record<string, string> = {
        authorization: `Bearer ${this.config.secretKey}`,
        "content-type": "application/json",
        accept: "application/json",
      };
      if (relay) headers["x-relay-secret"] = relay.secret;
      const base = relay ? `${relay.url.replace(/\/$/, "")}/v3` : this.base;
      response = await this.http(`${base}${path}`, {
        method,
        headers,
        body: body === undefined ? undefined : JSON.stringify(body),
        signal,
      });
    } catch (error) {
      return { ok: false, reason: unanswered(error) ?? "gateway_unreachable", unclear: true };
    }
    let envelope: FlwEnvelope<T> | null = null;
    let reason = `gateway_http_${response.status}`;
    try {
      envelope = await response.json() as FlwEnvelope<T> | null;
    } catch (error) {
      reason = unanswered(error) ?? reason;
    }
    if (envelope === null || typeof envelope !== "object") {
      return { ok: false, reason, ...(refusedByStatus(response.status) ? {} : { unclear: true as const }) };
    }
    if (!response.ok || envelope.status !== "success" || envelope.data === undefined || envelope.data === null) {
      // Our own relay said no (wrong secret, a path its image does not allow yet): the call never
      // reached Flutterwave, so it is our setup and not the gateway's answer.
      // Except a timeout or a lost connection past the relay: those were forwarded, so Flutterwave
      // may have acted, and they are as ambiguous as our own timeout.
      if (relayed && envelope.message === "relay_upstream_timeout") {
        return { ok: false, reason: "gateway_timeout", unclear: true };
      }
      if (relayed && envelope.message === "relay_upstream_unreachable") {
        return { ok: false, reason: "gateway_unreachable", unclear: true };
      }
      if (relayed && typeof envelope.message === "string" && /^relay_[a-z_]+$/.test(envelope.message)) {
        return { ok: false, reason: `gateway_${envelope.message}` };
      }
      reason = failureReason(response.status, envelope.message);
      return {
        ok: false,
        reason: this.testMode && method === "POST" && path === "/transfers"
          ? withTestDetail(reason, envelope.message)
          : reason,
        ...(mayHaveActed(response.status, envelope.status) ? { unclear: true as const } : {}),
      };
    }
    return { ok: true, data: envelope.data };
  }

  async createCheckout(request: CheckoutRequest, signal: AbortSignal): Promise<CheckoutResult> {
    let amount: number;
    try {
      amount = toMajor(request.amountMinor, request.currency);
    } catch {
      return { ok: false, reason: "unsupported_currency" };
    }
    const body: Record<string, unknown> = {
      tx_ref: request.reference,
      amount,
      currency: request.currency,
      redirect_url: request.redirectUrl ?? this.config.defaultRedirectUrl,
      customer: {
        email: request.customerEmail ?? `${request.customerRef}@customers.suskiierrand.com`,
        ...(request.customerName ? { name: request.customerName } : {}),
      },
      customizations: {
        title: "Suskii : Errands & Meet",
        description: request.description ?? "Errand payment",
        ...(this.config.logoUrl ? { logo: this.config.logoUrl } : {}),
      },
      meta: { payment_id: request.paymentId },
    };
    if (request.sessionMinutes) body.session_duration = Math.min(Math.max(request.sessionMinutes, 5), 1440);
    if (request.paymentOptions) body.payment_options = request.paymentOptions;

    const result = await this.call<{ link?: string }>("POST", "/payments", body, signal);
    if (!result.ok) return { ok: false, reason: result.reason };
    if (typeof result.data.link !== "string" || !result.data.link.startsWith("https://")) {
      return { ok: false, reason: "gateway_no_link" };
    }
    // Our `tx_ref` is the reference we look the charge up by; Flutterwave's own id only exists
    // once somebody pays.
    return { ok: true, gatewayReference: request.reference, checkoutUrl: result.data.link };
  }

  async verifyCharge(gatewayReference: string, signal: AbortSignal, chargeId?: string): Promise<ChargeVerification> {
    // The hosted checkout keeps the page open after a failed attempt [V, docs: Flutterwave Standard],
    // so one tx_ref can carry a declined transaction and then a paid one, and which of them
    // verify_by_reference returns is not documented [A]. Given the transaction a webhook names, ask
    // about that one, as the webhook guide's own sample does [V, docs: webhooks].
    const path = chargeId !== undefined && /^\d{1,20}$/.test(chargeId)
      ? `/transactions/${chargeId}/verify`
      : `/transactions/verify_by_reference?tx_ref=${encodeURIComponent(gatewayReference)}`;
    const result = await this.call<FlwCharge>("GET", path, undefined, signal);
    if (!result.ok) return { ok: false, settled: false, reason: result.reason };
    return chargeVerification(result.data, gatewayReference);
  }

  verifyWebhook(rawBody: string, headers: Headers): Promise<WebhookVerification> {
    // v3: the dashboard's secret hash, verbatim, in `verif-hash` (docs `/docs/webhooks`). Without
    // a configured hash every webhook is unverifiable, so it is refused rather than accepted.
    const provided = headers.get("verif-hash") ?? "";
    if (!this.config.secretHash || !timingSafeEqual(provided, this.config.secretHash)) {
      return Promise.resolve({ valid: false, reason: "signature_mismatch" });
    }
    let parsed: { event?: unknown; data?: Record<string, unknown> } & Record<string, unknown>;
    try {
      parsed = JSON.parse(rawBody);
    } catch {
      return Promise.resolve({ valid: false, reason: "body_not_json" });
    }
    // Some accounts still deliver charges in the older flat shape — `txRef`, `appfee` and
    // `"event.type"` at the top level, no `event` or `data` (seen from a live test account,
    // 2026-12-11). Read as v3 so both shapes of one charge get the same event id and de-duplicate.
    // Nothing is trusted from it either way: the handler verifies by reference before acting.
    if (typeof parsed.event !== "string" && parsed.data === undefined && typeof parsed.txRef === "string") {
      parsed = {
        event: "charge.completed",
        data: {
          id: parsed.id,
          tx_ref: parsed.txRef,
          status: parsed.status,
          amount: parsed.amount,
          currency: parsed.currency,
          app_fee: parsed.appfee,
        },
      };
    }
    const event = typeof parsed.event === "string" ? parsed.event : "";
    const data = parsed.data ?? {};
    const id = data.id === undefined || data.id === null ? "" : String(data.id);
    const status = typeof data.status === "string" ? data.status.toLowerCase() : "";
    const currency = typeof data.currency === "string" ? data.currency.toUpperCase() : undefined;
    // v3 webhooks carry no delivery id. The event, the object's id and its status together name
    // one state change: a retry repeats all three, and a later change of status is a new event.
    const eventId = event && id ? `${event}:${id}:${status}` : undefined;

    const money = (value: unknown) => currency ? safeFromMajor(value, currency) : undefined;

    if (event === "charge.completed") {
      return Promise.resolve({
        valid: true,
        eventId,
        kind: status === "successful" ? "charge.succeeded" : status === "failed" ? "charge.failed" : "other",
        gatewayReference: typeof data.tx_ref === "string" ? data.tx_ref : undefined,
        externalId: id || undefined,
        amountMinor: money(data.amount),
        currency,
        feeMinor: money(data.app_fee),
      });
    }
    if (event === "transfer.completed") {
      return Promise.resolve({
        valid: true,
        eventId,
        kind: status === "successful" ? "transfer.succeeded" : status === "failed" ? "transfer.failed" : "other",
        gatewayReference: typeof data.reference === "string" ? data.reference : undefined,
        externalId: id || undefined,
        amountMinor: money(data.amount),
        currency,
        feeMinor: money(data.fee),
        reason: status === "failed" ? "transfer_failed" : undefined,
      });
    }
    return Promise.resolve({ valid: true, eventId, kind: "other" });
  }

  async createTransfer(request: TransferRequest, signal: AbortSignal): Promise<TransferResult> {
    let amount: number;
    try {
      amount = toMajor(request.amountMinor, request.currency);
    } catch {
      return { ok: false, reason: "unsupported_currency" };
    }
    const reference = this.testMode ? `${request.reference}_PMCKDU_1` : request.reference;
    const body: Record<string, unknown> = {
      account_bank: request.institutionCode,
      account_number: request.accountNumber,
      amount,
      currency: request.currency,
      debit_currency: request.currency,
      narration: "Suskii payout",
      reference,
    };
    // Required for mobile money so Flutterwave can identify the beneficiary (docs
    // `/docs/payout-outflow/mobile-money-transfer`); harmless for a bank account.
    if (request.holderName) body.beneficiary_name = request.holderName;

    const result = await this.call<
      { id?: number | string; status?: string; fee?: number; complete_message?: string }
    >(
      "POST",
      "/transfers",
      body,
      signal,
    );
    if (!result.ok) {
      // A duplicate means Flutterwave already holds a transfer under this reference: say which
      // reference, so the payout can wait for that transfer's webhook instead of retrying.
      return result.reason === "gateway_duplicate_reference" ? { ...result, gatewayReference: reference } : result;
    }
    const status = String(result.data.status ?? "").toUpperCase();
    if (status === "FAILED") {
      return { ok: false, reason: ourBalanceShort(result.data.complete_message) ?? "transfer_refused" };
    }
    return {
      ok: true,
      gatewayReference: reference,
      transferId: result.data.id === undefined ? undefined : String(result.data.id),
      // NEW and PENDING both mean "asked, not done": the final answer is `transfer.completed` or
      // a later status lookup.
      status: status === "SUCCESSFUL" ? "succeeded" : "pending",
      feeMinor: safeFromMajor(result.data.fee, request.currency),
    };
  }

  async verifyTransfer(transferId: string, signal: AbortSignal): Promise<TransferVerification> {
    const result = await this.call<
      {
        id?: number | string;
        reference?: string;
        status?: string;
        fee?: number;
        currency?: string;
        complete_message?: string;
      }
    >(
      "GET",
      `/transfers/${encodeURIComponent(transferId)}`,
      undefined,
      signal,
    );
    if (!result.ok) return { ok: false, reason: result.reason };
    const status = String(result.data.status ?? "").toUpperCase();
    const currency = typeof result.data.currency === "string" ? result.data.currency : undefined;
    return {
      ok: true,
      status: status === "SUCCESSFUL" ? "succeeded" : status === "FAILED" ? "failed" : "pending",
      gatewayStatus: status ? status.slice(0, 32) : undefined,
      feeMinor: currency ? safeFromMajor(result.data.fee, currency) : undefined,
      transferId: result.data.id === undefined || result.data.id === null ? undefined : String(result.data.id),
      // The transfer object from POST /v3/transfers carries `reference` [V, SDK sample]; that
      // GET /v3/transfers/:id returns the same object is by analogy [A] — VERIFY-IN-RESEARCH
      // against the sandbox. Without it the webhook believes a failure only when the payout's
      // recorded transfer id matches.
      reference: typeof result.data.reference === "string" ? result.data.reference : undefined,
      reason: status === "FAILED" ? ourBalanceShort(result.data.complete_message) : undefined,
    };
  }

  async availableBalance(currency: string, signal: AbortSignal): Promise<AvailableBalance> {
    const highestFeeMinor = HIGHEST_TRANSFER_COST_MINOR.get(currency);
    if (highestFeeMinor === undefined) return { ok: false, reason: "unsupported_currency" };
    const result = await this.call<{ currency?: string; available_balance?: number }>(
      "GET",
      `/balances/${currency}`,
      undefined,
      signal,
    );
    if (!result.ok) {
      // There is no wallet for a currency before its first payment, so there is nothing to pay from.
      return result.reason === "gateway_no_wallet" && !result.unclear
        ? { ok: true, availableMinor: 0, highestFeeMinor }
        : { ok: false, reason: result.reason };
    }
    // Not `ledger_balance`: that has been collected and not settled, and transfers cannot use it.
    const availableMinor = result.data.currency === currency
      ? balanceMinor(result.data.available_balance, currency)
      : undefined;
    return availableMinor === undefined
      ? { ok: false, reason: "gateway_balance_unreadable" }
      : { ok: true, availableMinor, highestFeeMinor };
  }

  async resolveAccount(request: AccountResolveRequest, signal: AbortSignal): Promise<AccountResolveResult> {
    // The documented name enquiry is for bank accounts, and every example is Nigerian. Elsewhere
    // there is nothing to ask, which is an answer of its own rather than a failure.
    if (request.rail !== "bank" || request.countryCode !== "NG") {
      return { ok: true, nameCheck: "not_available" };
    }
    const result = await this.call<{ account_name?: string }>(
      "POST",
      "/accounts/resolve",
      { account_number: request.accountNumber, account_bank: request.institutionCode },
      signal,
    );
    if (!result.ok) {
      // Only a plain answer about the account is its owner's to put right. An outage, too many
      // requests, or a refusal of our own (our key, our address, a permission) says nothing about
      // it, so it goes back to the caller as that.
      return !result.unclear && /^gateway_(account_invalid|http_4(00|04|22))$/.test(result.reason)
        ? { ok: false, nameCheck: "failed", reason: "account_not_found" }
        : { ok: false, reason: result.reason };
    }
    const name = typeof result.data.account_name === "string" ? result.data.account_name.trim() : "";
    if (name === "") return { ok: false, nameCheck: "failed", reason: "account_not_found" };
    return { ok: true, holderName: name, nameCheck: "matched" };
  }

  async createRefund(request: RefundRequest, signal: AbortSignal): Promise<RefundResult> {
    if (!request.gatewayChargeId) return { ok: false, reason: "charge_id_unknown" };
    let amount: number;
    try {
      amount = toMajor(request.amountMinor, request.currency);
    } catch {
      return { ok: false, reason: "unsupported_currency" };
    }
    const result = await this.call<{ id?: number | string; status?: string }>(
      "POST",
      `/transactions/${encodeURIComponent(request.gatewayChargeId)}/refund`,
      { amount },
      signal,
    );
    if (!result.ok) return result;
    const status = String(result.data.status ?? "").toLowerCase();
    if (status === "failed") return { ok: false, reason: "refund_refused" };
    // `completed`, or a `pending-*` disbursement (the list endpoint shows `pending-momo`): either
    // way Flutterwave has taken the refund from our balance, which is what the books record.
    return { ok: true, gatewayReference: result.data.id === undefined ? undefined : String(result.data.id) };
  }

  async listBanks(countryCode: string, signal: AbortSignal): Promise<BankDirectory> {
    const country = countryCode.toUpperCase();
    const result = await this.call<Array<{ code?: string; name?: string }>>(
      "GET",
      `/banks/${encodeURIComponent(country)}`,
      undefined,
      signal,
    );
    const banks = (result.ok && Array.isArray(result.data) ? result.data : [])
      .filter((b) => typeof b.code === "string" && typeof b.name === "string")
      .map((b) => ({ code: b.code!, name: b.name!.trim(), rail: "bank" as const }))
      .sort((a, b) => a.name.localeCompare(b.name));
    if (banks.length > 0) return { ok: true, banks };
    return {
      ok: false,
      reason: result.ok ? "gateway_no_banks" : result.reason,
      ...(country === "NG" ? { published: NIGERIAN_BANKS } : {}),
    };
  }
}

interface FlwCharge {
  id?: number | string;
  tx_ref?: string;
  status?: string;
  amount?: number;
  /** What the customer's card actually paid; above `amount` when the fee was passed to them. */
  charged_amount?: number;
  currency?: string;
  app_fee?: number;
}

function unanswered(error: unknown): string | undefined {
  return error instanceof DOMException && error.name === "TimeoutError" ? "gateway_timeout" : undefined;
}

/** Turned away before anything was done, whatever the body says: a rejected key, too many requests. */
function refusedByStatus(status: number): boolean {
  return status === 401 || status === 429;
}

/**
 * Whether the gateway may have carried a call out although it did not say so. Decided by the status
 * before the text: an error on its side can carry any message, and one that sounds like a refusal
 * proves nothing.
 */
function mayHaveActed(status: number, answer: unknown): boolean {
  if (refusedByStatus(status)) return false;
  if (status >= 500 || status === 408) return true;
  return status < 400 && answer !== "error" && answer !== "failed";
}

function safeFromMajor(value: unknown, currency: string): number | undefined {
  try {
    return fromMajor(value, currency);
  } catch {
    return undefined;
  }
}

/** Rounded down, because fees leave fractions of a kobo that pay for nothing. */
function balanceMinor(value: unknown, currency: string): number | undefined {
  // A number and nothing else: `fromMajor` reads an empty string as 0, which would stop every payout.
  if (typeof value !== "number") return undefined;
  try {
    const minor = fromMajor(value, currency);
    if (minor === undefined) return undefined;
    return toMajor(minor, currency) > value ? minor - 1 : minor;
  } catch {
    return undefined;
  }
}

/** The documented checks: our reference, `successful`, and the amount and currency reported. */
export function chargeVerification(data: FlwCharge, expectedReference: string): ChargeVerification {
  if (data.tx_ref !== expectedReference) return { ok: false, settled: false, reason: "reference_mismatch" };
  const currency = typeof data.currency === "string" ? data.currency.toUpperCase() : undefined;
  const status = String(data.status ?? "").toLowerCase();
  const amountMinor = currency ? safeFromMajor(data.amount, currency) : undefined;
  return {
    ok: true,
    settled: status === "successful" && amountMinor !== undefined,
    failed: status === "failed" || status === "cancelled",
    amountMinor,
    currency,
    feeMinor: currency ? safeFromMajor(data.app_fee, currency) : undefined,
    chargedMinor: currency ? safeFromMajor(data.charged_amount, currency) : undefined,
    chargeId: data.id === undefined ? undefined : String(data.id),
  };
}

/**
 * A transfer Flutterwave took and then failed says why in `complete_message` ([V] on the transfer
 * object and the webhook; on the lookup by analogy [A]). Only our own balance being short is read
 * out of it, because that is ours to fix and not the provider's. Its wording is not documented [A],
 * so anything else, a beneficiary bank's words included, stays a failed transfer.
 */
function ourBalanceShort(message: unknown): string | undefined {
  const short = /insufficient[^.]*(balance|fund)|(balance|fund)[^.]*insufficient/i;
  return typeof message === "string" && short.test(message) ? "gateway_insufficient_balance" : undefined;
}

/**
 * Flutterwave's error text, reduced to a key an operator can act on without the text itself ever
 * leaving this file. Its messages are not documented as a list, so the patterns are broad [A];
 * anything they miss stays `gateway_http_<status>`, and a rejected key (401) and too many requests
 * (429) are always that.
 */
/**
 * Test-mode transfers only: an unrecognised refusal keeps Flutterwave's own words, every digit masked and
 * cut short, so a sandbox payout failure can be diagnosed; it lands in `private.outbox.last_error`, which
 * no client reads. Live mode and checkout never reach this.
 */
export function withTestDetail(reason: string, message: unknown): string {
  if (!reason.startsWith("gateway_http_") || typeof message !== "string") return reason;
  const detail = message.replace(/[0-9]/g, "#").replace(/\s+/g, " ").trim().slice(0, 120);
  return detail === "" ? reason : `${reason}: ${detail}`;
}

export function failureReason(status: number, message: unknown): string {
  const text = refusedByStatus(status) || typeof message !== "string" ? "" : message.toLowerCase();
  if (/insufficient/.test(text)) return "gateway_insufficient_balance";
  if (/no wallet found/.test(text)) return "gateway_no_wallet";
  if (/whitelist|ip address/.test(text)) return "gateway_ip_not_allowed";
  if (/duplicate|already (exists|been used)/.test(text)) return "gateway_duplicate_reference";
  if (/(account|bank)[^.]*(invalid|not found|resolve|incorrect)|invalid[^.]*(account|bank)/.test(text)) {
    return "gateway_account_invalid";
  }
  if (/minimum|maximum|limit/.test(text)) return "gateway_amount_limit";
  if (/not (enabled|allowed|permitted|approved)|disabled|permission|compliance approval/.test(text)) {
    return "gateway_not_enabled";
  }
  return `gateway_http_${status}`;
}
