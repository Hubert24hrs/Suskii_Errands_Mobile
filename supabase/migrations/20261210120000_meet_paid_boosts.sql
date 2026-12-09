-- Paid Meet boosts (ADR-0047; owner 2026-12-09: 30 min USD 1.25, 45 min USD 1.45, 60 min USD 2.00).
--
-- A boost is bought as a store consumable through RevenueCat, in the `boosts` offering. The prices
-- live in the stores; the database only knows which product id buys how many minutes
-- (`meet.boost.paid` → `products`), so nothing the app sends can choose a length.
--
-- Nothing here takes the app's word or the webhook's body. `revenuecat-webhook` (on
-- NON_RENEWING_PURCHASE, CANCELLATION and REFUND_REVERSED) and `meet-subscription`'s `boost_sync`
-- ask RevenueCat's v2 API for the purchase by its store transaction id
-- (GET /v2/projects/{project_id}/purchases?store_purchase_identifier=…), and only that answer reaches
-- `gateway_meet_boost_purchase_apply`, which is service_role's alone. RevenueCat's purchase `id` is
-- the idempotency key, and the store's transaction id is unique as well, so a replayed webhook, a
-- sync racing the webhook, or a second RevenueCat record of one store transaction grants nothing
-- twice.
--
-- A credited purchase starts its boost at once, or straight after the one already running, so two
-- never overlap. A refund (RevenueCat's `status` = `refunded`) takes back what is left: a boost not
-- started is deleted, one running ends now, one finished is recorded as refunded after use.

-- ---------------------------------------------------------------------------
-- Configuration. `enabled` only opens the buy button; crediting always honours `products`, so a
-- purchase in flight when the button closes is still credited.
-- ---------------------------------------------------------------------------
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('meet.boost.paid', NULL,
   '{"enabled": true, "products": {"meet_boost_30": 30, "meet_boost_45": 45, "meet_boost_60": 60}}',
   false)
ON CONFLICT (key, country_code) DO NOTHING;

-- Minutes for a store product id, or NULL for anything that is not a boost. Exact match first; a
-- Play id carrying a `:suffix` falls back to the part before it (VERIFY-IN-RESEARCH: RevenueCat
-- documents the suffix for subscriptions only, ADR-0047 §Sources).
CREATE FUNCTION private.meet_boost_product_minutes(p_product_id text)
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN jsonb_typeof(m.v) = 'number' AND (m.v #>> '{}') ~ '^[0-9]{1,3}$'
                   AND (m.v #>> '{}')::integer BETWEEN 5 AND 240
              THEN (m.v #>> '{}')::integer END
  FROM (SELECT coalesce(c.p -> p_product_id, c.p -> split_part(p_product_id, ':', 1)) AS v
        FROM (SELECT private.remote_config_json('meet.boost.paid') -> 'products' AS p) c) m
  WHERE p_product_id IS NOT NULL AND length(p_product_id) BETWEEN 1 AND 255;
$$;
REVOKE ALL ON FUNCTION private.meet_boost_product_minutes(text) FROM PUBLIC;

-- ---------------------------------------------------------------------------
-- Boosts gain a second source, and the purchases that pay for them.
-- ---------------------------------------------------------------------------
ALTER TABLE public.meet_boosts DROP CONSTRAINT meet_boosts_source_check;
ALTER TABLE public.meet_boosts ADD CONSTRAINT meet_boosts_source_check
  CHECK (source IN ('weekly_perk', 'purchase'));

CREATE TABLE public.meet_boost_purchases (
  id                   uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id              uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  rc_purchase_id       text NOT NULL UNIQUE CHECK (rc_purchase_id ~ '^[\x21-\x7e]{1,255}$'),
  store                text NOT NULL CHECK (store ~ '^[a-z_]{1,40}$'),
  store_transaction_id text NOT NULL CHECK (store_transaction_id ~ '^[\x21-\x7e]{1,255}$'),
  product_id           text NOT NULL CHECK (length(product_id) BETWEEN 1 AND 255),
  minutes              integer NOT NULL CHECK (minutes BETWEEN 5 AND 2400),
  environment          text CHECK (environment IS NULL OR environment IN ('production', 'sandbox')),
  purchased_at         timestamptz,
  status               text NOT NULL CHECK (status IN ('credited', 'not_credited', 'refunded')),
  -- Why a purchase that was paid for gave no boost.
  not_credited_reason  text CHECK (not_credited_reason IS NULL
                                   OR not_credited_reason IN ('no_profile', 'sandbox')),
  -- What a refund took back.
  refund_outcome       text CHECK (refund_outcome IS NULL OR refund_outcome IN
                                   ('before_credit', 'unused', 'ended_early', 'after_use')),
  boost_id             uuid UNIQUE REFERENCES public.meet_boosts (id) ON DELETE SET NULL,
  last_event_id        text CHECK (last_event_id IS NULL OR length(last_event_id) <= 200),
  created_at           timestamptz NOT NULL DEFAULT now(),
  refunded_at          timestamptz,
  CONSTRAINT meet_boost_purchases_refund CHECK ((status = 'refunded') = (refund_outcome IS NOT NULL)
                                                AND (status = 'refunded') = (refunded_at IS NOT NULL)),
  CONSTRAINT meet_boost_purchases_reason CHECK ((status = 'not_credited') = (not_credited_reason IS NOT NULL))
);
CREATE UNIQUE INDEX meet_boost_purchases_store_tx
  ON public.meet_boost_purchases (store, store_transaction_id);
CREATE INDEX meet_boost_purchases_user ON public.meet_boost_purchases (user_id, created_at DESC);

ALTER TABLE public.meet_boost_purchases ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_boost_purchases FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_boost_purchases FROM PUBLIC, anon, authenticated;
-- The buyer reads their own receipts; RevenueCat's ids and the event id are not client-readable.
GRANT SELECT (id, user_id, product_id, minutes, environment, purchased_at, status, refund_outcome,
              created_at, refunded_at)
  ON public.meet_boost_purchases TO authenticated;
GRANT ALL ON public.meet_boost_purchases TO service_role;
CREATE POLICY meet_boost_purchases_own ON public.meet_boost_purchases FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));

-- ---------------------------------------------------------------------------
-- The Edge Functions' door (service_role only).
-- ---------------------------------------------------------------------------

-- Applies RevenueCat's own record of one purchase: an item of
-- GET /v2/projects/{project_id}/purchases, slimmed by the Edge Function to id, customer_id,
-- original_customer_id, product_id, purchased_at (ms), quantity, status (`owned` | `refunded`),
-- environment, store and store_purchase_identifier. `p_customer_ref` must be the purchase's
-- customer (or original customer) and one of ours.
CREATE FUNCTION public.gateway_meet_boost_purchase_apply(
  p_customer_ref text, p_purchase jsonb, p_event_id text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user     uuid := public.gateway_meet_customer(p_customer_ref);
  v_pid      text;
  v_tx       text;
  v_store    text;
  v_product  text;
  v_status   text;
  v_env      text;
  v_minutes  integer;
  v_qty      integer;
  v_bought   timestamptz;
  v_row      public.meet_boost_purchases%ROWTYPE;
  v_profile  uuid;
  v_boost    public.meet_boosts%ROWTYPE;
  v_start    timestamptz;
  v_outcome  text;
BEGIN
  IF v_user IS NULL THEN
    RETURN 'unknown_customer';
  END IF;
  IF p_purchase IS NULL OR jsonb_typeof(p_purchase) <> 'object' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = 'P0001';
  END IF;
  v_pid := p_purchase ->> 'id';
  v_tx := p_purchase ->> 'store_purchase_identifier';
  v_store := lower(p_purchase ->> 'store');
  v_product := p_purchase ->> 'product_id';
  v_status := p_purchase ->> 'status';
  IF v_pid IS NULL OR v_pid !~ '^[\x21-\x7e]{1,255}$'
     OR v_tx IS NULL OR v_tx !~ '^[\x21-\x7e]{1,255}$'
     OR v_store IS NULL OR v_store !~ '^[a-z_]{1,40}$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = 'P0001';
  END IF;
  -- The Edge Function matched the owner already; this is the second lock on the same door.
  IF p_customer_ref IS DISTINCT FROM p_purchase ->> 'customer_id'
     AND p_customer_ref IS DISTINCT FROM p_purchase ->> 'original_customer_id' THEN
    RETURN 'not_owner';
  END IF;
  v_minutes := private.meet_boost_product_minutes(v_product);
  IF v_minutes IS NULL THEN
    RETURN 'not_a_boost';
  END IF;
  IF v_status IS NULL OR v_status NOT IN ('owned', 'refunded') THEN
    RETURN 'unknown_status';
  END IF;
  v_qty := CASE WHEN p_purchase ->> 'quantity' ~ '^[0-9]{1,2}$'
                THEN least(10, greatest(1, (p_purchase ->> 'quantity')::integer)) ELSE 1 END;
  v_env := CASE WHEN lower(p_purchase ->> 'environment') IN ('production', 'sandbox')
                THEN lower(p_purchase ->> 'environment') END;
  v_bought := CASE WHEN p_purchase ->> 'purchased_at' ~ '^[0-9]{10,15}$'
                   THEN to_timestamp((p_purchase ->> 'purchased_at')::numeric / 1000) END;

  PERFORM pg_advisory_xact_lock(hashtextextended('meet_boost_purchase:' || v_pid, 0));
  SELECT * INTO v_row FROM public.meet_boost_purchases p WHERE p.rc_purchase_id = v_pid FOR UPDATE;

  IF v_row.id IS NOT NULL AND v_row.user_id <> v_user THEN
    PERFORM private.audit_write('meet_boost_purchase.owner_mismatch', 'meet_boost_purchases',
      v_row.id::text, jsonb_build_object('event_id', p_event_id));
    RETURN 'owner_mismatch';
  END IF;
  IF v_row.id IS NULL AND EXISTS (SELECT 1 FROM public.meet_boost_purchases p
                                  WHERE p.store = v_store AND p.store_transaction_id = v_tx) THEN
    RETURN 'duplicate_transaction';
  END IF;

  IF v_status = 'owned' THEN
    IF v_row.id IS NOT NULL THEN
      IF v_row.status = 'refunded' THEN
        -- A reversed refund (App Store only) is recorded, not re-granted: support decides.
        PERFORM private.audit_write('meet_boost_purchase.refund_reversed', 'meet_boost_purchases',
          v_row.id::text, jsonb_build_object('event_id', p_event_id));
      END IF;
      RETURN 'already_applied';
    END IF;

    SELECT mp.id INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_user;
    IF v_profile IS NULL OR (v_env = 'sandbox' AND NOT coalesce(
         (private.remote_config_json('meet.vip.accept_sandbox') #>> '{}')::boolean, true)) THEN
      INSERT INTO public.meet_boost_purchases (user_id, rc_purchase_id, store, store_transaction_id,
        product_id, minutes, environment, purchased_at, status, not_credited_reason, last_event_id)
      VALUES (v_user, v_pid, v_store, v_tx, left(v_product, 255), v_minutes * v_qty, v_env, v_bought,
              'not_credited', CASE WHEN v_profile IS NULL THEN 'no_profile' ELSE 'sandbox' END,
              left(p_event_id, 200))
      RETURNING * INTO v_row;
      PERFORM private.audit_write('meet_boost_purchase.not_credited', 'meet_boost_purchases',
        v_row.id::text, jsonb_build_object('reason', v_row.not_credited_reason, 'event_id', p_event_id));
      RETURN 'not_credited';
    END IF;

    -- The same lock `meet_boost` takes, so a free boost and a paid one never overlap.
    PERFORM pg_advisory_xact_lock(hashtextextended('meet_boost:' || v_profile::text, 0));
    SELECT greatest(now(), coalesce(max(b.ends_at), now())) INTO v_start
    FROM public.meet_boosts b WHERE b.profile_id = v_profile AND b.ends_at > now();
    INSERT INTO public.meet_boosts (profile_id, source, starts_at, ends_at)
    VALUES (v_profile, 'purchase', v_start, v_start + make_interval(mins => v_minutes * v_qty))
    RETURNING * INTO v_boost;
    INSERT INTO public.meet_boost_purchases (user_id, rc_purchase_id, store, store_transaction_id,
      product_id, minutes, environment, purchased_at, status, boost_id, last_event_id)
    VALUES (v_user, v_pid, v_store, v_tx, left(v_product, 255), v_minutes * v_qty, v_env, v_bought,
            'credited', v_boost.id, left(p_event_id, 200))
    RETURNING * INTO v_row;
    PERFORM private.audit_write('meet_boost_purchase.credited', 'meet_boost_purchases', v_row.id::text,
      jsonb_build_object('minutes', v_row.minutes, 'environment', v_env, 'event_id', p_event_id));
    RETURN 'credited';
  END IF;

  -- Refunded.
  IF v_row.id IS NULL THEN
    INSERT INTO public.meet_boost_purchases (user_id, rc_purchase_id, store, store_transaction_id,
      product_id, minutes, environment, purchased_at, status, refund_outcome, refunded_at,
      last_event_id)
    VALUES (v_user, v_pid, v_store, v_tx, left(v_product, 255), v_minutes * v_qty, v_env, v_bought,
            'refunded', 'before_credit', now(), left(p_event_id, 200))
    RETURNING * INTO v_row;
    v_outcome := 'before_credit';
  ELSIF v_row.status = 'refunded' THEN
    RETURN 'already_applied';
  ELSE
    SELECT * INTO v_boost FROM public.meet_boosts b WHERE b.id = v_row.boost_id FOR UPDATE;
    IF v_boost.id IS NULL THEN
      v_outcome := 'unused';
    ELSIF v_boost.starts_at >= now() THEN
      DELETE FROM public.meet_boosts b WHERE b.id = v_boost.id;
      v_outcome := 'unused';
    ELSIF v_boost.ends_at > now() THEN
      UPDATE public.meet_boosts b SET ends_at = now() WHERE b.id = v_boost.id;
      v_outcome := 'ended_early';
    ELSE
      v_outcome := 'after_use';
    END IF;
    UPDATE public.meet_boost_purchases p
       SET status = 'refunded', refund_outcome = v_outcome, refunded_at = now(),
           not_credited_reason = NULL, last_event_id = coalesce(left(p_event_id, 200), p.last_event_id)
     WHERE p.id = v_row.id;
  END IF;
  PERFORM private.audit_write('meet_boost_purchase.refunded', 'meet_boost_purchases', v_row.id::text,
    jsonb_build_object('outcome', v_outcome, 'event_id', p_event_id));
  RETURN 'refunded';
END $$;
REVOKE ALL ON FUNCTION public.gateway_meet_boost_purchase_apply(text, jsonb, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_meet_boost_purchase_apply(text, jsonb, text) TO service_role;

-- ---------------------------------------------------------------------------
-- The status the boost sheet reads, restated from 20261206160000 with what the purchases add:
-- `active_until` runs to the end of a queued paid boost, and `paid_enabled` says whether the
-- sheet may sell one (the `meet.vip` flag, which already gates store purchases, and
-- `meet.boost.paid.enabled`). The store still has to offer a package before the button opens.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.meet_boost_status()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_me      uuid;
  v_country char(2);
  v_active  timestamptz;
  v_last    timestamptz;
  v_next    timestamptz;
  v_paid    jsonb := private.remote_config_json('meet.boost.paid');
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', false);
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  SELECT CASE WHEN bool_or(now() >= b.starts_at AND now() < b.ends_at)
              THEN max(b.ends_at) FILTER (WHERE b.ends_at > now()) END,
         max(b.starts_at) FILTER (WHERE b.source = 'weekly_perk')
  INTO v_active, v_last
  FROM public.meet_boosts b WHERE b.profile_id = v_me;
  v_next := v_last + make_interval(days => private.meet_cfg_int('meet.boost', 'weekly_free_days', 7, 1, 31));
  RETURN jsonb_build_object(
    'has_perk', private.meet_has_perk(v_uid, 'weekly_boost'),
    'active_until', v_active,
    'next_free_at', CASE WHEN v_next > now() THEN v_next END,
    'minutes', private.meet_cfg_int('meet.boost', 'profile_minutes', 30, 5, 240),
    'paid_enabled', v_me IS NOT NULL
                    AND coalesce(jsonb_typeof(v_paid -> 'enabled') = 'boolean'
                                 AND (v_paid ->> 'enabled')::boolean, false)
                    AND jsonb_typeof(v_paid -> 'products') = 'object'
                    AND v_paid -> 'products' <> '{}'::jsonb
                    AND private.meet_flag_on('meet.vip', v_uid, v_country));
END $$;
