-- Suskii Meet VIP through RevenueCat (ADR-0035): Google Play Billing on Android, Apple in-app
-- purchase on iOS, RevenueCat as the subscription manager. Replaces ADR-0028's own-verification
-- design for the subscription; Cowrie packs are not part of this.
--
-- The server never takes the app's word for a subscription. RevenueCat's webhook (authenticated
-- by a shared header, the only scheme RevenueCat offers) is stored raw and de-duplicated, and then
-- the Edge Function asks RevenueCat's v2 API for the customer's subscriptions; only that answer
-- reaches `gateway_meet_subscription_apply`. `gives_access` is RevenueCat's own access verdict.
--
-- RevenueCat knows a person by `customer_ref`, a random UUID minted here, never an email, phone
-- or auth id, so the vendor holds nothing that names anyone and erasure only has to drop the row.

-- ---------------------------------------------------------------------------
-- Gateways: RevenueCat events go through the same webhook pipeline as the payment gateways.
-- ('console' is repeated from 20261205130000 so this migration does not depend on its order.)
-- ---------------------------------------------------------------------------
ALTER TABLE public.webhook_events DROP CONSTRAINT webhook_events_gateway_check;
ALTER TABLE public.webhook_events ADD CONSTRAINT webhook_events_gateway_check
  CHECK (gateway IN ('flutterwave', 'paystack', 'stripe', 'console', 'revenuecat'));

-- ---------------------------------------------------------------------------
-- The billing identity and the subscription state.
-- ---------------------------------------------------------------------------
CREATE TABLE public.meet_billing_customers (
  user_id      uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  customer_ref uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
  created_at   timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.meet_billing_customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_billing_customers FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_billing_customers FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.meet_billing_customers TO service_role;

CREATE TABLE public.meet_subscriptions (
  user_id                uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  entitlement            text NOT NULL DEFAULT 'vip' CHECK (entitlement = 'vip'),
  gives_access           boolean NOT NULL DEFAULT false,
  status                 text CHECK (status IS NULL OR status IN ('trialing', 'active', 'expired',
                           'in_grace_period', 'in_billing_retry', 'paused', 'unknown', 'incomplete')),
  store                  text CHECK (store IS NULL OR length(store) <= 40),
  product_id             text CHECK (product_id IS NULL OR length(product_id) <= 200),
  environment            text CHECK (environment IS NULL OR environment IN ('production', 'sandbox')),
  auto_renewal_status    text CHECK (auto_renewal_status IS NULL OR length(auto_renewal_status) <= 60),
  current_period_ends_at timestamptz,
  last_event_id          text CHECK (last_event_id IS NULL OR length(last_event_id) <= 200),
  checked_at             timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.meet_subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_subscriptions FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_subscriptions FROM PUBLIC, anon, authenticated;
GRANT SELECT (user_id, gives_access, status, store, product_id, environment, auto_renewal_status,
              current_period_ends_at, checked_at)
  ON public.meet_subscriptions TO authenticated;
GRANT ALL ON public.meet_subscriptions TO service_role;
CREATE POLICY meet_subscriptions_own ON public.meet_subscriptions FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));

-- Sandbox purchases (Play license testers, Apple sandbox) count unless this is set to false:
-- testers buy against the real backend, as ADR-0028 already decided for Play.
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('meet.vip.accept_sandbox', NULL, 'true', false)
ON CONFLICT DO NOTHING;

