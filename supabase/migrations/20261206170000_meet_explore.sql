-- Meet Explore (owner brief 2026-12-06, ADR-0038): presence, distance in km, profile basics,
-- moods, and one Explore feed with the boosted people on top and subscribers first below.
--
-- The owner's choices, made after the risks were explained:
--   "Online" is shown        supersedes D20: `meet_presence.last_seen_at`, online within
--                            `meet.presence.online_minutes`, written at most once a minute.
--   distance in whole km     supersedes D21's bands for cards: measured between ~1 km cells
--                            (geohash 6 centroids, `distance_point`), never the raw position,
--                            and never under 1 km, so a card cannot be walked down to a door.
--   no "connect outside the app"; the contact filter stands.
-- Basics are optional and the member's own. Ethnicity is special-category data: it is stored only
-- with the `meet_sensitive_data` consent (D5), the same gate "show me" uses.

-- ---------------------------------------------------------------------------
-- Configuration.
-- ---------------------------------------------------------------------------
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('meet.presence', NULL, '{"online_minutes": 5, "recent_minutes": 60}', true),
  ('meet.explore',  NULL, '{"spotlight_max": 20, "page_size": 24, "popular_days": 7, "trending_min_likes": 5}', true),
  ('meet.moods',    NULL, '["vibing", "bored", "chill", "adventurous", "happy", "hungry", "sporty", "romantic"]', true)
ON CONFLICT (key, country_code) DO NOTHING;

