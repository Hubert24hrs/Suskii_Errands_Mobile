-- V6, the server's half (fix round 2026-12-22). `/jobs/<id>` is read by the mode the app is in: a
-- provider whose app was in customer mode was sent to the customer's page of somebody else's
-- errand. Three alerts that only a provider ever gets now carry the provider's link: a top-up the
-- customer paid, one they did not, and a cancelled job. Nothing else in these functions changes.

-- Replaced whole. Otherwise the 20261012120000 definition.
CREATE OR REPLACE FUNCTION private.settle_unpaid_top_up(p_top_up_id uuid, p_status text)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_top public.float_top_ups%ROWTYPE;
BEGIN
  UPDATE public.float_top_ups t
  SET status = p_status, responded_at = coalesce(t.responded_at, now())
  WHERE t.id = p_top_up_id
  RETURNING * INTO v_top;

  UPDATE public.jobs j
  SET item_float_spent_minor = v_top.float_minor, item_float_receipt_path = v_top.receipt_path
  WHERE j.request_id = v_top.request_id AND j.item_float_approved_at IS NULL;

  PERFORM private.notify(v_top.requested_by, 'job_status',
    'notification.float.top_up.unpaid.title', 'notification.float.top_up.unpaid.body',
    jsonb_build_object('request_id', v_top.request_id, 'top_up_id', v_top.id,
                       'status', p_status, 'disputable_minor', v_top.amount_minor,
                       'currency', v_top.currency),
    '/provider/jobs/' || v_top.request_id::text);
  PERFORM private.emit_event('payment', v_top.request_id::text, 'float.top_up_' || p_status,
    jsonb_build_object('request_id', v_top.request_id, 'top_up_id', v_top.id,
                       'amount_minor', v_top.amount_minor));
END $$;

-- Replaced whole. Otherwise the 20261208120100 definition.
CREATE OR REPLACE FUNCTION private.confirm_payment(
  p_gateway text, p_gateway_reference text, p_amount_minor bigint, p_fee_minor bigint)
RETURNS public.job_status
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
  v_job     public.jobs%ROWTYPE;
  v_top     public.float_top_ups%ROWTYPE;
  v_fee     bigint;
  v_jobfee  bigint;
  v_entries jsonb;
  v_bearer  text := coalesce(private.remote_config_text('gateway_fee_bearer'), 'provider');
  v_tipnet  bigint;
