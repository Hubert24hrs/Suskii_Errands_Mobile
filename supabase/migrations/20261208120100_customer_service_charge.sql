-- ADR-0040: a customer service charge on top of the price, which the provider never sees.
--
-- The owner's terms (2026-12-07): the customer pays the agreed price plus a 5% service charge,
-- shown as its own line before paying; the provider keeps seeing the price, the 10% commission and
-- their net, and never the charge; the platform bears every gateway and processing fee, so none of
-- it is taken from the provider or added to the customer. On a 100,000 job the customer pays
-- 105,000, the provider is owed 90,000 and the platform's gross revenue is 15,000, less the fees.
--
-- What that changes:
--   * `payments` records the charge (`service_charge_bps`, `service_charge_minor`); it is part of
--     `amount_minor`, so the hosted checkout and every amount check against the gateway already
--     include it. `start_payment` and `get_payment_quote` compute it with one function.
--   * The charge is held with the price until the job's outcome is known, and becomes revenue in
--     its own ledger account, `service_charge_revenue`, when the commission does.
--   * It follows the price on the way back: a refund of part of the job's payment returns the same
--     share of the charge, a fault-free cancellation returns all of it, and a late cancellation
--     keeps only the charge on the cancellation fee. A chargeback takes it back with everything.
--   * Each side sees only its own half of the platform's 15%: `get_job_earnings` gives the provider
--     the price, the 10% commission and their net, and the customer's apps stop reading them.
--   * A payment and its refunds become the payer's records. Until now any job participant read
--     them, and with the charge inside `amount_minor` a provider could subtract their way to it.
--     A provider's figures (price, commission, net) are on `jobs`, which knows nothing of the
--     charge, and every event and notification a provider sees is in the job's own terms.
--   * The goods-money surcharge (OD-04) applies only while the provider bears the gateway's fees.
--     Under ADR-0034 the platform bears them, so a customer no longer pays 3% extra on an item
--     float: that was a processing fee added to the customer, which the owner's terms rule out.
--   * Found while doing it: `resolve_dispute` could not resolve a dispute on a promo job. It took
--     the provider's share from the discounted amount and still posted the whole discount as the
--     platform's expense, so the entries did not balance and `ledger.post` refused them.

-- ---------------------------------------------------------------------------------------------
-- The charge on the payment, snapshotted when the payment starts, as the commission is on the job.
-- ---------------------------------------------------------------------------------------------
ALTER TABLE public.payments
  ADD COLUMN service_charge_bps   integer
    CHECK (service_charge_bps IS NULL OR service_charge_bps BETWEEN 0 AND 10000),
  ADD COLUMN service_charge_minor bigint NOT NULL DEFAULT 0 CHECK (service_charge_minor >= 0);

-- The payer reads them; after this migration nobody else outside the back office reads the row.
GRANT SELECT (service_charge_bps, service_charge_minor) ON public.payments TO authenticated;

-- Server-side only: the customer is shown the amount by `get_payment_quote`, and a provider has
-- no business with the rate. A country can differ with `service_charge_bps_<cc>`.
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('service_charge_bps', NULL, '500', false)
ON CONFLICT DO NOTHING;

-- ---------------------------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION private.service_charge_bps(p_country char(2))
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(private.remote_config_int('service_charge_bps_' || lower(p_country)),
                  private.remote_config_int('service_charge_bps'), 500);
$$;

-- The goods money's share of the gateway's fee is the customer's to pay only while the provider
-- bears the fees (OD-04). When the platform bears them (ADR-0034) it is the platform's cost, like
-- every other fee.
CREATE FUNCTION private.float_fee_surcharge_bps()
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN coalesce(private.remote_config_text('gateway_fee_bearer'), 'provider')
                   = 'platform' THEN 0
              ELSE coalesce(private.remote_config_int('item_float_fee_surcharge_bps'), 300) END;
$$;

-- `p_part` of `p_whole`, applied to `p_amount`, half-even. Exact at both ends: all of the price
-- carries all of the amount and none carries none, so a full refund returns the whole charge to
-- the unit and rounding can never return more than was paid.
CREATE FUNCTION private.proportional_share(p_amount bigint, p_part bigint, p_whole bigint)
RETURNS bigint
LANGUAGE plpgsql IMMUTABLE
SET search_path = ''
AS $$
BEGIN
  IF coalesce(p_amount, 0) <= 0 OR coalesce(p_part, 0) <= 0 OR coalesce(p_whole, 0) <= 0 THEN
    RETURN 0;
  END IF;
  IF p_part >= p_whole THEN
    RETURN p_amount;
  END IF;
  RETURN private.round_half_even(p_amount::numeric * p_part / p_whole)::bigint;
END $$;

-- What the customer pays, line by line. The one place the arithmetic lives: `start_payment` charges
-- it and `get_payment_quote` shows it. The service charge is on the agreed price before any promo,
-- because the owner's terms put it on "the original service price".
CREATE FUNCTION private.customer_charge(
  p_price_minor bigint, p_discount_minor bigint, p_float_minor bigint, p_country char(2))
RETURNS TABLE (service_charge_bps integer, service_charge_minor bigint,
               float_surcharge_minor bigint, total_minor bigint)
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_bps       integer := private.service_charge_bps(p_country);
  v_service   bigint;
  v_surcharge bigint := 0;
BEGIN
  v_service := private.apply_bps(p_price_minor, v_bps);
  IF coalesce(p_float_minor, 0) > 0 THEN
    v_surcharge := private.apply_bps(p_float_minor, private.float_fee_surcharge_bps());
  END IF;
  RETURN QUERY SELECT v_bps, v_service, v_surcharge,
                      p_price_minor - coalesce(p_discount_minor, 0) + v_service
                        + coalesce(p_float_minor, 0) + v_surcharge;
END $$;

