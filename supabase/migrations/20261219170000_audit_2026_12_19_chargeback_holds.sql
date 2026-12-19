-- Audit 2026-12-19 (docs/audit/AUDIT-2026-12-19.md): a chargeback a person has to decide.
--
-- ADR-0055 sends a chargeback the books cannot take to finance as a `chargeback_needs_review`
-- row, and says nothing is paid out on the job until finance decides. Only the earnings and
-- goods-money sweeps waited. Three other paths moved the job's money meanwhile:
--   * `cancel_job` could return money the bank had already returned;
--   * `resolve_dispute` could release the hold to either side;
--   * `pay_out_settled_jobs` could pay out earnings recognised before the chargeback arrived.
-- All three now wait, through `private.chargeback_review_open`, the same test the sweeps use.
--
-- `record_chargeback` (20261218200000) is replaced whole with three changes:
--   * it locks the job before the payment, the order the earnings sweep uses, so the two can no
--     longer both release one hold;
--   * a job payment that is not `held` did not fund the job, so its chargeback goes to a person
--     instead of releasing the hold of the payment that did;
--   * "the hold was already released" now means a refund or cancellation posting that touched
--     `held_funds`. The automatic refund of a late duplicate charge (`paid_after_close`) is
--     booked under the same request and kind without touching the hold.
-- `gateway_record_chargeback` (20261218200000) takes the job's lock before the block that can
-- refuse, so the lock lasts until the review row is committed.
-- `capture_payment` (20261215120400) sends a success reported for a payment the bank has already
-- taken back to finance. Left to its branches, such a payment could be refunded, or fund the job,
-- on top of the chargeback. No posting changes.
-- `cancel_job` (20261218190000), `resolve_dispute` (20261219150100) and `pay_out_settled_jobs`
-- (20261215130000) are replaced whole with one check each.

-- -----------------------------------------------------------------------------------------------
-- Is a chargeback on one of this job's payments (a tip aside) waiting for finance?
-- -----------------------------------------------------------------------------------------------
CREATE FUNCTION private.chargeback_review_open(p_request_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.payment_exceptions e
                 JOIN public.payments p ON p.id = e.payment_id
                 WHERE p.request_id = p_request_id AND p.kind <> 'tip'
                   AND e.kind = 'chargeback_needs_review' AND e.resolved_at IS NULL)
$$;
REVOKE ALL ON FUNCTION private.chargeback_review_open(uuid) FROM PUBLIC, anon, authenticated;

-- -----------------------------------------------------------------------------------------------
-- record_chargeback, replaced whole. Otherwise the 20261218200000 definition.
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
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'this payment did not fund the job';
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
-- gateway_record_chargeback, replaced whole. Otherwise the 20261218200000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.gateway_record_chargeback(
  p_payment_id uuid, p_chargeback_fee_minor bigint, p_reason_key text DEFAULT NULL)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
  v_message text;
  v_detail  text;
BEGIN
  -- The job's lock is taken here, outside the block, so it is held until the review row below is
  -- committed. Taken only inside, a refusal's rollback released it first, and a cancellation or a
  -- dispute decision waiting on the job could act before the row existed (audit 2026-12-19).
  PERFORM 1 FROM public.jobs j
  WHERE j.request_id = (SELECT p.request_id FROM public.payments p WHERE p.id = p_payment_id)
  FOR UPDATE;
  BEGIN
    RETURN private.record_chargeback(p_payment_id, p_chargeback_fee_minor, p_reason_key);
  EXCEPTION WHEN raise_exception THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
    IF v_message NOT IN ('ERR_CHARGEBACK_NEEDS_REVIEW', 'ERR_ILLEGAL_TRANSITION') THEN
      RAISE;
    END IF;
  END;

  SELECT * INTO v_payment FROM public.payments p WHERE p.id = p_payment_id;
  PERFORM private.open_payment_exception(p_payment_id, coalesce(v_payment.gateway, 'internal'),
    coalesce(v_payment.gateway_reference, p_payment_id::text), 'chargeback_needs_review',
    v_payment.amount_minor, v_payment.currency,
    jsonb_build_object('request_id', v_payment.request_id, 'payment_kind', v_payment.kind,
                       'reason_key', v_message, 'why', v_detail,
                       'fee_minor', p_chargeback_fee_minor, 'chargeback_reason', p_reason_key));
  RETURN NULL;
