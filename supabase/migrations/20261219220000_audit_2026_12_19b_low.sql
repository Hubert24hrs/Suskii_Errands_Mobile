-- Audit 2026-12-19b (docs/audit/AUDIT-2026-12-19b.md): A.6 to A.9, filed as Low and fixed here.
--
-- A.8 `gateway_refund_begin` (20261217150000) refuses to send a refund while a chargeback on its
--     payment waits for finance, or once one is booked on it: the customer's bank has repaid them,
--     and the refund would repay them twice. It raises rather than answering something new,
--     because the deployed worker reads any answer it does not know as "done" and would drop the
--     refund without a word. Resolving the review releases it.
-- A.6 `private.record_payment_exception` (20261205120000) kept the first report of an exception and
--     dropped later ones. A later report with a different `reason` now replaces the detail,
--     keeping the old reason, and opens the row again if finance had resolved it. A report that
--     differs only in the payment's status changes nothing, because that status moves on its own.
--     A refund whose outcome is unknown again, after finance resolved the last time, is a new
--     incident: it opens the row whatever the detail.
-- A.7 `private.record_chargeback` (20261219170000) is restated whole. The only change is the words
--     finance reads for a payment that is not `held`.
-- A.9 `public.gateway_confirm_payment` (20260921121700) makes the check `capture_payment` makes: no
--     confirmation of a payment the bank has taken back. Nothing calls it today.

-- -----------------------------------------------------------------------------------------------
-- A.8 gateway_refund_begin
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.gateway_refund_begin(p_refund_id uuid)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_refund public.refunds%ROWTYPE;
BEGIN
  IF p_refund_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = 'P0001';
  END IF;
  -- The job before the refund, the order `record_chargeback` takes them in: a chargeback arriving
  -- now is either seen below or waits until this attempt is written down.
  PERFORM 1 FROM public.jobs j
  WHERE j.request_id = (SELECT r.request_id FROM public.refunds r WHERE r.id = p_refund_id)
  FOR UPDATE;
  SELECT * INTO v_refund FROM public.refunds r WHERE r.id = p_refund_id FOR UPDATE;
  IF NOT FOUND OR v_refund.status <> 'pending' THEN
    RETURN 'done';
  END IF;
  -- Open reviews only: resolving the review is what lets the refund go. The refund's own payment
  -- is asked separately because the job-wide test leaves tips out.
  IF private.chargeback_review_open(v_refund.request_id)
     OR EXISTS (SELECT 1 FROM public.payment_exceptions e
                WHERE e.payment_id = v_refund.payment_id AND e.kind = 'chargeback_needs_review'
                  AND e.resolved_at IS NULL)
     OR EXISTS (SELECT 1 FROM ledger.transactions t
                WHERE t.kind = 'chargeback'
                  AND t.idempotency_key = 'chargeback:' || v_refund.payment_id::text) THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'the customer''s bank has taken this payment back: finance decides this refund';
  END IF;
  INSERT INTO private.refund_attempts (refund_id) VALUES (p_refund_id)
  ON CONFLICT (refund_id) DO NOTHING;
  RETURN CASE WHEN FOUND THEN 'send' ELSE 'hold' END;
END $$;

-- -----------------------------------------------------------------------------------------------
-- A.6 record_payment_exception
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.record_payment_exception(
  p_payment_id uuid, p_gateway text, p_reference text, p_kind text, p_amount_minor bigint,
  p_currency char(3), p_detail jsonb)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.payment_exceptions AS e (payment_id, gateway, reference, kind, amount_minor,
                                              currency, detail)
  VALUES (p_payment_id, p_gateway, p_reference, p_kind, p_amount_minor, p_currency,
          coalesce(p_detail, '{}'::jsonb))
  ON CONFLICT (gateway, reference, kind) DO UPDATE
  SET payment_id   = coalesce(EXCLUDED.payment_id, e.payment_id),
      amount_minor = EXCLUDED.amount_minor,
      currency     = EXCLUDED.currency,
      -- Flat keys, one change deep: the last reopening carried over, the new report, then what it
      -- replaced. Keys `open_payment_exception` also writes keep its names.
      detail = jsonb_strip_nulls(jsonb_build_object(
                 'reopened_at', e.detail -> 'reopened_at',
                 'previous_resolution', e.detail -> 'previous_resolution'))
               || EXCLUDED.detail
               || jsonb_strip_nulls(jsonb_build_object(
                    'previous_reason',
                    CASE WHEN (e.detail ->> 'reason') IS DISTINCT FROM (EXCLUDED.detail ->> 'reason')
                         THEN e.detail -> 'reason' END,
                    'previous_amount_minor',
                    CASE WHEN e.amount_minor IS DISTINCT FROM EXCLUDED.amount_minor
                         THEN e.amount_minor END))
               || CASE WHEN e.resolved_at IS NOT NULL
                       THEN jsonb_build_object('reopened_at', now(),
                                               'previous_resolution', e.resolution)
                       ELSE '{}'::jsonb END,
      resolved_at = NULL, resolved_by = NULL, resolution = NULL
  -- A new reason, never its absence: a later report that names none does not erase one that did.
  WHERE (EXCLUDED.detail ? 'reason'
         AND (e.detail ->> 'reason') IS DISTINCT FROM (EXCLUDED.detail ->> 'reason'))
     OR (e.kind = 'refund_outcome_unknown' AND e.resolved_at IS NOT NULL);
  PERFORM private.record_health_check('payment_exception', 'warn',
    jsonb_build_object('kind', p_kind, 'gateway', p_gateway));
