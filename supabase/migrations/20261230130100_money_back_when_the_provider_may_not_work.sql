-- Money that arrives for a provider who may not work any more goes back at once instead of after
-- the payment's half hour. The assignment refuses such a provider, so the errand cannot take the
-- money. The attempt now ends with the gateway's first message, and the money is returned in the
-- same step, the way it is for an attempt that had already ended: the same entries (money-flows
-- 5d), the same refund and the same notice.
--
-- A message that does not name its charge cannot be refunded, so it goes to finance. When a later
-- one is refunded, that case closes by itself. It now does so as well when the errand takes the
-- money after all, because the provider may work again by then.

-- -----------------------------------------------------------------------------------------------
-- capture_payment, replaced whole: an errand's payment that only the provider's standing stops
-- ends as `failed`, and the branch for failed attempts gives the money back. An ended attempt that
-- pays for the errand after all closes finance's case about it. Otherwise the 20261219170000
-- definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.capture_payment(
  p_gateway text, p_reference text, p_amount_minor bigint, p_currency char(3),
  p_fee_minor bigint, p_charge_id text)
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
  v_request public.requests%ROWTYPE;
  v_job     public.jobs%ROWTYPE;
  v_fee     bigint;
  v_entries jsonb;
  v_refused boolean := false;