END $$;

-- -----------------------------------------------------------------------------------------------
-- capture_payment, replaced whole. Otherwise the 20261215120400 definition.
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

    IF v_payment.kind = 'job' AND v_payment.discount_minor = 0 THEN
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

-- -----------------------------------------------------------------------------------------------
-- cancel_job, replaced whole. Otherwise the 20261218190000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cancel_job(
  p_idempotency_key text, p_request_id uuid, p_reason_code text)
RETURNS TABLE (refund_minor bigint, fee_minor bigint, currency char(3))
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_request  public.requests%ROWTYPE;
  v_job      public.jobs%ROWTYPE;
  v_payment  public.payments%ROWTYPE;
  v_provider boolean;
  v_fee      bigint;
  v_gwfee    bigint;
  v_refund   bigint;
  v_comm     bigint;
  v_sckept   bigint := 0;
  v_scback   bigint := 0;
  v_shown    bigint;
  v_entries  jsonb;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'cancel_job',
    jsonb_build_object('request_id', p_request_id, 'reason', p_reason_code));
  IF v_claim IS NOT NULL THEN
    RETURN QUERY SELECT (v_claim ->> 'refund_minor')::bigint,
                        (v_claim ->> 'fee_minor')::bigint,
                        (v_claim ->> 'currency')::char(3);
    RETURN;
  END IF;
  IF p_reason_code IS NULL OR p_reason_code !~ '^[a-z0-9_]{3,60}$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  v_provider := v_uid IN (v_job.provider_id, v_job.worker_id);
  IF NOT v_provider AND v_request.customer_id <> v_uid THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_request.status NOT IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                              'completed_by_provider') THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = p_request_id AND p.kind = 'job' AND p.status = 'held' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- The bank has taken this money back and finance has the case (ADR-0055 decision 3). Refunding
  -- it as well would repay the customer twice, so the job waits for finance (audit 2026-12-19).
  IF private.chargeback_review_open(p_request_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001',
      DETAIL = 'the payment is under review';
  END IF;
  -- A float already released is money the provider has spent in a shop. Unwinding that is a
  -- dispute, not a cancellation.
  IF v_job.item_float_approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001',
      DETAIL = 'the item float has already been released';
  END IF;
  -- So is one filed but not yet approved: the receipt says the goods are bought, and refunding
  -- the whole float would leave the provider paying for them. A receipt of nothing is no bar.
  IF coalesce(v_job.item_float_spent_minor, 0) > 0
     OR EXISTS (SELECT 1 FROM public.float_top_ups t WHERE t.request_id = p_request_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001',
      DETAIL = 'a goods receipt has been filed';
  END IF;
  -- After the goods checks, so a shopping job keeps the reason that is about its goods.
  -- Once the provider has marked the job done, the customer's way out is a dispute (ADR-0054).
  -- Cancelling here gave back about 90% of the price for work the provider says is finished.
  IF NOT v_provider AND v_request.status = 'completed_by_provider' THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001',
      DETAIL = 'the job is marked done: open a dispute instead';
  END IF;

  -- The fee is on the job price, never on the goods money.
  v_fee := private.cancellation_fee_minor(v_payment.job_amount_minor, v_request.status,
                                          v_provider);
  v_gwfee := CASE WHEN v_fee > 0 THEN coalesce(v_job.actual_gateway_fee_minor, 0) ELSE 0 END;
  -- The service charge (ADR-0054, superseding ADR-0040 decision 5): a customer who cancels keeps
  -- paying it, at any stage; a provider who cancels gives all of it back.
  v_sckept := CASE WHEN v_provider THEN 0 ELSE v_payment.service_charge_minor END;
  v_scback := v_payment.service_charge_minor - v_sckept;
  v_refund := v_payment.job_amount_minor + v_payment.service_charge_minor
              + v_payment.float_minor - v_fee - v_sckept - v_gwfee;
  IF v_refund <= 0 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'the fee would consume the whole payment';
  END IF;

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', v_payment.job_amount_minor
                                       + v_payment.service_charge_minor),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'refunds_payable',
                       'amount_minor', -v_refund));
  IF v_payment.float_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'item_float',
                         'amount_minor', v_payment.float_minor));
  END IF;
  IF v_fee > 0 THEN
    v_comm := private.apply_bps(v_fee, coalesce(v_job.commission_rate_bps, 1250));
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_revenue',
                         'amount_minor', -v_comm),
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                         'account_type', 'provider_earnings', 'amount_minor', -(v_fee - v_comm)));
  END IF;
  IF v_sckept > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'service_charge_revenue',
                         'amount_minor', -v_sckept));
  END IF;
  IF v_gwfee > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', -v_gwfee));
  END IF;

  PERFORM ledger.post('cancellation', v_payment.currency,
    'cancel:' || p_request_id::text, v_entries, p_request_id, v_uid);

  INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code,
                              requested_by)
  -- No `RETURNING`: the id was only ever wanted for the emit, and the trigger reads it off NEW.
  VALUES (v_payment.id, p_request_id, v_refund, v_payment.currency, p_reason_code, v_uid);

  UPDATE public.payments p SET status = 'refunded' WHERE p.id = v_payment.id;
  PERFORM private.job_transition(p_request_id, v_request.status, 'cancelled', v_uid,
    CASE WHEN v_provider THEN 'provider' ELSE 'customer' END::public.job_actor_kind,
    p_reason_code, p_idempotency_key,
    -- Both parties read a job's events, so the refund is in the job's own terms here, without the
    -- service charge that goes back beside it (ADR-0054).
    jsonb_build_object('refund_minor', v_refund - v_scback, 'fee_minor', v_fee));

  PERFORM private.notify(v_request.customer_id, 'job_status',
    'notification.job.cancelled.title', 'notification.job.cancelled.body',
    jsonb_build_object('request_id', p_request_id, 'refund_minor', v_refund,
                       'fee_minor', v_fee, 'currency', v_payment.currency,
                       'by_provider', v_provider), '/requests/' || p_request_id::text);
  PERFORM private.notify(v_job.provider_id, 'job_status',
    'notification.job.cancelled.title', 'notification.job.cancelled.body',
    jsonb_build_object('request_id', p_request_id,
                       'compensation_minor', v_fee - coalesce(v_comm, 0),
                       'currency', v_payment.currency, 'by_provider', v_provider),
    '/jobs/' || p_request_id::text);

  -- The `refund.requested` event belongs to the table now, not to this function. A provider who
  -- cancels is told the refund in the job's terms, like the event above.
  v_shown := CASE WHEN v_provider THEN v_refund - v_scback ELSE v_refund END;
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('refund_minor', v_shown, 'fee_minor', v_fee,
                       'currency', v_payment.currency));

  RETURN QUERY SELECT v_shown, v_fee, v_payment.currency;