-- ---------------------------------------------------------------------------
-- Is this person VIP right now? The one question every perk asks.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_is_vip(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce((
    SELECT s.gives_access
       AND (s.current_period_ends_at IS NULL OR s.current_period_ends_at > now())
       AND (s.environment IS DISTINCT FROM 'sandbox'
            OR coalesce((private.remote_config_json('meet.vip.accept_sandbox') #>> '{}')::boolean, true))
    FROM public.meet_subscriptions s WHERE s.user_id = p_user), false);
$$;
REVOKE ALL ON FUNCTION private.meet_is_vip(uuid) FROM PUBLIC;

-- The perk: the daily allowances already carry a `vip` figure (meet.limits.likes_per_day,
-- meet.limits.winks_per_day); a VIP caller gets it instead of the member one. Still capped by
-- `ceiling`. Every caller of meet_allowance passes a member field, so this is the one place.
CREATE OR REPLACE FUNCTION private.meet_allowance(p_key text, p_member_field text, p_default integer)
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH c AS (SELECT private.remote_config_json(p_key) AS v),
  f AS (
    SELECT CASE
      WHEN p_member_field IN ('member', 'member_free')
       AND jsonb_typeof(c.v -> 'vip') = 'number'
       AND (SELECT auth.uid()) IS NOT NULL
       AND private.meet_is_vip((SELECT auth.uid()))
      THEN 'vip' ELSE p_member_field END AS field
    FROM c)
  SELECT greatest(0, CASE
    WHEN jsonb_typeof(c.v) = 'number' THEN (c.v #>> '{}')::integer
    WHEN jsonb_typeof(c.v) = 'object' AND jsonb_typeof(c.v -> f.field) = 'number' THEN
      least((c.v ->> f.field)::integer,
            coalesce(CASE WHEN jsonb_typeof(c.v -> 'ceiling') = 'number'
                          THEN (c.v ->> 'ceiling')::integer END, 2147483647))
    ELSE p_default END)
  FROM c, f;
$$;

-- ---------------------------------------------------------------------------
-- What the app calls.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.meet_billing_customer_ref()
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_ref uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'ERR_UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.meet_billing_customers (user_id) VALUES (v_uid) ON CONFLICT (user_id) DO NOTHING;
  SELECT customer_ref INTO v_ref FROM public.meet_billing_customers WHERE user_id = v_uid;
  RETURN v_ref;
END $$;
REVOKE ALL ON FUNCTION public.meet_billing_customer_ref() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_billing_customer_ref() TO authenticated;

CREATE FUNCTION public.my_meet_subscription()
RETURNS TABLE (is_vip boolean, status text, store text, product_id text, environment text,
               current_period_ends_at timestamptz, will_renew boolean)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'ERR_UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;
  RETURN QUERY
  SELECT private.meet_is_vip(v_uid), s.status, s.store, s.product_id, s.environment,
         s.current_period_ends_at,
         CASE WHEN s.auto_renewal_status IS NULL THEN NULL
              ELSE s.auto_renewal_status = 'will_renew' END
  FROM (SELECT 1) one
  LEFT JOIN public.meet_subscriptions s ON s.user_id = v_uid;
END $$;
REVOKE ALL ON FUNCTION public.my_meet_subscription() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_meet_subscription() TO authenticated;

-- ---------------------------------------------------------------------------
-- The Edge Functions' door (service_role only).
-- ---------------------------------------------------------------------------

-- Who a RevenueCat app user id is. NULL for an id we never minted (an anonymous
-- `$RCAnonymousID:`, or another project's), which the webhook acknowledges and ignores.
CREATE FUNCTION public.gateway_meet_customer(p_customer_ref text)
RETURNS uuid
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT c.user_id FROM public.meet_billing_customers c
  WHERE p_customer_ref ~ '^[0-9a-fA-F-]{36}$' AND c.customer_ref = p_customer_ref::uuid;
$$;
REVOKE ALL ON FUNCTION public.gateway_meet_customer(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_meet_customer(text) TO service_role;

-- Applies RevenueCat's answer for one customer: `p_subscriptions` is the `items` array of
-- GET /v2/projects/{project}/customers/{customer}/subscriptions. The item that gives access and
-- runs longest wins; with none giving access, the most recent one is kept for its status.
CREATE FUNCTION public.gateway_meet_subscription_apply(
  p_customer_ref text, p_subscriptions jsonb, p_event_id text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user uuid := public.gateway_meet_customer(p_customer_ref);
  v_item jsonb;
  v_ends timestamptz;
BEGIN
  IF v_user IS NULL THEN
    RETURN 'unknown_customer';
  END IF;
  IF p_subscriptions IS NULL OR jsonb_typeof(p_subscriptions) <> 'array' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = 'P0001';
  END IF;

  SELECT i INTO v_item
  FROM jsonb_array_elements(p_subscriptions) i
  ORDER BY coalesce((i ->> 'gives_access')::boolean, false) DESC,
           (i ->> 'current_period_ends_at')::numeric DESC NULLS LAST
  LIMIT 1;

  IF v_item IS NULL THEN
    UPDATE public.meet_subscriptions
       SET gives_access = false, checked_at = now(), last_event_id = coalesce(p_event_id, last_event_id)
     WHERE user_id = v_user;
    RETURN 'none';
  END IF;

  v_ends := CASE WHEN v_item ->> 'current_period_ends_at' ~ '^[0-9]+$'
                 THEN to_timestamp((v_item ->> 'current_period_ends_at')::numeric / 1000) END;

  INSERT INTO public.meet_subscriptions AS s
    (user_id, gives_access, status, store, product_id, environment, auto_renewal_status,
     current_period_ends_at, last_event_id, checked_at)
  VALUES (v_user,
          coalesce((v_item ->> 'gives_access')::boolean, false),
          CASE WHEN v_item ->> 'status' IN ('trialing', 'active', 'expired', 'in_grace_period',
                    'in_billing_retry', 'paused', 'unknown', 'incomplete')
               THEN v_item ->> 'status' ELSE 'unknown' END,
          left(v_item ->> 'store', 40),
          left(v_item ->> 'product_id', 200),
          CASE WHEN v_item ->> 'environment' IN ('production', 'sandbox')
               THEN v_item ->> 'environment' END,
          left(v_item ->> 'auto_renewal_status', 60),
          v_ends, left(p_event_id, 200), now())
  ON CONFLICT (user_id) DO UPDATE SET
    gives_access = excluded.gives_access, status = excluded.status, store = excluded.store,
    product_id = excluded.product_id, environment = excluded.environment,
    auto_renewal_status = excluded.auto_renewal_status,
    current_period_ends_at = excluded.current_period_ends_at,
    last_event_id = coalesce(excluded.last_event_id, s.last_event_id), checked_at = now();

  PERFORM private.audit_write('meet_subscription.applied', 'meet_subscriptions', v_user::text,
    jsonb_build_object('gives_access', coalesce((v_item ->> 'gives_access')::boolean, false),
                       'status', v_item ->> 'status', 'environment', v_item ->> 'environment',
                       'event_id', p_event_id));
  RETURN CASE WHEN coalesce((v_item ->> 'gives_access')::boolean, false) THEN 'vip' ELSE 'none' END;
END $$;
REVOKE ALL ON FUNCTION public.gateway_meet_subscription_apply(text, jsonb, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_meet_subscription_apply(text, jsonb, text) TO service_role;

-- The ref for a signed-in caller of `meet-subscription` sync, minted if missing.
CREATE FUNCTION public.gateway_meet_customer_ref_for(p_user uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_ref uuid;
BEGIN
  INSERT INTO public.meet_billing_customers (user_id) VALUES (p_user) ON CONFLICT (user_id) DO NOTHING;
  SELECT customer_ref INTO v_ref FROM public.meet_billing_customers WHERE user_id = p_user;
  RETURN v_ref;
END $$;
REVOKE ALL ON FUNCTION public.gateway_meet_customer_ref_for(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_meet_customer_ref_for(uuid) TO service_role;
