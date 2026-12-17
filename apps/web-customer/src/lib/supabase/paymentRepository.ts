// PaymentRepository over Supabase: `start_payment` creates the attempt
// server-side (status flips arrive via webhook + server-side verify — the
// client only watches); the `payments-client` Edge Function supplies the
// gateway page for card/mobile-money completion (falling back to
// `get_payment_checkout`) and verifies on return (ADR-0034). Before a payment
// exists, `get_payment_quote` says what it would charge (ADR-0040). Mirrors
// packages/suskii_data/lib/src/supabase/supabase_payment_repository.dart.

import { AppError, ErrorCodes } from '@/mocks/errors';
import type {
  Money,
  Payment,
  PaymentMethod,
  PaymentQuote,
  PaymentSession,
  PaymentVerification,
} from '@/mocks/types';
import type { Unsubscribe } from '@/mocks/repos/base';

import { SupabaseGateway, type Row } from './gateway';
import {
  paymentFromRow,
  paymentMethodToWire,
  paymentQuoteFromRow,
  paymentVerificationFromJson,
} from './mappers';

/** Column grants on payments deliberately exclude `checkout_url` — the
 * checkout page only ever comes from `get_payment_checkout`. The last seven
 * are what the charge was made of, which only the payer reads (ADR-0040). */
const paymentColumns =
  'id, request_id, payer_id, gateway, gateway_reference, method, ' +
  'amount_minor, currency, status, expires_at, confirmed_at, ' +
  'failed_reason_key, created_at, kind, discount_minor, job_amount_minor, ' +
  'float_minor, float_surcharge_minor, service_charge_bps, service_charge_minor';

/** A job can have several attempts (failed retries), and a tip or a goods
 * top-up is a payment on the same request too; the latest job payment is
 * the one that matters. */
function latest(rows: Row[]): Row | undefined {
  return rows
    .filter((row) => (row['kind'] ?? 'job') === 'job')
    .sort((a, b) =>
      String(a['created_at']).localeCompare(String(b['created_at'])),
    )
    .at(-1);
}

