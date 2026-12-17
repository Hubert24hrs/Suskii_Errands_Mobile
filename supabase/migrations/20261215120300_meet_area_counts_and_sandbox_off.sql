-- Audit 2026-12-14, finding M.3 (Low), two halves.
--
-- 1. Explore's area headers (`meet_explore` -> `areas`) counted every area in the caller's pool,
--    ones and twos included, while the Gold area map (`meet_area_map`, OD-64's safer version)
--    shows an area only when it holds at least `meet.map.min_count` people. A count of one points
--    at a person. The headers now apply the map's rule, and the rule lives in one function both
--    of them ask, so the two cannot drift apart. Both also counted people the viewer is never
--    shown (a hidden errand contact, a suspended member), so even an area over the threshold
--    pointed at them as count minus cards; they now count only people who pass the card filter.
--    The app already falls back to the number of cards it is showing when an area comes back
--    without a count.
--
-- 2. `meet.vip.accept_sandbox` shipped `true` (ADR-0035 item 6), so a production database built
--    from the migrations treated store test purchases (Play license testers, Apple sandbox,
--    RevenueCat's Test Store) as paid ones: their subscriptions gave perks and their boosts were
--    credited. It ships `false` now. The code also reads a missing row, a null or a value that is
--    not a JSON boolean as `false`; before, a missing row meant `true` and a malformed value
--    raised inside every entitlement check. The dev and CI seed turns it on. An environment that
--    tests with store test purchases (staging) has to opt in explicitly with that one row.

-- ---------------------------------------------------------------------------
-- 1. One threshold for every per-area count.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_area_min_count()
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT private.meet_cfg_int('meet.map', 'min_count', 3, 3, 50);
$$;
REVOKE ALL ON FUNCTION private.meet_area_min_count() FROM PUBLIC;

-- Per-area counts over pool members, as (city_code, n), for areas at or above the threshold.
-- Only people the viewer could be shown are counted (`meet_pool_admits`, the card filter): a
-- count that includes a hidden errand contact or a suspended member singles them out as
-- count minus cards. Admission costs a few lookups per person, so it runs only for members of
-- areas whose raw count already reaches the threshold; an admitted count is never larger.
CREATE FUNCTION private.meet_area_counts(p_viewer uuid, p_viewer_hides boolean, p_user uuid[],
                                         p_hides boolean[], p_area text[])
RETURNS TABLE (area_city_code text, n integer)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH lim AS MATERIALIZED (SELECT private.meet_area_min_count() AS n),
  members AS MATERIALIZED (
    SELECT m.user_id, m.hides, m.area
    FROM unnest(p_user, p_hides, p_area) AS m (user_id, hides, area)
    WHERE m.area IS NOT NULL),
  candidates AS MATERIALIZED (
    SELECT m.* FROM members m
    WHERE m.area IN (SELECT x.area FROM members x GROUP BY x.area
                     HAVING count(*) >= (SELECT lim.n FROM lim))),
  admitted AS (
    SELECT c.area, count(*)::integer AS n
    FROM candidates c
    WHERE private.meet_pool_admits(p_viewer, p_viewer_hides, c.user_id, c.hides)
    GROUP BY c.area)
  SELECT a.area, a.n FROM admitted a WHERE a.n >= (SELECT lim.n FROM lim);
$$;
REVOKE ALL ON FUNCTION private.meet_area_counts(uuid, boolean, uuid[], boolean[], text[]) FROM PUBLIC;

-- meet_area_map (20261206160000), restated whole: counts come from meet_area_counts.
CREATE OR REPLACE FUNCTION public.meet_area_map()
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_country char(2);
  v_hides   boolean;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.nearby', true);
  PERFORM private.meet_require_perk(v_uid, 'full_map');
  SELECT mp.country_code, mp.hide_from_errand_contacts INTO v_country, v_hides
  FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  RETURN QUERY
  SELECT jsonb_build_object(
           'city_code', c.code, 'area_label', c.name, 'count', g.n,
           'lat', round(extensions.ST_Y(c.center::extensions.geometry)::numeric, 2),
           'lng', round(extensions.ST_X(c.center::extensions.geometry)::numeric, 2))
  FROM (SELECT coalesce(array_agg(p.user_id), '{}'::uuid[]) AS u,
               coalesce(array_agg(p.hide_errands), '{}'::boolean[]) AS h,
               coalesce(array_agg(t.area_city_code), '{}'::text[]) AS a
        FROM private.meet_pool(v_uid, private.meet_local_today(v_uid) - 6) p
        JOIN public.meet_profiles t ON t.id = p.profile_id) pool
  CROSS JOIN LATERAL private.meet_area_counts(v_uid, v_hides, pool.u, pool.h, pool.a) g
  JOIN public.cities c ON c.country_code = v_country AND c.code = g.area_city_code
  WHERE c.center IS NOT NULL
  ORDER BY g.n DESC, c.name;
END $$;
REVOKE ALL ON FUNCTION public.meet_area_map() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_area_map() TO authenticated;

-- meet_explore (20261206170000), restated whole: `areas` comes from meet_area_counts.
CREATE OR REPLACE FUNCTION public.meet_explore(p_tab text DEFAULT 'nearby', p_offset integer DEFAULT 0,
                                               p_limit integer DEFAULT 24)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_me       public.meet_profiles%ROWTYPE;
  v_day      date;
  v_set      public.meet_daily_sets%ROWTYPE;
  v_counter  public.meet_daily_counters%ROWTYPE;
  v_capped   boolean;
  v_room     integer;
  v_spot     uuid[];
  v_ids      uuid[];
  v_fresh    integer;
  v_areas    jsonb;
  -- Today's pool, read once and held column by column (plpgsql_check cannot see a temp table).
  v_pool_pid      uuid[];
  v_pool_puid     uuid[];
  v_pool_km       double precision[];
  v_pool_new      boolean[];
  v_pool_shuffle  text[];
  v_pool_hide     boolean[];
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.nearby', true);
  IF p_tab IS NULL OR p_tab NOT IN ('nearby', 'online', 'popular', 'new_here', 'same_goal')
     OR p_offset IS NULL OR p_offset NOT BETWEEN 0 AND 480
     OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_day := private.meet_local_today(v_uid);
  PERFORM private.meet_ensure_daily_set(v_uid);
  SELECT * INTO v_set FROM public.meet_daily_sets s
  WHERE s.user_id = v_uid AND s.set_date = v_day
  FOR UPDATE;
  v_counter := private.meet_lock_counters(v_uid, v_day);
  v_capped := NOT private.meet_has_perk(v_uid, 'extra_tabs');
  v_room := CASE WHEN v_capped
                 THEN least(500, greatest(0, coalesce(private.remote_config_int('meet.nearby.max_per_day'), 72)))
                      - v_counter.nearby_seen
                 ELSE 500 END;

  SELECT coalesce(array_agg(p.profile_id), '{}'::uuid[]), coalesce(array_agg(p.user_id), '{}'::uuid[]),
         coalesce(array_agg(p.km), '{}'::double precision[]), coalesce(array_agg(p.newcomer), '{}'::boolean[]),
         coalesce(array_agg(p.shuffle), '{}'::text[]), coalesce(array_agg(p.hide_errands), '{}'::boolean[])
  INTO v_pool_pid, v_pool_puid, v_pool_km, v_pool_new, v_pool_shuffle, v_pool_hide
  FROM private.meet_pool(v_uid, v_day - 6) p
  WHERE NOT (p.profile_id = ANY (v_set.acted));

  SELECT coalesce(array_agg(x.profile_id ORDER BY x.ends_at), '{}') INTO v_spot
  FROM (SELECT p.profile_id, max(b.ends_at) AS ends_at
        FROM unnest(v_pool_pid, v_pool_puid, v_pool_km, v_pool_new, v_pool_shuffle, v_pool_hide)
             AS p (profile_id, user_id, km, newcomer, shuffle, hide_errands)
        JOIN public.meet_boosts b ON b.profile_id = p.profile_id
                                 AND now() >= b.starts_at AND now() < b.ends_at
        WHERE private.meet_pool_admits(v_uid, v_me.hide_from_errand_contacts, p.user_id, p.hide_errands)
        GROUP BY p.profile_id
        ORDER BY max(b.ends_at)
        LIMIT private.meet_cfg_int('meet.explore', 'spotlight_max', 20, 1, 50)) x;

  WITH tiers AS MATERIALIZED (SELECT * FROM private.meet_tier_ranks()),
  ranked AS (
    SELECT p.profile_id, p.user_id, p.hide_errands,
           row_number() OVER (ORDER BY
             CASE WHEN p_tab = 'popular' THEN -(SELECT count(*) FROM public.meet_swipes s
                    WHERE s.to_profile_id = p.profile_id AND s.action = 'like'
                      AND s.created_at > now() - make_interval(days => private.meet_cfg_int(
                            'meet.explore', 'popular_days', 7, 1, 30))) END,
             CASE WHEN p_tab = 'online' THEN -extract(epoch FROM pr.last_seen_at) END,
             coalesce(t.rank, 3), round(p.km), p.shuffle) AS ord
    FROM unnest(v_pool_pid, v_pool_puid, v_pool_km, v_pool_new, v_pool_shuffle, v_pool_hide)
             AS p (profile_id, user_id, km, newcomer, shuffle, hide_errands)
    JOIN public.meet_profiles mp ON mp.id = p.profile_id
    LEFT JOIN public.meet_presence pr ON pr.user_id = p.user_id
    LEFT JOIN tiers t ON t.user_id = p.user_id
    WHERE (p_tab <> 'online' OR pr.last_seen_at > now() - make_interval(mins => private.meet_cfg_int(
             'meet.presence', 'recent_minutes', 60, 5, 1440)))
      AND (p_tab <> 'new_here' OR p.newcomer)
      AND NOT (p.profile_id = ANY (v_spot))
      AND (p_tab <> 'same_goal' OR mp.intent = v_me.intent)),
  admitted AS (
    SELECT a.profile_id, row_number() OVER (ORDER BY a.ord) AS ord
    FROM ranked a
    WHERE a.ord <= (p_offset + p_limit) * 3
      AND private.meet_pool_admits(v_uid, v_me.hide_from_errand_contacts, a.user_id, a.hide_errands))
  SELECT coalesce(array_agg(ad.profile_id ORDER BY ad.ord), '{}') INTO v_ids
  FROM admitted ad
  WHERE ad.ord > p_offset AND ad.ord <= p_offset + p_limit;

  -- People not yet shown today take room; with none left the page stops at those already seen.
  v_fresh := (SELECT count(*) FROM unnest(v_ids) i WHERE NOT (i = ANY (v_set.nearby)))::integer;
  IF v_fresh > greatest(v_room, 0) THEN
    v_ids := ARRAY(SELECT i FROM unnest(v_ids) WITH ORDINALITY x (i, k)
                   WHERE i = ANY (v_set.nearby)
                      OR k <= (SELECT min(k2) - 1 + greatest(v_room, 0)
                               FROM unnest(v_ids) WITH ORDINALITY y (i2, k2)
                               WHERE NOT (i2 = ANY (v_set.nearby)))
                   ORDER BY k);
    v_fresh := greatest(v_room, 0);
  END IF;

  UPDATE public.meet_daily_sets s
  SET nearby = s.nearby || ARRAY(
    SELECT i FROM unnest(v_spot || v_ids) WITH ORDINALITY x (i, k)
    WHERE NOT (i = ANY (s.nearby)) GROUP BY i ORDER BY min(k)
    LIMIT greatest(0, 500 - cardinality(s.nearby)))
  WHERE s.user_id = v_uid AND s.set_date = v_day;
  IF v_capped AND v_fresh > 0 THEN
    UPDATE public.meet_daily_counters c SET nearby_seen = c.nearby_seen + v_fresh
    WHERE c.user_id = v_uid AND c.day = v_day;
  END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object('area_label', c.name, 'city_code', c.code, 'count', g.n)
                            ORDER BY g.n DESC), '[]'::jsonb)
  INTO v_areas
  FROM private.meet_area_counts(
         v_uid, v_me.hide_from_errand_contacts, v_pool_puid, v_pool_hide,
         ARRAY(SELECT mp.area_city_code
               FROM unnest(v_pool_pid) WITH ORDINALITY p (profile_id, k)
               LEFT JOIN public.meet_profiles mp ON mp.id = p.profile_id
               ORDER BY p.k)) g
  JOIN public.cities c ON c.country_code = v_me.country_code AND c.code = g.area_city_code;

  RETURN jsonb_build_object(
    'spotlight', (SELECT coalesce(jsonb_agg(private.meet_card(v_me.id, s.id, 'explore') ORDER BY s.k), '[]'::jsonb)
                  FROM unnest(v_spot) WITH ORDINALITY s (id, k)),
    'items', (SELECT coalesce(jsonb_agg(private.meet_card(v_me.id, s.id, 'explore') ORDER BY s.k), '[]'::jsonb)
              FROM unnest(v_ids) WITH ORDINALITY s (id, k)),
    'next_offset', CASE WHEN cardinality(v_ids) = p_limit AND p_offset + p_limit <= 480
                        THEN p_offset + p_limit END,
    'refreshes_at', CASE WHEN v_capped AND v_room - v_fresh <= 0
                         THEN private.meet_next_local_midnight(v_uid) END,
    'areas', v_areas);
