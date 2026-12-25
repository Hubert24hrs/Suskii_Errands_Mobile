import { type PaymentProvider, payoutReference } from "../_shared/payments/provider.ts";
import { checkoutOptions, type CountryPaymentRoute, providersFor, routeFor } from "../_shared/payments/routing.ts";

// The outbox, drained. Four events need somebody to call a gateway:
//
//   payment.requested             → create a checkout, write the reference back
//   payout.requested              → create a transfer, write the reference and transfer id back
//   payout_account.registered     → name enquiry, write the answer back
//   refund.requested              → reverse a charge, write the answer back
//
// Then a reconcile pass: payments still pending and transfers not yet final are asked about
// again, because a webhook can be lost and the money cannot wait for one (ADR-0034).
//
// Nothing here decides anything about money. It takes an event, calls a provider, and hands the
// answer to a database function that does the deciding — which is why a worker that dies halfway
// loses a call, never a posting.
//
// **An event is claimed, not read.** Two workers polling the same table would otherwise both see
// the same row and both charge somebody; `gateway_claim_outbox` uses `FOR UPDATE SKIP LOCKED`.

export interface ClaimedEvent {
  id: number;
  aggregate: string;
  aggregate_id: string;
  event_type: string;
  payload: Record<string, unknown>;
  attempts: number;
}

/** An account number, decrypted by the caller. The worker's KMS key, not the adapter's business. */
export interface PayoutTarget {
  rail: "bank" | "mobile_money";
  institutionCode: string;
  accountNumber: string;
  holderName: string;
  countryCode: string;
}

