import { BodyTooLargeError, MAX_WEBHOOK_BYTES, readBodyBytes } from "../_shared/body.ts";
import { errorResponse } from "../_shared/http.ts";
import {
  type ChargeVerification,
  type PaymentProvider,
  payoutIdFromReference,
  type WebhookVerification,
} from "../_shared/payments/provider.ts";

// The gateway's side of the conversation. The spec's rule, in order: verify the signature, store
// the event, de-duplicate on the gateway's own event id, then verify server-side before any
// ledger movement. Nothing here computes money; it calls the database functions that do.
//
// **401 for a bad signature, 200 for everything we accepted, 500 when we failed or a charge reported
// as paid could not be looked up.** A forged or misdirected event is refused before anything is
// parsed or written: storing whatever anybody posts would let them fill a table. Only its size and a
// hash are logged, and a per-gateway counter is bumped for alerting. A gateway retries anything that
// is not 2xx (Flutterwave only when its dashboard says so, RB-02), which is also what a wrong
// FLW_SECRET_HASH needs: the events come back once the secret is fixed.

export interface PayoutRecord {
  id: string;
  gateway: string | null;
  gatewayReference: string | null;
  gatewayTransferId: string | null;
}

export interface WebhookDeps {
  providers: ReadonlyMap<string, PaymentProvider>;
  /** Stores the event. Returns null when this event id has already been seen. */
  ingest(
    gateway: string,
    eventId: string,
    signatureValid: boolean,
    payload: unknown,
  ): Promise<number | null>;
  /** Counts a refused signature for alerting. Best effort: bounded in time, failures ignored. */
  noteInvalidSignature?(gateway: string): Promise<void>;
  /**
   * Hands a gateway-verified charge to `capture_payment`, which checks the amount and currency
   * against what we asked for and holds the funds. Returns `held`, `already_held`, `refunded` or
   * `already_refunded` (paid after its attempt ended, with the job no longer waiting for it), or
   * `exception:<kind>` — an exception is recorded for finance and acknowledged, never retried.
   */
  capturePayment(
    gateway: string,
    reference: string,
    amountMinor: number,
    currency: string,
    feeMinor: number,
    chargeId?: string,
  ): Promise<string>;
  failPayment(gateway: string, reference: string, reasonKey: string): Promise<void>;
  /**
   * Records for finance that the card paid more than the price (`customer_overcharged`). Never
   * changes the capture; true when an exception was written.
   */
  recordOvercharge?(
    gateway: string,
    reference: string,
    chargedMinor: number,
    currency: string,
    chargeId?: string,
  ): Promise<boolean>;
  /** Marks a stored event done, so a retry of it is a duplicate and not a second attempt. */
  markProcessed?(rowId: number, error?: string): Promise<void>;
  /**
   * The payout a transfer reference belongs to: by the reference recorded on it, or by the payout
   * the reference names when the attempt that sent it never heard back. Null when it is not ours.
   */
  findPayout(gateway: string, reference: string): Promise<PayoutRecord | null>;
  recordPayoutResult(
    payoutId: string,
    gateway: string,
    reference: string,
    status: "succeeded" | "failed" | "reversed",
    feeMinor: number,
    reasonKey?: string,
  ): Promise<void>;
  recordChargeback(gateway: string, reference: string, feeMinor: number): Promise<void>;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

const NOTE_TIMEOUT_MS = 1500;

export function createPaymentsWebhookHandler(deps: WebhookDeps) {
  return async function handle(req: Request): Promise<Response> {
    if (req.method !== "POST") return new Response("method not allowed", { status: 405 });

    // `/payments-webhook/<gateway>` — one route per provider, because their signatures differ and
    // guessing which one sent something is not verification.
    const gateway = new URL(req.url).pathname.split("/").filter(Boolean).pop() ?? "";
    const provider = deps.providers.get(gateway);
    if (!provider) {
      deps.log("warn", "payments.webhook.unknown_gateway", { gateway });
      return new Response("unknown gateway", { status: 404 });
    }

    // The raw body, once, and never more than a gateway sends. Signatures are over bytes, not
    // over a re-serialised object.
    let bytes: Uint8Array<ArrayBuffer>;
    try {
      bytes = await readBodyBytes(req, MAX_WEBHOOK_BYTES);
    } catch (err) {
      if (!(err instanceof BodyTooLargeError)) throw err;
      deps.log("warn", "payments.webhook.too_large", { gateway });
      return errorResponse(413, "ERR_INVALID_ARGUMENT");
    }
    const raw = new TextDecoder().decode(bytes);
    const rawSha256 = await sha256Hex(bytes);
    const verification = await provider.verifyWebhook(raw, req.headers);

    if (!verification.valid) {
      if (verification.reason === "body_not_json") {
        // Signed, so it came from somebody holding the secret, but there is nothing to act on.
        deps.log("warn", "payments.webhook.not_json", { gateway, length: bytes.byteLength, sha256: rawSha256 });
        return errorResponse(400, "ERR_INVALID_ARGUMENT");
      }
      // Nothing from the body is logged: whoever sent it chose its contents.
      deps.log("warn", "payments.webhook.signature_invalid", {
        gateway,
        length: bytes.byteLength,
        sha256: rawSha256,
        reason: verification.reason ?? "invalid",
      });
      await noteInvalidSignature(deps, gateway);
      return errorResponse(401, "ERR_UNAUTHENTICATED");
    }

    let parsed: unknown = null;
    try {
      parsed = JSON.parse(raw);
    } catch {
      // The provider parsed it to verify it; this cannot fail, and a stored hash is enough if it does.
    }
    const payload = storedPayload(parsed, rawSha256);
    // Valid, but the provider could not name the event: keyed by a hash of its own bytes, so it is
    // still recorded and de-duplicated.
    const eventId = verification.eventId ?? `sha256:${rawSha256}`;

    const rowId = await deps.ingest(gateway, eventId, true, payload);
    if (rowId === null) {
      // The gateway is retrying, not telling us something new.
      deps.log("info", "payments.webhook.duplicate", { gateway, event_id: eventId });
      return new Response("ok", { status: 200 });
    }

    // Stored; not acted on, because an event we cannot de-duplicate by its own id could be
    // processed twice.
    if (!verification.eventId) {
      deps.log("warn", "payments.webhook.no_event_id", { gateway });
      return new Response("ok", { status: 200 });
    }

    const reference = verification.gatewayReference ?? "";
    if (reference === "") {
      deps.log("warn", "payments.webhook.no_reference", { gateway, event_id: eventId });
      return new Response("ok", { status: 200 });
    }

    try {
      const outcome = await process(deps, provider, gateway, reference, verification, eventId);
      await deps.markProcessed?.(rowId, outcome);
    } catch (error) {
      // Our side failed. This is the one case where a retry is the right answer: the event is left
      // unprocessed so the retry is handed back rather than dropped as a duplicate, and the error
      // goes up to `instrument()`, which reports it and answers 500.
      deps.log("error", "payments.webhook.processing_failed", {
        gateway,
        event_id: eventId,
        error_name: error instanceof Error ? error.name : typeof error,
      });
      throw error;
    }

    return new Response("ok", { status: 200 });
  };
}

async function noteInvalidSignature(deps: WebhookDeps, gateway: string): Promise<void> {
  if (!deps.noteInvalidSignature) return;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    await Promise.race([
      Promise.resolve().then(() => deps.noteInvalidSignature!(gateway)).catch(() => {}),
      new Promise<void>((resolve) => {
        timer = setTimeout(resolve, NOTE_TIMEOUT_MS);
      }),
    ]);
  } finally {
    clearTimeout(timer);
  }
}

