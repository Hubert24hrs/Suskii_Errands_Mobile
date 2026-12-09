-- Meet subscription tiers: Premium, Gold and VIP (owner brief 2026-12-06, ADR-0035 amended).
--
-- One subscription row per person becomes one row per entitlement. RevenueCat's v2
-- subscription object carries `entitlements.items[].lookup_key`; the Edge Functions pass those
-- lookup keys through, and each of `premium`, `gold` and `vip` is applied on its own.
--
-- Stacking (owner decision): Gold includes Premium; VIP is a separate add-on that stacks with
-- either. That rule lives in private.meet_has_entitlement and nowhere else.
--
-- Perks are configuration (`meet.tiers`), so the owner moves a perk between tiers without a
-- migration. A perk with nothing behind it yet (ad_free, event_fee_waiver) is still recorded:
-- ads and paid events are planned, and when they land they ask private.meet_has_perk rather
-- than inventing their own idea of who paid.

-- ---------------------------------------------------------------------------
-- One row per entitlement.
-- ---------------------------------------------------------------------------
ALTER TABLE public.meet_subscriptions DROP CONSTRAINT meet_subscriptions_entitlement_check;
ALTER TABLE public.meet_subscriptions ALTER COLUMN entitlement DROP DEFAULT;
ALTER TABLE public.meet_subscriptions ADD CONSTRAINT meet_subscriptions_entitlement_check
  CHECK (entitlement IN ('premium', 'gold', 'vip'));
ALTER TABLE public.meet_subscriptions DROP CONSTRAINT meet_subscriptions_pkey;
ALTER TABLE public.meet_subscriptions ADD PRIMARY KEY (user_id, entitlement);
GRANT SELECT (entitlement) ON public.meet_subscriptions TO authenticated;

-- ---------------------------------------------------------------------------
-- The perk catalogue and the tiered allowances.
-- ---------------------------------------------------------------------------
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('meet.tiers', NULL, '{
     "premium": {"perks": ["more_likes", "more_chats", "profile_visitors", "direct_requests", "ad_free"]},
     "gold":    {"includes": ["premium"],
                 "perks": ["unlimited_likes", "unlimited_chats", "see_likes", "rewind", "extra_tabs",
                           "full_map", "weekly_boost", "event_fee_waiver"]},
     "vip":     {"perks": ["priority_visibility", "vip_badge", "chat_themes", "read_receipts"]}
   }', true)
ON CONFLICT (key, country_code) DO UPDATE SET value = excluded.value;

-- "Unlimited" is the ceiling: a fair-use cap that stops a script, not a person. The paywall says so.
UPDATE public.remote_config SET value = '{"member": 50, "premium": 200, "gold": 300, "ceiling": 300}'
WHERE key = 'meet.limits.likes_per_day' AND country_code IS NULL;
UPDATE public.remote_config SET value = '{"member_free": 10, "premium": 100, "gold": 150, "ceiling": 150}'
WHERE key = 'meet.limits.winks_per_day' AND country_code IS NULL;

-- A renewal reaches us after the period it starts: the store charges, then RevenueCat's webhook
-- arrives, minutes later (seven on the Test Store, 2026-12-06). A plan set to renew keeps its perks
-- for this long past its period end; one set to lapse ends with its period.
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('meet.vip.renewal_grace_minutes', NULL, '60', false)
ON CONFLICT DO NOTHING;

