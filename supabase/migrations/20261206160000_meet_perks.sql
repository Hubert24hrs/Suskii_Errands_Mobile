-- Meet tier perks (ADR-0036; owner 2026-12-06: "use safer version", "use your recommendation").
--
-- Each perk is asked through private.meet_has_perk, so moving one between tiers is configuration.
--   Premium  more_chats, profile_visitors, direct_requests (more_likes and ad_free already)
--   Gold     unlimited_chats, see_likes, rewind, extra_tabs, full_map, weekly_boost
--   VIP      priority_visibility, vip_badge, chat_themes, read_receipts
--
-- The four perks that met Meet safety decisions are built as the safer versions (OD-64, answered):
--   profile_visitors  supersedes D14 in part: a visit is recorded only while the viewer does not
--                     browse privately (a free control, D6), is kept for `meet.visitors.retention_days`,
--                     and is listed only while each may still see the other (blocks hide it).
--   extra_tabs        "Active today", never "online now" (D20 stands).
--   full_map          counts per city, from the city's public centre, suppressed below
--                     `meet.map.min_count`; never a person's position (D21 stands).
--   read_receipts     the toggle stays free (D6); seeing the other person's read marker is VIP.
-- `ad_free` and `event_fee_waiver` have nothing to waive yet; ads and paid events ask meet_has_perk.

-- ---------------------------------------------------------------------------
-- Configuration.
-- ---------------------------------------------------------------------------
UPDATE public.remote_config
SET value = '{"member": 20, "premium": 50, "gold": 100, "ceiling": 100}'
WHERE key = 'meet.limits.new_conversations_per_day' AND country_code IS NULL;

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('meet.boost',       NULL, '{"profile_minutes": 30, "weekly_free_days": 7, "spotlight_per_viewer_day": 2}', true),
  ('meet.reach',       NULL, '{"ttl_days": 7, "per_day": 10, "decline_cooldown_days": 30, "max_chars": 300}', true),
  ('meet.rewind',      NULL, '{"window_hours": 24}', true),
  ('meet.visitors',    NULL, '{"retention_days": 30}', true),
  ('meet.map',         NULL, '{"min_count": 3}', true),
  ('meet.chat_themes', NULL, '["classic", "sunset", "ocean", "forest", "midnight", "rose"]', true)
ON CONFLICT (key, country_code) DO NOTHING;

CREATE FUNCTION private.meet_cfg_int(p_key text, p_field text, p_default integer, p_min integer, p_max integer)
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT least(p_max, greatest(p_min, coalesce(
    (SELECT (c.v ->> p_field)::integer
     FROM (SELECT private.remote_config_json(p_key) AS v) c
     WHERE jsonb_typeof(c.v -> p_field) = 'number' AND (c.v ->> p_field) ~ '^[0-9]{1,6}$'), p_default)));
$$;
REVOKE ALL ON FUNCTION private.meet_cfg_int(text, text, integer, integer, integer) FROM PUBLIC;