END $$;
REVOKE ALL ON FUNCTION public.meet_explore(text, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_explore(text, integer, integer) TO authenticated;

-- ---------------------------------------------------------------------------
-- 2. Store test purchases count only where an environment opts in.
-- ---------------------------------------------------------------------------
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('meet.vip.accept_sandbox', NULL, 'false', false)
ON CONFLICT (key, country_code) DO UPDATE SET value = EXCLUDED.value;

-- Only a JSON `true` opts in.
CREATE OR REPLACE FUNCTION private.meet_accepts_sandbox()
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(private.remote_config_json('meet.vip.accept_sandbox') = 'true'::jsonb, false);
$$;
REVOKE ALL ON FUNCTION private.meet_accepts_sandbox() FROM PUBLIC;

-- meet_entitlement_active (20261206150000), restated whole: sandbox through the one switch.
CREATE OR REPLACE FUNCTION private.meet_entitlement_active(p_user uuid, p_entitlement text)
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
       AND (s.environment IS DISTINCT FROM 'sandbox' OR private.meet_accepts_sandbox())
    FROM public.meet_subscriptions s
    WHERE s.user_id = p_user AND s.entitlement = p_entitlement), false);
$$;
REVOKE ALL ON FUNCTION private.meet_entitlement_active(uuid, text) FROM PUBLIC;

-- gateway_meet_boost_purchase_apply (20261210120000), restated whole: sandbox through the one switch.
CREATE OR REPLACE FUNCTION public.gateway_meet_boost_purchase_apply(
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
    IF v_profile IS NULL OR (v_env = 'sandbox' AND NOT private.meet_accepts_sandbox()) THEN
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