END $$;

-- -----------------------------------------------------------------------------------------------
-- A.7 record_chargeback, restated whole. Otherwise the 20261219170000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.record_chargeback(
  p_payment_id uuid, p_chargeback_fee_minor bigint, p_reason_key text DEFAULT NULL)
RETURNS bigint
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payment    public.payments%ROWTYPE;
  v_job        public.jobs%ROWTYPE;
  v_fee        bigint := greatest(coalesce(p_chargeback_fee_minor, 0), 0);
  v_net        bigint;
  v_provider   uuid;
  v_entries    jsonb;
  v_recognised boolean;
  v_tx         bigint;
  v_request    uuid;
BEGIN
  -- The job first, then the payment: the order `recognise_earnings` takes them in. Locking the
  -- payment alone let the earnings sweep recognise the job between this function's ledger read
  -- and its posting, and then both released the same hold (audit 2026-12-19).
  SELECT p.request_id INTO v_request FROM public.payments p WHERE p.id = p_payment_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  PERFORM 1 FROM public.jobs j WHERE j.request_id = v_request FOR UPDATE;
  SELECT * INTO v_payment FROM public.payments p WHERE p.id = p_payment_id FOR UPDATE;
  -- The same chargeback arriving a second time, by whatever route: the posting it already made,
  -- and no second notice, flag or task.
  SELECT t.id INTO v_tx FROM ledger.transactions t
  WHERE t.kind = 'chargeback' AND t.idempotency_key = 'chargeback:' || p_payment_id::text;
  IF FOUND THEN
    RETURN v_tx;
  END IF;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_payment.request_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_payment.float_minor > 0 THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'a chargeback on a job with an item float needs a person';
  END IF;
  -- Refunded already, and now charged back as well: the customer has been paid twice, and which
  -- of the two to unwind is not arithmetic. Refused rather than guessed at, exactly as the item
  -- float is.
  IF EXISTS (SELECT 1 FROM public.refunds r
             WHERE r.payment_id = p_payment_id AND r.status <> 'failed') THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'this payment has already been refunded';
  END IF;

  -- A tip is posting 2 reversed, whatever the job's own money has done: its capture went straight
  -- to the provider's earnings and never touched the hold. What the provider was credited is read
  -- back from that posting, because who bore the gateway's fee was configuration at the time. A
  -- tip carries no referral, so none is reversed.
  IF v_payment.kind = 'tip' THEN
    SELECT -e.amount_minor, a.owner_id INTO v_net, v_provider
    FROM ledger.transactions t
    JOIN ledger.entries e ON e.transaction_id = t.id
    JOIN ledger.accounts a ON a.id = e.account_id
    WHERE t.kind = 'tip_captured' AND t.idempotency_key = 'tip:' || p_payment_id::text
      AND a.account_type = 'provider_earnings';
    IF v_net IS NULL THEN
      RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
        DETAIL = 'this tip was never captured';
    END IF;

    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_provider,
                         'account_type', 'provider_earnings', 'amount_minor', v_net),
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                         'amount_minor', -(v_payment.amount_minor + v_fee)));
    IF v_payment.amount_minor > v_net THEN
      -- The provider bore the collection fee. With the tip gone there is nothing left to recover
      -- it from, so it is the platform's, as in posting 7.
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                           'amount_minor', v_payment.amount_minor - v_net));
    END IF;
    IF v_fee > 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'chargeback_losses',
                           'amount_minor', v_fee));
    END IF;

    UPDATE public.payments p SET status = 'refunded' WHERE p.id = p_payment_id;
    PERFORM private.raise_fraud_flag('user', v_payment.payer_id::text, 'payment_chargeback',
      80::smallint, jsonb_build_object('payment_id', p_payment_id, 'reason_key', p_reason_key));
    PERFORM private.emit_event('payment', p_payment_id::text, 'payment.charged_back',
      jsonb_build_object('payment_id', p_payment_id, 'request_id', v_payment.request_id,
                         'fee_minor', v_fee, 'reason_key', p_reason_key, 'kind', 'tip'));
    v_tx := ledger.post('chargeback', v_payment.currency, 'chargeback:' || p_payment_id::text,
      v_entries, v_payment.request_id, NULL);
    PERFORM private.record_chargeback_contest(p_payment_id, v_fee, p_reason_key);
    RETURN v_tx;
  END IF;
  -- Everything below reverses a job payment.
  IF v_payment.kind <> 'job' THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = format('a chargeback on a %s payment needs a person', v_payment.kind);
  END IF;
  -- Only the payment that funded the job is behind its hold. Another attempt the gateway took
  -- money on (a late success on an attempt that had already failed) put nothing in the hold, and
  -- reversing the hold for it would release the money of the payment that did (audit 2026-12-19).
  IF v_payment.status <> 'held' THEN
    -- The words say which: the funding capture is posted under `payment:<id>` (A.7, audit
    -- 2026-12-19b). Either way finance decides.
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = CASE WHEN EXISTS (SELECT 1 FROM ledger.transactions t
                                 WHERE t.kind = 'payment_captured'
                                   AND t.idempotency_key = 'payment:' || p_payment_id::text)
                    THEN format('this payment funded the job and is now %s', v_payment.status)
                    ELSE 'this payment did not fund the job' END;
  END IF;

  -- A dispute decision (`refund`) or a cancellation (`cancellation`) has released the hold already,
  -- even one that refunded nothing or whose refund then failed, which the check above cannot see.
  -- Neither branch below undoes what that posting booked, and releasing the hold again would take
  -- it out of `held_funds` twice.
  -- Only one that touched `held_funds`: the refund of a late duplicate charge (`paid_after_close`)
  -- shares the request and the kind but never touched the hold (audit 2026-12-19).
  IF EXISTS (SELECT 1 FROM ledger.transactions t
             JOIN ledger.entries e ON e.transaction_id = t.id
             JOIN ledger.accounts a ON a.id = e.account_id
             WHERE t.request_id = v_payment.request_id
               AND t.kind IN ('refund', 'cancellation')
               AND a.account_type = 'held_funds') THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'the hold was already released by a dispute decision or a cancellation';
  END IF;

  -- **Which posting this is depends on whether there is anything to reverse.** money-flows 7 is
  -- written for a chargeback *after payout*; a customer can equally dispute with their bank on
  -- the first day, while the money is still held. Reversing commission, provider earnings and
  -- the referral then invents three debts out of postings that were never made - in particular
  -- it leaves the provider owing the platform 84.60 for money they never saw, and leaves
  -- `held_funds` saying the platform still owes a customer who has already been paid by their
  -- bank. The ledger is asked the question, because it is the only thing that knows the answer.
  v_recognised := EXISTS (SELECT 1 FROM ledger.transactions t
                          WHERE t.request_id = v_payment.request_id
                            AND t.kind = 'earnings_recognised');

  IF NOT v_recognised THEN
    -- The hold is released because the money is gone; the gateway takes the charge and its own
    -- fee; and the collection fee recorded at 1a simply stays a platform expense, because there
    -- was no settlement to recover it from and there never will be.
    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                         'amount_minor', v_payment.job_amount_minor
                                         + v_payment.service_charge_minor),
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                         'amount_minor', -(v_payment.job_amount_minor
                                         + v_payment.service_charge_minor + v_fee)));
    IF v_fee > 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'chargeback_losses',
                           'amount_minor', v_fee));
    END IF;
    -- Anticipated commissions are closed out even though none was posted, or they would mature
    -- against a job the platform was never paid for.
    v_entries := v_entries || private.reverse_referrals(v_payment.request_id,
                                                        coalesce(p_reason_key, 'chargeback'));

    UPDATE public.payments p SET status = 'refunded' WHERE p.id = p_payment_id;
    PERFORM private.raise_fraud_flag('user', v_payment.payer_id::text, 'payment_chargeback',
      80::smallint, jsonb_build_object('payment_id', p_payment_id, 'reason_key', p_reason_key));
    PERFORM private.emit_event('payment', p_payment_id::text, 'payment.charged_back',
      jsonb_build_object('payment_id', p_payment_id, 'request_id', v_payment.request_id,
                         'fee_minor', v_fee, 'reason_key', p_reason_key, 'settled', false));
    v_tx := ledger.post('chargeback', v_payment.currency, 'chargeback:' || p_payment_id::text,
      v_entries, v_payment.request_id, NULL);
    -- The provider is not paid for this job unless the chargeback is won (owner, 2026-12-18), so
    -- the job stops here rather than carrying on unfunded.
    PERFORM private.end_job_after_chargeback(v_payment.request_id, true);
    PERFORM private.record_chargeback_contest(p_payment_id, v_fee, p_reason_key);
    RETURN v_tx;
  END IF;

  v_net := v_job.net_minor - coalesce(v_job.actual_gateway_fee_minor, 0);

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_revenue',
                       'amount_minor', v_job.commission_minor),
    jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                       'account_type', 'provider_earnings', 'amount_minor', v_net),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                       'amount_minor', -(v_payment.job_amount_minor
                                         + v_payment.service_charge_minor + v_fee)));
  IF coalesce(v_job.actual_gateway_fee_minor, 0) > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', v_job.actual_gateway_fee_minor));
  END IF;
  IF v_payment.service_charge_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'service_charge_revenue',
                         'amount_minor', v_payment.service_charge_minor));
  END IF;
  IF v_payment.discount_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_promo_expense',
                         'amount_minor', -v_payment.discount_minor));
  END IF;
  IF v_fee > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'chargeback_losses',
                         'amount_minor', v_fee));
  END IF;
  v_entries := v_entries || private.reverse_referrals(v_payment.request_id,
                                                      coalesce(p_reason_key, 'chargeback'));

  UPDATE public.payments p SET status = 'refunded' WHERE p.id = p_payment_id;
  PERFORM private.raise_fraud_flag('user', v_payment.payer_id::text, 'payment_chargeback',
    80::smallint, jsonb_build_object('payment_id', p_payment_id, 'reason_key', p_reason_key));
  PERFORM private.emit_event('payment', p_payment_id::text, 'payment.charged_back',
    jsonb_build_object('payment_id', p_payment_id, 'request_id', v_payment.request_id,
                       'fee_minor', v_fee, 'reason_key', p_reason_key));

  v_tx := ledger.post('chargeback', v_payment.currency, 'chargeback:' || p_payment_id::text,
    v_entries, v_payment.request_id, NULL);
  PERFORM private.record_chargeback_contest(p_payment_id, v_fee, p_reason_key);
  RETURN v_tx;