async function sha256Hex(bytes: Uint8Array<ArrayBuffer>): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

// What is kept of a verified event (ADR-0053): the event type, the transaction's id and
// references, its status, amount, currency and fees, and the SHA-256 of the exact bytes received.
// Names, emails, phone numbers, IP addresses, device fingerprints and card details are not ours to
// keep, and nothing reads the stored body: every decision is made on the gateway's answer to our
// own verify call. The shape is the one `20261218160200` rewrote the older rows to, so the table
// holds one shape: Flutterwave's older flat charge (`txRef`, `flwRef`, `appfee`, `"event.type"`)
// and transfer (`transfer.*`) land in the same fields, and the development provider's own names
// (`kind`, `reference`, `amount_minor`, `fee_minor`) are kept by the same rule.
const MAX_KEPT_STRING = 200;

export function storedPayload(parsed: unknown, rawSha256: string): Record<string, unknown> {
  const stored: Record<string, unknown> = {};
  if (isObject(parsed)) {
    const data = isObject(parsed.data) ? parsed.data : {};
    const transfer = isObject(parsed.transfer) ? parsed.transfer : {};
    keepFirst(stored, "event", parsed.event, parsed["event.type"], parsed.kind);
    const kept: Record<string, unknown> = {};
    keepFirst(kept, "id", data.id, parsed.id, transfer.id);
    keepFirst(kept, "tx_ref", data.tx_ref, parsed.txRef);
    keepFirst(kept, "flw_ref", data.flw_ref, parsed.flwRef);
    keepFirst(kept, "reference", data.reference, transfer.reference, parsed.reference);
    keepFirst(kept, "status", data.status, parsed.status, transfer.status);
    keepFirst(kept, "amount", data.amount, parsed.amount, transfer.amount);
    keepFirst(kept, "currency", data.currency, parsed.currency, transfer.currency);
    keepFirst(kept, "app_fee", data.app_fee, parsed.appfee);
    keepFirst(kept, "fee", data.fee, transfer.fee);
    keepFirst(kept, "amount_minor", parsed.amount_minor);
    keepFirst(kept, "fee_minor", parsed.fee_minor);
    if (Object.keys(kept).length > 0) stored.data = kept;
  }
  stored._raw_sha256 = rawSha256;
  return stored;
}