BEGIN
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.gateway = p_gateway AND p.gateway_reference = p_gateway_reference FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_payment.status = 'held' THEN
    RETURN (SELECT r.status FROM public.requests r WHERE r.id = v_payment.request_id);
  END IF;
  IF v_payment.status <> 'pending' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF p_amount_minor <> v_payment.amount_minor THEN
    RAISE EXCEPTION 'ERR_PAYMENT_FAILED' USING ERRCODE = 'P0001',
      DETAIL = format('gateway reported %s, expected %s', p_amount_minor,
                      v_payment.amount_minor);
  END IF;

  v_fee := greatest(coalesce(p_fee_minor, 0), 0);
  UPDATE public.payments p
  SET status = 'held', fee_minor = v_fee, confirmed_at = now()
  WHERE p.id = v_payment.id;

  IF v_payment.kind = 'tip' THEN
    SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_payment.request_id;
    -- Posting 2. With a platform-borne fee the provider receives the whole tip.
    v_tipnet := CASE WHEN v_bearer = 'platform' THEN p_amount_minor ELSE p_amount_minor - v_fee END;
    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_pending',
                         'amount_minor', p_amount_minor - v_fee),
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                         'account_type', 'provider_earnings', 'amount_minor', -v_tipnet));
    IF v_fee > 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                           'amount_minor', v_fee));
      IF v_bearer <> 'platform' THEN
        v_entries := v_entries || jsonb_build_array(
          jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                             'amount_minor', -v_fee));
      END IF;
    END IF;
    PERFORM ledger.post('tip_captured', v_payment.currency,
      'tip:' || v_payment.id::text, v_entries, v_payment.request_id, NULL);

    PERFORM private.notify(v_job.provider_id, 'job_status',
      'notification.tip.received.title', 'notification.tip.received.body',
      jsonb_build_object('request_id', v_payment.request_id,
                         'amount_minor', v_tipnet,
                         'currency', v_payment.currency), '/earnings');
    PERFORM private.emit_event('payment', v_payment.id::text, 'tip.captured',
      jsonb_build_object('payment_id', v_payment.id, 'request_id', v_payment.request_id,
                         'amount_minor', p_amount_minor));
    RETURN (SELECT r.status FROM public.requests r WHERE r.id = v_payment.request_id);
  END IF;

  -- The surcharge covers the float's share of the fee, as on the job payment (3a).
  v_jobfee := v_fee - v_payment.float_surcharge_minor;

  IF v_payment.kind = 'float_top_up' THEN
    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_pending',
                         'amount_minor', p_amount_minor - v_fee),
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'item_float',
                         'amount_minor', -v_payment.float_minor));
    IF v_jobfee <> 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                           'amount_minor', v_jobfee));
    END IF;
    PERFORM ledger.post('payment_captured', v_payment.currency,
      'float_top_up:' || v_payment.id::text, v_entries, v_payment.request_id, NULL);

    UPDATE public.float_top_ups t SET status = 'paid', paid_at = now()
    WHERE t.payment_id = v_payment.id AND t.status = 'approved'
    RETURNING * INTO v_top;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
        DETAIL = 'the top-up is no longer waiting for this payment';
    END IF;
    UPDATE public.jobs j
    SET item_float_spent_minor = v_top.spent_minor, item_float_receipt_path = v_top.receipt_path
    WHERE j.request_id = v_payment.request_id;

    PERFORM private.notify(v_top.requested_by, 'job_status',
      'notification.float.top_up.paid.title', 'notification.float.top_up.paid.body',
      jsonb_build_object('request_id', v_payment.request_id, 'top_up_id', v_top.id,
                         'amount_minor', v_payment.float_minor,
                         'currency', v_payment.currency),
      '/provider/jobs/' || v_payment.request_id::text);
    PERFORM private.emit_event('payment', v_payment.id::text, 'float.top_up_paid',
      jsonb_build_object('payment_id', v_payment.id, 'request_id', v_payment.request_id,
                         'top_up_id', v_top.id, 'amount_minor', p_amount_minor));
    RETURN (SELECT r.status FROM public.requests r WHERE r.id = v_payment.request_id);
  END IF;

  -- `actual_gateway_fee_minor` is the fee *the provider* carries: every earnings path subtracts
  -- it. A platform-borne fee is therefore written as 0 here and stays in `gateway_fees` below.
  -- A provider-borne fee is the job's share of it only: what the gateway took on the service
  -- charge is the platform's, like the charge itself (ADR-0040).
  UPDATE public.jobs j
  SET actual_gateway_fee_minor = CASE WHEN v_bearer = 'platform' THEN 0
                                      ELSE private.proportional_share(v_jobfee,
                                             v_payment.job_amount_minor,
                                             v_payment.job_amount_minor
                                               + v_payment.service_charge_minor) END,
      gateway_fee_bearer = v_bearer
  WHERE j.request_id = v_payment.request_id;

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_pending',
                       'amount_minor', p_amount_minor - v_fee),
    -- The service charge is held with the price until the job's outcome is known, because a
    -- cancellation or a dispute can still send it back (ADR-0040).
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', -(v_payment.job_amount_minor
                                         + v_payment.service_charge_minor)));
  IF v_payment.float_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'item_float',
                         'amount_minor', -v_payment.float_minor));
  END IF;
  IF v_jobfee <> 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', v_jobfee));
  END IF;
  PERFORM ledger.post('payment_captured', v_payment.currency,
    'payment:' || v_payment.id::text, v_entries, v_payment.request_id, NULL);

  PERFORM private.emit_event('payment', v_payment.id::text, 'payment.held',
    jsonb_build_object('payment_id', v_payment.id, 'request_id', v_payment.request_id,
                       'amount_minor', p_amount_minor, 'fee_minor', v_fee,
                       'float_minor', v_payment.float_minor,
                       'service_charge_minor', v_payment.service_charge_minor));
  RETURN private.mark_paid_held(v_payment.request_id);
END $$;

-- Replaced whole. Otherwise the 20261219170000 definition.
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
    '/provider/jobs/' || p_request_id::text);

  -- The `refund.requested` event belongs to the table now, not to this function. A provider who
  -- cancels is told the refund in the job's terms, like the event above.
  v_shown := CASE WHEN v_provider THEN v_refund - v_scback ELSE v_refund END;
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('refund_minor', v_shown, 'fee_minor', v_fee,
                       'currency', v_payment.currency));

  RETURN QUERY SELECT v_shown, v_fee, v_payment.currency;
END $$;
