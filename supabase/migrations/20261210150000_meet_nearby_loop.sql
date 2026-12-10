-- Meet's swipe deck loops instead of ending (owner, 2026-12-10).
--
-- `meet_nearby` hands out people nobody has swiped yet, and when the pool ran dry it returned an
-- empty page, which the app shows as the end of people. With a small pool (staging has 17) that
-- came within minutes. Now an empty pool starts again from the beginning: people passed or already
-- shown come back, least recently shown first, so everyone is seen once before anybody repeats.
--
-- Unchanged on purpose: the daily room (`meet.nearby.max_per_day`, and Gold's unlimited tabs), the
-- like and super-interest allowances in `meet_swipe`, and who may ever be shown. A like, a match, a
-- block or a permanent pass (an unmatch) still removes somebody for good, and a pass taken again
-- on a recycled card just renews its cooldown. `meet_pool_loop` is `meet_pool` without the pass
-- cooldown; it is a copy rather than a parameter so the hot path keeps its plan.

CREATE FUNCTION private.meet_pool_loop(p_user uuid, p_active_since date)
RETURNS TABLE (profile_id uuid, user_id uuid, km double precision, admirer boolean,
               shared integer, newcomer boolean, last_active_on date, shuffle text,
               hide_errands boolean)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH cfg AS MATERIALIZED (
    SELECT private.meet_guidelines_version() AS gv, private.meet_local_today(p_user) AS today,
           current_date AS on_day)
  SELECT t.id, t.user_id,
         extensions.ST_Distance(t.area_point, v.area_point) / 1000.0,
         EXISTS (SELECT 1 FROM public.meet_swipes s
                 WHERE s.from_profile_id = t.id AND s.to_profile_id = v.id AND s.action = 'like'),
         cardinality(ARRAY(SELECT unnest(t.interests) INTERSECT SELECT unnest(v.interests))),
         coalesce(t.newcomer_until > now(), false),
         t.last_active_on,
         md5(v.id::text || t.id::text || cfg.today::text),
         t.hide_from_errand_contacts
  FROM cfg
  JOIN public.meet_profiles v ON v.user_id = p_user AND v.status = 'active'
  JOIN public.meet_eligibility ve ON ve.user_id = v.user_id AND ve.status = 'eligible'
  LEFT JOIN public.meet_discovery_prefs vp ON vp.user_id = v.user_id
  JOIN public.meet_profiles t
    ON t.country_code = v.country_code
   AND t.status = 'active' AND t.discoverable AND t.paused_at IS NULL AND t.hold_reason IS NULL
   AND t.id <> v.id
   AND extensions.ST_DWithin(t.area_point, v.area_point, coalesce(vp.max_band_km, 50) * 1000.0)
  JOIN public.meet_eligibility te
    ON te.user_id = t.user_id AND te.status = 'eligible' AND te.guidelines_version >= cfg.gv
  LEFT JOIN public.meet_discovery_prefs tp ON tp.user_id = t.user_id
  WHERE (p_active_since IS NULL OR t.last_active_on >= p_active_since)
    AND private.meet_age_on(te.birth_date, cfg.on_day)
          BETWEEN coalesce(vp.age_min, 18) AND coalesce(vp.age_max, 60)
    AND private.meet_age_on(ve.birth_date, cfg.on_day)
          BETWEEN coalesce(tp.age_min, 18) AND coalesce(tp.age_max, 60)
    AND (coalesce(vp.seeking, 'everyone') = 'everyone'
         OR (vp.seeking = 'women' AND t.gender = 'woman')
         OR (vp.seeking = 'men' AND t.gender = 'man'))
    AND (coalesce(cardinality(vp.intents), 0) = 0 OR t.intent = ANY (vp.intents))
    AND NOT EXISTS (SELECT 1 FROM public.blocks b
                    WHERE (b.blocker_id = v.user_id AND b.blocked_id = t.user_id)
                       OR (b.blocker_id = t.user_id AND b.blocked_id = v.user_id))
    AND NOT EXISTS (SELECT 1 FROM public.meet_swipes s
                    WHERE s.from_profile_id = v.id AND s.to_profile_id = t.id
                      AND (s.action = 'like' OR s.pass_until = 'infinity'))
    AND NOT EXISTS (SELECT 1 FROM public.meet_swipes s
                    WHERE s.from_profile_id = t.id AND s.to_profile_id = v.id
                      AND s.pass_until = 'infinity');
$$;

CREATE OR REPLACE FUNCTION public.meet_nearby(p_band text DEFAULT NULL, p_limit integer DEFAULT 24)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_me      uuid;
  v_hide    boolean;
  v_bands   integer[] := private.meet_distance_bands();
  v_day     date;
  v_set     public.meet_daily_sets%ROWTYPE;
  v_counter public.meet_daily_counters%ROWTYPE;
  v_room    integer;
  v_take    integer;
  v_ids     uuid[];
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.nearby', true);
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
     OR (p_band IS NOT NULL AND NOT (p_band = ANY (private.meet_band_labels(v_bands)))) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id, mp.hide_from_errand_contacts INTO v_me, v_hide
  FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_day := private.meet_local_today(v_uid);
  PERFORM private.meet_ensure_daily_set(v_uid);
  SELECT * INTO v_set FROM public.meet_daily_sets s
  WHERE s.user_id = v_uid AND s.set_date = v_day
  FOR UPDATE;
  v_counter := private.meet_lock_counters(v_uid, v_day);
  -- At most 500: `meet_daily_sets.nearby` holds no more, and past it the append would fail.
  v_room := least(500, greatest(0, coalesce(private.remote_config_int('meet.nearby.max_per_day'), 72)))
            - v_counter.nearby_seen;
  IF v_room <= 0 THEN
    RETURN NEXT jsonb_build_object('refreshes_at', private.meet_next_local_midnight(v_uid));
    RETURN;
  END IF;
  v_take := least(p_limit, greatest(1, coalesce(private.remote_config_int('meet.nearby.page_size'), 24)),
                  v_room);

  WITH ranked AS (
    SELECT p.profile_id, p.user_id, p.hide_errands,
           row_number() OVER (ORDER BY private.meet_band_rank(p.km, v_bands),
                                       (p.profile_id = ANY ((SELECT private.meet_boosted_profiles())::uuid[])) DESC,
                                       (p.user_id = ANY ((SELECT private.meet_priority_users())::uuid[])) DESC,
                                       p.last_active_on DESC NULLS LAST, p.shuffle) AS ord
    FROM private.meet_pool(v_uid, v_day - 6) p
    WHERE NOT (p.profile_id = ANY (v_set.nearby))
      AND (p_band IS NULL OR private.meet_band_label(p.km, v_bands) = p_band)
    ORDER BY ord
    LIMIT v_take * 3),
  admitted AS (
    SELECT a.profile_id, a.ord FROM ranked a
    WHERE private.meet_pool_admits(v_uid, v_hide, a.user_id, a.hide_errands)
    ORDER BY a.ord
    LIMIT v_take)
  SELECT coalesce(array_agg(ad.profile_id ORDER BY ad.ord), '{}'::uuid[]) INTO v_ids
  FROM admitted ad;

  -- Nobody new: start again from the beginning. Passed and already-shown people come back, the
  -- one seen longest ago first, so the deck cycles through everyone before repeating anybody.
  -- Liked, matched and blocked people never do (meet_pool_loop), and the daily room above is
  -- unchanged, so a plan's limits still apply.
  IF cardinality(v_ids) = 0 THEN
    WITH seen AS (
      SELECT x.id, max(x.k) AS last_k
      FROM unnest(v_set.nearby) WITH ORDINALITY x (id, k)
      GROUP BY x.id),
    ranked AS (
      SELECT p.profile_id, p.user_id, p.hide_errands,
             row_number() OVER (ORDER BY coalesce(se.last_k, 0), p.shuffle) AS ord
      FROM private.meet_pool_loop(v_uid, v_day - 6) p
      LEFT JOIN seen se ON se.id = p.profile_id
      WHERE (p_band IS NULL OR private.meet_band_label(p.km, v_bands) = p_band)
      ORDER BY ord
      LIMIT v_take * 3),
    admitted AS (
      SELECT a.profile_id, a.ord FROM ranked a
      WHERE private.meet_pool_admits(v_uid, v_hide, a.user_id, a.hide_errands)
      ORDER BY a.ord
      LIMIT v_take)
    SELECT coalesce(array_agg(ad.profile_id ORDER BY ad.ord), '{}'::uuid[]) INTO v_ids
    FROM admitted ad;
  END IF;

  UPDATE public.meet_daily_sets s SET nearby = s.nearby || v_ids
  WHERE s.user_id = v_uid AND s.set_date = v_day;
  UPDATE public.meet_daily_counters c SET nearby_seen = c.nearby_seen + cardinality(v_ids)
  WHERE c.user_id = v_uid AND c.day = v_day;

  RETURN QUERY
  SELECT private.meet_card(v_me, n.id, 'nearby')
  FROM unnest(v_ids) WITH ORDINALITY n (id, k)
  ORDER BY n.k;
END $$;

REVOKE ALL ON FUNCTION private.meet_pool_loop(uuid, date) FROM PUBLIC, anon, authenticated;