export class SupabasePaymentRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  async getPaymentForJob(jobId: string): Promise<Payment | undefined> {
    const rows = await this.gateway.selectList('payments', paymentColumns, {
      column: 'request_id',
      value: jobId,
    });
    const row = latest(rows);
    return row === undefined ? undefined : paymentFromRow(row);
  }

  /** Emits the latest payment (or undefined) immediately, then changes. */
  watchPaymentForJob(
    jobId: string,
    onChange: (payment: Payment | undefined) => void,
  ): Unsubscribe {
    return this.gateway.watchRows(
      'payments',
      paymentColumns,
      (rows) => {
        const row = latest(rows);
        onChange(row === undefined ? undefined : paymentFromRow(row));
      },
      {
        column: 'request_id',
        value: jobId,
        filterColumn: 'request_id',
        filterValue: jobId,
        topics: [`request:${jobId}:customer`, `job:${jobId}`],
        everyMs: 10_000,
      },
    );
  }

  /** What a promo code takes off this job, as the server computes it. */
  async previewPromo(options: { jobId: string; code: string }): Promise<Money> {
    const rows = (await this.gateway.rpc('preview_promo', {
      p_code: options.code.trim(),
      p_request_id: options.jobId,
    })) as Row[];
    if (rows.length === 0) throw new AppError(ErrorCodes.promoInvalid);
    return {
      amountMinor: SupabaseGateway.asMinorUnits(rows[0]['discount_minor']),
      currency: String(rows[0]['currency']),
    };
  }

  /**
   * What paying would charge right now, line by line (`get_payment_quote`):
   * the price, any promo discount, the service charge, the goods money and
   * the total. Read-only, so no idempotency key. A promo code is checked
   * exactly as `start_payment` checks it, so a bad one fails here first.
   */
  async getPaymentQuote(options: { jobId: string; promoCode?: string }): Promise<PaymentQuote> {
    const code = options.promoCode?.trim();
    const rows = (await this.gateway.rpc('get_payment_quote', {
      p_request_id: options.jobId,
      p_promo_code: code ? code : null,
    })) as Row[];
    if (rows.length === 0) throw new AppError(ErrorCodes.jobNotFound);
    return paymentQuoteFromRow(rows[0]);
  }

  async initializePayment(options: {
    jobId: string;
    method: PaymentMethod;
    idempotencyKey: string;
    promoCode?: string;
  }): Promise<PaymentSession> {
    const code = options.promoCode?.trim();
    const rows = (await this.gateway.rpc('start_payment', {
      p_idempotency_key: options.idempotencyKey,
      p_request_id: options.jobId,
      p_method: paymentMethodToWire(options.method),
      p_promo_code: code ? code : null,
    })) as Row[];
    const paymentId = SupabaseGateway.asId(rows[0]['payment_id']);
    const paymentRow = await this.gateway.selectSingle(
      'payments',
      paymentColumns,
      'id',
      paymentId,
    );
    if (paymentRow === null) {
      // The RPC created the attempt; an unreadable row is a server problem.
      throw new AppError(ErrorCodes.unknown);
    }
    // Every method completes on the gateway's own page: Flutterwave's hosted
    // checkout takes card, bank transfer, USSD and mobile money, so there are
    // no in-app instructions to wait for (CR-20260923-02).
    let checkoutUrl: string | undefined;
    try {
      checkoutUrl = await this.getCheckoutUrl({ paymentId, jobId: options.jobId });
    } catch (error) {
      // The payment exists either way; the screen offers to open the page
      // again, and the payment watch keeps going.
      if (!(error instanceof AppError)) throw error;
    }
    return { payment: paymentFromRow(paymentRow), checkoutUrl };
  }

  /**
   * `payments-client` `checkout` creates the gateway session now and returns
   * its page, where the worker would write it only on its next run. If the
   * function cannot answer, `get_payment_checkout` may still have a page the
   * worker wrote; if neither has one the screen keeps waiting on the watch.
   */
  async getCheckoutUrl(options: { paymentId: string; jobId: string }): Promise<string | undefined> {
    try {
      const body = await this.gateway.invokeFunction('payments-client', {
        action: 'checkout',
        payment_id: options.paymentId,
      });
      const url = body['checkout_url'];
      if (typeof url === 'string' && url !== '') return url;
    } catch (error) {
      // Not pending any more, or expired: there is no page to open, and the
      // fallback would only say the same thing.
      if (
        error instanceof AppError &&
        (error.code === ErrorCodes.invalidState ||
          error.code === ErrorCodes.illegalTransition ||
          error.code === ErrorCodes.paymentTtlExpired ||
          error.code === ErrorCodes.paymentNotFound)
      ) {
        throw error;
      }
    }
    const checkout = (await this.gateway.rpc('get_payment_checkout', {
      p_request_id: options.jobId,
    })) as Row[];
    // The request's latest payment of any kind: a float top-up or a tip can
    // be newer than the payment asked about, and its page is not this one.
    const latest = checkout[0];
    if (latest === undefined || latest['payment_id'] == null) return undefined;
    if (SupabaseGateway.asId(latest['payment_id']) !== options.paymentId) return undefined;
    return (latest['checkout_url'] as string | null) ?? undefined;
  }

  /**
   * "I'm back from the payment page": the server asks the gateway now instead
   * of waiting for the webhook. Throttled server-side, so calling it on every
   * return is safe. The client still only watches the result.
   */
  async verifyPayment(paymentId: string): Promise<PaymentVerification> {
    const body = await this.gateway.invokeFunction('payments-client', {
      action: 'verify',
      payment_id: paymentId,
    });
    return paymentVerificationFromJson(body);
  }
}