-- The payer of a payment, for the policies below. Definer rights, because a policy's own
-- subqueries are filtered by the policies they would be checking.
CREATE FUNCTION private.is_payment_payer(p_payment_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.payments p
                 WHERE p.id = p_payment_id AND p.payer_id = (SELECT auth.uid()));
$$;

-- ---------------------------------------------------------------------------------------------
-- get_payment_quote: what the customer will be charged, before anything is charged. Read-only, so
-- it takes no idempotency key; `start_payment` recomputes every figure and the payment row is
-- what was actually charged. A promo code is checked exactly as `start_payment` checks it.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION public.get_payment_quote(p_request_id uuid, p_promo_code text DEFAULT NULL)
RETURNS TABLE (price_minor bigint, discount_minor bigint, service_charge_bps integer,
               service_charge_minor bigint, float_minor bigint, float_surcharge_minor bigint,
               total_minor bigint, currency char(3))
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_request  public.requests%ROWTYPE;
  v_job      public.jobs%ROWTYPE;
  v_promo    public.promo_codes%ROWTYPE;
  v_discount bigint := 0;
  v_float    bigint;
BEGIN
  SELECT * INTO v_request FROM public.requests r
  WHERE r.id = p_request_id AND r.customer_id = v_uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id;
  IF NOT FOUND OR v_job.agreed_amount_minor IS NULL THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_job.direct_payment THEN
    RAISE EXCEPTION 'ERR_DIRECT_PAYMENT_ONLY' USING ERRCODE = 'P0001';
  END IF;
  IF v_request.status NOT IN ('agreed', 'payment_pending') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  IF nullif(btrim(coalesce(p_promo_code, '')), '') IS NOT NULL THEN
    SELECT * INTO v_promo FROM public.promo_codes p
    WHERE p.country_code = v_request.country_code AND p.code = upper(btrim(p_promo_code));
    IF NOT FOUND THEN
      RAISE EXCEPTION 'ERR_PROMO_INVALID' USING ERRCODE = 'P0001';
    END IF;
    PERFORM private.assert_promo_usable(v_promo, v_uid, v_job.agreed_amount_minor, v_job.currency);
    v_discount := private.promo_discount_minor(v_promo, v_job.agreed_amount_minor);
  END IF;

  v_float := coalesce(v_request.item_float_minor, 0);
  RETURN QUERY
  SELECT v_job.agreed_amount_minor, v_discount, c.service_charge_bps, c.service_charge_minor,
         v_float, c.float_surcharge_minor, c.total_minor, v_job.currency
  FROM private.customer_charge(v_job.agreed_amount_minor, v_discount, v_float,
                               v_request.country_code) c;
END $$;

-- -----------------------------------------------------------------------------------------------
-- start_payment, replaced whole: the service charge, and the float surcharge only under a provider-borne fee.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.start_payment(
  p_idempotency_key text, p_request_id uuid, p_method text DEFAULT NULL,
  p_promo_code text DEFAULT NULL)
