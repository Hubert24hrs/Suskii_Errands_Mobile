-- Nobody is asked to pay for a provider who may not work any more. Verification and suspension
-- can change between "I accept this offer" and "I pay", and the assignment asks about them when
-- the money is there. The price and the payment now ask first, with the assignment's own test
-- (`private.is_active_provider`: verified, not suspended, not in a suspended business), so
-- nothing is written and no payment page opens.
--
--   * The question is about the person who made the offer, `jobs.provider_id`. In a business that
--     is who the assignment asks about too: a worker is named only once the errand is paid for,
--     and `dispatch_job` and `claim_job` ask about the worker then.
--   * The customer gets `ERR_OFFER_NOT_ACTIVE` ("this offer is no longer available").
--     `ERR_PROVIDER_NOT_VERIFIED` is worded for the provider, and why somebody may not work is
--     not the customer's to know.
--   * Nothing moves the errand. While it is `agreed` the customer can cancel it at no cost and post
--     a new one. With an attempt open it is `payment_pending`, and that is possible once the
--     attempt has ended, as for every open attempt.
--
-- Money that arrives all the same: 20261230130100.

-- -----------------------------------------------------------------------------------------------
-- get_payment_quote, replaced whole: the provider must still be allowed to work. Otherwise the
-- 20261215130000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_payment_quote(p_request_id uuid, p_promo_code text DEFAULT NULL)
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
  IF v_request.status NOT IN ('agreed', 'payment_pending') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.is_active_provider(v_job.provider_id) THEN
    RAISE EXCEPTION 'ERR_OFFER_NOT_ACTIVE' USING ERRCODE = 'P0001';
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
-- start_payment, replaced whole: the same question. Otherwise the 20261208120100 definition.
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
  -- Before an open attempt is handed back: its page would still take the money.
  IF NOT private.is_active_provider(v_job.provider_id) THEN
    RAISE EXCEPTION 'ERR_OFFER_NOT_ACTIVE' USING ERRCODE = 'P0001';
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