-- ---------------------------------------------------------------------------
-- Presence: its own table, because a heartbeat must not touch the profile row.
-- ---------------------------------------------------------------------------
CREATE TABLE public.meet_presence (
  user_id      uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  last_seen_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX meet_presence_recent ON public.meet_presence (last_seen_at DESC);
ALTER TABLE public.meet_presence ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_presence FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_presence FROM PUBLIC, anon, authenticated, service_role;

ALTER TABLE public.meet_member_prefs
  ADD COLUMN mood        text CHECK (mood ~ '^[a-z_]{1,24}$'),
  ADD COLUMN mood_set_at timestamptz,
  ADD CONSTRAINT meet_member_prefs_mood_whole CHECK ((mood IS NULL) = (mood_set_at IS NULL));

-- ---------------------------------------------------------------------------
-- Distance and basics on the profile.
-- ---------------------------------------------------------------------------
ALTER TABLE public.meet_profiles
  ADD COLUMN distance_point extensions.geography(Point, 4326),
  ADD COLUMN height_cm      smallint CHECK (height_cm BETWEEN 120 AND 230),
  ADD COLUMN kids           text CHECK (kids IN ('have', 'want_someday', 'dont_want', 'not_sure')),
  ADD COLUMN smoking        text CHECK (smoking IN ('no', 'sometimes', 'yes')),
  ADD COLUMN drinking       text CHECK (drinking IN ('no', 'socially', 'yes')),
  ADD COLUMN work           text CHECK (work IN ('student', 'employed', 'self_employed', 'entrepreneur',
                                                 'creative', 'healthcare', 'tech', 'trade', 'other')),
  ADD COLUMN education      text CHECK (education IN ('secondary', 'high_school', 'diploma', 'bachelors',
                                                      'masters', 'doctorate', 'other')),
  ADD COLUMN ethnicity      text CHECK (ethnicity IN ('black_african', 'mixed', 'arab', 'asian', 'white',
                                                      'other')),
  ADD COLUMN zodiac         text CHECK (zodiac IN ('aries', 'taurus', 'gemini', 'cancer', 'leo', 'virgo',
                                                   'libra', 'scorpio', 'sagittarius', 'capricorn',
                                                   'aquarius', 'pisces')),
  ADD COLUMN languages      text[] NOT NULL DEFAULT '{}'
                            CHECK (cardinality(languages) <= 6
                                   AND languages <@ ARRAY['en', 'fr', 'pcm', 'yo', 'ig', 'ha', 'rw', 'sw',
                                                          'lg', 'ar', 'pt', 'es', 'zh', 'de']::text[]);

-- ---------------------------------------------------------------------------
-- Helpers.
-- ---------------------------------------------------------------------------
-- Whole kilometres between two members, never under 1.
CREATE FUNCTION private.meet_km(p_viewer uuid, p_target uuid)
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT greatest(1, round(extensions.ST_Distance(coalesce(t.distance_point, t.area_point),
                                                  coalesce(v.distance_point, v.area_point)) / 1000.0)::integer)
  FROM public.meet_profiles v, public.meet_profiles t
  WHERE v.id = p_viewer AND t.id = p_target
    AND coalesce(t.distance_point, t.area_point) IS NOT NULL
    AND coalesce(v.distance_point, v.area_point) IS NOT NULL;
$$;
REVOKE ALL ON FUNCTION private.meet_km(uuid, uuid) FROM PUBLIC;

CREATE FUNCTION private.meet_online(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce((SELECT pr.last_seen_at > now() - make_interval(mins => private.meet_cfg_int(
                     'meet.presence', 'online_minutes', 5, 1, 30))
                   FROM public.meet_presence pr WHERE pr.user_id = p_user), false);
$$;
REVOKE ALL ON FUNCTION private.meet_online(uuid) FROM PUBLIC;

-- Subscribers by tier, asked once per query: 0 VIP, 1 Gold, 2 Premium.
CREATE FUNCTION private.meet_tier_ranks()
RETURNS TABLE (user_id uuid, rank integer)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT u.user_id,
         CASE WHEN private.meet_has_entitlement(u.user_id, 'vip') THEN 0
              WHEN private.meet_has_entitlement(u.user_id, 'gold') THEN 1
              WHEN private.meet_has_entitlement(u.user_id, 'premium') THEN 2 END
  FROM (SELECT DISTINCT s.user_id FROM public.meet_subscriptions s WHERE s.gives_access) u;
$$;
REVOKE ALL ON FUNCTION private.meet_tier_ranks() FROM PUBLIC;

-- ---------------------------------------------------------------------------
-- Basics and moods.
-- ---------------------------------------------------------------------------
-- A setting: absent keys are left alone, a JSON null clears one. Ethnicity needs the sensitive
-- data consent, recorded by `p_sensitive_consent` the first time.
CREATE FUNCTION public.meet_set_basics(p_basics jsonb, p_sensitive_consent boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid  uuid := private.require_user();
  v_prof public.meet_profiles%ROWTYPE;
  v_keys text[] := ARRAY['height_cm', 'kids', 'smoking', 'drinking', 'work', 'education',
                         'ethnicity', 'zodiac', 'languages'];
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', true);
  IF p_basics IS NULL OR jsonb_typeof(p_basics) <> 'object'
     OR EXISTS (SELECT 1 FROM jsonb_object_keys(p_basics) k WHERE NOT (k = ANY (v_keys)))
     OR (p_basics ? 'height_cm' AND jsonb_typeof(p_basics -> 'height_cm') NOT IN ('number', 'null'))
     OR (p_basics ? 'languages' AND jsonb_typeof(p_basics -> 'languages') NOT IN ('array', 'null'))
     OR EXISTS (SELECT 1 FROM jsonb_each(p_basics) e
                WHERE e.key NOT IN ('height_cm', 'languages')
                  AND jsonb_typeof(e.value) NOT IN ('string', 'null')) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF p_basics ->> 'ethnicity' IS NOT NULL
     AND NOT private.has_consent(v_uid, 'meet_sensitive_data'::public.consent_kind) THEN
    IF NOT coalesce(p_sensitive_consent, false) THEN
      RAISE EXCEPTION 'ERR_CONSENT_REQUIRED' USING ERRCODE = 'P0001';
    END IF;
    PERFORM private.meet_record_consent(v_uid, 'meet_sensitive_data'::public.consent_kind, NULL);
  END IF;
  SELECT * INTO v_prof FROM public.meet_profiles mp WHERE mp.user_id = v_uid FOR UPDATE;
  BEGIN
    UPDATE public.meet_profiles mp SET
      height_cm = CASE WHEN p_basics ? 'height_cm' THEN (p_basics ->> 'height_cm')::smallint ELSE mp.height_cm END,
      kids      = CASE WHEN p_basics ? 'kids' THEN p_basics ->> 'kids' ELSE mp.kids END,
      smoking   = CASE WHEN p_basics ? 'smoking' THEN p_basics ->> 'smoking' ELSE mp.smoking END,
      drinking  = CASE WHEN p_basics ? 'drinking' THEN p_basics ->> 'drinking' ELSE mp.drinking END,
      work      = CASE WHEN p_basics ? 'work' THEN p_basics ->> 'work' ELSE mp.work END,
      education = CASE WHEN p_basics ? 'education' THEN p_basics ->> 'education' ELSE mp.education END,
      ethnicity = CASE WHEN p_basics ? 'ethnicity' THEN p_basics ->> 'ethnicity' ELSE mp.ethnicity END,
      zodiac    = CASE WHEN p_basics ? 'zodiac' THEN p_basics ->> 'zodiac' ELSE mp.zodiac END,
      languages = CASE WHEN p_basics ? 'languages'
                       THEN coalesce(ARRAY(SELECT DISTINCT jsonb_array_elements_text(
                                             coalesce(p_basics -> 'languages', '[]'::jsonb))), '{}')
                       ELSE mp.languages END
    WHERE mp.id = v_prof.id;
  EXCEPTION WHEN check_violation OR invalid_text_representation OR numeric_value_out_of_range THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END;
  RETURN private.meet_card(v_prof.id, v_prof.id, 'full') -> 'basics';
END $$;
REVOKE ALL ON FUNCTION public.meet_set_basics(jsonb, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_set_basics(jsonb, boolean) TO authenticated;

-- Today's mood, shown for 24 hours. NULL clears it.
CREATE FUNCTION public.meet_set_mood(p_mood text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', true);
  IF p_mood IS NOT NULL AND NOT coalesce(private.remote_config_json('meet.moods') ? p_mood, false) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.meet_member_prefs AS p (user_id, mood, mood_set_at)
  VALUES (v_uid, p_mood, CASE WHEN p_mood IS NOT NULL THEN now() END)
  ON CONFLICT (user_id) DO UPDATE
  SET mood = EXCLUDED.mood, mood_set_at = EXCLUDED.mood_set_at, updated_at = now();
  RETURN jsonb_build_object('mood', p_mood,
                            'until', CASE WHEN p_mood IS NOT NULL THEN now() + interval '24 hours' END);
END $$;
REVOKE ALL ON FUNCTION public.meet_set_mood(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_set_mood(text) TO authenticated;

CREATE FUNCTION private.meet_current_mood(p_user uuid)
RETURNS text
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT p.mood FROM public.meet_member_prefs p
  WHERE p.user_id = p_user AND p.mood_set_at > now() - interval '24 hours';
$$;
REVOKE ALL ON FUNCTION private.meet_current_mood(uuid) FROM PUBLIC;

-- ---------------------------------------------------------------------------
-- Explore (owner brief 2026-12-06). One call per screen:
--   spotlight  everybody boosted in the caller's pool, swiped left and right (boost first ended last)
--   items      a page of the tab, two columns in the app, less whoever is in the spotlight. `nearby` orders VIP, Gold, Premium, then
--              everybody else, each by distance; `online` those seen in `recent_minutes`;
--              `popular` most liked this week; `new_here` newcomers; `same_goal` the caller's intent.
--   areas      people per area of the pool, for the section headers.
-- Everything shown joins today's Nearby list, so a swipe on it is an ordinary `nearby` swipe.
-- Members see `meet.nearby.max_per_day` new people a day, as in Nearby; `extra_tabs` (Gold)
-- lifts the cap. The spotlight never counts against it.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.meet_explore(p_tab text DEFAULT 'nearby', p_offset integer DEFAULT 0,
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
  FROM (SELECT mp.area_city_code, count(*)::integer AS n
        FROM unnest(v_pool_pid, v_pool_puid, v_pool_km, v_pool_new, v_pool_shuffle, v_pool_hide)
             AS p (profile_id, user_id, km, newcomer, shuffle, hide_errands) JOIN public.meet_profiles mp ON mp.id = p.profile_id
        WHERE mp.area_city_code IS NOT NULL GROUP BY mp.area_city_code) g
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
-- Restated whole from their latest definitions, with only the lines Explore needs.
-- ---------------------------------------------------------------------------
-- meet_require_access (20261126120200): also the presence heartbeat, at most once a minute.

CREATE OR REPLACE FUNCTION private.meet_require_access(
  p_user uuid, p_feature text, p_need_profile boolean)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_refusal text;
  v_today   date;
BEGIN
  IF p_user IS NULL OR p_feature IS NULL OR p_need_profile IS NULL
     OR p_feature !~ '^meet\.[a-z0-9_.]+$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_refusal := private.meet_access_refusal(p_user, p_feature, p_need_profile);
  IF v_refusal IS NOT NULL THEN
    RAISE EXCEPTION '%', v_refusal USING ERRCODE = 'P0001';
  END IF;
  -- Day granularity only ("Active today"); written once a day, never per call.
  v_today := private.meet_local_today(p_user);
  UPDATE public.meet_profiles mp SET last_active_on = v_today
  WHERE mp.user_id = p_user AND mp.last_active_on IS DISTINCT FROM v_today;
  INSERT INTO public.meet_presence AS pr (user_id, last_seen_at) VALUES (p_user, now())
  ON CONFLICT (user_id) DO UPDATE SET last_seen_at = now()
  WHERE pr.last_seen_at < now() - interval '1 minute';
END $$;


-- meet_set_area (20261126120200): the ~1 km cell's centre as well, for distances only.

CREATE OR REPLACE FUNCTION public.meet_set_area(
  p_idempotency_key text, p_lat double precision, p_lng double precision)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_profile public.meet_profiles%ROWTYPE;
  v_cell    text;
  v_centre  extensions.geography;
  v_city    public.cities%ROWTYPE;
  v_claim   jsonb;
  v_result  jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', false);
  IF p_lat IS NULL OR p_lng IS NULL OR p_lat NOT BETWEEN -90 AND 90
     OR p_lng NOT BETWEEN -180 AND 180 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_cell := extensions.ST_GeoHash(
    extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326), 5);
  v_centre := extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_set_area',
    jsonb_build_object('cell', v_cell));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_INCOMPLETE' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.has_consent(v_uid, 'location'::public.consent_kind) THEN
    RAISE EXCEPTION 'ERR_CONSENT_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
  IF v_profile.area_set_at > now() - make_interval(
       hours => greatest(coalesce((private.remote_config_json('meet.area.min_update_hours')
                                   #>> '{}')::integer, 6), 0)) THEN
    RAISE EXCEPTION 'ERR_MEET_RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;

  SELECT c.* INTO v_city FROM public.cities c
  WHERE c.center IS NOT NULL
  ORDER BY extensions.ST_Distance(c.center, v_centre), c.code
  LIMIT 1;
  IF v_city.country_code IS DISTINCT FROM v_profile.country_code
     OR extensions.ST_Distance(v_city.center, v_centre) > 1000000 THEN
    RAISE EXCEPTION 'ERR_LOCATION_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.meet_profiles mp
  SET area_geohash = v_cell, area_point = v_centre, area_city_code = v_city.code,
      distance_point = extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(extensions.ST_GeoHash(
        extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326), 6)), 4326)::extensions.geography,
      area_set_at = now()
  WHERE mp.id = v_profile.id;
  PERFORM private.meet_refresh_profile(v_profile.id);

  v_result := jsonb_build_object('area_label', v_city.name, 'city_code', v_city.code);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;


-- meet_card (20261206160000): online, km and mood on every shape; the `explore` shape; basics,
-- languages and star signs on the full card.

CREATE OR REPLACE FUNCTION private.meet_card(p_viewer uuid, p_target uuid, p_shape text)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH t AS (
    SELECT mp.*, e.birth_date,
           (now() AT TIME ZONE private.user_timezone(mp.user_id))::date AS local_today,
           c.name AS area_label
    FROM public.meet_profiles mp
    JOIN public.meet_eligibility e ON e.user_id = mp.user_id AND e.status = 'eligible'
    LEFT JOIN public.cities c ON c.country_code = mp.country_code AND c.code = mp.area_city_code
    WHERE mp.id = p_target),
  v AS (SELECT mp.id, mp.interests, mp.area_point FROM public.meet_profiles mp WHERE mp.id = p_viewer),
  photos AS (
    SELECT coalesce(jsonb_agg(jsonb_build_object('photo_id', ph.id, 'path', ph.media_path,
                                                 'thumb_path', ph.thumb_path, 'w', ph.width,
                                                 'h', ph.height) ORDER BY ph.position),
                    '[]'::jsonb) AS all_photos,
           (array_agg(jsonb_build_object('photo_id', ph.id, 'thumb_path', ph.thumb_path)
                      ORDER BY ph.position))[1] AS first_photo
    FROM public.meet_photos ph
    WHERE ph.profile_id = p_target AND ph.status = 'approved'
      AND ph.media_path IS NOT NULL AND ph.thumb_path IS NOT NULL),
  lite AS (
    SELECT t.*, jsonb_build_object(
             'profile_id', t.id,
             'first_name', t.first_name,
             'age', private.meet_age_on(t.birth_date, t.local_today),
             'verified', t.photo_verified_at IS NOT NULL,
             'photo', photos.first_photo,
             'vip', private.meet_shows_vip_badge(t.user_id),
             'online', private.meet_online(t.user_id),
             'km', private.meet_km(p_viewer, t.id),
             'mood', private.meet_current_mood(t.user_id)) AS j,
           CASE WHEN t.last_active_on >= t.local_today THEN 'today'
                WHEN t.last_active_on >= t.local_today - 6 THEN 'this_week' END AS active,
           private.meet_band_label(extensions.ST_Distance(v.area_point, t.area_point) / 1000.0,
                                   private.meet_distance_bands()) AS band,
           photos.all_photos, v.interests AS viewer_interests
    FROM t CROSS JOIN v CROSS JOIN photos)
  SELECT CASE p_shape
    WHEN 'lite' THEN l.j
    WHEN 'explore' THEN l.j || jsonb_build_object(
      'area_label', l.area_label, 'active', l.active, 'intent', l.intent,
      'bio', CASE WHEN l.text_moderation = 'clean' THEN l.bio END,
      'photos', l.all_photos,
      'tags', to_jsonb(array_remove(ARRAY[
                CASE WHEN l.newcomer_until > now() THEN 'new_here' END,
                CASE WHEN (SELECT count(*) FROM public.meet_swipes s
                           WHERE s.to_profile_id = l.id AND s.action = 'like'
                             AND s.created_at > now() - interval '7 days')
                          >= private.meet_cfg_int('meet.explore', 'trending_min_likes', 5, 1, 1000)
                     THEN 'trending' END], NULL)))
    WHEN 'nearby' THEN l.j || jsonb_build_object('distance_band', l.band,
                                                 'area_label', l.area_label, 'active', l.active)
    WHEN 'full' THEN jsonb_build_object(
      'profile_id', l.id,
      'first_name', l.first_name,
      'age', l.j -> 'age',
      'gender', CASE WHEN l.show_gender THEN l.gender END,
      'intent', l.intent,
      'bio', CASE WHEN l.text_moderation = 'clean' THEN l.bio END,
      'interests', to_jsonb(l.interests),
      'shared_interests', to_jsonb(ARRAY(SELECT unnest(l.interests)
                                         INTERSECT SELECT unnest(l.viewer_interests) ORDER BY 1)),
      'distance_band', l.band,
      'area_label', l.area_label,
      'active', l.active,
      'photos', l.all_photos,
      'prompts', (SELECT coalesce(jsonb_agg(jsonb_build_object('key', pr.prompt_key,
                                                               'answer', pr.answer)
                                            ORDER BY pr.position), '[]'::jsonb)
                  FROM public.meet_prompts pr
                  WHERE pr.profile_id = l.id AND pr.moderation = 'clean'),
      'daily_answer', private.meet_daily_answer_for(p_viewer, l.id),
      'verified', l.photo_verified_at IS NOT NULL,
      'vip', l.j -> 'vip',
      'online', l.j -> 'online',
      'km', l.j -> 'km',
      'mood', l.j -> 'mood',
      'basics', jsonb_strip_nulls(jsonb_build_object(
                  'height_cm', l.height_cm, 'kids', l.kids, 'smoking', l.smoking,
                  'drinking', l.drinking, 'work', l.work, 'education', l.education,
                  'ethnicity', l.ethnicity, 'zodiac', l.zodiac)),
      'languages', to_jsonb(l.languages),
      'zodiac', l.zodiac,
      'viewer_zodiac', (SELECT vz.zodiac FROM public.meet_profiles vz WHERE vz.id = p_viewer),
      'tags', to_jsonb(array_remove(ARRAY[
                CASE WHEN l.photo_verified_at IS NOT NULL THEN 'verified' END,
                CASE WHEN l.newcomer_until > now() THEN 'new_here' END], NULL)),
      'super_interest_from_them', EXISTS (
        SELECT 1 FROM public.meet_swipes s
        WHERE s.from_profile_id = l.id AND s.to_profile_id = p_viewer
          AND s.action = 'like' AND s.like_kind = 'super_interest'))
    END
  FROM lite l;
$$;


-- People a list showed join today's Nearby list, de-duplicated and in order, up to its 500, so a
-- like from their profile is an ordinary `nearby` swipe (meet_swipe's sources). Nothing is counted:
-- only Explore's grid spends the member's daily cap.
CREATE FUNCTION private.meet_join_nearby(p_user uuid, p_day date, p_ids uuid[])
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF coalesce(cardinality(p_ids), 0) = 0 THEN
    RETURN;
  END IF;
  PERFORM private.meet_ensure_daily_set(p_user);
  UPDATE public.meet_daily_sets s
  SET nearby = s.nearby || ARRAY(
    SELECT i FROM unnest(p_ids) WITH ORDINALITY x (i, k)
    WHERE NOT (i = ANY (s.nearby)) GROUP BY i ORDER BY min(k)
    LIMIT greatest(0, 500 - cardinality(s.nearby)))
  WHERE s.user_id = p_user AND s.set_date = p_day;
END $$;
REVOKE ALL ON FUNCTION private.meet_join_nearby(uuid, date, uuid[]) FROM PUBLIC;

-- meet_get_profile (20261206160000): one's own profile too. meet_may_view goes through
-- meet_reachable, which pairs two different profiles, so the caller's own id was refused and the
-- app's Account and Basics never saw the saved basics, languages or mood. One's own card says
-- nothing about anybody else, so it is no oracle; it counts no view and records no visit, and a
-- removed profile is still nobody's.
--
-- Another's profile also says what Send message should do (2026-12-06): open the chat the two
-- already have, or say that a request is waiting in either direction, or that the caller's last one
-- was not accepted. meet_send_reach_request refuses all of these with the not-found it gives a
-- stranger, which is right for a stranger and told somebody looking at the profile that it "isn't
-- available". Each is already the caller's to see, in Chats or in Requests.
CREATE OR REPLACE FUNCTION public.meet_get_profile(p_profile_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_me     uuid;
  v_target uuid;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', false);
  IF p_profile_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  IF p_profile_id = v_me AND EXISTS (SELECT 1 FROM public.meet_profiles mp
                                     WHERE mp.id = v_me AND mp.status <> 'removed') THEN
    RETURN private.meet_card(v_me, v_me, 'full');
  END IF;
  IF v_me IS NULL OR NOT private.meet_may_view(v_me, p_profile_id) THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT mp.user_id INTO v_target FROM public.meet_profiles mp WHERE mp.id = p_profile_id;
  INSERT INTO public.meet_profile_view_counts AS vc (profile_id, day, views)
  VALUES (p_profile_id, private.meet_local_today(v_target), 1)
  ON CONFLICT (profile_id, day) DO UPDATE SET views = vc.views + 1;
  IF NOT coalesce((SELECT p.browse_privately FROM public.meet_member_prefs p
                   WHERE p.user_id = v_uid), false) THEN
    INSERT INTO public.meet_profile_visits AS pv (viewed_profile_id, viewer_profile_id)
    VALUES (p_profile_id, v_me)
    ON CONFLICT (viewed_profile_id, viewer_profile_id) DO UPDATE SET visited_at = now();
  END IF;
  RETURN private.meet_card(v_me, p_profile_id, 'full') || jsonb_build_object(
    'conversation_id', (SELECT c.id FROM public.meet_conversations c
                        WHERE c.profile_low = least(v_me, p_profile_id)
                          AND c.profile_high = greatest(v_me, p_profile_id) AND c.status = 'open'),
    'reach', (SELECT CASE WHEN r.status = 'declined' THEN 'not_accepted'
                          WHEN r.from_profile_id = v_me THEN 'sent' ELSE 'received' END
              FROM public.meet_reach_requests r
              WHERE (r.from_profile_id = v_me AND r.to_profile_id = p_profile_id
                     AND ((r.status = 'pending' AND r.expires_at > now())
                          OR (r.status = 'declined' AND r.responded_at > now() - make_interval(
                                days => private.meet_cfg_int('meet.reach', 'decline_cooldown_days', 30, 1, 365)))))
                 OR (r.from_profile_id = p_profile_id AND r.to_profile_id = v_me
                     AND r.status = 'pending' AND r.expires_at > now())
              ORDER BY r.created_at DESC LIMIT 1));
END $$;

-- meet_profile_visitors (20261206160000): the visitors shown join today's Nearby list, so a
-- Premium member can like back somebody who looked at them.
CREATE OR REPLACE FUNCTION public.meet_profile_visitors(p_limit integer DEFAULT 30)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  uuid;
  v_ids uuid[];
  v_at  timestamptz[];
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  PERFORM private.meet_require_perk(v_uid, 'profile_visitors');
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT coalesce(array_agg(q.viewer_profile_id ORDER BY q.visited_at DESC), '{}'::uuid[]),
         coalesce(array_agg(q.visited_at ORDER BY q.visited_at DESC), '{}'::timestamptz[])
  INTO v_ids, v_at
  FROM (SELECT pv.viewer_profile_id, pv.visited_at
        FROM public.meet_profile_visits pv
        WHERE pv.viewed_profile_id = v_me
          AND pv.visited_at > now() - make_interval(days => private.meet_cfg_int(
                'meet.visitors', 'retention_days', 30, 1, 90))
          AND private.meet_may_view(v_me, pv.viewer_profile_id)
        ORDER BY pv.visited_at DESC
        LIMIT p_limit) q;
  PERFORM private.meet_join_nearby(v_uid, private.meet_local_today(v_uid), v_ids);
  RETURN QUERY
  SELECT private.meet_card(v_me, f.id, 'lite') || jsonb_build_object('visited_at', v_at[f.k::integer])
  FROM unnest(v_ids) WITH ORDINALITY f (id, k)
  ORDER BY f.k;
END $$;

-- meet_reach_requests (20261206160000): whoever sent a pending request joins today's Nearby list
-- too, so liking them from their profile works like anywhere else.
CREATE OR REPLACE FUNCTION public.meet_reach_requests(p_box text DEFAULT 'inbox')
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  uuid;
  v_ids uuid[];
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', false);
  IF p_box IS NULL OR p_box NOT IN ('inbox', 'sent') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  IF p_box = 'inbox' THEN
    SELECT coalesce(array_agg(q.from_profile_id ORDER BY q.created_at DESC), '{}'::uuid[]) INTO v_ids
    FROM (SELECT r.from_profile_id, r.created_at
          FROM public.meet_reach_requests r
          WHERE r.to_profile_id = v_me AND r.status = 'pending' AND r.expires_at > now()
            AND private.meet_may_view(v_me, r.from_profile_id)
          ORDER BY r.created_at DESC
          LIMIT 100) q;
    IF v_me IS NOT NULL THEN
      PERFORM private.meet_join_nearby(v_uid, private.meet_local_today(v_uid), v_ids);
    END IF;
    RETURN QUERY
    SELECT jsonb_build_object('request_id', r.id, 'message', r.body, 'status', 'pending',
                              'created_at', r.created_at, 'expires_at', r.expires_at,
                              'profile', private.meet_card(v_me, r.from_profile_id, 'lite'))
    FROM public.meet_reach_requests r
    WHERE r.to_profile_id = v_me AND r.status = 'pending' AND r.expires_at > now()
      AND private.meet_may_view(v_me, r.from_profile_id)
    ORDER BY r.created_at DESC
    LIMIT 100;
  ELSE
    RETURN QUERY
    SELECT jsonb_build_object('request_id', r.id, 'message', r.body,
                              'status', CASE WHEN r.status = 'pending' AND r.expires_at <= now() THEN 'expired'
                                             WHEN r.status = 'declined' THEN 'not_accepted'
                                             ELSE r.status END,
                              'created_at', r.created_at, 'expires_at', r.expires_at,
                              'conversation_id', r.conversation_id,
                              'profile', CASE WHEN private.meet_may_view(v_me, r.to_profile_id)
                                              THEN private.meet_card(v_me, r.to_profile_id, 'lite') END)
    FROM public.meet_reach_requests r
    WHERE r.from_profile_id = v_me AND r.created_at > now() - interval '30 days'
    ORDER BY r.created_at DESC
    LIMIT 100;
  END IF;
END $$;


-- The Featured row on Chats: whoever is boosted in the caller's pool, newest boost first. Lite
-- cards. They join today's Nearby list, as Explore's spotlight does, so a like from their profile
-- is an ordinary `nearby` swipe; like the spotlight, they never count against the daily cap.
CREATE FUNCTION public.meet_featured(p_limit integer DEFAULT 20)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  public.meet_profiles%ROWTYPE;
  v_day date;
  v_ids uuid[];
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_day := private.meet_local_today(v_uid);
  SELECT coalesce(array_agg(x.profile_id ORDER BY x.since DESC), '{}'::uuid[]) INTO v_ids
  FROM (SELECT p.profile_id, max(b.starts_at) AS since
        FROM private.meet_pool(v_uid, v_day - 6) p
        JOIN public.meet_boosts b ON b.profile_id = p.profile_id
                                 AND now() >= b.starts_at AND now() < b.ends_at
        WHERE private.meet_pool_admits(v_uid, v_me.hide_from_errand_contacts, p.user_id, p.hide_errands)
        GROUP BY p.profile_id
        ORDER BY max(b.starts_at) DESC
        LIMIT p_limit) x;
  PERFORM private.meet_join_nearby(v_uid, v_day, v_ids);
  RETURN QUERY
  SELECT private.meet_card(v_me.id, f.id, 'lite')
  FROM unnest(v_ids) WITH ORDINALITY f (id, k)
  ORDER BY f.k;
END $$;
REVOKE ALL ON FUNCTION public.meet_featured(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_featured(integer) TO authenticated;


-- The Activity tab's three counts, free for everybody: who liked the caller and is unanswered,
-- live matches, and profile visits in the retention window. Listing the likers and the visitors
-- stays with their perks (`see_likes`, `profile_visitors`).
CREATE FUNCTION public.meet_activity_counts()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  uuid;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  RETURN jsonb_build_object(
    'likes', (SELECT count(*)::integer FROM public.meet_swipes s
              WHERE s.to_profile_id = v_me AND s.action = 'like'
                AND NOT EXISTS (SELECT 1 FROM public.meet_swipes m
                                WHERE m.from_profile_id = v_me AND m.to_profile_id = s.from_profile_id)
                AND private.meet_reachable(v_me, s.from_profile_id, true)),
    'matches', (SELECT count(*)::integer FROM public.meet_matches m
                WHERE v_me IN (m.profile_low, m.profile_high) AND m.status IN ('pending', 'active')),
    'views', (SELECT count(*)::integer FROM public.meet_profile_visits pv
              WHERE pv.viewed_profile_id = v_me
                AND pv.visited_at > now() - make_interval(days => private.meet_cfg_int(
                      'meet.visitors', 'retention_days', 30, 1, 90))
                AND private.meet_may_view(v_me, pv.viewer_profile_id)),
    'can_see_likes', private.meet_has_perk(v_uid, 'see_likes'),
    'can_see_views', private.meet_has_perk(v_uid, 'profile_visitors'));
END $$;
REVOKE ALL ON FUNCTION public.meet_activity_counts() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_activity_counts() TO authenticated;