RETURNS TABLE (payment_id uuid, amount_minor bigint, currency char(3),
               status public.payment_status)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_claim     jsonb;
  v_request   public.requests%ROWTYPE;
  v_job       public.jobs%ROWTYPE;
  v_promo     public.promo_codes%ROWTYPE;
  v_discount  bigint := 0;
  v_float     bigint := 0;
  v_surcharge bigint := 0;
  v_scbps     integer;
  v_service   bigint;
  v_jobamount bigint;
  v_charge    bigint;
  v_rate      integer;
  v_ttl       integer;
  v_id        uuid;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'start_payment',
    jsonb_build_object('request_id', p_request_id, 'method', p_method, 'promo', p_promo_code));
  IF v_claim IS NOT NULL THEN
    RETURN QUERY SELECT (v_claim ->> 'payment_id')::uuid,
                        (v_claim ->> 'amount_minor')::bigint,
                        (v_claim ->> 'currency')::char(3),
                        (v_claim ->> 'status')::public.payment_status;
    RETURN;
  END IF;

  SELECT * INTO v_request FROM public.requests r
  WHERE r.id = p_request_id AND r.customer_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_request.status NOT IN ('agreed', 'payment_pending') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  -- The country names how its customers pay (20261208120200): Nigeria has no mobile money, and
  -- an app hiding it is not the only thing keeping it out.
  IF p_method IS NOT NULL
     AND NOT private.country_offers_payment_method(v_request.country_code, p_method) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  SELECT p.id INTO v_id FROM public.payments p
  WHERE p.request_id = p_request_id AND p.kind = 'job' AND p.status IN ('pending', 'held');
  IF FOUND THEN
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
      jsonb_build_object('payment_id', v_id,
                         'amount_minor', (SELECT p.amount_minor FROM public.payments p
                                          WHERE p.id = v_id),
                         'currency', v_job.currency,
                         'status', (SELECT p.status FROM public.payments p WHERE p.id = v_id)));
    RETURN QUERY SELECT v_id, (SELECT p.amount_minor FROM public.payments p WHERE p.id = v_id),
                        v_job.currency,
                        (SELECT p.status FROM public.payments p WHERE p.id = v_id);
    RETURN;
  END IF;

  IF v_job.commission_rate_bps IS NULL THEN
    v_rate := coalesce(
      private.remote_config_int('commission_rate_bps_' || lower(v_request.country_code)),
      private.remote_config_int('commission_rate_bps'),
      1250);
    UPDATE public.jobs j
    SET commission_rate_bps = v_rate,
        commission_minor = private.apply_bps(j.agreed_amount_minor, v_rate),
        net_minor = j.agreed_amount_minor - private.apply_bps(j.agreed_amount_minor, v_rate)
    WHERE j.request_id = p_request_id;
    SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id;
  END IF;

  IF nullif(btrim(coalesce(p_promo_code, '')), '') IS NOT NULL THEN
    SELECT * INTO v_promo FROM public.promo_codes p
    WHERE p.country_code = v_request.country_code AND p.code = upper(btrim(p_promo_code))
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'ERR_PROMO_INVALID' USING ERRCODE = 'P0001';
    END IF;
    PERFORM private.assert_promo_usable(v_promo, v_uid, v_job.agreed_amount_minor, v_job.currency);
    v_discount := private.promo_discount_minor(v_promo, v_job.agreed_amount_minor);

    INSERT INTO public.promo_redemptions (promo_id, user_id, request_id, discount_minor, currency)
    VALUES (v_promo.id, v_uid, p_request_id, v_discount, v_job.currency);
    UPDATE public.promo_codes p SET spent_minor = p.spent_minor + v_discount
    WHERE p.id = v_promo.id;
  END IF;

  -- The customer's lines come from the function `get_payment_quote` shows them with, so what the
  -- customer saw is what they are charged (ADR-0040): the service charge on the agreed price
  -- before any promo, the goods money as its own line, and a fee surcharge on the goods money
  -- only while the provider bears the gateway's fees (OD-04).
  v_float := coalesce(v_request.item_float_minor, 0);
  SELECT c.service_charge_bps, c.service_charge_minor, c.float_surcharge_minor, c.total_minor
  INTO v_scbps, v_service, v_surcharge, v_charge
  FROM private.customer_charge(v_job.agreed_amount_minor, v_discount, v_float,
                               v_request.country_code) c;
  v_jobamount := v_job.agreed_amount_minor - v_discount;
  v_ttl := coalesce(private.remote_config_int('payment_ttl_minutes'), 30);
  INSERT INTO public.payments (request_id, payer_id, method, amount_minor, currency, expires_at,
                               kind, discount_minor, job_amount_minor, float_minor,
                               float_surcharge_minor, service_charge_bps, service_charge_minor)
  VALUES (p_request_id, v_uid, p_method, v_charge, v_job.currency,
          now() + make_interval(mins => v_ttl), 'job', v_discount, v_jobamount, v_float,
          v_surcharge, v_scbps, v_service)
  RETURNING id INTO v_id;

  IF v_request.status = 'agreed' THEN
    PERFORM private.job_transition(p_request_id, 'agreed', 'payment_pending', v_uid, 'customer',
      NULL, p_idempotency_key);
  END IF;

  PERFORM private.emit_event('payment', v_id::text, 'payment.requested',
    jsonb_build_object('payment_id', v_id, 'request_id', p_request_id, 'payer_id', v_uid,
                       'amount_minor', v_charge, 'currency', v_job.currency,
                       'discount_minor', v_discount, 'float_minor', v_float,
                       'float_surcharge_minor', v_surcharge,
                       'service_charge_minor', v_service, 'kind', 'job',
                       'method', p_method, 'country_code', v_request.country_code));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('payment_id', v_id, 'amount_minor', v_charge,
                       'currency', v_job.currency, 'status', 'pending'));

  RETURN QUERY SELECT v_id, v_charge, v_job.currency, 'pending'::public.payment_status;
END $$;

-- -----------------------------------------------------------------------------------------------
-- Capture (posting 1a), replaced whole: the service charge is held with the price.
-- -----------------------------------------------------------------------------------------------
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
      '/jobs/' || v_payment.request_id::text);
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

-- -----------------------------------------------------------------------------------------------
-- Earnings (posting 1c), replaced whole: the service charge becomes its own revenue.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.recognise_earnings(p_request_id uuid)
RETURNS bigint
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_job     public.jobs%ROWTYPE;
  v_payment public.payments%ROWTYPE;
  v_fee     bigint;
  v_net     bigint;
  v_entries jsonb;
BEGIN
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = p_request_id AND p.kind = 'job' AND p.status = 'held';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_job.commission_minor IS NULL THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'the money was never snapshotted on this job';
  END IF;
  IF v_payment.float_minor > 0 AND v_job.item_float_approved_at IS NULL THEN
    RAISE EXCEPTION 'ERR_ITEM_FLOAT_PENDING' USING ERRCODE = 'P0001';
  END IF;

  v_fee := coalesce(v_job.actual_gateway_fee_minor, 0);
  v_net := v_job.net_minor - v_fee;

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', v_payment.job_amount_minor
                                       + v_payment.service_charge_minor),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_revenue',
                       'amount_minor', -v_job.commission_minor),
    jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                       'account_type', 'provider_earnings', 'amount_minor', -v_net));
  IF v_fee > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', -v_fee));
  END IF;
  -- The customer's service charge becomes revenue when the commission does, and stays out of
  -- everything the provider is paid (ADR-0040).
  IF v_payment.service_charge_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'service_charge_revenue',
                         'amount_minor', -v_payment.service_charge_minor));
  END IF;
  IF v_payment.discount_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_promo_expense',
                         'amount_minor', v_payment.discount_minor));
  END IF;
  -- The referral is 2.5% of net — gross minus commission, before the gateway fee — because the
  -- spec's formula says so, and the platform funds it (OD-01 default) so the provider's share is
  -- untouched by it.
  v_entries := v_entries || private.accrue_referrals(p_request_id, v_job.net_minor,
                                                     v_job.currency);

  PERFORM private.job_transition(p_request_id, 'confirmed', 'settlement_pending', NULL, 'system');
  PERFORM private.notify(v_job.provider_id, 'job_status',
    'notification.earnings.released.title', 'notification.earnings.released.body',
    jsonb_build_object('request_id', p_request_id, 'amount_minor', v_net,
                       'currency', v_job.currency), '/earnings');

  RETURN ledger.post('earnings_recognised', v_job.currency,
    'earnings:' || p_request_id::text, v_entries, p_request_id, NULL);
END $$;