BEGIN
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.gateway = p_gateway AND p.gateway_reference = p_reference FOR UPDATE;
  IF NOT FOUND THEN
    PERFORM private.record_payment_exception(NULL, p_gateway, p_reference, 'unknown_reference',
      p_amount_minor, p_currency, jsonb_build_object('charge_id', p_charge_id));
    RETURN 'exception:unknown_reference';
  END IF;

  IF p_charge_id IS NOT NULL AND v_payment.gateway_charge_id IS NULL THEN
    UPDATE public.payments p SET gateway_charge_id = p_charge_id WHERE p.id = v_payment.id;
  END IF;
  IF v_payment.status = 'held' THEN
    -- The same charge again is a retry. A different successful charge on a payment that is already
    -- held is a second payment for one job (two paid tries on one checkout, say): only a person
    -- can tell which to give back, but it must not pass without anybody seeing it.
    IF p_charge_id IS NOT NULL AND v_payment.gateway_charge_id IS NOT NULL
       AND p_charge_id <> v_payment.gateway_charge_id THEN
      PERFORM private.record_payment_exception(v_payment.id, p_gateway, p_reference,
        'late_capture', p_amount_minor, upper(p_currency),
        jsonb_build_object('status', v_payment.status, 'charge_id', p_charge_id,
                           'recorded_charge_id', v_payment.gateway_charge_id));
      RETURN 'exception:late_capture';
    END IF;
    RETURN 'already_held';
  END IF;
  IF upper(p_currency) <> v_payment.currency THEN
    PERFORM private.record_payment_exception(v_payment.id, p_gateway, p_reference,
      'currency_mismatch', p_amount_minor, upper(p_currency),
      jsonb_build_object('expected', v_payment.currency));
    RETURN 'exception:currency_mismatch';
  END IF;
  -- Less than we asked for is never a payment. More is money to give back: Flutterwave's own
  -- guidance is to give value and refund the excess, but an overpayment here is rare enough that a
  -- person decides, rather than code that refunds automatically.
  IF p_amount_minor <> v_payment.amount_minor THEN
    PERFORM private.record_payment_exception(v_payment.id, p_gateway, p_reference,
      'amount_mismatch', p_amount_minor, v_payment.currency,
      jsonb_build_object('expected', v_payment.amount_minor));
    RETURN 'exception:amount_mismatch';
  END IF;
  -- The bank has already taken this payment back: a chargeback was booked on it, or one was sent
  -- to finance. Funding the job with it, or refunding it, would repay the customer twice, so a
  -- person decides (audit 2026-12-19).
  IF EXISTS (SELECT 1 FROM public.payment_exceptions e
             WHERE e.payment_id = v_payment.id AND e.kind = 'chargeback_needs_review')
     OR EXISTS (SELECT 1 FROM ledger.transactions t
                WHERE t.kind = 'chargeback'
                  AND t.idempotency_key = 'chargeback:' || v_payment.id::text) THEN
    PERFORM private.record_payment_exception(v_payment.id, p_gateway, p_reference,
      'late_capture', p_amount_minor, v_payment.currency,
      jsonb_build_object('status', v_payment.status, 'reason', 'charged_back'));
    RETURN 'exception:late_capture';
  END IF;

  IF v_payment.status = 'pending' AND v_payment.kind = 'job' THEN
    -- Locked before the block, which would let go of its locks when it is undone, and in the order
    -- `start_payment` and the branch below take them.
    SELECT * INTO v_request FROM public.requests r
    WHERE r.id = v_payment.request_id FOR UPDATE;
    PERFORM 1 FROM public.jobs j WHERE j.request_id = v_payment.request_id FOR UPDATE;
    BEGIN
      PERFORM private.confirm_payment(p_gateway, p_reference, p_amount_minor, p_fee_minor);
      RETURN 'held';
    EXCEPTION WHEN raise_exception THEN
      -- Only the assignment's two answers about the provider. Anything else is a fault, and the
      -- gateway's message has to come again.
      IF SQLERRM NOT IN ('ERR_PROVIDER_NOT_VERIFIED', 'ERR_PROVIDER_SUSPENDED') THEN
        RAISE;
      END IF;
    END;

    -- Whoever was to do this errand may not work now. Everything above is undone with the block, so
    -- the attempt ends here, its promo goes back with it (`payments_release_promo`), the errand can
    -- be cancelled or paid again, and the money is returned below. One reason for both answers: the
    -- customer can read it.
    UPDATE public.payments p SET status = 'failed', failed_reason_key = 'provider_unavailable'
    WHERE p.id = v_payment.id;
    IF v_request.status = 'payment_pending' THEN
      PERFORM private.job_transition(v_payment.request_id, 'payment_pending', 'agreed', NULL,
        'system', 'provider_unavailable');
    END IF;
    PERFORM private.emit_event('payment', v_payment.id::text, 'payment.failed',
      jsonb_build_object('payment_id', v_payment.id, 'request_id', v_payment.request_id,
                         'reason_key', 'provider_unavailable'));
    v_payment.status := 'failed';
    v_refused := true;
  END IF;

  IF v_payment.status = 'failed' THEN
    -- A refund reverses the one charge the payment names. A second success on the same attempt,
    -- or one that is not the charge already recorded, is for a person: an automatic refund of it
    -- would reverse the wrong transaction or pay the customer back twice.
    IF p_charge_id IS NOT NULL AND v_payment.gateway_charge_id IS NOT NULL
       AND p_charge_id <> v_payment.gateway_charge_id THEN
      PERFORM private.record_payment_exception(v_payment.id, p_gateway, p_reference,
        'late_capture', p_amount_minor, v_payment.currency,
        jsonb_build_object('status', v_payment.status, 'charge_id', p_charge_id,
                           'recorded_charge_id', v_payment.gateway_charge_id));
      RETURN 'exception:late_capture';
    END IF;
    IF EXISTS (SELECT 1 FROM public.refunds f WHERE f.payment_id = v_payment.id) THEN
      RETURN 'already_refunded';
    END IF;

    IF v_payment.kind = 'job' AND v_payment.discount_minor = 0 AND NOT v_refused THEN
      SELECT * INTO v_request FROM public.requests r
      WHERE r.id = v_payment.request_id FOR UPDATE;
      SELECT * INTO v_job FROM public.jobs j
      WHERE j.request_id = v_payment.request_id FOR UPDATE;
      IF v_request.status = 'agreed' AND v_job.request_id IS NOT NULL
         AND NOT coalesce(v_job.direct_payment, false)
         AND v_payment.payer_id = v_request.customer_id
         AND v_payment.currency = v_job.currency
         AND v_payment.job_amount_minor = v_job.agreed_amount_minor
         AND v_payment.float_minor = coalesce(v_request.item_float_minor, 0)
         AND NOT EXISTS (SELECT 1 FROM public.payments p
                         WHERE p.request_id = v_payment.request_id AND p.kind = 'job'
                           AND p.id <> v_payment.id
                           AND p.status IN ('pending', 'held', 'refunded', 'partially_refunded'))
      THEN
        BEGIN
          UPDATE public.payments p SET status = 'pending', failed_reason_key = NULL
          WHERE p.id = v_payment.id;
          PERFORM private.job_transition(v_payment.request_id, 'agreed', 'payment_pending', NULL,
            'system', 'payment_paid_after_failure');
          PERFORM private.confirm_payment(p_gateway, p_reference, p_amount_minor, p_fee_minor);
          -- As for a refund below: a report without a charge id went to finance, and this answers
          -- it. The money is booked now, so there is nothing left to return.
          UPDATE public.payment_exceptions e
          SET resolved_at = now(),
              resolution = 'Used for the errand after all, so nothing goes back to the customer.'
          WHERE e.payment_id = v_payment.id AND e.kind = 'late_capture' AND e.resolved_at IS NULL
            AND e.detail ->> 'reason' = 'charge_id_unknown';
          RETURN 'held';
        EXCEPTION WHEN raise_exception THEN
          -- The job cannot take the money now (its provider has been suspended since, say). The
          -- revival is undone with the block, and the money goes back below.
          NULL;
        END;
      END IF;
    END IF;

    -- A gateway refund names the charge it reverses. Without one the refund could only fail, and
    -- its row would then answer every later report of this success with `already_refunded`. So
    -- finance hears of it now, and a later report that does carry the charge id refunds as usual.
    IF coalesce(p_charge_id, v_payment.gateway_charge_id) IS NULL THEN
      PERFORM private.record_payment_exception(v_payment.id, p_gateway, p_reference,
        'late_capture', p_amount_minor, v_payment.currency,
        jsonb_build_object('status', v_payment.status, 'reason', 'charge_id_unknown'));
      RETURN 'exception:late_capture';
    END IF;

    -- The gateway holds the money less its fee, the fee is spent, and the customer is owed all of
    -- it. `execute_refund` settles `refunds_payable` when the gateway confirms the refund.
    v_fee := greatest(coalesce(p_fee_minor, 0), 0);
    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_pending',
                         'amount_minor', p_amount_minor - v_fee),
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'refunds_payable',
                         'amount_minor', -p_amount_minor));
    IF v_fee > 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                           'amount_minor', v_fee));
    END IF;
    PERFORM ledger.post('refund', v_payment.currency, 'paid_after_close:' || v_payment.id::text,
      v_entries, v_payment.request_id, NULL);

    -- The attempt stays `failed`: it never funded anything, and a `refunded` attempt would count
    -- as money taken for the job, in the finance summary and in the promo release.
    UPDATE public.payments p SET fee_minor = v_fee WHERE p.id = v_payment.id;
    -- An earlier report of this success without a charge id went to finance. It is answered now,
    -- and leaving it open would invite somebody to return the same money by hand.
    UPDATE public.payment_exceptions e
    SET resolved_at = now(),
        resolution = 'Refunded automatically once the gateway named the charge (paid_after_close).'
    WHERE e.payment_id = v_payment.id AND e.kind = 'late_capture' AND e.resolved_at IS NULL
      AND e.detail ->> 'reason' = 'charge_id_unknown';
    INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code)
    VALUES (v_payment.id, v_payment.request_id, p_amount_minor, v_payment.currency,
            'paid_after_close');
    PERFORM private.notify(v_payment.payer_id, 'system',
      'notification.payment.refunded.title', 'notification.payment.refunded.body',
      jsonb_build_object('request_id', v_payment.request_id, 'amount_minor', p_amount_minor,
                         'currency', v_payment.currency, 'reason_key', 'paid_after_close'),
      '/requests/' || v_payment.request_id::text);
    RETURN 'refunded';
  END IF;

  IF v_payment.status <> 'pending' THEN
    -- Paid again after the attempt was held and refunded: what that means is finance's (RB-03).
    PERFORM private.record_payment_exception(v_payment.id, p_gateway, p_reference,
      'late_capture', p_amount_minor, v_payment.currency,
      jsonb_build_object('status', v_payment.status));
    RETURN 'exception:late_capture';
  END IF;

  PERFORM private.confirm_payment(p_gateway, p_reference, p_amount_minor, p_fee_minor);
  RETURN 'held';
END $$;

REVOKE ALL ON FUNCTION private.capture_payment(text, text, bigint, char, bigint, text)
  FROM PUBLIC, anon, authenticated;