END $$;

-- -----------------------------------------------------------------------------------------------
-- resolve_dispute, replaced whole. Otherwise the 20261219150100 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.resolve_dispute(
  p_idempotency_key text, p_dispute_id uuid, p_resolution_key text,
  p_refund_minor bigint, p_note text, p_fault text DEFAULT NULL,
  p_party_reason text DEFAULT NULL)
RETURNS public.dispute_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_claim     jsonb;
  v_reason    text := nullif(btrim(coalesce(p_party_reason, '')), '');
  v_dispute   public.disputes%ROWTYPE;
  v_job       public.jobs%ROWTYPE;
  v_payment   public.payments%ROWTYPE;
  v_refunded  bigint;
  v_kept      bigint;
  v_comm      bigint;
  v_fee       bigint;
  v_provider  bigint;
  v_scref     bigint;
  v_back      bigint;
  v_promo     bigint;
  v_customer  uuid;
  v_entries   jsonb;
  v_top       uuid;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_resolution_key IS NULL OR p_resolution_key !~ '^[a-z0-9_]{3,60}$'
     OR nullif(btrim(coalesce(p_note, '')), '') IS NULL
     OR length(btrim(p_note)) > 2000 OR length(v_reason) > 2000 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a resolution needs a key and a written reason';
  END IF;
  IF p_fault IS NOT NULL AND p_fault NOT IN ('customer', 'provider', 'platform', 'none') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'fault is customer, provider, platform or none';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'resolve_dispute',
    jsonb_build_object('dispute_id', p_dispute_id, 'resolution', p_resolution_key,
                       'refund_minor', p_refund_minor, 'fault', p_fault));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.dispute_status;
  END IF;

  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.admin_may_read_request(v_dispute.request_id,
                                        ARRAY['dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_dispute.status NOT IN ('open', 'under_review') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  -- And nobody decides a job they were on, however senior they are.
  IF private.is_job_participant(v_dispute.request_id) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you were on this job';
  END IF;

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id FOR UPDATE;
  -- The bank has taken this payment back and finance has the case (ADR-0055 decision 3). A
  -- decision now would release or return money the platform no longer holds, so finance settles
  -- the chargeback first (audit 2026-12-19). Asked under the job's lock, which a chargeback holds
  -- until its review row is committed.
  IF private.chargeback_review_open(v_dispute.request_id) THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'the bank has taken this payment back: finance settles the chargeback first';
  END IF;
  -- The goods money is settled first, on the receipt: the provider is reimbursed what it says
  -- was spent and the rest goes back, exactly as approval would. The officer decides the job's
  -- price; left alone, the float would stay held under a payment no longer `held`, and nothing
  -- could ever release it. No receipt means nothing bought; an unanswered top-up settles as the
  -- sweep would settle it. Only a top-up checkout still in flight makes the officer wait.
  IF v_job.item_float_approved_at IS NULL
     AND EXISTS (SELECT 1 FROM public.payments p
                 WHERE p.request_id = v_dispute.request_id AND p.kind = 'job'
                   AND p.status = 'held' AND p.float_minor > 0) THEN
    IF EXISTS (SELECT 1 FROM public.float_top_ups t
               JOIN public.payments p ON p.id = t.payment_id
               WHERE t.request_id = v_dispute.request_id AND t.status = 'approved'
                 AND p.status = 'pending') THEN
      RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
        DETAIL = 'a top-up payment is still in flight';
    END IF;
    FOR v_top IN SELECT t.id FROM public.float_top_ups t
                 WHERE t.request_id = v_dispute.request_id
                   AND t.status IN ('requested', 'approved') LOOP
      PERFORM private.settle_unpaid_top_up(v_top, 'expired');
    END LOOP;
    UPDATE public.jobs j SET item_float_spent_minor = 0
    WHERE j.request_id = v_dispute.request_id AND j.item_float_spent_minor IS NULL;
    PERFORM private.release_item_float(v_dispute.request_id, v_uid);
    SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id;
  END IF;
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = v_dispute.request_id AND p.kind = 'job' AND p.status = 'held' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF p_refund_minor IS NULL OR p_refund_minor < 0
     OR p_refund_minor > v_payment.job_amount_minor THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'the refund cannot exceed what is held for the job';
  END IF;

  -- **Checked here, catchably.** The `refunds` invariant is a deferred constraint trigger, whose
  -- abort cannot be caught and would take this whole transaction — the audit row, the events,
  -- everything — with it (S-14). A partial refund decided by a person is the first thing in the
  -- system that can actually breach it.
  -- The decision is in the job's own terms. The service charge goes back whole or not at all, on
  -- the finding of fault (ADR-0054). What the customer is actually paid back is `v_back`, which is
  -- the charge alone when Suskii was at fault and the provider is still paid in full.
  v_scref := private.dispute_charge_back(p_fault, p_refund_minor, v_payment.service_charge_minor);
  v_back := p_refund_minor + v_scref;
  SELECT coalesce(sum(r.amount_minor), 0)::bigint INTO v_refunded
  FROM public.refunds r WHERE r.payment_id = v_payment.id AND r.status <> 'failed';
  IF v_refunded + v_back > v_payment.amount_minor THEN
    RAISE EXCEPTION 'ERR_REFUND_EXCEEDS_PAYMENT' USING ERRCODE = 'P0001',
      DETAIL = format('%s already refunded against a payment of %s',
                      v_refunded, v_payment.amount_minor);
  END IF;

  -- A promo is funded for what is kept, in proportion. The provider's share used to be taken from
  -- the discounted amount while the whole discount was still posted as the platform's expense, so
  -- the entries did not balance and a dispute on a promo job could not be resolved at all.
  v_promo := CASE WHEN p_refund_minor = 0 THEN v_payment.discount_minor
                  ELSE private.proportional_share(v_payment.discount_minor,
                         v_payment.job_amount_minor - p_refund_minor,
                         v_payment.job_amount_minor) END;
  v_kept := v_payment.job_amount_minor - p_refund_minor + v_promo;
  v_comm := private.apply_bps(v_kept, coalesce(v_job.commission_rate_bps, 1250));
  v_fee  := coalesce(v_job.actual_gateway_fee_minor, 0);
  -- The provider still bears the collection fee on the original charge (ADR-0003), even when
  -- most of it goes back: the gateway kept it either way.
  v_provider := v_kept - v_comm - v_fee;

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', v_payment.job_amount_minor
                                       + v_payment.service_charge_minor));
  IF v_back > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'refunds_payable',
                         'amount_minor', -v_back));
  END IF;
  IF v_payment.service_charge_minor - v_scref > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'service_charge_revenue',
                         'amount_minor', -(v_payment.service_charge_minor - v_scref)));
  END IF;
  IF v_comm <> 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_revenue',
                         'amount_minor', -v_comm));
  END IF;
  IF v_fee <> 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', -v_fee));
  END IF;
  IF v_provider <> 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                         'account_type', 'provider_earnings', 'amount_minor', -v_provider));
  END IF;
  IF v_promo > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_promo_expense',
                         'amount_minor', v_promo));
  END IF;

  -- money-flows 6a's last two lines: the referral is **recalculated**, not reversed. The job
  -- still happened and the referrer still introduced somebody; what changed is how much the job
  -- was worth, so 2.5% of the reduced net is what is owed. Nothing was posted for it before now,
  -- because a dispute freezes settlement before `recognise_earnings` ever runs.
  v_entries := v_entries || private.accrue_referrals(v_dispute.request_id, v_kept - v_comm,
                                                     v_payment.currency);

  PERFORM ledger.post('refund', v_payment.currency, 'dispute:' || p_dispute_id::text,
    v_entries, v_dispute.request_id, v_uid);

  -- The job row says what was just posted. With nothing taken off the price the figures are the
  -- ones written at payment, so the row is left exactly as it was.
  IF p_refund_minor > 0 THEN
    UPDATE public.jobs j
    SET dispute_adjustment_minor = j.agreed_amount_minor - v_kept,
        commission_minor = v_comm,
        net_minor = v_kept - v_comm
    WHERE j.request_id = v_dispute.request_id;
  END IF;

  -- On what goes back, not on the price: the charge alone is still owed, and a credit to
  -- `refunds_payable` with no refund row would leave nothing to pay it.
  IF v_back > 0 THEN
    INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code,
                                requested_by, approved_by)
    VALUES (v_payment.id, v_dispute.request_id, v_back, v_payment.currency,
            p_resolution_key, v_dispute.opened_by, v_uid);
  END IF;

  -- The whole price back settles the payment as `cancel_job` does, charge returned or not.
  UPDATE public.payments p
  SET status = CASE WHEN p_refund_minor > 0 AND p_refund_minor >= p.job_amount_minor
                    THEN 'refunded'
                    WHEN v_back > 0 THEN 'partially_refunded'
                    ELSE p.status END::public.payment_status
  WHERE p.id = v_payment.id;

  UPDATE public.disputes d
  SET status = 'resolved', resolution_key = p_resolution_key, fault = p_fault,
      resolution_note = v_reason, refund_minor = p_refund_minor, resolved_at = now(),
      assigned_officer_id = coalesce(d.assigned_officer_id, v_uid)
  WHERE d.id = p_dispute_id;
  INSERT INTO public.dispute_notes (dispute_id, kind, note, author_id)
  VALUES (p_dispute_id, 'resolution', btrim(p_note), v_uid);

  PERFORM private.job_transition(v_dispute.request_id, 'disputed',
    CASE WHEN v_kept > 0 THEN 'settlement_pending' ELSE 'refunded' END::public.job_status,
    v_uid, 'admin', p_resolution_key, p_idempotency_key,
    jsonb_build_object('dispute_id', p_dispute_id, 'refund_minor', p_refund_minor));

  -- Each side is told in its own terms: the customer what comes back to them, service charge
  -- included; the provider the decision on the job's price, which says nothing about the charge.
  SELECT r.customer_id INTO v_customer FROM public.requests r WHERE r.id = v_dispute.request_id;
  PERFORM private.notify(v_customer, 'job_status',
    'notification.dispute.resolved.title', 'notification.dispute.resolved.body',
    jsonb_build_object('dispute_id', p_dispute_id, 'resolution_key', p_resolution_key,
                       'refund_minor', v_back, 'currency', v_payment.currency),
    '/disputes/' || p_dispute_id::text);
  PERFORM private.notify(v_job.provider_id, 'job_status',
    'notification.dispute.resolved.title', 'notification.dispute.resolved.body',
    jsonb_build_object('dispute_id', p_dispute_id, 'resolution_key', p_resolution_key,
                       'refund_minor', p_refund_minor, 'currency', v_payment.currency),
    '/disputes/' || p_dispute_id::text);

  PERFORM private.audit_write('dispute.resolve', 'public.disputes', p_dispute_id::text,
    jsonb_build_object('status', v_dispute.status),
    jsonb_build_object('status', 'resolved', 'refund_minor', p_refund_minor,
                       'resolution_key', p_resolution_key, 'fault', p_fault,
                       'party_reason_given', v_reason IS NOT NULL), p_resolution_key);
  PERFORM private.emit_event('dispute', p_dispute_id::text, 'dispute.resolved',
    jsonb_build_object('dispute_id', p_dispute_id, 'request_id', v_dispute.request_id,
                       'refund_minor', p_refund_minor, 'service_charge_refund_minor', v_scref,
                       'resolution_key', p_resolution_key, 'fault', p_fault, 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'resolved'));
  RETURN 'resolved'::public.dispute_status;