-- -----------------------------------------------------------------------------------------------
-- resolve_dispute, replaced whole: the service charge follows the refund, and a promo job balances.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.resolve_dispute(
  p_idempotency_key text, p_dispute_id uuid, p_resolution_key text,
  p_refund_minor bigint, p_note text)
RETURNS public.dispute_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_claim     jsonb;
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
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_resolution_key IS NULL OR p_resolution_key !~ '^[a-z0-9_]{3,60}$'
     OR nullif(btrim(coalesce(p_note, '')), '') IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a resolution needs a key and a written reason';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'resolve_dispute',
    jsonb_build_object('dispute_id', p_dispute_id, 'resolution', p_resolution_key,
                       'refund_minor', p_refund_minor));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.dispute_status;
  END IF;

  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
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
  -- The decision is in the job's own terms. The service charge follows it (ADR-0040): the share
  -- of the job's payment that goes back takes the same share of the charge with it, so what the
  -- customer is actually paid back is `v_back`.
  v_scref := private.proportional_share(v_payment.service_charge_minor, p_refund_minor,
                                        v_payment.job_amount_minor);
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

  IF p_refund_minor > 0 THEN
    INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code,
                                requested_by, approved_by)
    VALUES (v_payment.id, v_dispute.request_id, v_back, v_payment.currency,
            p_resolution_key, v_dispute.opened_by, v_uid);
  END IF;

  UPDATE public.payments p
  SET status = CASE WHEN p_refund_minor > 0 AND p_refund_minor >= p.job_amount_minor
                    THEN 'refunded'
                    WHEN p_refund_minor > 0 THEN 'partially_refunded'
                    ELSE p.status END::public.payment_status
  WHERE p.id = v_payment.id;

  UPDATE public.disputes d
  SET status = 'resolved', resolution_key = p_resolution_key,
      resolution_note = btrim(p_note), refund_minor = p_refund_minor, resolved_at = now(),
      assigned_officer_id = coalesce(d.assigned_officer_id, v_uid)
  WHERE d.id = p_dispute_id;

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
                       'resolution_key', p_resolution_key), p_resolution_key);
  PERFORM private.emit_event('dispute', p_dispute_id::text, 'dispute.resolved',
    jsonb_build_object('dispute_id', p_dispute_id, 'request_id', v_dispute.request_id,
                       'refund_minor', p_refund_minor, 'service_charge_refund_minor', v_scref,
                       'resolution_key', p_resolution_key, 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'resolved'));
  RETURN 'resolved'::public.dispute_status;
END $$;

-- -----------------------------------------------------------------------------------------------
-- cancel_job, replaced whole: the service charge follows the cancellation fee.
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

  IF v_job.direct_payment THEN
    IF v_request.status NOT IN ('assigned', 'en_route', 'arrived', 'in_progress') THEN
      RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001';
    END IF;
    UPDATE public.requests r
    SET cancelled_at = now(), cancellation_reason_code = p_reason_code
    WHERE r.id = p_request_id;
    PERFORM private.job_transition(p_request_id, v_request.status, 'cancelled', v_uid,
      CASE WHEN v_provider THEN 'provider' ELSE 'customer' END::public.job_actor_kind,
      p_reason_code, p_idempotency_key, jsonb_build_object('direct_payment', true));
    PERFORM private.notify(v_request.customer_id, 'job_status',
      'notification.job.cancelled.title', 'notification.job.cancelled.body',
      jsonb_build_object('request_id', p_request_id, 'by_provider', v_provider,
                         'direct_payment', true), '/requests/' || p_request_id::text);
    PERFORM private.notify(v_job.provider_id, 'job_status',
      'notification.job.cancelled.title', 'notification.job.cancelled.body',
      jsonb_build_object('request_id', p_request_id, 'by_provider', v_provider,
                         'direct_payment', true), '/jobs/' || p_request_id::text);
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
      jsonb_build_object('refund_minor', 0, 'fee_minor', 0, 'currency', v_request.currency));
    RETURN QUERY SELECT 0::bigint, 0::bigint, v_request.currency;
    RETURN;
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
  -- A float already released is money the provider has spent in a shop. Unwinding that is a
  -- dispute, not a cancellation.
  IF v_job.item_float_approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001',
      DETAIL = 'the item float has already been released';
  END IF;

  -- The fee is on the job price, never on the goods money.
  v_fee := private.cancellation_fee_minor(v_payment.job_amount_minor, v_request.status,
                                          v_provider);
  v_gwfee := CASE WHEN v_fee > 0 THEN coalesce(v_job.actual_gateway_fee_minor, 0) ELSE 0 END;
  -- The service charge follows the price (ADR-0040): the platform keeps the charge on the fee
  -- the customer pays, and the rest of it goes back with the refund.
  v_sckept := private.proportional_share(v_payment.service_charge_minor, v_fee,
                                         v_payment.job_amount_minor);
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
    -- service charge that goes back beside it (ADR-0040).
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
-- record_chargeback, replaced whole: a chargeback takes the service charge back too.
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
  v_entries    jsonb;
  v_recognised boolean;
BEGIN
  SELECT * INTO v_payment FROM public.payments p WHERE p.id = p_payment_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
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
    RETURN ledger.post('chargeback', v_payment.currency, 'chargeback:' || p_payment_id::text,
      v_entries, v_payment.request_id, NULL);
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

  RETURN ledger.post('chargeback', v_payment.currency, 'chargeback:' || p_payment_id::text,
    v_entries, v_payment.request_id, NULL);
END $$;

