-- Security pass 2026-12-18 (owner's instruction): amounts a client chooses are bounded.
--
-- 1. Offer prices: a category with no price cap of its own is held to the highest cap in its
--    country, and a country with no caps at all takes no offers. Before this, no guardrail row
--    meant no cap (audit 2026-12-18, prices 3.2).
-- 2. Goods money (`requests.item_float_minor`) is capped per country: `item_float_max_minor` in
--    remote_config for that country, otherwise the country's highest offer cap. A trigger, so it
--    holds for the RPC and for the draft column grant alike (3.3). The category check the audit
--    also proposed waits for the apps: both show the goods-money field for every category today.
-- 3. Tips: at most `tip_max_bps` of the job price (default 10000, the price itself) and at most a
--    country's `tip_max_minor` when one is set; one live tip per job; not once the job is
--    `closed`, and not later than `tip_window_days` (default 7) after it was confirmed (3.4).
-- 4. Meet subscriptions: an item whose store environment is neither `production` nor `sandbox`
--    gives no access. It used to be stored with a NULL environment, which the entitlement
--    checks read as production (2.6).
--
-- Existing rows are not rewritten by the caps: they apply to new values only.

-- 1. Offer prices --------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.offer_guardrail_check(
  p_country char(2), p_category uuid, p_amount_minor bigint)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_hard_max bigint;
BEGIN
  SELECT g.hard_max_minor INTO v_hard_max FROM public.pricing_guardrails g
  WHERE g.country_code = p_country AND g.category_id = p_category;
  IF v_hard_max IS NULL THEN
    SELECT max(g.hard_max_minor) INTO v_hard_max FROM public.pricing_guardrails g
    WHERE g.country_code = p_country;
  END IF;
  IF v_hard_max IS NULL OR p_amount_minor > v_hard_max THEN
    RAISE EXCEPTION 'ERR_PRICE_OUT_OF_RANGE' USING ERRCODE = 'P0001';
  END IF;
END $$;

-- 2. Goods money ---------------------------------------------------------------------------------
-- Money is in a country's own minor units, so only a row for that country counts: a global row
-- would mean a different amount in every currency.
CREATE FUNCTION private.item_float_cap(p_country char(2))
RETURNS bigint
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT coalesce(
    (SELECT (rc.value #>> '{}')::bigint FROM public.remote_config rc
     WHERE rc.key = 'item_float_max_minor' AND rc.country_code = p_country
       AND jsonb_typeof(rc.value) = 'number' AND (rc.value #>> '{}') ~ '^[0-9]{1,15}$'),
    (SELECT max(g.hard_max_minor) FROM public.pricing_guardrails g
     WHERE g.country_code = p_country));
$$;

CREATE FUNCTION private.requests_item_float_cap()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_cap bigint;
BEGIN
  IF NEW.item_float_minor IS NULL THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.item_float_minor IS NOT DISTINCT FROM OLD.item_float_minor
     AND NEW.country_code IS NOT DISTINCT FROM OLD.country_code THEN
    RETURN NEW;
  END IF;
  v_cap := private.item_float_cap(NEW.country_code);
  IF v_cap IS NULL OR NEW.item_float_minor > v_cap THEN
    RAISE EXCEPTION 'ERR_PRICE_OUT_OF_RANGE' USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER requests_item_float_cap
  BEFORE INSERT OR UPDATE OF item_float_minor, country_code ON public.requests
  FOR EACH ROW EXECUTE FUNCTION private.requests_item_float_cap();

REVOKE ALL ON FUNCTION private.item_float_cap(char), private.requests_item_float_cap()
  FROM PUBLIC, anon, authenticated;

-- 3. Tips ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.add_tip(
  p_idempotency_key text, p_request_id uuid, p_amount_minor bigint)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_request public.requests%ROWTYPE;
  v_job     public.jobs%ROWTYPE;
  v_ttl     integer;
  v_id      uuid;
  v_cap     bigint;
  v_abs     bigint;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'add_tip',
    jsonb_build_object('request_id', p_request_id, 'amount_minor', p_amount_minor));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'payment_id')::uuid;
  END IF;

  IF p_amount_minor IS NULL OR p_amount_minor <= 0 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_request FROM public.requests r
  WHERE r.id = p_request_id AND r.customer_id = v_uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- A tip is for work that happened. Offering one mid-job would look like a price negotiation
  -- conducted outside the offer, which is the thing the marketplace exists to prevent; one long
  -- after the job is closed is money with no job behind it.
  IF v_request.status NOT IN ('completed_by_provider', 'confirmed', 'settlement_pending',
                              'settled') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF now() > coalesce(v_job.confirmed_at, v_job.completed_at, now())
             + make_interval(days => greatest(coalesce(private.remote_config_int('tip_window_days'), 7), 0)) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  -- A tip carries no commission, so it is bounded by the job it thanks.
  v_cap := coalesce(v_job.agreed_amount_minor, 0)
           * greatest(coalesce(private.remote_config_int('tip_max_bps'), 10000), 0) / 10000;
  SELECT (rc.value #>> '{}')::bigint INTO v_abs FROM public.remote_config rc
  WHERE rc.key = 'tip_max_minor' AND rc.country_code = v_request.country_code
    AND jsonb_typeof(rc.value) = 'number' AND (rc.value #>> '{}') ~ '^[0-9]{1,15}$';
  IF v_abs IS NOT NULL THEN
    v_cap := least(v_cap, v_abs);
  END IF;
  IF p_amount_minor > v_cap THEN
    RAISE EXCEPTION 'ERR_PRICE_OUT_OF_RANGE' USING ERRCODE = 'P0001';
  END IF;
  -- One live tip per job, serialised so two taps cannot both pass the check. A tip whose payment
  -- failed, was refunded or ran out of time unpaid does not count.
  PERFORM pg_advisory_xact_lock(hashtextextended('tip:' || p_request_id::text, 0));
  IF EXISTS (SELECT 1 FROM public.tips tp JOIN public.payments p ON p.id = tp.payment_id
             WHERE tp.request_id = p_request_id
               AND p.status NOT IN ('failed', 'refunded')
               AND NOT (p.status = 'pending' AND p.expires_at < now())) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  v_ttl := coalesce(private.remote_config_int('payment_ttl_minutes'), 30);
  INSERT INTO public.payments (request_id, payer_id, amount_minor, currency, expires_at, kind)
  VALUES (p_request_id, v_uid, p_amount_minor, v_job.currency,
          now() + make_interval(mins => v_ttl), 'tip')
  RETURNING id INTO v_id;

  INSERT INTO public.tips (request_id, customer_id, provider_id, payment_id, amount_minor,
                           currency)
  VALUES (p_request_id, v_uid, v_job.provider_id, v_id, p_amount_minor, v_job.currency);

  PERFORM private.emit_event('payment', v_id::text, 'payment.requested',
    jsonb_build_object('payment_id', v_id, 'request_id', p_request_id, 'payer_id', v_uid,
                       'amount_minor', p_amount_minor, 'currency', v_job.currency,
                       'kind', 'tip', 'country_code', v_request.country_code));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('payment_id', v_id));
  RETURN v_id;
END $$;

-- 4. Meet subscriptions: a known store environment ---------------------------------------------
CREATE OR REPLACE FUNCTION public.gateway_meet_subscription_apply(
  p_customer_ref text, p_subscriptions jsonb, p_event_id text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user uuid := public.gateway_meet_customer(p_customer_ref);
  v_ent text;
  v_item jsonb;
  v_ends timestamptz;
  v_access text[] := '{}'::text[];
  v_gives  boolean;
BEGIN
  IF v_user IS NULL THEN
    RETURN 'unknown_customer';
  END IF;
  IF p_subscriptions IS NULL OR jsonb_typeof(p_subscriptions) <> 'array' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = 'P0001';
  END IF;

  FOREACH v_ent IN ARRAY ARRAY['premium', 'gold', 'vip'] LOOP
    SELECT i INTO v_item
    FROM jsonb_array_elements(p_subscriptions) i
    WHERE CASE WHEN jsonb_typeof(i -> 'entitlements') = 'array' THEN i -> 'entitlements' ? v_ent
               ELSE v_ent = 'vip' END
    ORDER BY (coalesce((i ->> 'gives_access')::boolean, false)
              AND coalesce(i ->> 'environment' IN ('production', 'sandbox'), false)) DESC,
             (i ->> 'current_period_ends_at')::numeric DESC NULLS LAST
    LIMIT 1;

    IF v_item IS NULL THEN
      UPDATE public.meet_subscriptions
         SET gives_access = false, checked_at = now(), last_event_id = coalesce(left(p_event_id, 200), last_event_id)
       WHERE user_id = v_user AND entitlement = v_ent AND gives_access;
      CONTINUE;
    END IF;

    v_ends := CASE WHEN v_item ->> 'current_period_ends_at' ~ '^[0-9]+$'
                   THEN to_timestamp((v_item ->> 'current_period_ends_at')::numeric / 1000) END;
    -- Access only from a store environment we know: anything else is stored without it.
    v_gives := coalesce((v_item ->> 'gives_access')::boolean, false)
               AND coalesce(v_item ->> 'environment' IN ('production', 'sandbox'), false);

    INSERT INTO public.meet_subscriptions AS s
      (user_id, entitlement, gives_access, status, store, product_id, environment, auto_renewal_status,
       current_period_ends_at, last_event_id, checked_at)
    VALUES (v_user, v_ent,
            v_gives,
            CASE WHEN v_item ->> 'status' IN ('trialing', 'active', 'expired', 'in_grace_period',
                      'in_billing_retry', 'paused', 'unknown', 'incomplete')
                 THEN v_item ->> 'status' ELSE 'unknown' END,
            left(v_item ->> 'store', 40),
            left(v_item ->> 'product_id', 200),
            CASE WHEN v_item ->> 'environment' IN ('production', 'sandbox')
                 THEN v_item ->> 'environment' END,
            left(v_item ->> 'auto_renewal_status', 60),
            v_ends, left(p_event_id, 200), now())
    ON CONFLICT (user_id, entitlement) DO UPDATE SET
      gives_access = excluded.gives_access, status = excluded.status, store = excluded.store,
      product_id = excluded.product_id, environment = excluded.environment,
      auto_renewal_status = excluded.auto_renewal_status,
      current_period_ends_at = excluded.current_period_ends_at,
      last_event_id = coalesce(excluded.last_event_id, s.last_event_id), checked_at = now();

    IF v_gives THEN
      v_access := v_access || v_ent;
    END IF;
  END LOOP;

  PERFORM private.audit_write('meet_subscription.applied', 'meet_subscriptions', v_user::text,
    jsonb_build_object('giving_access', to_jsonb(v_access), 'event_id', p_event_id));
  RETURN CASE WHEN cardinality(v_access) = 0 THEN 'none' ELSE array_to_string(v_access, ',') END;
END $$;