END $$;

-- -----------------------------------------------------------------------------------------------
-- A.9 gateway_confirm_payment
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.gateway_confirm_payment(
  p_gateway text, p_gateway_reference text, p_amount_minor bigint, p_fee_minor bigint)
RETURNS public.job_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_payment uuid;
BEGIN
  -- Locked first, as `capture_payment` and `confirm_payment` take it. A payment that does not
  -- exist is left to `confirm_payment` to refuse.
  SELECT p.id INTO v_payment FROM public.payments p
  WHERE p.gateway = p_gateway AND p.gateway_reference = p_gateway_reference FOR UPDATE;
  -- `capture_payment`'s test, resolved reviews included: nothing confirms a payment the bank has
  -- taken back without a person.
  IF FOUND AND (EXISTS (SELECT 1 FROM public.payment_exceptions e
                        WHERE e.payment_id = v_payment AND e.kind = 'chargeback_needs_review')
                OR EXISTS (SELECT 1 FROM ledger.transactions t
                           WHERE t.kind = 'chargeback'
                             AND t.idempotency_key = 'chargeback:' || v_payment::text)) THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'the customer''s bank has taken this payment back: finance decides it';
  END IF;
  RETURN private.confirm_payment(p_gateway, p_gateway_reference, p_amount_minor, p_fee_minor);
END $$;