-- -----------------------------------------------------------------------------------------------
-- respond_float_top_up, replaced whole: the top-up's surcharge follows the fee bearer.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.respond_float_top_up(
  p_idempotency_key text, p_top_up_id uuid, p_approve boolean)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_claim     jsonb;
  v_top       public.float_top_ups%ROWTYPE;
  v_request   public.requests%ROWTYPE;
  v_surcharge bigint;
  v_payment   uuid;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'respond_float_top_up',
    jsonb_build_object('top_up_id', p_top_up_id, 'approve', p_approve));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'payment_id')::uuid;
  END IF;
  IF p_approve IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_top FROM public.float_top_ups t WHERE t.id = p_top_up_id FOR UPDATE;
  IF FOUND THEN
    SELECT * INTO v_request FROM public.requests r WHERE r.id = v_top.request_id;
  END IF;
  IF NOT FOUND OR v_request.customer_id IS DISTINCT FROM v_uid THEN
    RAISE EXCEPTION 'ERR_FLOAT_TOP_UP_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- `confirmed` too: a customer can confirm the work before answering, and the float is not
  -- released (so earnings are not recognised) until the top-up is settled either way.
  IF v_top.status <> 'requested' OR v_top.respond_by <= now()
     OR v_request.status NOT IN ('in_progress', 'completed_by_provider', 'confirmed') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  IF NOT p_approve THEN
    PERFORM private.settle_unpaid_top_up(v_top.id, 'declined');
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
      jsonb_build_object('payment_id', NULL));
    RETURN NULL;
  END IF;

  -- Like the float it extends: a fee surcharge only while the provider bears the gateway's fees.
  v_surcharge := private.apply_bps(v_top.amount_minor, private.float_fee_surcharge_bps());
  INSERT INTO public.payments (request_id, payer_id, amount_minor, currency, expires_at, kind,
                               job_amount_minor, float_minor, float_surcharge_minor)
  VALUES (v_top.request_id, v_uid, v_top.amount_minor + v_surcharge, v_top.currency,
          now() + make_interval(mins =>
            coalesce(private.remote_config_int('payment_ttl_minutes'), 30)),
          'float_top_up', 0, v_top.amount_minor, v_surcharge)
  RETURNING id INTO v_payment;

  UPDATE public.float_top_ups t
  SET status = 'approved', payment_id = v_payment, responded_at = now()
  WHERE t.id = v_top.id;

  PERFORM private.emit_event('payment', v_payment::text, 'payment.requested',
    jsonb_build_object('payment_id', v_payment, 'request_id', v_top.request_id,
                       'payer_id', v_uid, 'amount_minor', v_top.amount_minor + v_surcharge,
                       'currency', v_top.currency, 'kind', 'float_top_up',
                       'country_code', v_request.country_code));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('payment_id', v_payment));
  RETURN v_payment;
END $$;