-- ---------------------------------------------------------------------------
-- The questions every perk asks.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_entitlement_active(p_user uuid, p_entitlement text)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce((
    SELECT s.gives_access
       AND (s.current_period_ends_at IS NULL OR s.current_period_ends_at > now()
            OR (s.auto_renewal_status = 'will_renew'
                AND s.current_period_ends_at > now() - make_interval(mins => coalesce(
                  (SELECT least((c.v #>> '{}')::integer, 1440)
                   FROM (SELECT private.remote_config_json('meet.vip.renewal_grace_minutes') AS v) c
                   WHERE jsonb_typeof(c.v) = 'number' AND (c.v #>> '{}') ~ '^[0-9]{1,6}$'), 60))))
       AND (s.environment IS DISTINCT FROM 'sandbox'
            OR coalesce((private.remote_config_json('meet.vip.accept_sandbox') #>> '{}')::boolean, true))
    FROM public.meet_subscriptions s
    WHERE s.user_id = p_user AND s.entitlement = p_entitlement), false);
$$;
REVOKE ALL ON FUNCTION private.meet_entitlement_active(uuid, text) FROM PUBLIC;

-- Does this person hold `p_entitlement`, directly or through a tier that includes it?
CREATE FUNCTION private.meet_has_entitlement(p_user uuid, p_entitlement text)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT p_user IS NOT NULL AND (
    private.meet_entitlement_active(p_user, p_entitlement)
    OR EXISTS (
      SELECT 1 FROM jsonb_each(coalesce(private.remote_config_json('meet.tiers'), '{}'::jsonb)) t(tier, def)
      WHERE jsonb_typeof(t.def -> 'includes') = 'array'
        AND t.def -> 'includes' ? p_entitlement
        AND private.meet_entitlement_active(p_user, t.tier)));
$$;
REVOKE ALL ON FUNCTION private.meet_has_entitlement(uuid, text) FROM PUBLIC;

-- The entitlements a person holds, inclusions expanded, in a stable order.
CREATE FUNCTION private.meet_entitlements(p_user uuid)
RETURNS text[]
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce(array_agg(e ORDER BY o), '{}')
  FROM unnest(ARRAY['premium', 'gold', 'vip']) WITH ORDINALITY u(e, o)
  WHERE private.meet_has_entitlement(p_user, e);
$$;
REVOKE ALL ON FUNCTION private.meet_entitlements(uuid) FROM PUBLIC;

CREATE FUNCTION private.meet_has_perk(p_user uuid, p_perk text)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM jsonb_each(coalesce(private.remote_config_json('meet.tiers'), '{}'::jsonb)) t(tier, def)
    WHERE jsonb_typeof(t.def -> 'perks') = 'array' AND t.def -> 'perks' ? p_perk
      AND t.tier = ANY (private.meet_entitlements(p_user)));
$$;
REVOKE ALL ON FUNCTION private.meet_has_perk(uuid, text) FROM PUBLIC;

-- Kept for its callers: VIP is now the add-on entitlement only.
CREATE OR REPLACE FUNCTION private.meet_is_vip(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT private.meet_has_entitlement(p_user, 'vip');
$$;

-- The best figure among the member field and every tier the caller holds, under `ceiling`.
CREATE OR REPLACE FUNCTION private.meet_allowance(p_key text, p_member_field text, p_default integer)
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH c AS (SELECT private.remote_config_json(p_key) AS v),
  held AS (
    SELECT CASE WHEN p_member_field IN ('member', 'member_free') AND (SELECT auth.uid()) IS NOT NULL
                THEN private.meet_entitlements((SELECT auth.uid())) ELSE '{}'::text[] END AS tiers),
  best AS (
    SELECT max((c.v ->> f)::integer) AS n
    FROM c, held, unnest(p_member_field || held.tiers) f
    WHERE jsonb_typeof(c.v -> f) = 'number')
  SELECT greatest(0, CASE
    WHEN jsonb_typeof(c.v) = 'number' THEN (c.v #>> '{}')::integer
    WHEN jsonb_typeof(c.v) = 'object' AND best.n IS NOT NULL THEN
      least(best.n, coalesce(CASE WHEN jsonb_typeof(c.v -> 'ceiling') = 'number'
                                  THEN (c.v ->> 'ceiling')::integer END, 2147483647))
    ELSE p_default END)
  FROM c, best;
$$;

-- ---------------------------------------------------------------------------
-- What the app calls.
-- ---------------------------------------------------------------------------

-- Everything the paywall and the Me tab need: what is held, what it unlocks, and per held
-- entitlement its period and renewal. Prices are not here: the store's localised price string is
-- the only price the app shows.
CREATE FUNCTION public.my_meet_entitlements()
RETURNS jsonb
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_held text[];
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'ERR_UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;
  v_held := private.meet_entitlements(v_uid);
  RETURN jsonb_build_object(
    'entitlements', to_jsonb(v_held),
    'perks', coalesce((
      SELECT jsonb_agg(DISTINCT p ORDER BY p)
      FROM jsonb_each(coalesce(private.remote_config_json('meet.tiers'), '{}'::jsonb)) t(tier, def),
           jsonb_array_elements_text(CASE WHEN jsonb_typeof(t.def -> 'perks') = 'array'
                                          THEN t.def -> 'perks' ELSE '[]' END) p
      WHERE t.tier = ANY (v_held)), '[]'),
    'subscriptions', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
               'entitlement', s.entitlement,
               'active', private.meet_entitlement_active(v_uid, s.entitlement),
               'status', s.status, 'store', s.store, 'product_id', s.product_id,
               'environment', s.environment, 'current_period_ends_at', s.current_period_ends_at,
               'will_renew', CASE WHEN s.auto_renewal_status IS NULL THEN NULL
                                  ELSE s.auto_renewal_status = 'will_renew' END)
             ORDER BY s.entitlement)
      FROM public.meet_subscriptions s WHERE s.user_id = v_uid), '[]'));
END $$;
REVOKE ALL ON FUNCTION public.my_meet_entitlements() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_meet_entitlements() TO authenticated;

-- Unchanged shape for the VIP page already built: it reads the `vip` row only.
CREATE OR REPLACE FUNCTION public.my_meet_subscription()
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
  LEFT JOIN public.meet_subscriptions s ON s.user_id = v_uid AND s.entitlement = 'vip';
END $$;

-- ---------------------------------------------------------------------------
-- The Edge Functions' door: apply RevenueCat's answer per entitlement.
-- ---------------------------------------------------------------------------

-- `p_subscriptions` items carry `entitlements` (lookup keys). An item without that field came
-- from an Edge Function deployed before this migration and is read as `vip`, which was the only
-- entitlement then. For each entitlement the item that gives access and runs longest wins; an
-- entitlement no item names any more loses access. Returns the entitlements now giving access,
-- comma-separated, or 'none'.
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
    ORDER BY coalesce((i ->> 'gives_access')::boolean, false) DESC,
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

    INSERT INTO public.meet_subscriptions AS s
      (user_id, entitlement, gives_access, status, store, product_id, environment, auto_renewal_status,
       current_period_ends_at, last_event_id, checked_at)
    VALUES (v_user, v_ent,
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
    ON CONFLICT (user_id, entitlement) DO UPDATE SET
      gives_access = excluded.gives_access, status = excluded.status, store = excluded.store,
      product_id = excluded.product_id, environment = excluded.environment,
      auto_renewal_status = excluded.auto_renewal_status,
      current_period_ends_at = excluded.current_period_ends_at,
      last_event_id = coalesce(excluded.last_event_id, s.last_event_id), checked_at = now();

    IF coalesce((v_item ->> 'gives_access')::boolean, false) THEN
      v_access := v_access || v_ent;
    END IF;
  END LOOP;

  PERFORM private.audit_write('meet_subscription.applied', 'meet_subscriptions', v_user::text,
    jsonb_build_object('giving_access', to_jsonb(v_access), 'event_id', p_event_id));
  RETURN CASE WHEN cardinality(v_access) = 0 THEN 'none' ELSE array_to_string(v_access, ',') END;
END $$;