-- ---------------------------------------------------------------------------
-- Readers that call meet_require_access are VOLATILE: it records activity.
-- Tables. None is client-readable: every read and write goes through a function below.
-- ---------------------------------------------------------------------------
CREATE TABLE public.meet_member_prefs (
  user_id          uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  browse_privately boolean NOT NULL DEFAULT false,
  show_vip_badge   boolean NOT NULL DEFAULT true,
  allow_requests   boolean NOT NULL DEFAULT true,
  chat_theme       text NOT NULL DEFAULT 'classic' CHECK (chat_theme ~ '^[a-z_]{1,24}$'),
  updated_at       timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.meet_boosts (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_id uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  source     text NOT NULL CHECK (source IN ('weekly_perk')),
  starts_at  timestamptz NOT NULL DEFAULT now(),
  ends_at    timestamptz NOT NULL,
  CONSTRAINT meet_boosts_window CHECK (ends_at > starts_at)
);
CREATE INDEX meet_boosts_profile ON public.meet_boosts (profile_id, starts_at DESC);
CREATE INDEX meet_boosts_live ON public.meet_boosts (ends_at);

-- One row per viewer and viewed, moved forward on each visit.
CREATE TABLE public.meet_profile_visits (
  viewed_profile_id uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  viewer_profile_id uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  visited_at        timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (viewed_profile_id, viewer_profile_id),
  CONSTRAINT meet_profile_visits_not_self CHECK (viewed_profile_id <> viewer_profile_id)
);
CREATE INDEX meet_profile_visits_recent ON public.meet_profile_visits (viewed_profile_id, visited_at DESC);
CREATE INDEX meet_profile_visits_age ON public.meet_profile_visits (visited_at);

CREATE TABLE public.meet_reach_requests (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  from_profile_id uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  to_profile_id   uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  body            text NOT NULL CHECK (length(body) BETWEEN 1 AND 1000),
  status          text NOT NULL DEFAULT 'pending'
                  CHECK (status IN ('pending', 'accepted', 'declined')),
  conversation_id uuid REFERENCES public.meet_conversations (id) ON DELETE SET NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  expires_at      timestamptz NOT NULL,
  responded_at    timestamptz,
  CONSTRAINT meet_reach_requests_not_self CHECK (from_profile_id <> to_profile_id),
  CONSTRAINT meet_reach_requests_responded CHECK ((status = 'pending') = (responded_at IS NULL))
);
CREATE UNIQUE INDEX meet_reach_requests_one_pending
  ON public.meet_reach_requests (from_profile_id, to_profile_id) WHERE status = 'pending';
CREATE INDEX meet_reach_requests_inbox ON public.meet_reach_requests (to_profile_id, created_at DESC);
CREATE INDEX meet_reach_requests_sent ON public.meet_reach_requests (from_profile_id, created_at DESC);

ALTER TABLE public.meet_member_prefs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_member_prefs FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_boosts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_boosts FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_profile_visits ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_profile_visits FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_reach_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_reach_requests FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_member_prefs, public.meet_boosts, public.meet_profile_visits,
  public.meet_reach_requests FROM PUBLIC, anon, authenticated, service_role;

-- Visits older than the retention go nightly.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('meet-visits-purge', '41 3 * * *',
      $cron$DELETE FROM public.meet_profile_visits
            WHERE visited_at < now() - make_interval(days => private.meet_cfg_int(
              'meet.visitors', 'retention_days', 30, 1, 90))$cron$);
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Helpers.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_require_perk(p_user uuid, p_perk text)
RETURNS void
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
BEGIN
  IF NOT private.meet_has_perk(p_user, p_perk) THEN
    RAISE EXCEPTION 'ERR_MEET_PERK_REQUIRED' USING ERRCODE = 'P0001', DETAIL = p_perk;
  END IF;
END $$;
REVOKE ALL ON FUNCTION private.meet_require_perk(uuid, text) FROM PUBLIC;

-- The badge shows while the perk holds and its owner has not hidden it.
CREATE FUNCTION private.meet_shows_vip_badge(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT private.meet_has_perk(p_user, 'vip_badge')
     AND coalesce((SELECT p.show_vip_badge FROM public.meet_member_prefs p WHERE p.user_id = p_user), true);
$$;
REVOKE ALL ON FUNCTION private.meet_shows_vip_badge(uuid) FROM PUBLIC;

-- Asked once per query as `(SELECT ...)`, so a ranking does not re-ask it for every row.
CREATE FUNCTION private.meet_boosted_profiles()
RETURNS uuid[]
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(array_agg(DISTINCT b.profile_id), '{}'::uuid[])
  FROM public.meet_boosts b WHERE now() >= b.starts_at AND now() < b.ends_at;
$$;
REVOKE ALL ON FUNCTION private.meet_boosted_profiles() FROM PUBLIC;

-- Who is shown to more people: subscribers whose tiers carry `priority_visibility`. Only people
-- with a subscription row are asked, so the cost is the subscriber count, not the pool's.
CREATE FUNCTION private.meet_priority_users()
RETURNS uuid[]
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(array_agg(DISTINCT s.user_id), '{}'::uuid[])
  FROM public.meet_subscriptions s
  WHERE private.meet_has_perk(s.user_id, 'priority_visibility');
$$;
REVOKE ALL ON FUNCTION private.meet_priority_users() FROM PUBLIC;

-- ---------------------------------------------------------------------------
-- Preferences: browse privately, the VIP badge, direct requests, the chat theme.
-- The first three are free (D6); a theme other than `classic` needs `chat_themes`, and lapses to
-- `classic` in `effective_theme` when the perk does.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.meet_member_prefs()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid  uuid := private.require_user();
  v_pref public.meet_member_prefs%ROWTYPE;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', false);
  SELECT * INTO v_pref FROM public.meet_member_prefs p WHERE p.user_id = v_uid;
  RETURN jsonb_build_object(
    'browse_privately', coalesce(v_pref.browse_privately, false),
    'show_vip_badge', coalesce(v_pref.show_vip_badge, true),
    'allow_requests', coalesce(v_pref.allow_requests, true),
    'chat_theme', coalesce(v_pref.chat_theme, 'classic'),
    'effective_theme', CASE WHEN private.meet_has_perk(v_uid, 'chat_themes')
                            THEN coalesce(v_pref.chat_theme, 'classic') ELSE 'classic' END,
    'themes', coalesce(private.remote_config_json('meet.chat_themes'), '["classic"]'::jsonb));
END $$;
REVOKE ALL ON FUNCTION public.meet_member_prefs() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_member_prefs() TO authenticated;

-- A setting, so the same call twice lands in the same state and takes no key.
CREATE FUNCTION public.meet_set_member_prefs(p_prefs jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_theme text := p_prefs ->> 'chat_theme';
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', false);
  IF p_prefs IS NULL OR jsonb_typeof(p_prefs) <> 'object'
     OR EXISTS (SELECT 1 FROM jsonb_each(p_prefs) e
                WHERE e.key NOT IN ('browse_privately', 'show_vip_badge', 'allow_requests', 'chat_theme')
                   OR (e.key <> 'chat_theme' AND jsonb_typeof(e.value) <> 'boolean')
                   OR (e.key = 'chat_theme' AND jsonb_typeof(e.value) <> 'string'))
     OR (v_theme IS NOT NULL AND NOT coalesce(
           private.remote_config_json('meet.chat_themes') ? v_theme, v_theme = 'classic')) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF v_theme IS NOT NULL AND v_theme <> 'classic' THEN
    PERFORM private.meet_require_perk(v_uid, 'chat_themes');
  END IF;
  INSERT INTO public.meet_member_prefs AS p (user_id, browse_privately, show_vip_badge, allow_requests,
                                             chat_theme)
  VALUES (v_uid, coalesce((p_prefs ->> 'browse_privately')::boolean, false),
          coalesce((p_prefs ->> 'show_vip_badge')::boolean, true),
          coalesce((p_prefs ->> 'allow_requests')::boolean, true), coalesce(v_theme, 'classic'))
  ON CONFLICT (user_id) DO UPDATE SET
    browse_privately = coalesce((p_prefs ->> 'browse_privately')::boolean, p.browse_privately),
    show_vip_badge = coalesce((p_prefs ->> 'show_vip_badge')::boolean, p.show_vip_badge),
    allow_requests = coalesce((p_prefs ->> 'allow_requests')::boolean, p.allow_requests),
    chat_theme = coalesce(v_theme, p.chat_theme),
    updated_at = now();
  RETURN public.meet_member_prefs();
END $$;
REVOKE ALL ON FUNCTION public.meet_set_member_prefs(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_set_member_prefs(jsonb) TO authenticated;

-- ---------------------------------------------------------------------------
-- Rewind (Gold): undo the caller's most recent pass, within `meet.rewind.window_hours`. The card
-- comes back to wherever it was (today's set or Nearby), so the next swipe on it is ordinary.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.meet_rewind(p_idempotency_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_me     uuid;
  v_target uuid;
  v_result jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  PERFORM private.meet_require_perk(v_uid, 'rewind');
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_rewind', '{}'::jsonb);
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT s.to_profile_id INTO v_target
  FROM public.meet_swipes s
  WHERE s.from_profile_id = v_me AND s.action = 'pass' AND s.pass_until <> 'infinity'
    AND s.pass_until > now()
    AND s.created_at > now() - make_interval(hours => private.meet_cfg_int(
          'meet.rewind', 'window_hours', 24, 1, 168))
  ORDER BY s.created_at DESC
  LIMIT 1
  FOR UPDATE;
  IF v_target IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_NOTHING_TO_REWIND' USING ERRCODE = 'P0001';
  END IF;
  DELETE FROM public.meet_swipes s WHERE s.from_profile_id = v_me AND s.to_profile_id = v_target;
  UPDATE public.meet_daily_sets s SET acted = array_remove(s.acted, v_target)
  WHERE s.user_id = v_uid AND s.set_date = private.meet_local_today(v_uid);
  v_result := jsonb_build_object(
    'profile_id', v_target,
    'card', CASE WHEN private.meet_may_view(v_me, v_target) THEN private.meet_card(v_me, v_target, 'full') END);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;
REVOKE ALL ON FUNCTION public.meet_rewind(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_rewind(text) TO authenticated;

-- ---------------------------------------------------------------------------
-- See who liked you (Gold): the likers the caller has not answered, newest first. Liking one
-- back is an ordinary `meet_swipe` with source `likes`.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.meet_likes_received(p_limit integer DEFAULT 30)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  uuid;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  PERFORM private.meet_require_perk(v_uid, 'see_likes');
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  RETURN QUERY
  SELECT private.meet_card(v_me, s.from_profile_id, 'lite')
         || jsonb_build_object('liked_at', s.created_at,
                               'super_interest', s.like_kind = 'super_interest')
  FROM public.meet_swipes s
  WHERE s.to_profile_id = v_me AND s.action = 'like'
    AND NOT EXISTS (SELECT 1 FROM public.meet_swipes m
                    WHERE m.from_profile_id = v_me AND m.to_profile_id = s.from_profile_id)
    AND EXISTS (SELECT 1 FROM public.meet_profiles t
                WHERE t.id = s.from_profile_id AND t.discoverable AND t.paused_at IS NULL)
    AND private.meet_reachable(v_me, s.from_profile_id, true)
  ORDER BY s.created_at DESC
  LIMIT p_limit;
END $$;
REVOKE ALL ON FUNCTION public.meet_likes_received(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_likes_received(integer) TO authenticated;

-- ---------------------------------------------------------------------------
-- Weekly boost (Gold): `meet.boost.profile_minutes` as a spotlight card in other people's sets
-- (at most `spotlight_per_viewer_day` a day each) and first in Nearby within its band. One free
-- boost per `weekly_free_days`, and never two at once.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.meet_boost_status()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_me     uuid;
  v_active timestamptz;
  v_last   timestamptz;
  v_next   timestamptz;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', false);
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT max(b.ends_at) FILTER (WHERE now() >= b.starts_at AND now() < b.ends_at),
         max(b.starts_at) FILTER (WHERE b.source = 'weekly_perk')
  INTO v_active, v_last
  FROM public.meet_boosts b WHERE b.profile_id = v_me;
  v_next := v_last + make_interval(days => private.meet_cfg_int('meet.boost', 'weekly_free_days', 7, 1, 31));
  RETURN jsonb_build_object(
    'has_perk', private.meet_has_perk(v_uid, 'weekly_boost'),
    'active_until', v_active,
    'next_free_at', CASE WHEN v_next > now() THEN v_next END,
    'minutes', private.meet_cfg_int('meet.boost', 'profile_minutes', 30, 5, 240));
END $$;
REVOKE ALL ON FUNCTION public.meet_boost_status() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_boost_status() TO authenticated;

CREATE FUNCTION public.meet_boost(p_idempotency_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_me     uuid;
  v_boost  public.meet_boosts%ROWTYPE;
  v_result jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  PERFORM private.meet_require_perk(v_uid, 'weekly_boost');
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_boost', '{}'::jsonb);
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  PERFORM pg_advisory_xact_lock(hashtextextended('meet_boost:' || v_me::text, 0));
  IF EXISTS (SELECT 1 FROM public.meet_boosts b
             WHERE b.profile_id = v_me
               AND (b.ends_at > now()
                    OR (b.source = 'weekly_perk' AND b.starts_at > now() - make_interval(
                          days => private.meet_cfg_int('meet.boost', 'weekly_free_days', 7, 1, 31))))) THEN
    RAISE EXCEPTION 'ERR_MEET_BOOST_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.meet_boosts (profile_id, source, ends_at)
  VALUES (v_me, 'weekly_perk',
          now() + make_interval(mins => private.meet_cfg_int('meet.boost', 'profile_minutes', 30, 5, 240)))
  RETURNING * INTO v_boost;
  v_result := jsonb_build_object('boost_id', v_boost.id, 'ends_at', v_boost.ends_at);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;
REVOKE ALL ON FUNCTION public.meet_boost(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_boost(text) TO authenticated;

-- ---------------------------------------------------------------------------
-- Profile visitors (Premium, OD-64's safer version): who opened the caller's profile in the
-- retention window, while each may still see the other. Visits are recorded in meet_get_profile.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.meet_profile_visitors(p_limit integer DEFAULT 30)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  uuid;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  PERFORM private.meet_require_perk(v_uid, 'profile_visitors');
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  RETURN QUERY
  SELECT private.meet_card(v_me, pv.viewer_profile_id, 'lite')
         || jsonb_build_object('visited_at', pv.visited_at)
  FROM public.meet_profile_visits pv
  WHERE pv.viewed_profile_id = v_me
    AND pv.visited_at > now() - make_interval(days => private.meet_cfg_int(
          'meet.visitors', 'retention_days', 30, 1, 90))
    AND private.meet_may_view(v_me, pv.viewer_profile_id)
  ORDER BY pv.visited_at DESC
  LIMIT p_limit;
END $$;
REVOKE ALL ON FUNCTION public.meet_profile_visitors(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_profile_visitors(integer) TO authenticated;

-- ---------------------------------------------------------------------------
-- Extra discovery tabs (Gold): `active_today`, `verified`, `popular` (most liked this week, with
-- no count shown), `new_here`. The pool's own rules, the Nearby card shape, and the people shown
-- join today's Nearby list so a swipe on them is an ordinary `nearby` swipe.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.meet_discover_tab(p_tab text, p_limit integer DEFAULT 24)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid  uuid := private.require_user();
  v_me   uuid;
  v_hide boolean;
  v_day  date;
  v_set  public.meet_daily_sets%ROWTYPE;
  v_ids  uuid[];
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  PERFORM private.meet_require_perk(v_uid, 'extra_tabs');
  IF p_tab IS NULL OR p_tab NOT IN ('active_today', 'verified', 'popular', 'new_here')
     OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id, mp.hide_from_errand_contacts INTO v_me, v_hide
  FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_day := private.meet_local_today(v_uid);
  PERFORM private.meet_ensure_daily_set(v_uid);
  SELECT * INTO v_set FROM public.meet_daily_sets s
  WHERE s.user_id = v_uid AND s.set_date = v_day
  FOR UPDATE;

  WITH ranked AS (
    SELECT p.profile_id, p.user_id, p.hide_errands,
           row_number() OVER (ORDER BY
             CASE WHEN p_tab = 'popular' THEN
               (SELECT count(*) FROM public.meet_swipes s
                WHERE s.to_profile_id = p.profile_id AND s.action = 'like'
                  AND s.created_at > now() - interval '7 days') END DESC NULLS LAST,
             p.last_active_on DESC NULLS LAST, p.shuffle) AS ord
    FROM private.meet_pool(v_uid, CASE WHEN p_tab = 'active_today' THEN v_day - 1 ELSE v_day - 29 END) p
    JOIN public.meet_profiles t ON t.id = p.profile_id
    WHERE NOT (p.profile_id = ANY (v_set.acted))
      AND (p_tab <> 'verified' OR t.photo_verified_at IS NOT NULL)
      AND (p_tab <> 'new_here' OR p.newcomer)
    ORDER BY ord
    LIMIT p_limit * 3),
  admitted AS (
    SELECT a.profile_id, a.ord FROM ranked a
    WHERE private.meet_pool_admits(v_uid, v_hide, a.user_id, a.hide_errands)
    ORDER BY a.ord
    LIMIT p_limit)
  SELECT coalesce(array_agg(ad.profile_id ORDER BY ad.ord), '{}'::uuid[]) INTO v_ids
  FROM admitted ad;

  UPDATE public.meet_daily_sets s
  SET nearby = s.nearby || ARRAY(
    SELECT i FROM unnest(v_ids) WITH ORDINALITY x (i, k)
    WHERE NOT (i = ANY (s.nearby)) ORDER BY k
    LIMIT greatest(0, 500 - cardinality(s.nearby)))
  WHERE s.user_id = v_uid AND s.set_date = v_day;

  RETURN QUERY
  SELECT private.meet_card(v_me, n.id, 'nearby')
  FROM unnest(v_ids) WITH ORDINALITY n (id, k)
  ORDER BY n.k;
END $$;
REVOKE ALL ON FUNCTION public.meet_discover_tab(text, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_discover_tab(text, integer) TO authenticated;

-- ---------------------------------------------------------------------------
-- The area map (Gold, OD-64's safer version): how many people in the caller's pool are in each
-- city, at the city's public centre, and only where there are at least `meet.map.min_count`.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.meet_area_map()
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_country char(2);
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.nearby', true);
  PERFORM private.meet_require_perk(v_uid, 'full_map');
  SELECT mp.country_code INTO v_country FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  RETURN QUERY
  SELECT jsonb_build_object(
           'city_code', c.code, 'area_label', c.name, 'count', g.n,
           'lat', round(extensions.ST_Y(c.center::extensions.geometry)::numeric, 2),
           'lng', round(extensions.ST_X(c.center::extensions.geometry)::numeric, 2))
  FROM (SELECT t.area_city_code, count(*)::integer AS n
        FROM private.meet_pool(v_uid, private.meet_local_today(v_uid) - 6) p
        JOIN public.meet_profiles t ON t.id = p.profile_id
        WHERE t.area_city_code IS NOT NULL
        GROUP BY t.area_city_code) g
  JOIN public.cities c ON c.country_code = v_country AND c.code = g.area_city_code
  WHERE g.n >= private.meet_cfg_int('meet.map', 'min_count', 3, 3, 50) AND c.center IS NOT NULL
  ORDER BY g.n DESC, c.name;
END $$;
REVOKE ALL ON FUNCTION public.meet_area_map() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_area_map() TO authenticated;

-- ---------------------------------------------------------------------------
-- Direct requests (Premium, design §5.13 without the Cowries): a screened note to somebody the
-- caller may view, who has not turned requests off. Accepting opens a conversation with the note
-- as its first message; declining tells the sender only "not accepted" and stops requests from
-- them for `decline_cooldown_days`. A note the screen would hold is refused, not held: it is
-- unsolicited. Every refusal about the target is ERR_MEET_PROFILE_NOT_FOUND (no oracle).
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.meet_send_reach_request(p_idempotency_key text, p_profile_id uuid, p_message text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_body      text := btrim(p_message);
  v_claim     jsonb;
  v_me        public.meet_profiles%ROWTYPE;
  v_target    public.meet_profiles%ROWTYPE;
  v_screen    jsonb;
  v_moderated jsonb;
  v_request   uuid;
  v_result    jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', true);
  PERFORM private.meet_require_perk(v_uid, 'direct_requests');
  IF p_profile_id IS NULL OR v_body IS NULL
     OR length(v_body) NOT BETWEEN 1 AND private.meet_cfg_int('meet.reach', 'max_chars', 300, 20, 1000) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_send_reach_request',
    jsonb_build_object('profile_id', p_profile_id, 'body', v_body));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  IF private.meet_restricted_until(v_uid, 'reach') IS NOT NULL
     OR private.meet_restricted_until(v_uid, 'new_conversations') IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT * INTO v_target FROM public.meet_profiles mp WHERE mp.id = p_profile_id;
  PERFORM pg_advisory_xact_lock(hashtextextended(
    least(v_me.id, p_profile_id)::text || greatest(v_me.id, p_profile_id)::text, 0));
  IF v_target.id IS NULL OR v_target.id = v_me.id OR NOT v_target.discoverable
     OR v_target.paused_at IS NOT NULL
     OR NOT private.meet_may_view(v_me.id, v_target.id)
     OR NOT private.meet_reachable(v_target.id, v_me.id, false)
     OR NOT coalesce((SELECT p.allow_requests FROM public.meet_member_prefs p
                      WHERE p.user_id = v_target.user_id), true)
     OR EXISTS (SELECT 1 FROM public.meet_reach_requests r
                WHERE ((r.from_profile_id = v_me.id AND r.to_profile_id = v_target.id)
                       OR (r.from_profile_id = v_target.id AND r.to_profile_id = v_me.id))
                  AND r.status = 'pending' AND r.expires_at > now())
     OR EXISTS (SELECT 1 FROM public.meet_reach_requests r
                WHERE r.from_profile_id = v_me.id AND r.to_profile_id = v_target.id
                  AND r.status = 'declined'
                  AND r.responded_at > now() - make_interval(days => private.meet_cfg_int(
                        'meet.reach', 'decline_cooldown_days', 30, 1, 365)))
     OR EXISTS (SELECT 1 FROM public.meet_conversations c
                WHERE c.profile_low = least(v_me.id, v_target.id)
                  AND c.profile_high = greatest(v_me.id, v_target.id) AND c.status = 'open') THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF (SELECT count(*) FROM public.meet_reach_requests r
      WHERE r.from_profile_id = v_me.id AND r.created_at > now() - interval '24 hours')
     >= private.meet_cfg_int('meet.reach', 'per_day', 10, 1, 100) THEN
    RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
  END IF;

  -- From here nothing raises on purpose: the screen may have recorded a strike.
  v_screen := private.meet_screen_outgoing(v_me.id, NULL, v_body, 'reach_note');
  v_moderated := CASE WHEN v_screen ->> 'action' = 'allow'
                      THEN private.moderate_text(v_body, v_me.country_code) END;
  IF v_screen ->> 'action' <> 'allow' OR v_moderated ->> 'action' <> 'allow' THEN
    v_result := jsonb_build_object('status', 'blocked', 'request_id', NULL,
      'reason', CASE WHEN v_screen ->> 'action' <> 'allow'
                      THEN coalesce(v_screen ->> 'category', 'not_allowed') ELSE 'not_allowed' END,
      'restricted_until', v_screen -> 'restricted_until');
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
    RETURN v_result;
  END IF;

  DELETE FROM public.meet_reach_requests r
  WHERE r.from_profile_id = v_me.id AND r.to_profile_id = v_target.id AND r.status = 'pending';
  INSERT INTO public.meet_reach_requests (from_profile_id, to_profile_id, body, expires_at)
  VALUES (v_me.id, v_target.id, v_body,
          now() + make_interval(days => private.meet_cfg_int('meet.reach', 'ttl_days', 7, 1, 30)))
  RETURNING id INTO v_request;
  PERFORM private.meet_notify(v_target.user_id, 'meet_message', 'notification.meet.reach.title',
    'notification.meet.reach.body', jsonb_build_object('request_id', v_request),
    '/meet/requests', 'reach', interval '1 hour');
  v_result := jsonb_build_object('status', 'sent', 'request_id', v_request, 'reason', NULL,
                                 'restricted_until', NULL);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;
REVOKE ALL ON FUNCTION public.meet_send_reach_request(text, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_send_reach_request(text, uuid, text) TO authenticated;

-- `inbox`: pending requests to the caller from people they may still see. `sent`: the caller's
-- requests of the last 30 days, `expired` derived; a decline reads `not_accepted`, and the target's
-- card only while the caller may still see them.
CREATE FUNCTION public.meet_reach_requests(p_box text DEFAULT 'inbox')
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  uuid;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', false);
  IF p_box IS NULL OR p_box NOT IN ('inbox', 'sent') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  IF p_box = 'inbox' THEN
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
REVOKE ALL ON FUNCTION public.meet_reach_requests(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_reach_requests(text) TO authenticated;

CREATE FUNCTION public.meet_respond_reach_request(p_idempotency_key text, p_request_id uuid, p_accept boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_me      uuid;
  v_req     public.meet_reach_requests%ROWTYPE;
  v_sender  uuid;
  v_match   public.meet_matches%ROWTYPE;
  v_conv    uuid;
  v_message bigint;
  v_at      timestamptz;
  v_result  jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', true);
  IF p_request_id IS NULL OR p_accept IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_respond_reach_request',
    jsonb_build_object('request_id', p_request_id, 'accept', p_accept));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT * INTO v_req FROM public.meet_reach_requests r
  WHERE r.id = p_request_id AND r.to_profile_id = v_me AND r.status = 'pending' AND r.expires_at > now()
  FOR UPDATE;
  IF v_req.id IS NULL OR NOT private.meet_may_view(v_me, v_req.from_profile_id)
     OR NOT private.meet_reachable(v_req.from_profile_id, v_me, false) THEN
    RAISE EXCEPTION 'ERR_MEET_REACH_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT mp.user_id INTO v_sender FROM public.meet_profiles mp WHERE mp.id = v_req.from_profile_id;

  IF NOT p_accept THEN
    UPDATE public.meet_reach_requests r SET status = 'declined', responded_at = now() WHERE r.id = v_req.id;
    v_result := jsonb_build_object('conversation_id', NULL);
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
    RETURN v_result;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(
    least(v_me, v_req.from_profile_id)::text || greatest(v_me, v_req.from_profile_id)::text, 0));
  SELECT * INTO v_match FROM public.meet_matches m
  WHERE m.profile_low = least(v_me, v_req.from_profile_id)
    AND m.profile_high = greatest(v_me, v_req.from_profile_id) AND m.status IN ('pending', 'active');
  IF v_match.id IS NULL THEN
    INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at, status, engaged_at)
    VALUES (least(v_me, v_req.from_profile_id), greatest(v_me, v_req.from_profile_id), 'reach_accepted',
            now(), 'active', now())
    RETURNING * INTO v_match;
  END IF;
  v_conv := private.meet_open_conversation(v_match.id);

  INSERT INTO public.meet_messages (conversation_id, sender_profile_id, kind, body)
  VALUES (v_conv, v_req.from_profile_id, 'text', v_req.body)
  RETURNING meet_messages.id, meet_messages.created_at INTO v_message, v_at;
  UPDATE public.meet_conversations c SET last_message_id = v_message, last_message_at = v_at
  WHERE c.id = v_conv;
  UPDATE public.meet_conversation_members cm
  SET messages_sent = cm.messages_sent + 1,
      last_read_message_id = greatest(cm.last_read_message_id, v_message)
  WHERE cm.conversation_id = v_conv AND cm.profile_id = v_req.from_profile_id;
  UPDATE public.meet_reach_requests r
  SET status = 'accepted', responded_at = now(), conversation_id = v_conv
  WHERE r.id = v_req.id;

  PERFORM private.broadcast('meet:' || v_conv::text, 'meet.message',
    jsonb_build_object('conversation_id', v_conv, 'message_id', v_message));
  PERFORM private.meet_notify(v_sender, 'meet_match', 'notification.meet.reach_accepted.title',
    'notification.meet.reach_accepted.body', jsonb_build_object('conversation_id', v_conv),
    '/meet/chats/' || v_conv::text, 'reach_accepted:' || v_conv::text, NULL);
  v_result := jsonb_build_object('conversation_id', v_conv);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;
REVOKE ALL ON FUNCTION public.meet_respond_reach_request(text, uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_respond_reach_request(text, uuid, boolean) TO authenticated;

-- ---------------------------------------------------------------------------
-- Today's faces, restated from 20261126120400 with the spotlight: boosted profiles from the
-- caller's own pool, at most `meet.boost.spotlight_per_viewer_day` a day, shown first and marked;
-- one already in the set moves up rather than appearing twice.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.meet_daily_set()
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid  uuid := private.require_user();
  v_me   uuid;
  v_hide boolean;
  v_set  public.meet_daily_sets%ROWTYPE;
  v_cap  integer := private.meet_cfg_int('meet.boost', 'spotlight_per_viewer_day', 2, 0, 2);
  v_new  uuid[];
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  SELECT mp.id, mp.hide_from_errand_contacts INTO v_me, v_hide
  FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_set := private.meet_ensure_daily_set(v_uid);
  -- meet_ensure_daily_set holds the set's lock for the rest of this transaction.
  IF cardinality(v_set.spotlight) < v_cap
     AND EXISTS (SELECT 1 FROM public.meet_boosts b WHERE b.ends_at > now() AND b.starts_at <= now()) THEN
    SELECT array_agg(x.profile_id) INTO v_new
    FROM (SELECT p.profile_id
          FROM private.meet_pool(v_uid, NULL) p
          WHERE p.profile_id = ANY ((SELECT private.meet_boosted_profiles())::uuid[])
            AND NOT (p.profile_id = ANY (v_set.spotlight || v_set.acted))
            AND private.meet_pool_admits(v_uid, v_hide, p.user_id, p.hide_errands)
          ORDER BY p.shuffle
          LIMIT v_cap - cardinality(v_set.spotlight)) x;
    IF v_new IS NOT NULL THEN
      UPDATE public.meet_daily_sets s SET spotlight = s.spotlight || v_new
      WHERE s.user_id = v_set.user_id AND s.set_date = v_set.set_date
      RETURNING * INTO v_set;
    END IF;
  END IF;
  RETURN QUERY
  SELECT q.card FROM (
    SELECT private.meet_card(v_me, c.id, 'full') || jsonb_build_object('spotlight', c.spot) AS card,
           c.spot, c.n
    FROM (SELECT s.id, true AS spot, s.n FROM unnest(v_set.spotlight) WITH ORDINALITY s (id, n)
          UNION ALL
          SELECT d.id, false, d.n FROM unnest(v_set.candidates) WITH ORDINALITY d (id, n)
          WHERE NOT (d.id = ANY (v_set.spotlight))) c
    WHERE NOT (c.id = ANY (v_set.acted))
      AND NOT EXISTS (SELECT 1 FROM public.meet_swipes s
                      WHERE s.from_profile_id = v_me AND s.to_profile_id = c.id
                        AND (s.action = 'like' OR s.pass_until > now()))
      AND EXISTS (SELECT 1 FROM public.meet_profiles t
                  WHERE t.id = c.id AND t.discoverable AND t.paused_at IS NULL)
      AND private.meet_reachable(v_me, c.id, true)) q
  ORDER BY q.spot DESC, q.n;
END $$;

-- ---------------------------------------------------------------------------
-- Restated whole, each from its latest definition, with only the lines the perks need.
-- ---------------------------------------------------------------------------

-- meet_card (20261126120600): `vip`, the badge, on every shape.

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
             'vip', private.meet_shows_vip_badge(t.user_id)) AS j,
           CASE WHEN t.last_active_on >= t.local_today THEN 'today'
                WHEN t.last_active_on >= t.local_today - 6 THEN 'this_week' END AS active,
           private.meet_band_label(extensions.ST_Distance(v.area_point, t.area_point) / 1000.0,
                                   private.meet_distance_bands()) AS band,
           photos.all_photos, v.interests AS viewer_interests
    FROM t CROSS JOIN v CROSS JOIN photos)
  SELECT CASE p_shape
    WHEN 'lite' THEN l.j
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


-- meet_ensure_daily_set (20261126120400): priority visibility ranks after whoever was shown recently.

CREATE OR REPLACE FUNCTION private.meet_ensure_daily_set(p_user uuid)
RETURNS public.meet_daily_sets
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_day      date := private.meet_local_today(p_user);
  v_set      public.meet_daily_sets%ROWTYPE;
  v_hide     boolean;
  v_size     integer;
  v_admirers integer;
  v_reshow   integer;
  v_ids      uuid[];
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('meet_set:' || p_user::text, 0));
  SELECT * INTO v_set FROM public.meet_daily_sets s
  WHERE s.user_id = p_user AND s.set_date = v_day;
  IF FOUND THEN
    RETURN v_set;
  END IF;

  SELECT mp.hide_from_errand_contacts INTO v_hide
  FROM public.meet_profiles mp WHERE mp.user_id = p_user;
  -- Parsed only when it is a number, so a mistyped config value falls back to 15 rather than
  -- breaking today's set for everybody.
  v_size := least(40, greatest(1, coalesce(
    (SELECT (c.v ->> 'member')::integer
     FROM (SELECT private.remote_config_json('meet.discovery.daily_size') AS v) c
     WHERE jsonb_typeof(c.v -> 'member') = 'number'
       AND (c.v ->> 'member') ~ '^[0-9]{1,6}$'), 15)));
  v_admirers := least(v_size, greatest(0, coalesce(
    private.remote_config_int('meet.discovery.admirer_slots'), 3)));
  v_reshow := greatest(0, coalesce(private.remote_config_int('meet.discovery.reshow_after_days'), 14));

  WITH pool AS (
    SELECT p.*,
           row_number() OVER (PARTITION BY p.admirer ORDER BY p.shuffle) AS admirer_rank,
           EXISTS (SELECT 1 FROM public.meet_daily_sets s
                   WHERE s.user_id = p_user AND s.set_date >= v_day - v_reshow
                     AND s.set_date < v_day AND p.profile_id = ANY (s.candidates)) AS recent
    FROM private.meet_pool(p_user, NULL) p),
  ranked AS (
    SELECT r.profile_id, r.user_id, r.hide_errands,
           row_number() OVER (ORDER BY (r.admirer AND r.admirer_rank <= v_admirers) DESC,
                                       r.recent,
                                       (r.user_id = ANY ((SELECT private.meet_priority_users())::uuid[])) DESC,
                                       r.newcomer DESC, r.shared DESC,
                                       r.last_active_on DESC NULLS LAST, r.shuffle) AS ord
    FROM pool r
    ORDER BY ord
    LIMIT v_size * 3),
  admitted AS (
    SELECT a.profile_id, a.ord FROM ranked a
    WHERE private.meet_pool_admits(p_user, v_hide, a.user_id, a.hide_errands)
    ORDER BY a.ord
    LIMIT v_size)
  SELECT coalesce(array_agg(ad.profile_id ORDER BY ad.ord), '{}'::uuid[]) INTO v_ids
  FROM admitted ad;

  INSERT INTO public.meet_daily_sets (user_id, set_date, candidates)
  VALUES (p_user, v_day, v_ids)
  RETURNING * INTO v_set;
  RETURN v_set;
END $$;


-- meet_get_profile (20261126120400): a visit is recorded unless the viewer browses privately.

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
  IF v_me IS NULL OR NOT private.meet_may_view(v_me, p_profile_id) THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT mp.user_id INTO v_target FROM public.meet_profiles mp WHERE mp.id = p_profile_id;
  INSERT INTO public.meet_profile_view_counts AS vc (profile_id, day, views)
  VALUES (p_profile_id, private.meet_local_today(v_target), 1)
  ON CONFLICT (profile_id, day) DO UPDATE SET views = vc.views + 1;
  IF p_profile_id <> v_me AND NOT coalesce((SELECT p.browse_privately FROM public.meet_member_prefs p
                                            WHERE p.user_id = v_uid), false) THEN
    INSERT INTO public.meet_profile_visits AS pv (viewed_profile_id, viewer_profile_id)
    VALUES (p_profile_id, v_me)
    ON CONFLICT (viewed_profile_id, viewer_profile_id) DO UPDATE SET visited_at = now();
  END IF;
  RETURN private.meet_card(v_me, p_profile_id, 'full');
END $$;


-- meet_nearby (20261126120400): within a band, boosted profiles first, then priority visibility.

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

  UPDATE public.meet_daily_sets s SET nearby = s.nearby || v_ids
  WHERE s.user_id = v_uid AND s.set_date = v_day;
  UPDATE public.meet_daily_counters c SET nearby_seen = c.nearby_seen + cardinality(v_ids)
  WHERE c.user_id = v_uid AND c.day = v_day;

  RETURN QUERY
  SELECT private.meet_card(v_me, n.id, 'nearby')
  FROM unnest(v_ids) WITH ORDINALITY n (id, k)
  ORDER BY n.k;
END $$;


-- meet_swipe (20261126120400): a spotlight card is part of the set, and with `see_likes` anybody
-- who liked the caller may be answered from the likes list.

CREATE OR REPLACE FUNCTION public.meet_swipe(
  p_idempotency_key text, p_profile_id uuid, p_action text, p_like_kind text DEFAULT 'like',
  p_expected_cost integer DEFAULT 0)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_kind     text := CASE WHEN p_action = 'like' THEN p_like_kind END;
  v_claim    jsonb;
  v_me       uuid;
  v_target   uuid;
  v_day      date;
  v_set      public.meet_daily_sets%ROWTYPE;
  v_source   text;
  v_prev     public.meet_swipes%ROWTYPE;
  v_counter  public.meet_daily_counters%ROWTYPE;
  v_new_like boolean;
  v_upgrade  boolean;
  v_match    public.meet_matches%ROWTYPE;
  v_conv     uuid;
  v_result   jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  IF p_profile_id IS NULL OR p_action IS NULL OR p_action NOT IN ('like', 'pass')
     OR (p_action = 'like' AND (v_kind IS NULL OR v_kind NOT IN ('like', 'super_interest')))
     OR p_expected_cost IS DISTINCT FROM 0 THEN
    -- Nothing costs anything in M1 (M2 prices super interest beyond the free one).
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_swipe',
    jsonb_build_object('profile_id', p_profile_id, 'action', p_action, 'like_kind', v_kind));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  IF p_action = 'like' AND private.meet_restricted_until(v_uid, 'likes') IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
  END IF;

  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT mp.user_id INTO v_target FROM public.meet_profiles mp WHERE mp.id = p_profile_id;
  v_day := private.meet_local_today(v_uid);
  SELECT * INTO v_set FROM public.meet_daily_sets s WHERE s.user_id = v_uid AND s.set_date = v_day;
  v_source := CASE
    WHEN p_profile_id = ANY (v_set.candidates || v_set.spotlight) THEN 'set'
    WHEN p_profile_id = ANY (v_set.nearby) THEN 'nearby'
    WHEN EXISTS (SELECT 1 FROM public.meet_swipes s
                 WHERE s.from_profile_id = p_profile_id AND s.to_profile_id = v_me
                   AND s.action = 'like' AND s.like_kind = 'super_interest')
      OR EXISTS (SELECT 1 FROM public.meet_signals g
                 WHERE g.from_profile_id = p_profile_id AND g.to_profile_id = v_me
                   AND g.kind = 'wink' AND g.created_at > now() - interval '7 days')
      OR (private.meet_has_perk(v_uid, 'see_likes') AND EXISTS (
            SELECT 1 FROM public.meet_swipes s
            WHERE s.from_profile_id = p_profile_id AND s.to_profile_id = v_me AND s.action = 'like')) THEN 'likes'
  END;
  IF v_target IS NULL OR v_source IS NULL OR NOT private.meet_reachable(v_me, p_profile_id, true)
     OR NOT EXISTS (SELECT 1 FROM public.meet_profiles t
                    WHERE t.id = p_profile_id AND t.discoverable AND t.paused_at IS NULL) THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  -- One pair at a time: two people liking each other at the same moment take turns here, so the
  -- second sees the first's like and exactly one match is made (meet_swipe_e2e.sh). An unmatch
  -- takes the same lock, so one that landed while this waited is seen here.
  PERFORM pg_advisory_xact_lock(hashtextextended(
    least(v_me, p_profile_id)::text || greatest(v_me, p_profile_id)::text, 0));
  IF EXISTS (SELECT 1 FROM public.meet_swipes s
             WHERE ((s.from_profile_id = v_me AND s.to_profile_id = p_profile_id)
                    OR (s.from_profile_id = p_profile_id AND s.to_profile_id = v_me))
               AND s.pass_until = 'infinity') THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- Today's set row before the counters, the order `meet_nearby` takes them in.
  UPDATE public.meet_daily_sets s SET acted = s.acted || p_profile_id
  WHERE s.user_id = v_uid AND s.set_date = v_day AND NOT (p_profile_id = ANY (s.acted));

  SELECT * INTO v_prev FROM public.meet_swipes s
  WHERE s.from_profile_id = v_me AND s.to_profile_id = p_profile_id;
  v_new_like := p_action = 'like' AND v_prev.action IS DISTINCT FROM 'like';
  v_upgrade := p_action = 'like' AND v_prev.action = 'like' AND v_prev.like_kind = 'like'
               AND v_kind = 'super_interest';
  IF v_prev.like_kind = 'super_interest' AND p_action = 'like' THEN
    v_kind := 'super_interest';
  END IF;

  IF v_new_like OR v_upgrade THEN
    v_counter := private.meet_lock_counters(v_uid, v_day);
    IF v_kind = 'super_interest' THEN
      IF v_counter.super_interests >= private.meet_allowance(
           'meet.limits.super_interest_free_per_day', 'member', 1) THEN
        RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
      END IF;
      UPDATE public.meet_daily_counters c SET super_interests = c.super_interests + 1
      WHERE c.user_id = v_uid AND c.day = v_day;
    ELSE
      IF v_counter.likes >= private.meet_allowance('meet.limits.likes_per_day', 'member', 50) THEN
        RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
      END IF;
      UPDATE public.meet_daily_counters c SET likes = c.likes + 1
      WHERE c.user_id = v_uid AND c.day = v_day;
    END IF;
  END IF;

  INSERT INTO public.meet_swipes AS sw (from_profile_id, to_profile_id, action, like_kind,
                                        pass_until, source)
  VALUES (v_me, p_profile_id, p_action, v_kind,
          CASE WHEN p_action = 'pass' THEN now() + make_interval(days => greatest(1, coalesce(
                 private.remote_config_int('meet.discovery.pass_cooldown_days'), 30))) END,
          v_source)
  ON CONFLICT (from_profile_id, to_profile_id) DO UPDATE
  SET action = EXCLUDED.action, like_kind = EXCLUDED.like_kind, pass_until = EXCLUDED.pass_until,
      source = EXCLUDED.source,
      created_at = CASE WHEN sw.action = EXCLUDED.action AND sw.like_kind IS NOT DISTINCT FROM
                                 EXCLUDED.like_kind THEN sw.created_at ELSE now() END,
      seen_by_target_at = CASE WHEN sw.action = 'like' AND EXCLUDED.action = 'like'
                                AND sw.like_kind = EXCLUDED.like_kind
                               THEN sw.seen_by_target_at END;

  -- Answering somebody's like is seeing it.
  UPDATE public.meet_swipes s SET seen_by_target_at = now()
  WHERE s.from_profile_id = p_profile_id AND s.to_profile_id = v_me AND s.action = 'like'
    AND s.seen_by_target_at IS NULL;

  IF p_action = 'like' THEN
    SELECT * INTO v_match FROM public.meet_matches m
    WHERE m.profile_low = least(v_me, p_profile_id) AND m.profile_high = greatest(v_me, p_profile_id)
      AND m.status IN ('pending', 'active');
    IF v_match.id IS NULL AND EXISTS (
         SELECT 1 FROM public.meet_swipes s
         WHERE s.from_profile_id = p_profile_id AND s.to_profile_id = v_me AND s.action = 'like') THEN
      INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
      VALUES (least(v_me, p_profile_id), greatest(v_me, p_profile_id), 'mutual_like',
              now() + make_interval(hours => least(168, greatest(1, coalesce(
                private.remote_config_int('meet.match.ttl_hours'), 24)))))
      RETURNING * INTO v_match;
      v_conv := private.meet_open_conversation(v_match.id);
      PERFORM private.meet_notify(u.user_id, 'meet_match', 'notification.meet.match.title',
                                  'notification.meet.match.body',
                                  jsonb_build_object('match_id', v_match.id),
                                  '/meet/matches/' || v_match.id,
                                  'match:' || v_match.id, NULL)
      FROM (VALUES (v_uid), (v_target)) u (user_id);
    ELSIF v_match.id IS NOT NULL THEN
      v_conv := private.meet_match_conversation(v_match.id);
    ELSIF v_new_like OR v_upgrade THEN
      PERFORM private.meet_notify(v_target, 'meet_like',
        CASE WHEN v_kind = 'super_interest' THEN 'notification.meet.super_interest.title'
             ELSE 'notification.meet.like.title' END,
        CASE WHEN v_kind = 'super_interest' THEN 'notification.meet.super_interest.body'
             ELSE 'notification.meet.like.body' END,
        '{}'::jsonb, '/meet/likes', 'like', interval '3 hours');
    END IF;
  END IF;

  v_result := jsonb_build_object(
    'matched', v_match.id IS NOT NULL,
    'match_id', v_match.id,
    'conversation_id', v_conv,
    'expires_at', v_match.expires_at,
    'wallet', NULL);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;


-- meet_messages (20261126120500): the peer's read marker shows only to a reader with `read_receipts`.

CREATE OR REPLACE FUNCTION public.meet_messages(
  p_conversation_id uuid, p_before_id bigint DEFAULT NULL, p_limit integer DEFAULT 50)
RETURNS TABLE (id bigint, from_me boolean, kind text, body text, payload jsonb,
               reactions jsonb, created_at timestamptz, removed boolean,
               peer_last_read_id bigint)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_me        uuid;
  v_peer      uuid;
  v_peer_read bigint;
  v_reason    text;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', false);
  IF p_conversation_id IS NULL OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
     OR p_before_id < 1 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- The other member's profile may be gone (`erased`), so their read marker is a LEFT JOIN away.
  SELECT mine.profile_id, peer.profile_id,
         CASE WHEN pp.read_receipts AND private.meet_has_perk(v_uid, 'read_receipts') THEN nullif(peer.last_read_message_id, 0) END,
         c.closed_reason
  INTO v_me, v_peer, v_peer_read, v_reason
  FROM public.meet_conversation_members mine
  JOIN public.meet_conversations c ON c.id = mine.conversation_id
  JOIN public.meet_conversation_members peer
    ON peer.conversation_id = mine.conversation_id AND peer.profile_id <> mine.profile_id
  LEFT JOIN public.meet_profiles pp ON pp.id = peer.profile_id
  WHERE mine.conversation_id = p_conversation_id AND mine.user_id = v_uid;
  IF v_me IS NULL OR NOT private.meet_chat_peer_visible(v_me, v_peer, v_reason) THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  RETURN QUERY
  SELECT m.id,
         m.sender_profile_id IS NOT DISTINCT FROM v_me,
         m.kind,
         CASE WHEN m.removed_at IS NULL THEN m.body END,
         CASE WHEN m.removed_at IS NULL THEN m.payload ELSE '{}'::jsonb END,
         CASE WHEN m.removed_at IS NULL THEN
           (SELECT coalesce(jsonb_agg(jsonb_build_object('emoji', r.emoji,
                                                         'from_me', r.profile_id = v_me)
                                      ORDER BY r.created_at, r.profile_id), '[]'::jsonb)
            FROM public.meet_message_reactions r
            WHERE r.message_id = m.id AND r.message_created_at = m.created_at)
           ELSE '[]'::jsonb END,
         m.created_at,
         m.removed_at IS NOT NULL,
         v_peer_read
  FROM public.meet_messages m
  WHERE m.conversation_id = p_conversation_id
    AND (p_before_id IS NULL OR m.id < p_before_id)
  ORDER BY m.id DESC
  LIMIT p_limit;
END $$;


-- meet_send_message (20261126120500): new conversations a day by tier (`more_chats`, `unlimited_chats`).

CREATE OR REPLACE FUNCTION public.meet_send_message(
  p_idempotency_key text, p_conversation_id uuid, p_body text, p_kind text DEFAULT 'text')
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_body      text := btrim(p_body);
  v_claim     jsonb;
  v_me        public.meet_profiles%ROWTYPE;
  v_mine      public.meet_conversation_members%ROWTYPE;
  v_peer      public.meet_conversation_members%ROWTYPE;
  v_conv      public.meet_conversations%ROWTYPE;
  v_match     public.meet_matches%ROWTYPE;
  v_day       date;
  v_counter   public.meet_daily_counters%ROWTYPE;
  v_minute    timestamptz := date_trunc('minute', now());
  v_first     boolean;
  v_screen    jsonb;
  v_moderated jsonb;
  v_hold      boolean;
  v_message   bigint;
  v_at        timestamptz;
  v_result    jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', false);
  IF p_conversation_id IS NULL OR p_kind IS NULL OR p_kind NOT IN ('text', 'emoji')
     OR v_body IS NULL OR length(v_body) NOT BETWEEN 1 AND 1000
     OR (p_kind = 'emoji' AND (length(v_body) > 16 OR v_body ~ '[[:alnum:]]')) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- Only a hash of the arguments is kept with the key (`idempotency_claim`), never the text.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_send_message',
    jsonb_build_object('conversation_id', p_conversation_id, 'body', v_body, 'kind', p_kind));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_mine FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.user_id = v_uid;
  IF v_mine.conversation_id IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_me FROM public.meet_profiles mp WHERE mp.id = v_mine.profile_id;

  -- Locks in the order every other path takes them: the match, then the conversation (the expiry
  -- sweep, an unmatch and a block update the match first and close the conversation after).
  SELECT * INTO v_conv FROM public.meet_conversations c WHERE c.id = p_conversation_id;
  IF v_conv.match_id IS NOT NULL THEN
    SELECT * INTO v_match FROM public.meet_matches m WHERE m.id = v_conv.match_id FOR UPDATE;
  END IF;
  SELECT * INTO v_conv FROM public.meet_conversations c WHERE c.id = p_conversation_id FOR UPDATE;
  SELECT * INTO v_peer FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.profile_id <> v_mine.profile_id;
  -- Closed, a match that has run out but not yet been swept, or a pair that can no longer reach
  -- each other **in either direction**: `meet_reachable` tests the hold on its target only, so a
  -- sender on a discovery hold (a suspected minor, OD-49) is checked as the peer's target too, or
  -- they could go on writing to somebody whose list already hides them. The same answer for every
  -- one of these, with no reason (§4.2).
  IF v_conv.status <> 'open'
     OR (v_match.id IS NOT NULL
         AND NOT (v_match.status = 'active'
                  OR (v_match.status = 'pending' AND v_match.expires_at > now())))
     OR v_peer.profile_id IS NULL
     OR NOT private.meet_reachable(v_mine.profile_id, v_peer.profile_id, false)
     OR NOT private.meet_reachable(v_peer.profile_id, v_mine.profile_id, false) THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_CLOSED' USING ERRCODE = 'P0001';
  END IF;

  v_first := v_mine.messages_sent = 0;
  IF private.meet_restricted_until(v_uid, 'messages') IS NOT NULL
     OR (v_first AND private.meet_restricted_until(v_uid, 'new_conversations') IS NOT NULL) THEN
    RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
  END IF;
  v_day := private.meet_local_today(v_uid);
  v_counter := private.meet_lock_counters(v_uid, v_day);
  IF v_counter.msg_minute_bucket IS NOT DISTINCT FROM v_minute
     AND v_counter.msg_minute_count >= greatest(coalesce(
           private.remote_config_int('meet.limits.messages_per_minute'), 20), 1) THEN
    RAISE EXCEPTION 'ERR_MEET_RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;
  IF v_first AND v_counter.new_conversations >= private.meet_allowance(
       'meet.limits.new_conversations_per_day', 'member', 20) THEN
    RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
  END IF;
  -- A refused message counts towards the rate too, so the filter cannot be probed at speed.
  UPDATE public.meet_daily_counters c
  SET msg_minute_count = CASE WHEN c.msg_minute_bucket IS NOT DISTINCT FROM v_minute
                              THEN c.msg_minute_count + 1 ELSE 1 END,
      msg_minute_bucket = v_minute
  WHERE c.user_id = v_uid AND c.day = v_day;

  -- From here nothing raises on purpose: the screen may have recorded a strike.
  v_screen := private.meet_screen_outgoing(v_mine.profile_id, p_conversation_id, v_body, 'message');
  IF v_screen ->> 'action' = 'block' THEN
    v_result := jsonb_build_object('status', 'blocked', 'message_id', NULL,
                                   'reason', v_screen ->> 'category',
                                   'restricted_until', v_screen -> 'restricted_until');
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
    RETURN v_result;
  END IF;
  v_moderated := private.moderate_text(v_body, v_me.country_code);
  IF v_moderated ->> 'action' = 'block' THEN
    -- Not delivered, so its digits were never seen and do not join the next message.
    PERFORM private.meet_set_digit_tail(p_conversation_id, v_mine.profile_id, NULL);
    v_result := jsonb_build_object('status', 'blocked', 'message_id', NULL,
                                   'reason', 'not_allowed', 'restricted_until', NULL);
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
    RETURN v_result;
  END IF;
  v_hold := v_screen ->> 'action' = 'hold' OR v_moderated ->> 'action' = 'hold';

  INSERT INTO public.meet_messages (conversation_id, sender_profile_id, kind, body, hold)
  VALUES (p_conversation_id, v_mine.profile_id, p_kind, v_body, v_hold)
  RETURNING meet_messages.id, meet_messages.created_at INTO v_message, v_at;
  UPDATE public.meet_conversations c
  SET last_message_id = v_message, last_message_at = v_at
  WHERE c.id = p_conversation_id;
  -- Sending is reading: the sender has seen everything up to their own message.
  UPDATE public.meet_conversation_members cm
  SET messages_sent = cm.messages_sent + 1,
      last_read_message_id = greatest(cm.last_read_message_id, v_message)
  WHERE cm.conversation_id = p_conversation_id AND cm.profile_id = v_mine.profile_id;
  IF v_first THEN
    UPDATE public.meet_daily_counters c SET new_conversations = c.new_conversations + 1
    WHERE c.user_id = v_uid AND c.day = v_day;
  END IF;
  -- Transition 3: the first delivered message engages the match and stops its timer.
  IF v_match.id IS NOT NULL AND v_match.status = 'pending' THEN
    UPDATE public.meet_matches m SET status = 'active', engaged_at = now()
    WHERE m.id = v_match.id AND m.status = 'pending';
  END IF;
  -- §8.2: in chat a hold opens a case only for the sexual and underage categories.
  IF v_screen ->> 'action' = 'hold' AND v_screen ->> 'category' IN ('sexual', 'underage') THEN
    PERFORM private.open_moderation_case('meet_message', v_message::text, v_uid,
      jsonb_build_object('action', 'hold', 'labels', jsonb_build_array(
        jsonb_build_object('review', 'hold', 'surface', 'message',
                           'category', v_screen ->> 'category',
                           'rule_keys', v_screen -> 'rule_keys',
                           -- The case keeps its own copy: a rematch empties the conversation and
                           -- the retention purge empties a closed one, and neither waits for a
                           -- moderator. A report keeps its copy in `meet_report_evidence`.
                           'snapshot', jsonb_build_object('text', v_body, 'kind', p_kind,
                                                          'conversation_id', p_conversation_id,
                                                          'sent_at', v_at)))));
  END IF;

  PERFORM private.broadcast('meet:' || p_conversation_id::text, 'meet.message',
    jsonb_build_object('conversation_id', p_conversation_id, 'message_id', v_message));
  IF NOT v_peer.muted THEN
    PERFORM private.meet_notify(v_peer.user_id, 'meet_message', 'notification.meet.message.title',
      'notification.meet.message.body', jsonb_build_object('conversation_id', p_conversation_id),
      '/meet/chats/' || p_conversation_id::text, 'message:' || p_conversation_id::text,
      interval '10 minutes');
  END IF;

  v_result := jsonb_build_object('status', 'sent', 'message_id', v_message,
                                 'reason', CASE WHEN v_screen ->> 'action' = 'allow'
                                                THEN v_screen ->> 'category' END,
                                 'restricted_until', NULL);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;


-- meet_mark_read (20261126120500): the read event goes out only when the peer may see it.

CREATE OR REPLACE FUNCTION public.meet_mark_read(p_conversation_id uuid, p_last_message_id bigint)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_mine   public.meet_conversation_members%ROWTYPE;
  v_peer   uuid;
  v_last   bigint;
  v_status text;
  v_reason text;
  v_to     bigint;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', false);
  IF p_conversation_id IS NULL OR p_last_message_id IS NULL OR p_last_message_id < 1 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_mine FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.user_id = v_uid;
  SELECT c.last_message_id, c.status, c.closed_reason INTO v_last, v_status, v_reason
  FROM public.meet_conversations c WHERE c.id = p_conversation_id;
  SELECT cm.profile_id INTO v_peer FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.profile_id <> v_mine.profile_id;
  -- Readable is markable: the same test as `meet_messages`, so a closed conversation the caller
  -- can still read takes a marker and one they cannot is not found.
  IF v_mine.conversation_id IS NULL OR v_peer IS NULL
     OR NOT private.meet_chat_peer_visible(v_mine.profile_id, v_peer, v_reason) THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  v_to := least(p_last_message_id, coalesce(v_last, 0));
  IF v_to <= v_mine.last_read_message_id THEN
    RETURN;
  END IF;
  UPDATE public.meet_conversation_members cm
  SET last_read_message_id = v_to
  WHERE cm.conversation_id = p_conversation_id AND cm.profile_id = v_mine.profile_id
    AND cm.last_read_message_id < v_to;
  IF FOUND AND v_status = 'open' AND EXISTS (SELECT 1 FROM public.meet_profiles mp
                                             WHERE mp.id = v_mine.profile_id AND mp.read_receipts)
     AND EXISTS (SELECT 1 FROM public.meet_conversation_members pm
                 JOIN public.meet_profiles pp ON pp.id = pm.profile_id
                 WHERE pm.conversation_id = p_conversation_id AND pm.profile_id <> v_mine.profile_id
                   AND private.meet_has_perk(pp.user_id, 'read_receipts')) THEN
    PERFORM private.broadcast('meet:' || p_conversation_id::text, 'meet.read',
      jsonb_build_object('profile_id', v_mine.profile_id, 'message_id', v_to));
  END IF;
END $$;