-- -----------------------------------------------------------------------------------------------
-- The finance summary, with the two revenue streams, the processing fees and the net.
-- New columns go last, so a reader of the old ones is unaffected. A changed result type
-- needs DROP and CREATE.
-- -----------------------------------------------------------------------------------------------
DROP FUNCTION public.admin_finance_summary(date, date, char);
CREATE FUNCTION public.admin_finance_summary(p_from date, p_to date, p_country char(2) DEFAULT NULL)
RETURNS TABLE (country_code char(2), currency char(3),
               payments_count bigint, collected_minor bigint, gateway_fees_minor bigint,
               commission_minor bigint, provider_share_minor bigint,
               refunded_minor bigint,
               payouts_succeeded_count bigint, payouts_succeeded_minor bigint,
               payouts_failed_count bigint, payouts_in_flight_minor bigint,
               held_now_minor bigint, open_exceptions bigint,
               service_charge_minor bigint, commission_revenue_minor bigint,
               service_charge_revenue_minor bigint, processing_fees_minor bigint,
               net_revenue_minor bigint)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_scope char(2)[] := private.kpi_guard(
    ARRAY['super_admin', 'finance_officer']::public.admin_role[], p_country);
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from OR p_to - p_from > 366 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  RETURN QUERY
  WITH pay AS (
    SELECT r.country_code AS cc, p.currency AS cur, count(*)::bigint AS n,
           sum(p.amount_minor)::bigint AS amt, sum(p.fee_minor)::bigint AS fee,
           sum(p.service_charge_minor)::bigint AS sc
    FROM public.payments p JOIN public.requests r ON r.id = p.request_id
    WHERE p.confirmed_at >= p_from AND p.confirmed_at < p_to + 1
      AND p.status IN ('held', 'refunded', 'partially_refunded')
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  job AS (
    SELECT r.country_code AS cc, j.currency AS cur,
           sum(coalesce(j.commission_minor, 0))::bigint AS comm,
           sum(coalesce(j.net_minor, 0) - coalesce(j.actual_gateway_fee_minor, 0))::bigint AS share,
           -- The collection fee a provider bore, under the legacy terms: recovered, so not the
           -- platform's processing cost.
           sum(coalesce(j.actual_gateway_fee_minor, 0))::bigint AS borne
    FROM public.jobs j JOIN public.requests r ON r.id = j.request_id
    JOIN public.payments p ON p.request_id = j.request_id AND p.kind = 'job'
      AND p.status IN ('held', 'refunded', 'partially_refunded')
    WHERE p.confirmed_at >= p_from AND p.confirmed_at < p_to + 1
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  ref AS (
    SELECT r.country_code AS cc, f.currency AS cur, sum(f.amount_minor)::bigint AS amt
    FROM public.refunds f JOIN public.requests r ON r.id = f.request_id
    WHERE f.status = 'succeeded' AND f.created_at >= p_from AND f.created_at < p_to + 1
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  pout AS (
    SELECT pa.country_code AS cc, o.currency AS cur,
           count(*) FILTER (WHERE o.status = 'succeeded')::bigint AS ok_n,
           coalesce(sum(o.amount_minor) FILTER (WHERE o.status = 'succeeded'), 0)::bigint AS ok_amt,
           count(*) FILTER (WHERE o.status = 'failed')::bigint AS bad_n,
           coalesce(sum(o.fee_minor) FILTER (WHERE o.status = 'succeeded'), 0)::bigint AS fees,
           coalesce(sum(o.amount_minor) FILTER (WHERE o.status IN ('requested', 'submitted',
                                                                   'pending')), 0)::bigint AS fly
    FROM public.payouts o JOIN public.payout_accounts pa ON pa.id = o.payout_account_id
    WHERE o.created_at >= p_from AND o.created_at < p_to + 1
      AND (v_scope IS NULL OR pa.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  held AS (
    -- The service charge is held with the price until the outcome is known (ADR-0040).
    SELECT r.country_code AS cc, p.currency AS cur,
           sum(p.job_amount_minor + p.service_charge_minor)::bigint AS amt
    FROM public.payments p JOIN public.requests r ON r.id = p.request_id
    WHERE p.status = 'held' AND p.kind = 'job'
      AND r.status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                       'completed_by_provider', 'confirmed', 'disputed')
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  -- Revenue as the books recognise it, so a refund, a cancellation fee or a dispute counts for
  -- exactly what the platform kept: the provider commission and the customer service charge,
  -- each in its own account (ADR-0040).
  rev AS (
    SELECT r.country_code AS cc, t.currency AS cur,
           coalesce(-sum(e.amount_minor) FILTER (WHERE a.account_type = 'platform_revenue'),
                    0)::bigint AS comm,
           coalesce(-sum(e.amount_minor) FILTER (WHERE a.account_type = 'service_charge_revenue'),
                    0)::bigint AS sc
    FROM ledger.transactions t
    JOIN ledger.entries e ON e.transaction_id = t.id
    JOIN ledger.accounts a ON a.id = e.account_id
    JOIN public.requests r ON r.id = t.request_id
    WHERE t.created_at >= p_from AND t.created_at < p_to + 1
      AND a.owner_kind = 'platform'
      AND a.account_type IN ('platform_revenue', 'service_charge_revenue')
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  keys AS (
    SELECT cc, cur FROM pay UNION SELECT cc, cur FROM pout UNION SELECT cc, cur FROM held
    UNION SELECT cc, cur FROM rev)
  SELECT k.cc, k.cur, coalesce(pay.n, 0), coalesce(pay.amt, 0), coalesce(pay.fee, 0),
         coalesce(job.comm, 0), coalesce(job.share, 0), coalesce(ref.amt, 0),
         coalesce(pout.ok_n, 0), coalesce(pout.ok_amt, 0), coalesce(pout.bad_n, 0),
         coalesce(pout.fly, 0), coalesce(held.amt, 0),
         (SELECT count(*) FROM public.payment_exceptions e
          WHERE e.resolved_at IS NULL AND (e.currency IS NULL OR e.currency = k.cur))::bigint,
         coalesce(pay.sc, 0), coalesce(rev.comm, 0), coalesce(rev.sc, 0),
         -- What the platform pays to process money, collection and transfer alike.
         coalesce(pay.fee, 0) - coalesce(job.borne, 0) + coalesce(pout.fees, 0),
         coalesce(rev.comm, 0) + coalesce(rev.sc, 0)
           - (coalesce(pay.fee, 0) - coalesce(job.borne, 0) + coalesce(pout.fees, 0))
  FROM keys k
  LEFT JOIN pay ON pay.cc = k.cc AND pay.cur = k.cur
  LEFT JOIN job ON job.cc = k.cc AND job.cur = k.cur
  LEFT JOIN ref ON ref.cc = k.cc AND ref.cur = k.cur
  LEFT JOIN pout ON pout.cc = k.cc AND pout.cur = k.cur
  LEFT JOIN held ON held.cc = k.cc AND held.cur = k.cur
  LEFT JOIN rev ON rev.cc = k.cc AND rev.cur = k.cur
  ORDER BY 1, 2;
END $$;
REVOKE ALL ON FUNCTION public.admin_finance_summary(date, date, char) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_finance_summary(date, date, char) TO authenticated;

-- -----------------------------------------------------------------------------------------------
-- dispute_resolution_quote, replaced: the officer's preview is `resolve_dispute`'s arithmetic, so
-- it learns the service charge and the promo share with it. `refund_minor` stays the decision in
-- the job's terms, which is what `resolve_dispute` takes; `customer_refund_minor` is what the
-- customer is actually paid back, charge included. New columns go last so a reader of the old
-- six still reads them.
-- -----------------------------------------------------------------------------------------------
DROP FUNCTION public.dispute_resolution_quote(uuid, integer);
CREATE FUNCTION public.dispute_resolution_quote(p_dispute_id uuid, p_refund_bps integer)
RETURNS TABLE (
  currency char(3), held_minor bigint, refund_minor bigint, commission_minor bigint,
  gateway_fee_minor bigint, provider_minor bigint,
  service_charge_refund_minor bigint, customer_refund_minor bigint,
  service_charge_kept_minor bigint, promo_minor bigint)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_dispute  public.disputes%ROWTYPE;
  v_job      public.jobs%ROWTYPE;
  v_payment  public.payments%ROWTYPE;
  v_refund   bigint;
  v_refunded bigint;
  v_scref    bigint;
  v_promo    bigint;
  v_kept     bigint;
  v_comm     bigint;
  v_fee      bigint;
BEGIN
  PERFORM private.require_user();
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_refund_bps IS NULL OR p_refund_bps < 0 OR p_refund_bps > 10000 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id;
  IF NOT FOUND OR NOT private.admin_may_read_request(v_dispute.request_id,
       ARRAY['dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_dispute.status NOT IN ('open', 'under_review') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id;
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = v_dispute.request_id AND p.kind = 'job' AND p.status = 'held';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  v_refund := private.apply_bps(v_payment.job_amount_minor, p_refund_bps);
  v_scref := private.proportional_share(v_payment.service_charge_minor, v_refund,
                                        v_payment.job_amount_minor);
  SELECT coalesce(sum(r.amount_minor), 0)::bigint INTO v_refunded
  FROM public.refunds r WHERE r.payment_id = v_payment.id AND r.status <> 'failed';
  IF v_refunded + v_refund + v_scref > v_payment.amount_minor THEN
    RAISE EXCEPTION 'ERR_REFUND_EXCEEDS_PAYMENT' USING ERRCODE = 'P0001';
  END IF;

  v_promo := CASE WHEN v_refund = 0 THEN v_payment.discount_minor
                  ELSE private.proportional_share(v_payment.discount_minor,
                         v_payment.job_amount_minor - v_refund,
                         v_payment.job_amount_minor) END;
  v_kept := v_payment.job_amount_minor - v_refund + v_promo;
  v_comm := private.apply_bps(v_kept, coalesce(v_job.commission_rate_bps, 1250));
  v_fee  := coalesce(v_job.actual_gateway_fee_minor, 0);

  RETURN QUERY SELECT v_payment.currency, v_payment.job_amount_minor, v_refund, v_comm, v_fee,
                      v_kept - v_comm - v_fee, v_scref, v_refund + v_scref,
                      v_payment.service_charge_minor - v_scref, v_promo;
END $$;
REVOKE ALL ON FUNCTION public.dispute_resolution_quote(uuid, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispute_resolution_quote(uuid, integer) TO authenticated;

-- -----------------------------------------------------------------------------------------------
-- get_job_earnings: the provider's side of a job's money, which the customer is never shown. The
-- platform's 15% comes in two halves that each side sees only its own of (owner, 2026-12-07): the
-- customer sees the price and the 5% service charge, the provider sees the price, the 10%
-- commission and their net. These columns are still readable on `jobs` by both participants
-- while the 1.5 apps select them; the apps now read the customer's figures from the payment and
-- the provider's from here, and a follow-up revokes them from `authenticated` once the minimum
-- supported app version no longer asks for them (ADR-0040).
-- -----------------------------------------------------------------------------------------------
CREATE FUNCTION public.get_job_earnings(p_request_ids uuid[])
RETURNS TABLE (request_id uuid, currency char(3), agreed_amount_minor bigint,
               commission_rate_bps integer, commission_minor bigint, net_minor bigint,
               estimated_gateway_fee_minor bigint, actual_gateway_fee_minor bigint,
               tip_minor bigint)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF p_request_ids IS NULL OR cardinality(p_request_ids) > 200 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'between 0 and 200 jobs at a time';
  END IF;
  -- The provider side of `jobs_read_participant`, and the back office's read, without the
  -- customer's clause.
  RETURN QUERY
  SELECT j.request_id, j.currency, j.agreed_amount_minor, j.commission_rate_bps,
         j.commission_minor, j.net_minor, j.estimated_gateway_fee_minor,
         j.actual_gateway_fee_minor, j.tip_minor
  FROM public.jobs j
  WHERE j.request_id = ANY (p_request_ids)
    AND (v_uid IN (j.provider_id, j.worker_id)
         OR private.admin_may_read_request(j.request_id,
              ARRAY['finance_officer', 'dispute_officer', 'support_agent']::public.admin_role[]));
END $$;
REVOKE ALL ON FUNCTION public.get_job_earnings(uuid[]) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_job_earnings(uuid[]) TO authenticated;

-- -----------------------------------------------------------------------------------------------
-- Two signatures for a money rate, wherever it is kept. Since ADR-0034 the commission is charged
-- from `remote_config` rather than from `countries`, and the service charge lives beside it, so
-- the two-signature rule the country row has had since Phase 8 did not reach the rates actually
-- charged: one person could change what every customer pays or every provider keeps. The rule now
-- names the keys, global or per country (`_ng`, `_rw`, and every country added later), which needs
-- the key, so the function gains it and `propose_config_change` is replaced to pass it.
-- -----------------------------------------------------------------------------------------------
CREATE FUNCTION private.config_change_levels(
  p_target text, p_target_key text, p_proposed jsonb, p_previous jsonb)
RETURNS smallint
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    -- A campaign is a budget. Two people.
    WHEN p_target = 'referral_campaign' THEN 2
    WHEN p_target = 'remote_config'
         AND p_target_key ~ ('^(commission_rate_bps|service_charge_bps|cancellation_fee_bps'
                             '|item_float_fee_surcharge_bps|gateway_fee_bearer)(_[a-z]{2})?$')
      THEN 2
    WHEN p_target <> 'country' THEN 1
    WHEN p_proposed ? 'status' AND p_proposed ->> 'status' = 'live'
         AND coalesce(p_previous ->> 'status', '') <> 'live' THEN 2
    WHEN p_proposed ? 'commission_rate_bps' OR p_proposed ? 'referral_rate_bps' THEN 2
    ELSE 1
  END::smallint;
$$;

CREATE OR REPLACE FUNCTION public.propose_config_change(
  p_idempotency_key text,
  p_target text,
  p_target_key text,
  p_proposed jsonb,
  p_country_code char(2) DEFAULT NULL,
  p_note text DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_previous jsonb;
  v_levels   smallint;
  v_problem  text;
  v_country  char(2);
  v_id       uuid;
BEGIN
  IF NOT private.has_admin_role(
       CASE WHEN p_target = 'referral_campaign'
            THEN ARRAY['super_admin', 'finance_officer']::public.admin_role[]
            ELSE ARRAY['super_admin']::public.admin_role[] END) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- Step-up (Z.11): private.require_recent_mfa is defined in 20261013120200.
  PERFORM private.require_recent_mfa();

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'propose_config_change',
    jsonb_build_object('target', p_target, 'target_key', p_target_key,
                       'country_code', p_country_code, 'proposed', p_proposed));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'change_id')::uuid;
  END IF;

  IF p_target NOT IN ('country', 'feature_flag', 'remote_config', 'referral_campaign',
                      'admin_user', 'promo_code')
     OR p_proposed IS NULL OR jsonb_typeof(p_proposed) <> 'object'
     OR p_proposed = '{}'::jsonb THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF p_target = 'country' AND p_target_key !~ '^[A-Z]{2}$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a country change is keyed by its ISO code';
  END IF;
  IF p_target = 'referral_campaign' THEN
    IF p_country_code IS NULL THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
        DETAIL = 'a campaign belongs to a country';
    END IF;
    IF p_target_key <> 'new' AND private.try_uuid(p_target_key) IS NULL THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
        DETAIL = 'a campaign change names an existing id or the word new';
    END IF;
  ELSIF p_target IN ('admin_user', 'promo_code') THEN
    v_problem := private.config_proposal_problem(p_target, p_target_key, p_proposed,
                                                 p_country_code, v_uid);
    IF v_problem IS NOT NULL THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = v_problem;
    END IF;
  ELSIF p_target <> 'country' AND p_target_key !~ '^[a-z0-9_.]+$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a flag or config key is lowercase, digits, underscore and dot';
  END IF;

  v_previous := CASE p_target
    WHEN 'country' THEN
      (SELECT to_jsonb(c) - 'updated_at' FROM public.countries c
       WHERE c.code = p_target_key::char(2))
    WHEN 'feature_flag' THEN
      (SELECT to_jsonb(f) - 'updated_at' - 'id' FROM public.feature_flags f
       WHERE f.key = p_target_key AND f.country_code IS NOT DISTINCT FROM p_country_code)
    WHEN 'referral_campaign' THEN
      (SELECT to_jsonb(rc) - 'created_at' FROM public.referral_campaigns rc
       WHERE rc.id = private.try_uuid(p_target_key))
    WHEN 'admin_user' THEN
      (SELECT jsonb_build_object('roles', to_jsonb(a.roles),
                                 'country_scope', to_jsonb(a.country_scope),
                                 'active', a.disabled_at IS NULL)
       FROM public.admin_users a WHERE a.user_id = private.try_uuid(p_target_key))
    WHEN 'promo_code' THEN
      (SELECT to_jsonb(pc) - 'created_at' - 'spent_minor' FROM public.promo_codes pc
       WHERE pc.id = private.try_uuid(p_target_key))
    ELSE
      (SELECT to_jsonb(r) - 'updated_at' - 'id' FROM public.remote_config r
       WHERE r.key = p_target_key AND r.country_code IS NOT DISTINCT FROM p_country_code)
  END;

  -- An existing promo carries its own country, so a proposal cannot file it under another one.
  v_country := CASE
    WHEN p_target = 'country' THEN p_target_key::char(2)
    WHEN p_target = 'promo_code' AND p_target_key <> 'new' THEN
      (SELECT pc.country_code FROM public.promo_codes pc
       WHERE pc.id = private.try_uuid(p_target_key))
    ELSE p_country_code END;

  v_levels := private.config_change_levels(p_target, p_target_key, p_proposed, v_previous);

  INSERT INTO public.config_changes (target, target_key, country_code, proposed, previous, note,
                                     approvals_required, requested_by)
  VALUES (p_target, p_target_key, v_country,
          p_proposed, v_previous, nullif(btrim(coalesce(p_note, '')), ''), v_levels, v_uid)
  RETURNING id INTO v_id;

  INSERT INTO public.approvals (subject_kind, subject_id, action, payload, requested_by, level)
  SELECT 'config_change', v_id::text, p_target || '.apply',
         jsonb_build_object('target_key', p_target_key, 'country_code', v_country),
         v_uid, lvl
  FROM generate_series(1, v_levels) lvl;

  PERFORM private.audit_write('config.propose', 'public.config_changes', v_id::text,
    v_previous, p_proposed, NULL);
  PERFORM private.emit_event('config', v_id::text, 'config.change_proposed',
    jsonb_build_object('change_id', v_id, 'target', p_target, 'target_key', p_target_key,
                       'approvals_required', v_levels));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('change_id', v_id));
  RETURN v_id;
END $$;


DROP FUNCTION private.config_change_levels(text, jsonb, jsonb);
REVOKE ALL ON FUNCTION private.config_change_levels(text, text, jsonb, jsonb)
  FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- A payment and its refunds are the payer's records (ADR-0040). With the service charge inside
-- `amount_minor`, a provider reading the row could subtract the price and find the charge, and a
-- refund's amount carries the share of it that went back. The provider's own figures are on
-- `jobs`; the back office reads both tables exactly as before.
-- ---------------------------------------------------------------------------------------------
DROP POLICY payments_read_participant ON public.payments;
CREATE POLICY payments_read_payer ON public.payments FOR SELECT TO authenticated
  USING (payer_id = (SELECT auth.uid())
         OR (SELECT private.admin_may_read_request(payments.request_id,
               ARRAY['finance_officer', 'dispute_officer', 'support_agent']::public.admin_role[])));

DROP POLICY refunds_read ON public.refunds;
CREATE POLICY refunds_read ON public.refunds FOR SELECT TO authenticated
  USING ((SELECT private.is_payment_payer(refunds.payment_id))
         OR (SELECT private.admin_may_read_request(refunds.request_id,
               ARRAY['finance_officer', 'dispute_officer',
                     'support_agent']::public.admin_role[])));

-- ---------------------------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.service_charge_bps(char),
  private.float_fee_surcharge_bps(),
  private.proportional_share(bigint, bigint, bigint),
  private.customer_charge(bigint, bigint, bigint, char),
  private.is_payment_payer(uuid),
  public.get_payment_quote(uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_payment_quote(uuid, text) TO authenticated;
-- The refunds policy calls it as the invoking role.
GRANT EXECUTE ON FUNCTION private.is_payment_payer(uuid) TO authenticated;