END $$;
REVOKE ALL ON FUNCTION public.resolve_dispute(text, uuid, text, bigint, text, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_dispute(text, uuid, text, bigint, text, text, text)
  TO authenticated;

-- -----------------------------------------------------------------------------------------------
-- pay_out_settled_jobs, replaced whole. Otherwise the 20261215130000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.pay_out_settled_jobs(p_limit integer DEFAULT 100)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer := 0;
  v_row   record;
  v_owed  bigint;
BEGIN
  IF NOT coalesce((SELECT (rc.value #>> '{}')::boolean FROM public.remote_config rc
                   WHERE rc.key = 'auto_payout_settled_jobs' AND rc.country_code IS NULL
                     AND jsonb_typeof(rc.value) = 'boolean'), true) THEN
    RETURN 0;
  END IF;
  FOR v_row IN
    SELECT j.request_id, j.provider_id, j.currency,
           j.net_minor - coalesce(j.actual_gateway_fee_minor, 0) AS share
    FROM public.jobs j
    JOIN public.requests r ON r.id = j.request_id
    WHERE r.status = 'settlement_pending'
      AND NOT EXISTS (SELECT 1 FROM public.payouts p
                      WHERE p.request_id = j.request_id
                        AND p.status IN ('requested', 'submitted', 'pending', 'succeeded'))
      -- Nothing is paid out on a job while the bank's chargeback on it waits for finance
      -- (ADR-0055): the earnings and goods-money sweeps already wait (audit 2026-12-19).
      AND NOT private.chargeback_review_open(j.request_id)
    ORDER BY j.confirmed_at
    LIMIT least(greatest(coalesce(p_limit, 100), 1), 500)
  LOOP
    BEGIN
      PERFORM pg_advisory_xact_lock(hashtextextended(
        'available:' || v_row.provider_id::text || ':' || v_row.currency, 0));
      v_owed := least(v_row.share,
                      private.available_minor(v_row.provider_id, 'provider_earnings',
                                              v_row.currency));
      IF v_owed > 0 THEN
        PERFORM private.create_payout(v_row.provider_id, 'provider_earnings', v_owed,
          v_row.currency, v_row.request_id, NULL);
        v_count := v_count + 1;
      ELSE
        -- Already withdrawn by the provider: the job's money left by another route.
        PERFORM private.job_transition(v_row.request_id, 'settlement_pending', 'settled',
          NULL, 'system', 'paid_by_withdrawal');
      END IF;
    EXCEPTION WHEN OTHERS THEN
      PERFORM private.emit_event('payout', v_row.request_id::text, 'payout.deferred',
        jsonb_build_object('request_id', v_row.request_id,
                           'reason_key', CASE WHEN SQLERRM ~ '^ERR_[A-Z_]+$'
                                              THEN SQLERRM ELSE 'ERR_INTERNAL' END));
    END;
  END LOOP;
  RETURN v_count;
END $$;
