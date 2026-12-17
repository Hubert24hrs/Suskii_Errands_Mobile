import {
  type ChargeVerification,
  type PaymentProvider,
  sha256Hex,
  type WebhookVerification,
} from "../_shared/payments/provider.ts";

// The gateway's side of the conversation. The spec's rule, in order: verify the signature, store
// the raw event, de-duplicate on the gateway's own event id, then verify server-side before any
// ledger movement. Nothing here computes money; it calls the database functions that do.
//
// **Always 200, except when we genuinely failed.** A gateway retries anything that is not 2xx,
// and retrying is right for an outage and wrong for a forged event — so a bad signature is
// recorded and acknowledged, and only an error on our side asks for a retry.

export interface WebhookDeps {
  providers: ReadonlyMap<string, PaymentProvider>;
  /** Stores the raw event. Returns null when this event id has already been seen. */
  ingest(
    gateway: string,
    eventId: string,
    signatureValid: boolean,
    payload: unknown,
  ): Promise<number | null>;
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
  recordPayoutResult(
    gateway: string,
    reference: string,
    status: "succeeded" | "failed" | "reversed",
    feeMinor: number,
    reasonKey?: string,
  ): Promise<void>;
  recordChargeback(gateway: string, reference: string, feeMinor: number): Promise<void>;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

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

    // The raw body, once. Signatures are over bytes, not over a re-serialised object.
    const raw = await req.text();
    const verification = await provider.verifyWebhook(raw, req.headers);

    // A forged event has no id we can trust — the provider stops at the signature and never
    // parses the body. It still has to be stored, because somebody posting forged events at us is
    // exactly the thing worth having a record of, so it is keyed by a hash of its own body. That
    // also de-duplicates a flood of identical forgeries.
    const eventId = verification.eventId ?? `sha256:${await sha256Hex(raw)}`;

    let payload: unknown = null;
    try {
      payload = JSON.parse(raw);
    } catch {
      payload = { unparsed: true };
    }

    const rowId = await deps.ingest(gateway, eventId, verification.valid, payload);
    if (rowId === null) {
      // The gateway is retrying, not telling us something new.
      deps.log("info", "payments.webhook.duplicate", { gateway, event_id: eventId });
      return new Response("ok", { status: 200 });
    }

    if (!verification.valid) {
      // Stored as evidence and acknowledged: retrying a forged event helps nobody.
      deps.log("warn", "payments.webhook.signature_invalid", { gateway, event_id: eventId });
      return new Response("ok", { status: 200 });
    }

    // Valid, but the provider could not name the event. Stored; not acted on, because an event we
    // cannot de-duplicate by its own id could be processed twice.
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
      // Our side failed. This is the one case where a retry is the right answer, and the event is
      // left unprocessed so the retry is handed back rather than dropped as a duplicate.
      deps.log("error", "payments.webhook.processing_failed", {
        gateway,
        event_id: eventId,
        reason: error instanceof Error ? error.message : "unknown",
      });
      return new Response("processing failed", { status: 500 });
    }

    return new Response("ok", { status: 200 });
  };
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
  switch (verification.kind) {
    case "charge.succeeded":
    case "charge.failed": {
      // A webhook says what happened; this asks whether it really did. The amounts posted are the
      // ones the gateway reports on verification, never the ones in the webhook body. It asks
      // about the transaction the webhook names: a declined card and the retry that paid share
      // our reference, and the answer has to be about this one (audit A.4).
      const checked = await provider.verifyCharge(reference, AbortSignal.timeout(8000), verification.externalId);
      if (!checked.ok) {
        // The gateway could not be asked. The reconcile pass asks again within five minutes.
        deps.log("warn", "payments.webhook.verify_failed", { gateway, event_id: eventId, reason: checked.reason });
        return `verify_failed:${checked.reason ?? "unknown"}`;
      }
      // The console provider has no records to verify against, so in development its own webhook
      // body stands in. It refuses to run in production, which is what makes this safe.
      const trustBody = provider.name === "console";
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
      // Still pending on the gateway's side, whatever the webhook said.
      return "not_final";
    }
    case "transfer.succeeded":
    case "transfer.failed": {
      // The same rule for money going out: ask about the transfer by its own id before believing
      // a webhook about it.
      let status: "succeeded" | "failed" = verification.kind === "transfer.succeeded" ? "succeeded" : "failed";
      let feeMinor = verification.feeMinor ?? 0;
      if (verification.externalId) {
        const checked = await provider.verifyTransfer(verification.externalId, AbortSignal.timeout(8000));
        if (!checked.ok) {
          deps.log("warn", "payments.webhook.verify_failed", { gateway, event_id: eventId, reason: checked.reason });
          return `verify_failed:${checked.reason ?? "unknown"}`;
        }
        if (checked.status !== "succeeded" && checked.status !== "failed") return "not_final";
        status = checked.status;
        feeMinor = checked.feeMinor ?? feeMinor;
      }
      await deps.recordPayoutResult(
        gateway,
        reference,
        status,
        status === "succeeded" ? feeMinor : 0,
        status === "failed" ? (verification.reason ?? "transfer_failed") : undefined,
      );
      return undefined;
    }
    case "transfer.reversed":
      await deps.recordPayoutResult(gateway, reference, "reversed", 0, verification.reason);
      return undefined;
    case "chargeback":
      await deps.recordChargeback(gateway, reference, verification.feeMinor ?? 0);
      return undefined;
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
      error: e instanceof Error ? e.message : String(e),
    });
  }
}