export interface WorkerDeps {
  providers: ReadonlyMap<string, PaymentProvider>;
  routes(): Promise<CountryPaymentRoute[]>;
  claim(aggregates: string[], limit: number): Promise<ClaimedEvent[]>;
  complete(id: number): Promise<void>;
  fail(id: number, reasonKey: string, retry: boolean): Promise<void>;
  /**
   * Puts an event off without using up one of its tries: nothing was sent, and it comes back after
   * that many minutes. The database gives a refund up after five days, and refuses a payout that an
   * earlier try may have sent.
   */
  defer?(id: number, reasonKey: string, waitMinutes: number): Promise<void>;
  recordCheckout(
    paymentId: string,
    gateway: string,
    reference: string,
    checkoutUrl: string,
  ): Promise<void>;
  recordPayoutResult(
    payoutId: string,
    status: "submitted" | "pending",
    gateway: string,
    reference: string,
  ): Promise<void>;
  recordAccountVerification(
    accountId: string,
    verified: boolean,
    holderName?: string,
    nameCheck?: "matched" | "not_available" | "failed",
  ): Promise<void>;
  /** Who is paying and for how long the attempt lives; the email is the gateway's receipt address. */
  checkoutContext?(paymentId: string): Promise<
    { email?: string; name?: string; expiresAt?: string; pending?: boolean; hasCheckout?: boolean } | null
  >;
  recordTransferId?(payoutId: string, transferId: string): Promise<void>;
  reconcileCandidates?(limit: number): Promise<ReconcileCandidate[]>;
  markReconciled?(kind: "payment" | "payout", id: string): Promise<void>;
  capturePayment?(
    gateway: string,
    reference: string,
    amountMinor: number,
    currency: string,
    feeMinor: number,
    chargeId?: string,
  ): Promise<string>;
  failPayment?(gateway: string, reference: string, reasonKey: string): Promise<void>;
  /** As the webhook's: a charge that took more than the price, recorded for finance. */
  recordOvercharge?(
    gateway: string,
    reference: string,
    chargedMinor: number,
    currency: string,
    chargeId?: string,
  ): Promise<boolean>;
  recordPayoutFinal?(
    payoutId: string,
    status: "succeeded" | "failed",
    gateway: string,
    feeMinor: number,
    reasonKey?: string,
  ): Promise<void>;
  recordRefundResult(
    refundId: string,
    succeeded: boolean,
    reference: string,
    reasonKey?: string,
  ): Promise<void>;
  /** A refund whose outcome is unknown: recorded as a payment exception, left `pending`. */
  holdRefund?(refundId: string, reasonKey: string): Promise<void>;
  /** Records that a refund is about to be sent: "send", "hold" (sent before, answer lost) or "done". */
  beginRefund?(refundId: string): Promise<"send" | "hold" | "done">;
  /** Forgets an attempt that never left our side, so the retry may send. */
  refundUnsent?(refundId: string): Promise<void>;
  /** The charge a refund reverses, and the country that routes it. */
  resolveRefund?(
    refundId: string,
  ): Promise<
    { gatewayReference: string; countryCode: string; gateway: string; chargeId?: string } | null
  >;
  /** Opens the account a payout goes to (`gateway_payout_target`, audited in the database). */
  resolvePayoutTarget?(payoutId: string): Promise<PayoutTarget | null>;
  /** Opens a payout account by its own id, for the name enquiry (`gateway_payout_account_target`). */
  resolveAccountTarget?(accountId: string): Promise<PayoutTarget | null>;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

export interface ReconcileCandidate {
  kind: "payment" | "payout";
  id: string;
  gateway: string;
  reference: string;
  external_id: string | null;
  country_code: string;
}

export interface WorkerResult {
  claimed: number;
  completed: number;
  failed: number;
  reconciled?: number;
}

/** Events on the claimed aggregates that are somebody else's to act on, and expected. */
const QUIET_EVENTS: ReadonlySet<string> = new Set([
  "payment.confirmed",
  "payment.failed",
  "payment.expired",
  "payout.result_recorded",
  "payout.succeeded",
  "payout.failed",
  "payout.reversed",
  // The hourly run's note that a job waits, for an account to be added or its hold to end. It tries
  // again by itself.
  "payout.deferred",
  "payout_account.verification_recorded",
  "refund.succeeded",
  // Finance has it on its list of payment problems, unless they failed it themselves.
  "refund.failed",
]);

const TIMEOUT_MS = 10_000;
// A refund waits longer than the relay's own 20 s upstream timeout (services/flw-relay), so a slow
// Flutterwave comes back through the relay as a timeout we can name, rather than us abandoning a
// call the relay is still making. Only refunds: they are the call with no idempotency key.
const REFUND_TIMEOUT_MS = 25_000;

export function createPaymentsWorker(deps: WorkerDeps) {
  return async function run(limit = 25): Promise<WorkerResult> {
    const events = await deps.claim(["payment", "payout"], limit);
    const routes = await deps.routes();
    const balances: Balances = new Map();
    let completed = 0;
    let failed = 0;

    for (const event of events) {
      try {
        const handled = await dispatch(deps, routes, event, balances);
        if (handled === "done") {
          await deps.complete(event.id);
          completed++;
        } else if (handled === "ignored") {
          // Not ours to act on — a notification for somebody else's worker. Marked done so it
          // stops being claimed, rather than retried for ever.
          await deps.complete(event.id);
          completed++;
        } else if (handled.waitMinutes !== undefined && deps.defer) {
          await deps.defer(event.id, handled.reason, handled.waitMinutes);
          failed++;
        } else {
          await deps.fail(event.id, handled.reason, handled.retry);
          failed++;
        }
      } catch (error) {
        deps.log("error", "payments.worker.unhandled", {
          event_id: event.id,
          event_type: event.event_type,
          reason: error instanceof Error ? error.message : "unknown",
        });
        await deps.fail(event.id, "ERR_INTERNAL", true);
        failed++;
      }
    }

    const reconciled = await reconcile(deps, limit);
    return { claimed: events.length, completed, failed, reconciled };
  };
}

/**
 * Asks the gateway about what a webhook should have told us. Each candidate is marked asked
 * whatever the answer, so a gateway that keeps saying "pending" is asked every five minutes and
 * not every minute. A failure on one never stops the rest.
 *
 * Whatever leaves a candidate unchanged is logged, except a checkout nobody has paid yet, which is
 * the normal case. Otherwise a payout the gateway never finishes looks, from the database, the
 * same as one whose lookup keeps failing (audit 2026-12-19, the two payouts still pending).
 */
async function reconcile(deps: WorkerDeps, limit: number): Promise<number> {
  if (!deps.reconcileCandidates || !deps.markReconciled) return 0;
  const candidates = await deps.reconcileCandidates(limit);
  let changed = 0;
  for (const c of candidates) {
    const provider = deps.providers.get(c.gateway);
    const subject = { kind: c.kind, id: c.id, gateway: c.gateway };
    try {
      if (!provider) {
        deps.log("warn", "payments.worker.reconcile_no_provider", subject);
        continue;
      }
      if (c.kind === "payment" && deps.capturePayment && deps.failPayment) {
        const checked = await provider.verifyCharge(c.reference, AbortSignal.timeout(TIMEOUT_MS));
        if (!checked.ok) {
          // Info, and not the payout line: whether Flutterwave answers a checkout nobody has
          // paid with an error is not documented, and if it does, this fires for every abandoned
          // checkout every five minutes. A transfer we created always exists at the gateway.
          deps.log("info", "payments.worker.reconcile_payment_unanswered", {
            ...subject,
            reason: checked.reason ?? "unknown",
          });
        } else if (checked.settled && checked.amountMinor !== undefined && checked.currency) {
          await deps.capturePayment(
            c.gateway,
            c.reference,
            checked.amountMinor,
            checked.currency,
            checked.feeMinor ?? 0,
            checked.chargeId,
          );
          if (
            deps.recordOvercharge && checked.chargedMinor !== undefined &&
            checked.chargedMinor > checked.amountMinor
          ) {
            await deps.recordOvercharge(
              c.gateway,
              c.reference,
              checked.chargedMinor,
              checked.currency,
              checked.chargeId,
            );
          }
          changed++;
        } else if (checked.failed) {
          await deps.failPayment(c.gateway, c.reference, "gateway_declined");
          changed++;
        }
      } else if (c.kind === "payout" && deps.recordPayoutFinal) {
        if (!c.external_id) {
          // The transfer's id never came back (a request that timed out, say), so there is
          // nothing to look up: only the stuck-payout alarm can surface it (ADR-0057).
          deps.log("warn", "payments.worker.reconcile_no_transfer_id", subject);
          continue;
        }
        const checked = await provider.verifyTransfer(c.external_id, AbortSignal.timeout(TIMEOUT_MS));
        if (!checked.ok) {
          deps.log("warn", "payments.worker.reconcile_lookup_failed", {
            ...subject,
            transfer_id: c.external_id,
            reason: checked.reason ?? "unknown",
          });
        } else if (checked.status === "succeeded" || checked.status === "failed") {
          await deps.recordPayoutFinal(
            c.id,
            checked.status,
            c.gateway,
            checked.status === "succeeded" ? checked.feeMinor ?? 0 : 0,
            checked.status === "failed" ? checked.reason ?? "transfer_failed" : undefined,
          );
          changed++;
        } else {
          deps.log("info", "payments.worker.reconcile_not_final", {
            ...subject,
            transfer_id: c.external_id,
            gateway_status: checked.gatewayStatus ?? "unknown",
          });
        }
      }
    } catch (error) {
      deps.log("warn", "payments.worker.reconcile_failed", {
        ...subject,
        reason: error instanceof Error ? error.message : "unknown",
      });
    } finally {
      await deps.markReconciled(c.kind, c.id).catch(() => {});
    }
  }
  return changed;
}

/** `waitMinutes`: nothing was sent, so come back later (`WorkerDeps.defer`). */
type Outcome = "done" | "ignored" | { reason: string; retry: boolean; waitMinutes?: number };

async function dispatch(
  deps: WorkerDeps,
  routes: CountryPaymentRoute[],
  event: ClaimedEvent,
  balances: Balances,
): Promise<Outcome> {
  switch (event.event_type) {
    case "payment.requested":
      return await doCheckout(deps, routes, event);
    case "payout.requested":
      return await doTransfer(deps, routes, event, balances);
    case "payout_account.registered":
      return await doNameEnquiry(deps, routes, event);
    case "refund.requested":
      return await doRefund(deps, routes, event);
    default:
      if (QUIET_EVENTS.has(event.event_type)) return "ignored";
      // Not ours, but it arrived on an aggregate we claim, so say so at a level somebody reads.
      // A refund spent a release being silently completed here (audit T.2).
      deps.log("warn", "payments.worker.unhandled_event", {
        event_id: event.id,
        event_type: event.event_type,
      });
      return "ignored";
  }
}

function pickProvider(
  deps: WorkerDeps,
  routes: CountryPaymentRoute[],
  countryCode: string,
  options: { method?: string; amountMinor?: number; payout?: boolean },
): PaymentProvider | { reason: string } {
  const route = routeFor(countryCode, routes);
  if (!route) return { reason: "ERR_COUNTRY_NOT_SUPPORTED" };
  const names = options.payout && route.payoutProviders.length > 0
    ? route.payoutProviders
    : providersFor(route, options);
  for (const name of names) {
    const provider = deps.providers.get(name);
    if (provider) return provider;
  }
  // A country pack naming a provider nobody has implemented is a configuration mistake, and it
  // should look like one rather than like a gateway outage.
  return { reason: "ERR_NO_PROVIDER_CONFIGURED" };
}

async function doCheckout(
  deps: WorkerDeps,
  routes: CountryPaymentRoute[],
  event: ClaimedEvent,
): Promise<Outcome> {
  const p = event.payload;
  const country = String(p.country_code ?? "");
  const amountMinor = Number(p.amount_minor ?? 0);
  const chosen = pickProvider(deps, routes, country, {
    method: typeof p.method === "string" ? p.method : undefined,
    amountMinor,
  });
  if ("reason" in chosen) return { reason: chosen.reason, retry: false };

  const paymentId = String(p.payment_id ?? event.aggregate_id);
  const context = deps.checkoutContext ? await deps.checkoutContext(paymentId) : null;
  // The app asks `payments-client` for the page as soon as the payment starts, so usually there is
  // one already, and a second would be a second live page for one payment. A payment that is no
  // longer pending needs none: recording one would be refused, and the event retried for nothing.
  if (context && (context.pending === false || context.hasCheckout)) return "ignored";
  const result = await chosen.createCheckout({
    paymentId,
    amountMinor,
    currency: String(p.currency ?? ""),
    countryCode: country,
    method: typeof p.method === "string" ? p.method : undefined,
    reference: `suskii-${paymentId}`,
    customerRef: String(p.payer_id ?? ""),
    customerEmail: context?.email,
    customerName: context?.name,
    sessionMinutes: minutesUntil(context?.expiresAt),
    paymentOptions: checkoutOptions(
      typeof p.method === "string" ? p.method : undefined,
      routeFor(country, routes)?.paymentOptions,
    ),
  }, AbortSignal.timeout(TIMEOUT_MS));

  if (!result.ok || !result.gatewayReference) {
    return { reason: result.reason ?? "ERR_PAYMENT_FAILED", retry: true };
  }
  await deps.recordCheckout(
    String(p.payment_id ?? event.aggregate_id),
    chosen.name,
    result.gatewayReference,
    result.checkoutUrl ?? "",
  );
  deps.log("info", "payments.worker.checkout_created", {
    payment_id: p.payment_id,
    provider: chosen.name,
  });
  return "done";
}

/** Whole minutes left on the attempt. The gateway's page does not keep to them (`sessionMinutes`). */
export function minutesUntil(iso: string | undefined, now = Date.now()): number | undefined {
  if (!iso) return undefined;
  const ms = Date.parse(iso) - now;
  return Number.isFinite(ms) && ms > 0 ? Math.max(Math.floor(ms / 60_000), 1) : undefined;
}

/** Refusals that say the beneficiary account is wrong, so no retry can succeed. */
const DEFINITE_TRANSFER_REFUSALS = new Set(["gateway_account_invalid", "transfer_refused"]);

async function failPayout(deps: WorkerDeps, payoutId: string, gateway: string, reason: string): Promise<Outcome> {
  if (deps.recordPayoutFinal) await deps.recordPayoutFinal(payoutId, "failed", gateway, 0, reason);
  return { reason, retry: false };
}

/** What is left to pay with in this run, by gateway and currency. Null: the gateway did not say. */
type Balances = Map<string, { leftMinor: number; feeMinor: number } | null>;

/** How long a payout waits before the balance is looked at again. */
const BALANCE_WAIT_MINUTES = 15;

/** What a payout would be paid from, asked for once in a run. Not knowing it (null) stops no payout. */
async function balanceFor(
  deps: WorkerDeps,
  routes: CountryPaymentRoute[],
  balances: Balances,
  countryCode: string,
  currency: string,
): Promise<{ leftMinor: number; feeMinor: number } | null> {
  const chosen = pickProvider(deps, routes, countryCode, { payout: true });
  if ("reason" in chosen || !chosen.availableBalance) return null;
  const key = `${chosen.name}:${currency}`;
  const asked = balances.get(key);
  if (asked !== undefined) return asked;
  let reason: string;
  try {
    const answer = await chosen.availableBalance(currency, AbortSignal.timeout(TIMEOUT_MS));
    if (answer.ok) {
      const balance = { leftMinor: answer.availableMinor, feeMinor: answer.highestFeeMinor };
      balances.set(key, balance);
      return balance;
    }
    reason = answer.reason;
  } catch (error) {
    reason = error instanceof Error ? error.message : "unknown";
  }
  deps.log("warn", "payments.worker.balance_unknown", { gateway: chosen.name, currency, reason });
  balances.set(key, null);
  return null;
}

async function doTransfer(
  deps: WorkerDeps,
  routes: CountryPaymentRoute[],
  event: ClaimedEvent,
  balances: Balances,
): Promise<Outcome> {
  const p = event.payload;
  const payoutId = String(p.payout_id ?? event.aggregate_id);
  const amountMinor = Number(p.amount_minor ?? 0);
  const currency = String(p.currency ?? "");

  if (!deps.resolvePayoutTarget) {
    // No way to open the account number, so no transfer. Retryable: it is a deployment concern,
    // and the event should still be waiting when it is fixed.
    return { reason: "ERR_PAYOUT_KEY_UNAVAILABLE", retry: true };
  }

  // With too little to pay it, the payout waits instead of being refused. Before the account is opened,
  // which is written down each time. Only at the first try: after that an earlier one may have been
  // sent, and only sending the same reference again finds out.
  const balance = await balanceFor(deps, routes, balances, String(p.country_code ?? ""), currency);
  if (
    balance && event.attempts === 1 && deps.defer && balance.leftMinor < amountMinor + balance.feeMinor
  ) {
    deps.log("info", "payments.worker.payout_waits", { payout_id: payoutId, currency });
    return { reason: "waiting_for_balance", retry: true, waitMinutes: BALANCE_WAIT_MINUTES };
  }

  let target: PayoutTarget | null;
  try {
    target = await deps.resolvePayoutTarget(payoutId);
  } catch (error) {
    // Finished, or held for staff: the database opens no account for it, and there is nothing to
    // send. Its instruction was left behind by an earlier try, so it is closed.
    if (error instanceof Error && error.message.includes("ERR_ILLEGAL_TRANSITION")) {
      deps.log("warn", "payments.worker.payout_not_sendable", { payout_id: payoutId });
      return "ignored";
    }
    throw error;
  }
  if (!target) return await failPayout(deps, payoutId, "", "ERR_PAYOUT_ACCOUNT_NOT_FOUND");

  const chosen = pickProvider(deps, routes, target.countryCode, { payout: true });
  if ("reason" in chosen) return { reason: chosen.reason, retry: false };

  // Whatever the answer is: one that never comes may still have moved the money.
  if (balance) balance.leftMinor -= amountMinor + balance.feeMinor;
  const result = await chosen.createTransfer({
    payoutId,
    amountMinor,
    currency,
    countryCode: target.countryCode,
    rail: target.rail,
    institutionCode: target.institutionCode,
    accountNumber: target.accountNumber,
    holderName: target.holderName,
    reference: payoutReference(payoutId),
  }, AbortSignal.timeout(TIMEOUT_MS));

  if (!result.ok || !result.gatewayReference) {
    // A refusal about the account itself will not change on retry: fail the payout so the money
    // is available to the provider again, instead of leaving it `requested` for ever (audit
    // 2026-12-14, A.1). Anything else — a timeout, an error on the gateway's side whatever it says,
    // our own setup, a duplicate reference — may mean the transfer exists, so it stays for a retry
    // and a person (RB-04).
    if (!result.unclear && result.reason && DEFINITE_TRANSFER_REFUSALS.has(result.reason)) {
      return await failPayout(deps, payoutId, chosen.name, result.reason);
    }
    // The gateway already has a transfer under this payout's reference: an earlier attempt reached
    // it and the answer was lost. Retrying only repeats the refusal, and failing could pay twice.
    // Record the reference and stop; that transfer's own webhook settles the payout.
    if (result.reason === "gateway_duplicate_reference" && result.gatewayReference) {
      await deps.recordPayoutResult(payoutId, "submitted", chosen.name, result.gatewayReference);
      deps.log("warn", "payments.worker.transfer_duplicate_reference", { payout_id: payoutId });
      return "done";
    }
    // A refusal of the platform's own (its balance, settings, address or key) goes back the same
    // way, and `gateway_fail_outbox` decides: it holds the payout for staff and closes the event,
    // so nothing here has to be trusted not to send it again.
    return { reason: result.reason ?? "ERR_INTERNAL", retry: true };
  }
  if (result.transferId && deps.recordTransferId) await deps.recordTransferId(payoutId, result.transferId);
  // Submitted or pending only. A transfer is not successful because we asked for it — that
  // arrives by webhook, hours later (REPORT §3.1).
  await deps.recordPayoutResult(
    payoutId,
    result.status === "submitted" ? "submitted" : "pending",
    chosen.name,
    result.gatewayReference,
  );
  // Then asked once straight away, so a transfer the gateway finishes at once is final now rather
  // than at the next reconcile (owner, 2026-12-08: withdrawals should arrive immediately). The
  // answer is the gateway's, as in `reconcile`; if asking fails, `reconcile` asks again later.
  if (result.transferId && deps.recordPayoutFinal) {
    try {
      const checked = await chosen.verifyTransfer(result.transferId, AbortSignal.timeout(TIMEOUT_MS));
      if (checked.ok && (checked.status === "succeeded" || checked.status === "failed")) {
        await deps.recordPayoutFinal(
          payoutId,
          checked.status,
          chosen.name,
          checked.status === "succeeded" ? checked.feeMinor ?? 0 : 0,
          checked.status === "failed" ? checked.reason ?? "transfer_failed" : undefined,
        );
      }
    } catch (error) {
      deps.log("warn", "payments.worker.transfer_check_failed", {
        payout_id: payoutId,
        reason: error instanceof Error ? error.message : "unknown",
      });
    }
  }
  return "done";
}

/**
 * Refusals that prove the refund was not made and that can pass: our balance, a setting, our address,
 * our key, too many requests. How many minutes to wait before the next try. The balance fills when
 * customers' payments settle, and the others end when somebody has put them right.
 */
const REFUND_WAIT_MINUTES: ReadonlyMap<string, number> = new Map([
  ["gateway_insufficient_balance", 60],
  ["gateway_not_enabled", 60],
  ["gateway_ip_not_allowed", 60],
  ["gateway_http_401", 60],
  ["gateway_http_429", 10],
]);

/** A refund no gateway can make as things are: failed, which puts it on finance's list. */
async function failRefund(deps: WorkerDeps, refundId: string, reason: string): Promise<Outcome> {
  try {
    await deps.recordRefundResult(refundId, false, "", reason);
  } catch (error) {
    // Not pending any more: somebody has recorded how it ended, and that stands.
    if (!(error instanceof Error && error.message.includes("ERR_REFUND_NOT_FOUND"))) throw error;
    deps.log("warn", "payments.worker.refund_already_ended", { refund_id: refundId, reason });
  }
  return { reason, retry: false };
}

async function doRefund(
  deps: WorkerDeps,
  routes: CountryPaymentRoute[],
  event: ClaimedEvent,
): Promise<Outcome> {
  const p = event.payload;
  const refundId = String(p.refund_id ?? event.aggregate_id);
  const amountMinor = Number(p.amount_minor ?? 0);
  if (amountMinor <= 0) {
    // A refund of nothing is a row somebody should look at, not a call to a gateway.
    return await failRefund(deps, refundId, "ERR_INVALID_AMOUNT");
  }
  if (!deps.resolveRefund) return { reason: "ERR_INTERNAL", retry: true };

  const target = await deps.resolveRefund(refundId);
  // No charge reference means the payment never reached a gateway, so there is nothing to reverse
  // there. Retrying cannot change it; a person has to see why the refund exists.
  if (!target) return await failRefund(deps, refundId, "ERR_REFUND_NOT_FOUND");

  // The charge was taken on a particular gateway and must be reversed on that one; the country
  // route is only a fallback for a refund whose payment predates the gateway column.
  const chosen = deps.providers.get(target.gateway) ??
    pickProvider(deps, routes, target.countryCode, {});
  if ("reason" in chosen) return await failRefund(deps, refundId, chosen.reason);

  // Written down before it is sent: an attempt that died before recording its answer is found
  // here and held for a person, never sent again (audit 2026-12-17, P.1).
  if (deps.beginRefund) {
    let begun: "send" | "hold" | "done";
    try {
      begun = await deps.beginRefund(refundId);
    } catch (error) {
      // The customer's bank has taken the payment back, or finance is deciding whether it has:
      // sending would repay them twice. It waits, unsent, for finance (RB-02). A retry would only
      // hear the same until a person acts (audit 2026-12-19b, A.8).
      if (error instanceof Error && error.message.includes("ERR_CHARGEBACK_NEEDS_REVIEW")) {
        deps.log("warn", "payments.worker.refund_held_for_chargeback", { refund_id: refundId });
        return { reason: "ERR_CHARGEBACK_NEEDS_REVIEW", retry: false };
      }
      throw error;
    }
    if (begun === "done") return "done";
    if (begun === "hold") {
      await holdUnknownRefund(deps, refundId, "previous_attempt_unanswered");
      return { reason: "refund_outcome_unknown", retry: false };
    }
  }

  const result = await chosen.createRefund({
    refundId,
    gatewayReference: target.gatewayReference,
    gatewayChargeId: target.chargeId,
    amountMinor,
    currency: String(p.currency ?? ""),
    reasonCode: String(p.reason_code ?? "refund"),
  }, AbortSignal.timeout(REFUND_TIMEOUT_MS));

  // No answer is not a refusal: the gateway may have refunded and the reply was lost. Recording
  // it as failed would let a second refund pay the customer twice (audit 2026-12-14, A.3), and so
  // would sending it again, because a refund carries no idempotency key (audit 2026-12-17, P.1).
  // It is held for a person: the exception fails the health check and RB-02 says what to check. The
  // same goes for an error on the gateway's side, or an answer nobody can read.
  if (
    !result.ok &&
    (result.unclear || result.reason === "gateway_timeout" || result.reason === "gateway_unreachable")
  ) {
    const reason = result.reason ?? "gateway_unreachable";
    if (!deps.holdRefund) return { reason, retry: true };
    await holdUnknownRefund(deps, refundId, reason);
    return { reason: "refund_outcome_unknown", retry: false };
  }
  // Our relay refused before Flutterwave saw anything (`gateway_relay_*`, e.g. an image older
  // than the refund path): nothing was refunded and nothing was refused, so it waits for the fix
  // rather than being recorded as failed, which nothing would ever retry.
  if (!result.ok && result.reason?.startsWith("gateway_relay_")) {
    await deps.refundUnsent?.(refundId);
    deps.log("warn", "payments.worker.refund_relay_refused", { refund_id: refundId, reason: result.reason });
    return { reason: result.reason, retry: true };
  }
  // Refused for something that can pass, so nothing was sent and the customer is still owed: it
  // waits and is tried again, and the money alarm says that it waits.
  const wait = result.ok ? undefined : REFUND_WAIT_MINUTES.get(result.reason ?? "");
  if (!result.ok && wait !== undefined) {
    await deps.refundUnsent?.(refundId);
    deps.log("warn", "payments.worker.refund_waits", { refund_id: refundId, reason: result.reason });
    return { reason: result.reason ?? "gateway_refused", retry: true, waitMinutes: wait };
  }
  // **Either answer is written back.** A refund the gateway refuses must be recorded as failed,
  // because the platform still owes the money and the books should say so (money-flows 5c);
  // leaving it `pending` is how somebody waits for ever. Failed, it is on finance's list.
  await deps.recordRefundResult(
    refundId,
    result.ok,
    result.gatewayReference ?? "",
    result.ok ? undefined : (result.reason ?? "gateway_refused"),
  );
  deps.log("info", "payments.worker.refund_recorded", {
    refund_id: refundId,
    succeeded: result.ok,
  });
  return "done";
}

// Never throws: once a refund may have been sent, nothing on this path may hand the event back
// for a retry, which would send it again. If recording the hold fails, the log line and the
// attempt marker are what is left, and the marker still stops a second send.
async function holdUnknownRefund(deps: WorkerDeps, refundId: string, reason: string): Promise<void> {
  try {
    await deps.holdRefund?.(refundId, reason);
  } catch (error) {
    deps.log("error", "payments.worker.refund_hold_failed", { refund_id: refundId, error: String(error) });
  }
  deps.log("error", "payments.worker.refund_outcome_unknown", { refund_id: refundId, reason });
}

async function doNameEnquiry(
  deps: WorkerDeps,
  routes: CountryPaymentRoute[],
  event: ClaimedEvent,
): Promise<Outcome> {
  const p = event.payload;
  const accountId = String(p.payout_account_id ?? event.aggregate_id);

  // The account's own id, not a payout's: this asks about an account nobody has been paid into yet.
  if (!deps.resolveAccountTarget) {
    return { reason: "ERR_PAYOUT_KEY_UNAVAILABLE", retry: true };
  }
  const target = await deps.resolveAccountTarget(accountId);
  if (!target) return { reason: "ERR_PAYOUT_ACCOUNT_NOT_FOUND", retry: false };

  const chosen = pickProvider(deps, routes, target.countryCode, { payout: true });
  if ("reason" in chosen) return { reason: chosen.reason, retry: false };

  const result = await chosen.resolveAccount({
    countryCode: target.countryCode,
    rail: target.rail,
    institutionCode: target.institutionCode,
    accountNumber: target.accountNumber,
  }, AbortSignal.timeout(TIMEOUT_MS));

  // An unreachable gateway is not an answer: try again later rather than tell somebody their
  // account is wrong.
  if (!result.ok && !result.nameCheck) return { reason: result.reason ?? "gateway_unreachable", retry: true };
  // A negative answer is an answer: the account is recorded as unverified and the person is not
  // left waiting for something that already happened. `not_available` (no name enquiry for this
  // country or rail — Rwanda's mobile money) verifies the account and says so.
  await deps.recordAccountVerification(accountId, result.ok, result.holderName, result.nameCheck);
  return "done";
}