function isObject(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

/** The first candidate that is a plain value; objects and arrays are never kept. */
function keepFirst(into: Record<string, unknown>, key: string, ...candidates: unknown[]): void {
  for (const value of candidates) {
    if (typeof value === "string") {
      into[key] = value.slice(0, MAX_KEPT_STRING);
      return;
    }
    if ((typeof value === "number" && Number.isFinite(value)) || typeof value === "boolean") {
      into[key] = value;
      return;
    }
  }
}

/**
 * Whether the transfer the gateway confirmed is this payout's. The transfer id recorded when the
 * transfer was sent is the strongest evidence. Before one is recorded, the transfer's own
 * reference — as the gateway's record states it, never as the webhook claims it — has to name
 * this payout; Flutterwave's test mode appends `_PMCKDU_<n>`, which `payoutIdFromReference`
 * allows for. When the gateway's record does not state the reference, a failure is not
 * believed: marking a paid transfer failed would pay the provider twice.
 */
export function transferBelongsToPayout(
  payout: PayoutRecord,
  transferId: string,
  verifiedReference: string | undefined,
  status: "succeeded" | "failed",
): "match" | "mismatch" | "unproven" {
  if (payout.gatewayTransferId) return payout.gatewayTransferId === transferId ? "match" : "mismatch";
  if (verifiedReference) {
    const same = verifiedReference === payout.gatewayReference ||
      payoutIdFromReference(verifiedReference) === payout.id.toLowerCase();
    return same ? "match" : "mismatch";
  }
  return status === "succeeded" ? "match" : "unproven";
}

/**
 * What the event means, after asking the gateway. Returns a short note for the stored event, or
 * undefined when it was acted on cleanly.
 */
async function process(
  deps: WebhookDeps,
  provider: PaymentProvider,
  gateway: string,
  reference: string,
  verification: WebhookVerification,
  eventId: string,
): Promise<string | undefined> {
  // The console provider has no records to verify against, so in development its own signed
  // event stands in. It refuses to run in production, which is what makes this safe.
  const trustBody = provider.name === "console";
  switch (verification.kind) {
    case "charge.succeeded":
    case "charge.failed": {
      // A webhook says what happened; this asks whether it really did. The amounts posted are the
      // ones the gateway reports on verification, never the ones in the webhook body. It asks
      // about the transaction the webhook names: a declined card and the retry that paid share
      // our reference, and the answer has to be about this one (audit A.4).
      const checked = await provider.verifyCharge(reference, AbortSignal.timeout(8000), verification.externalId);
      if (!checked.ok) {
        const note = `verify_failed:${checked.reason ?? "unknown"}`;
        deps.log("warn", "payments.webhook.verify_failed", { gateway, event_id: eventId, reason: checked.reason });
        // Money that was reported as paid is asked about until there is an answer: the event stays
        // open, and the gateway sends it again. Nobody else asks about this transaction. The
        // reconcile pass asks by our reference, and never about a payment that is already held, so
        // a second payment on the same page (ADR-0068) would be lost without a trace. A decline
        // needs no second look, and a transaction that is not ours stays that way.
        if (verification.kind === "charge.succeeded" && checked.reason !== "reference_mismatch") {
          throw new Error(note);
        }
        return note;
      }
      const amountMinor = checked.amountMinor ?? (trustBody ? verification.amountMinor : undefined);
      const currency = checked.currency ?? (trustBody ? verification.currency : undefined);
      const feeMinor = checked.feeMinor ?? (trustBody ? verification.feeMinor : undefined) ?? 0;
      if (checked.settled && amountMinor !== undefined && currency) {
        const result = await deps.capturePayment(
          gateway,
          reference,
          amountMinor,
          currency,
          feeMinor,
          checked.chargeId ?? verification.externalId,
        );
        await noteOvercharge(deps, gateway, reference, checked, currency, eventId);
        if (result.startsWith("exception:")) {
          deps.log("warn", "payments.webhook.capture_exception", { gateway, event_id: eventId, result });
          return result;
        }
        // Paid after its attempt had ended, with the job no longer waiting for it: the database
        // has queued the refund. Worth a line, and a note on the stored event.
        if (result === "refunded" || result === "already_refunded") {
          deps.log("warn", "payments.webhook.paid_after_close", { gateway, event_id: eventId, result });
          return result;
        }
        return undefined;
      }
      if (checked.failed) {
        await deps.failPayment(gateway, reference, "gateway_declined");
        return undefined;
      }
      // Neither paid nor failed on the gateway's side, whatever the webhook said. Money that was
      // reported as paid stays open here too, for the reason given above.
      if (verification.kind === "charge.succeeded") {
        deps.log("warn", "payments.webhook.not_final", { gateway, event_id: eventId });
        throw new Error("not_final");
      }
      return "not_final";
    }
    case "transfer.succeeded":
    case "transfer.failed": {
      const payout = await deps.findPayout(gateway, reference);
      // A transfer we did not make (one sent from the dashboard by hand) is not ours to record.
      if (!payout) {
        deps.log("info", "payments.webhook.transfer_not_ours", { gateway, event_id: eventId });
        return "not_ours";
      }
      if (trustBody) {
        const claimed = verification.kind === "transfer.succeeded" ? "succeeded" : "failed";
        await deps.recordPayoutResult(
          payout.id,
          gateway,
          reference,
          claimed,
          claimed === "succeeded" ? verification.feeMinor ?? 0 : 0,
          claimed === "failed" ? (verification.reason ?? "transfer_failed") : undefined,
        );
        return undefined;
      }
      // The same rule for money going out: ask about the transfer by its own id before believing
      // a webhook about it. An event that names no transfer cannot be asked about, so it is
      // stored and left to the reconcile pass.
      if (!verification.externalId) {
        deps.log("warn", "payments.webhook.transfer_unverifiable", { gateway, event_id: eventId });
        return "unverifiable";
      }
      const checked = await provider.verifyTransfer(verification.externalId, AbortSignal.timeout(8000));
      if (!checked.ok) {
        deps.log("warn", "payments.webhook.verify_failed", { gateway, event_id: eventId, reason: checked.reason });
        return `verify_failed:${checked.reason ?? "unknown"}`;
      }
      if (checked.status !== "succeeded" && checked.status !== "failed") return "not_final";
      const status = checked.status;
      const belongs = transferBelongsToPayout(payout, verification.externalId, checked.reference, status);
      if (belongs !== "match") {
        // A real transfer, but not shown to be this payout's: recorded on the event, never on
        // the payout. The reconcile pass asks about the payout's own transfer.
        deps.log("warn", "payments.webhook.transfer_not_this_payout", {
          gateway,
          event_id: eventId,
          result: belongs,
        });
        return `transfer_${belongs}`;
      }
      await deps.recordPayoutResult(
        payout.id,
        gateway,
        checked.reference ?? reference,
        status,
        status === "succeeded" ? (checked.feeMinor ?? verification.feeMinor ?? 0) : 0,
        status === "failed" ? (checked.reason ?? verification.reason ?? "transfer_failed") : undefined,
      );
      return undefined;
    }
    case "transfer.reversed":
    case "chargeback": {
      // No gateway we integrate reports either through this path in a form we can verify, so only
      // the development provider's own events are acted on.
      if (!trustBody) {
        deps.log("warn", "payments.webhook.unverifiable_kind", { gateway, event_id: eventId, kind: verification.kind });
        return "unverifiable";
      }
      if (verification.kind === "chargeback") {
        await deps.recordChargeback(gateway, reference, verification.feeMinor ?? 0);
        return undefined;
      }
      const payout = await deps.findPayout(gateway, reference);
      if (!payout) return "not_ours";
      await deps.recordPayoutResult(payout.id, gateway, reference, "reversed", 0, verification.reason);
      return undefined;
    }
    default:
      // Recorded, not acted on. An event we do not understand is not an error.
      deps.log("info", "payments.webhook.ignored", { gateway, event_id: eventId, kind: verification.kind });
      return "ignored";
  }
}

/**
 * A charge that took more from the card than the price goes to finance as an exception. It is a
 * side note to the capture: a failure here is logged and never fails the webhook.
 */
async function noteOvercharge(
  deps: WebhookDeps,
  gateway: string,
  reference: string,
  checked: ChargeVerification,
  currency: string,
  eventId: string,
): Promise<void> {
  if (!deps.recordOvercharge || checked.chargedMinor === undefined || checked.amountMinor === undefined) return;
  if (checked.chargedMinor <= checked.amountMinor) return;
  try {
    if (await deps.recordOvercharge(gateway, reference, checked.chargedMinor, currency, checked.chargeId)) {
      deps.log("warn", "payments.webhook.customer_overcharged", { gateway, event_id: eventId });
    }
  } catch (e) {
    deps.log("error", "payments.webhook.overcharge_record_failed", {
      gateway,
      event_id: eventId,
      error_name: e instanceof Error ? e.name : typeof e,
    });
  }
}
