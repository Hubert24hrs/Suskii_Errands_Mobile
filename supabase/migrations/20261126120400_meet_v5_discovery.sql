-- Meet v5 M1, part 5 (`docs/plan/meet-v5-design.md` §2.2, §2.5, §2.8, §3.2.4, §4.2, §8.6,
-- §9 M1-PR5; `contracts/v1/state-machines/meet_match.json`): discovery, Nearby, likes, matches
-- and the notifications they send.
--
--   Discovery   `meet_daily_sets`: a finite set of faces a day, built once on the first call of the
--               person's local day, set-based (one pool query against the partial pool index,
--               then a bounded overfetch checked against the access rules), under an advisory lock
--               so two calls cannot build two. The pool follows the one visibility vocabulary of
--               §2.2: blocks either way, "show me" one way (it narrows what the viewer sees and
--               never who sees them), age ranges both ways, the viewer's distance, and errand
--               contacts hidden unless both have switched that off.
--   Nearby      by distance **band** only (§8.6, D21): centroid to centroid of two ~4.9 km cells,
--               returned as `under_5` … `over_50` with an area label, ordered by band and then by
--               activity, never by distance. The first band is never smaller than the cell, no
--               distance in metres, no position and no "online now" leaves the database (D20).
--               Capped per day; a person shown is not shown again the same day.
--   Swipes      likes, super interest and passes, with the pass cooldown and the daily like
--               allowance (`meet_daily_counters`, locked FOR UPDATE as `ai_usage` is). A pair
--               advisory lock makes two simultaneous mutual likes one match
--               (`supabase/tests/e2e/meet_swipe_e2e.sh` proves it through the real API).
--               `ERR_MEET_RESTRICTED` holds likes, super interest, winks and pokes back while a
--               `likes` (or `all`) restriction runs (M1-PR4's hand-over). Passing never is.
--   Signals     winks (to anybody the caller may view) and pokes (to a match), one of each kind
--               per pair per day.
--   Matches     `meet_matches` with the 24-hour timer and one reminder, per `meet_match.json`:
--               pending → active (M1-PR6's first message), expired (the sweep), unmatched
--               (permanent: both swipes become passes until 'infinity'), closed_block (any block,
--               `private.meet_after_block` restated) and closed_moderation (a suspension, or a
--               profile set to 'removed'; a lifted suspension leaves them closed). The conversation
--               is M1-PR6's: three seams answer NULL or do nothing until it restates them.
--   Views       `meet_profile_view_counts`: a number per profile per day, no viewer (D14).
--   Notify      `private.meet_notify` coalesces likes, winks and pokes (3 h) and caps social
--               pushes per hour; params carry ids only. `notification_preferences.category` gains
--               `social` and `social_nudges`; `private.notification_category` maps a kind to one,
--               and `private.notification_channels` is restated whole to read it (every existing
--               kind maps to `transactional`, so its answer for them is unchanged).
--               `public.dispatch_push_targets_for_kind` is the existing target list plus the app
--               version for `meet_*` kinds, so the public 1.4.0 never receives a Meet push.
--   Visibility  `private.meet_may_view` restated whole: discoverable, or connected (a live match),
--               or in the viewer's lists for today (the set, Nearby, a super interest or a wink
--               they were sent), with blocks, holds, suspensions and access re-checked at read
--               time **for both people on every branch** (M1-PR3's open question: the target's
--               access check stays on the connected branch too, because somebody Meet refuses is
--               shown to nobody, their matches included).
--
-- Restated whole from their latest definitions, each said again where it is restated:
-- `private.notification_channels` (20260921120600), `private.meet_may_view` (20261126120200),
-- `private.meet_state_unread` (20261126120200), `private.meet_after_block` (20261126120300) and
-- `private.meet_erase_profile` (20261126120300). Eight stubs from 20261126120100 get their bodies
-- with the same signatures and grants.
--
-- **1.4.0 calls nothing here.** The changes to shared objects: the preference CHECK (widened), the
-- channel decision (same answer for every existing kind) and a new service-role function beside
-- `dispatch_push_targets`, which stays as it was.

-- ---------------------------------------------------------------------------
-- Tables (§3.2.4). Functions are the only door: no client role, and not the service role, holds a
-- privilege on any of them.
-- ---------------------------------------------------------------------------

-- One finite set a day per person, keyed by their local day. `nearby` and `acted` grow through the
-- day; `spotlight` is M2's.
CREATE TABLE public.meet_daily_sets (
  user_id      uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  set_date     date NOT NULL,
  candidates   uuid[] NOT NULL CHECK (cardinality(candidates) <= 40),
  spotlight    uuid[] NOT NULL DEFAULT '{}' CHECK (cardinality(spotlight) <= 2),
  nearby       uuid[] NOT NULL DEFAULT '{}' CHECK (cardinality(nearby) <= 500),
  acted        uuid[] NOT NULL DEFAULT '{}' CHECK (cardinality(acted) <= 600),
  generated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, set_date)
);

CREATE TABLE public.meet_swipes (
  from_profile_id   uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  to_profile_id     uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  action            text NOT NULL CHECK (action IN ('like', 'pass')),
  like_kind         text CHECK (like_kind IN ('like', 'super_interest')),
  -- 'infinity' after an unmatch: neither is shown the other again.
  pass_until        timestamptz,
  source            text NOT NULL CHECK (source IN ('set', 'nearby', 'likes', 'profile')),
  seen_by_target_at timestamptz,
  created_at        timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (from_profile_id, to_profile_id),
  CONSTRAINT meet_swipes_not_self CHECK (from_profile_id <> to_profile_id),
  CONSTRAINT meet_swipes_like_kind CHECK ((action = 'like') = (like_kind IS NOT NULL)),
  CONSTRAINT meet_swipes_pass_until CHECK ((action = 'pass') = (pass_until IS NOT NULL))
);
CREATE INDEX meet_swipes_likes_to ON public.meet_swipes (to_profile_id, created_at DESC)
  WHERE action = 'like';
CREATE INDEX meet_swipes_to ON public.meet_swipes (to_profile_id, from_profile_id);

CREATE TABLE public.meet_signals (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  from_profile_id uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  to_profile_id   uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  kind            text NOT NULL CHECK (kind IN ('wink', 'poke')),
  -- M2 prices winks beyond the free ones; nothing in M1 costs anything.
  cost_cowries    integer NOT NULL DEFAULT 0 CHECK (cost_cowries >= 0),
  entry_id        bigint,
  created_on      date NOT NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  seen_at         timestamptz,
  CONSTRAINT meet_signals_not_self CHECK (from_profile_id <> to_profile_id),
  CONSTRAINT meet_signals_once_a_day UNIQUE (from_profile_id, to_profile_id, kind, created_on)
);
CREATE INDEX meet_signals_to ON public.meet_signals (to_profile_id, created_at DESC);

CREATE TABLE public.meet_daily_counters (
  user_id           uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  day               date NOT NULL,
  likes             integer NOT NULL DEFAULT 0 CHECK (likes >= 0),
  super_interests   integer NOT NULL DEFAULT 0 CHECK (super_interests >= 0),
  winks             integer NOT NULL DEFAULT 0 CHECK (winks >= 0),
  pokes             integer NOT NULL DEFAULT 0 CHECK (pokes >= 0),
  new_conversations integer NOT NULL DEFAULT 0 CHECK (new_conversations >= 0),
  reports           integer NOT NULL DEFAULT 0 CHECK (reports >= 0),
  nearby_seen       integer NOT NULL DEFAULT 0 CHECK (nearby_seen >= 0),
  msg_minute_bucket timestamptz,
  msg_minute_count  integer NOT NULL DEFAULT 0 CHECK (msg_minute_count >= 0),
  vip_free_actions  integer NOT NULL DEFAULT 0 CHECK (vip_free_actions >= 0),
  PRIMARY KEY (user_id, day)
);

CREATE TABLE public.meet_matches (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_low       uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  profile_high      uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  origin            text NOT NULL CHECK (origin IN ('mutual_like', 'reach_accepted')),
  matched_at        timestamptz NOT NULL DEFAULT now(),
  expires_at        timestamptz NOT NULL,
  engaged_at        timestamptz,
  status            text NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending', 'active', 'expired', 'unmatched', 'closed_block',
                                      'closed_moderation')),
  reminded_at       timestamptz,
  closed_at         timestamptz,
  closed_by_profile uuid,
  CONSTRAINT meet_matches_ordered CHECK (profile_low < profile_high),
  CONSTRAINT meet_matches_closed CHECK ((status IN ('pending', 'active')) = (closed_at IS NULL)),
  CONSTRAINT meet_matches_engaged CHECK (status <> 'active' OR engaged_at IS NOT NULL)
);
-- At most one live match per pair (meet_match.json's first invariant).
CREATE UNIQUE INDEX meet_matches_live_pair ON public.meet_matches (profile_low, profile_high)
  WHERE status IN ('pending', 'active');
CREATE INDEX meet_matches_expiry ON public.meet_matches (expires_at) WHERE status = 'pending';
CREATE INDEX meet_matches_low ON public.meet_matches (profile_low, status);
CREATE INDEX meet_matches_high ON public.meet_matches (profile_high, status);

-- How many times a profile was opened on a day. No viewer, ever (D14).
CREATE TABLE public.meet_profile_view_counts (
  profile_id uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  day        date NOT NULL,
  views      integer NOT NULL DEFAULT 0 CHECK (views >= 0),
  PRIMARY KEY (profile_id, day)
);

ALTER TABLE public.meet_daily_sets ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_daily_sets FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_swipes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_swipes FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_signals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_signals FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_daily_counters ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_daily_counters FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_matches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_matches FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_profile_view_counts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_profile_view_counts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_daily_sets, public.meet_swipes, public.meet_signals,
  public.meet_daily_counters, public.meet_matches, public.meet_profile_view_counts
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Distance bands (§8.6, D21). Centroid to centroid of two geohash-5 cells, as a band and nothing
-- finer. The bands come from `meet.discovery.distance_bands_km`; a list that is not one to six
-- strictly rising whole numbers of kilometres falls back to the design's [5, 10, 25, 50], and the
-- first is never below 5, the cell's size (about 4.9 km a side at the equator and less towards the
-- poles): a smaller first band would split one cell from its neighbours and help somebody
-- triangulate, which a band exists to prevent.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_distance_bands()
RETURNS integer[]
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH raw AS (
    SELECT private.remote_config_json('meet.discovery.distance_bands_km') AS v),
  parsed AS (
    SELECT CASE WHEN jsonb_typeof(raw.v) = 'array' AND jsonb_array_length(raw.v) BETWEEN 1 AND 6
                 AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(raw.v) e
                                 WHERE jsonb_typeof(e) <> 'number'
                                    OR (e #>> '{}') !~ '^[0-9]{1,4}$')
                THEN ARRAY(SELECT (e #>> '{}')::integer
                           FROM jsonb_array_elements(raw.v) WITH ORDINALITY x (e, n) ORDER BY n)
           END AS b
    FROM raw)
  SELECT CASE WHEN p.b IS NOT NULL AND p.b[1] >= 5
               AND NOT EXISTS (SELECT 1 FROM generate_subscripts(p.b, 1) i
                               WHERE i > 1 AND p.b[i] <= p.b[i - 1])
              THEN p.b ELSE ARRAY[5, 10, 25, 50] END
  FROM parsed p;
$$;

-- A distance in kilometres as its band label: `under_<first>`, `<a>_<b>`, `over_<last>`.
CREATE FUNCTION private.meet_band_label(p_km double precision, p_bands integer[])
RETURNS text
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_km IS NULL OR p_bands IS NULL OR cardinality(p_bands) = 0 THEN NULL
    WHEN p_km < p_bands[1] THEN 'under_' || p_bands[1]
    ELSE coalesce((SELECT p_bands[i - 1] || '_' || p_bands[i]
                   FROM generate_subscripts(p_bands, 1) i
                   WHERE i > 1 AND p_km >= p_bands[i - 1] AND p_km < p_bands[i]
                   ORDER BY i LIMIT 1),
                  'over_' || p_bands[cardinality(p_bands)]) END;
$$;

-- The band's position, for ordering Nearby by band and never by the distance itself.
CREATE FUNCTION private.meet_band_rank(p_km double precision, p_bands integer[])
RETURNS integer
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT (SELECT count(*)::integer FROM unnest(p_bands) b WHERE p_km >= b);
$$;

CREATE FUNCTION private.meet_band_labels(p_bands integer[])
RETURNS text[]
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT ARRAY['under_' || p_bands[1]]
      || ARRAY(SELECT p_bands[i - 1] || '_' || p_bands[i]
               FROM generate_subscripts(p_bands, 1) i WHERE i > 1 ORDER BY i)
      || ARRAY['over_' || p_bands[cardinality(p_bands)]];
$$;

-- ---------------------------------------------------------------------------
-- Visibility (§2.2), restated and widened.
-- ---------------------------------------------------------------------------

-- What every path from one person to another re-checks at read time, whatever brought them
-- together: one country, neither on hold, neither blocked either way, the pair not closed for
-- ever by an unmatch, and **both** passing the Meet access check as it stands now (the flag,
-- eligibility, a barred phone, guidelines, suspension). `p_need_active` asks for an active target
-- (the lists); a match is still shown while its other member's profile waits for a photo review.
CREATE FUNCTION private.meet_reachable(p_viewer uuid, p_target uuid, p_need_active boolean)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.meet_profiles v
    JOIN public.meet_profiles t ON t.id = p_target AND t.id <> v.id
    WHERE v.id = p_viewer
      AND t.country_code = v.country_code
      AND t.status <> 'removed' AND v.status <> 'removed'
      AND (NOT p_need_active OR t.status = 'active')
      AND t.hold_reason IS NULL
      AND NOT private.is_blocked_pair(v.user_id, t.user_id)
      AND NOT EXISTS (SELECT 1 FROM public.meet_swipes s
                      WHERE ((s.from_profile_id = v.id AND s.to_profile_id = t.id)
                             OR (s.from_profile_id = t.id AND s.to_profile_id = v.id))
                        AND s.pass_until = 'infinity')
      AND private.meet_access_refusal(v.user_id, 'meet.v5', false) IS NULL
      AND private.meet_access_refusal(t.user_id, 'meet.v5', false) IS NULL);
$$;

-- Restated whole from 20261126120200, which answered "discoverable to the viewer" alone. A viewer
-- may see a profile's approved content when it is discoverable to them, or the two have a live
-- match (M1-PR6 adds an open conversation), or the target is in the viewer's lists for their
-- local today: the daily set, Nearby, a super interest they were sent, or a wink in the last week
-- (M2 adds revealed likers), while the target is still discoverable and not paused. Every branch
-- goes through `meet_reachable`, so a block, a hold, a suspension or a lost access hides the target
-- on the next read, and an unmatched pair is never shown to each other again. A match still sees
-- a paused partner: pausing leaves discovery, not one's matches.
CREATE OR REPLACE FUNCTION private.meet_may_view(p_viewer uuid, p_target uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT private.meet_reachable(p_viewer, p_target, false)
     AND (private.meet_discoverable_to(p_viewer, p_target)
          OR EXISTS (SELECT 1 FROM public.meet_matches m
                     WHERE m.profile_low = least(p_viewer, p_target)
                       AND m.profile_high = greatest(p_viewer, p_target)
                       AND m.status IN ('pending', 'active'))
          OR (EXISTS (SELECT 1 FROM public.meet_profiles t
                      WHERE t.id = p_target AND t.status = 'active' AND t.discoverable
                        AND t.paused_at IS NULL)
              AND (EXISTS (SELECT 1 FROM public.meet_daily_sets s
                           JOIN public.meet_profiles v ON v.user_id = s.user_id
                           WHERE v.id = p_viewer
                             AND s.set_date = private.meet_local_today(v.user_id)
                             AND (p_target = ANY (s.candidates) OR p_target = ANY (s.nearby)))
                   OR EXISTS (SELECT 1 FROM public.meet_swipes s
                              WHERE s.from_profile_id = p_target AND s.to_profile_id = p_viewer
                                AND s.action = 'like' AND s.like_kind = 'super_interest')
                   OR EXISTS (SELECT 1 FROM public.meet_signals g
                              WHERE g.from_profile_id = p_target AND g.to_profile_id = p_viewer
                                AND g.kind = 'wink' AND g.created_at > now() - interval '7 days'))));
$$;

-- ---------------------------------------------------------------------------
-- The pool (§2.2, §2.11): everybody one viewer may be shown, set-based, in one query whose
-- predicate is the partial pool index's (`meet_profiles_pool`, and `meet_profiles_pool_area` for
-- the distance). It applies what a query can apply to thousands of rows at once: one country, the
-- target active, discoverable, not paused and not held, eligible at the current guidelines, the
-- viewer's distance, ages both ways, the viewer's "show me" and intents one way, blocks either
-- way, and the viewer's own swipes (a like, a pass still cooling down, an unmatch either way).
-- What costs a function call a row (the access check, errand contacts) the callers apply to a
-- bounded overfetch of the ranked result, so the per-row trap of `private.meetup_rows` is not
-- copied. `p_active_since` is Nearby's activity window.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_pool(p_user uuid, p_active_since date)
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
                      AND (s.action = 'like' OR s.pass_until > now()))
    AND NOT EXISTS (SELECT 1 FROM public.meet_swipes s
                    WHERE s.from_profile_id = t.id AND s.to_profile_id = v.id
                      AND s.pass_until = 'infinity');
$$;

-- What the pool cannot ask cheaply, asked of a short list: the target passes the access check and
-- is not an errand contact the viewer or the target hides from.
CREATE FUNCTION private.meet_pool_admits(p_user uuid, p_hide boolean, p_target_user uuid,
                                         p_target_hides boolean)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT private.meet_access_refusal(p_target_user, 'meet.v5', false) IS NULL
     AND ((NOT p_hide AND NOT p_target_hides)
          OR NOT private.meet_errand_contacts(p_user, p_target_user));
$$;

-- ---------------------------------------------------------------------------
-- Cards (§4.2, `fixtures/meet/daily-set.json`, `expiring-match.json`). One builder, three shapes:
--   full    the discovery card and `meet_get_profile`
--   lite    a match, a liker, a winker: {profile_id, first_name, age, verified, photo}
--   nearby  lite plus the band, the area label and the activity word
-- Never a distance, a point, a cell, a city code or a presence signal (D20, D21); `active` is
-- 'today', 'this_week' or null, in the target's own day. Gender only when its owner shows it (D5).
-- Approved photos only, and only prompts nobody holds or removed.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_card(p_viewer uuid, p_target uuid, p_shape text)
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
             'photo', photos.first_photo) AS j,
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
      'daily_answer', NULL,
      'verified', l.photo_verified_at IS NOT NULL,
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

-- ---------------------------------------------------------------------------
-- The conversation seams. Conversations are M1-PR6's table; until it restates these three a match
-- has no conversation: opening answers NULL, closing does nothing, and the lookup answers NULL.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_open_conversation(p_match_id uuid)
RETURNS uuid
LANGUAGE sql
SET search_path = ''
AS $$
  SELECT NULL::uuid WHERE p_match_id IS NOT NULL;
$$;

CREATE FUNCTION private.meet_match_conversation(p_match_id uuid)
RETURNS uuid
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT NULL::uuid WHERE p_match_id IS NOT NULL;
$$;

-- `p_reason` is the conversation's `closed_reason`: unmatched, blocked, expired, moderation.
CREATE FUNCTION private.meet_close_conversation(p_match_id uuid, p_reason text)
RETURNS void
LANGUAGE sql
SET search_path = ''
AS $$
  SELECT NULL::void WHERE p_match_id IS NOT NULL AND p_reason IS NOT NULL;
$$;

-- Closes every live match of a profile for a moderation decision (transition 7).
CREATE FUNCTION private.meet_close_matches_for_moderation(p_profile_id uuid)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_match uuid;
  v_n     integer := 0;
BEGIN
  FOR v_match IN
    UPDATE public.meet_matches m
    SET status = 'closed_moderation', closed_at = now()
    WHERE (m.profile_low = p_profile_id OR m.profile_high = p_profile_id)
      AND m.status IN ('pending', 'active')
    RETURNING m.id
  LOOP
    PERFORM private.meet_close_conversation(v_match, 'moderation');
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END $$;

-- A suspension or ban closes the person's matches as soon as it is written (meet_match.json
-- transition 7, the open question M1-PR4 left: every suspension, a moderator's or a ban, closes
-- them; a discovery hold does not, D16). Lifting it restores nothing: closed states are terminal.
CREATE FUNCTION private.meet_suspensions_close_matches()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  PERFORM private.meet_close_matches_for_moderation(mp.id)
  FROM public.meet_profiles mp WHERE mp.user_id = NEW.user_id;
  RETURN NULL;
END $$;

CREATE TRIGGER meet_suspensions_close_matches
  AFTER INSERT ON public.meet_suspensions
  FOR EACH ROW EXECUTE FUNCTION private.meet_suspensions_close_matches();

CREATE FUNCTION private.meet_profiles_close_matches()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  PERFORM private.meet_close_matches_for_moderation(NEW.id);
  RETURN NULL;
END $$;

CREATE TRIGGER meet_profiles_close_matches
  AFTER UPDATE OF status ON public.meet_profiles
  FOR EACH ROW WHEN (NEW.status = 'removed' AND OLD.status IS DISTINCT FROM 'removed')
  EXECUTE FUNCTION private.meet_profiles_close_matches();

-- Restated whole from 20261126120300, which checked its arguments and closed nothing because no
-- match existed. A block closes the pair's live match (transition 6), and its conversation through
-- the seam; M1-PR6 and M1-PR7 restate this again for conversations, games and statuses. The
-- blocked person is never told, and an unblock restores nothing.
CREATE OR REPLACE FUNCTION private.meet_after_block(p_blocker uuid, p_blocked uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_blocker_profile uuid;
  v_blocked_profile uuid;
  v_match           uuid;
BEGIN
  IF p_blocker IS NULL OR p_blocked IS NULL OR p_blocker = p_blocked THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_blocker_profile FROM public.meet_profiles mp WHERE mp.user_id = p_blocker;
  SELECT mp.id INTO v_blocked_profile FROM public.meet_profiles mp WHERE mp.user_id = p_blocked;
  IF v_blocker_profile IS NULL OR v_blocked_profile IS NULL THEN
    RETURN;
  END IF;
  FOR v_match IN
    UPDATE public.meet_matches m
    SET status = 'closed_block', closed_at = now(), closed_by_profile = v_blocker_profile
    WHERE m.profile_low = least(v_blocker_profile, v_blocked_profile)
      AND m.profile_high = greatest(v_blocker_profile, v_blocked_profile)
      AND m.status IN ('pending', 'active')
    RETURNING m.id
  LOOP
    PERFORM private.meet_close_conversation(v_match, 'blocked');
  END LOOP;
END $$;

-- Every block closes the pair's match, whichever path wrote it: `meet_block` and `meet_report`
-- call `meet_after_block` themselves, but an errands block (`block_user`) did not, so an unblock
-- there handed back a match the block should have ended (meet_match.json: an unblock never
-- restores one). A trigger covers today's paths and any later one; a second call for the same
-- pair finds no live match and does nothing. Definer rights because the service role, which may
-- write a block, holds no grant on `meet_matches`.
CREATE FUNCTION private.meet_blocks_close_matches()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM private.meet_after_block(NEW.blocker_id, NEW.blocked_id);
  RETURN NULL;
END $$;

REVOKE ALL ON FUNCTION private.meet_blocks_close_matches() FROM PUBLIC;

CREATE TRIGGER meet_blocks_close_matches
  AFTER INSERT ON public.blocks
  FOR EACH ROW EXECUTE FUNCTION private.meet_blocks_close_matches();

-- ---------------------------------------------------------------------------
-- Notifications (§2.8).
-- ---------------------------------------------------------------------------

-- The preference categories gain Meet's two. Widened from 20260916120600, its only definition.
ALTER TABLE public.notification_preferences DROP CONSTRAINT notification_preferences_category_check;
ALTER TABLE public.notification_preferences ADD CONSTRAINT notification_preferences_category_check
  CHECK (category IN ('transactional', 'marketing', 'social', 'social_nudges'));

-- Which preference row a kind is decided by. Compared as text, so the M2 and M3 kinds are mapped
-- before their enum values exist. Every kind that existed before Meet v5 is `transactional`.
CREATE FUNCTION private.notification_category(p_kind public.notification_kind)
RETURNS text
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_kind::text IN ('meet_like', 'meet_match', 'meet_message', 'meet_gift', 'meet_request',
                          'meet_call_incoming', 'meet_call_missed') THEN 'social'
    WHEN p_kind::text IN ('meet_reminder', 'meet_progress') THEN 'social_nudges'
    ELSE 'transactional' END;
$$;

-- Restated whole from 20260921120600 with one change: the preference row is the kind's category
-- (`notification_category`) rather than always `transactional`. For every existing kind that is
-- `transactional`, so the answer for them is what it was. A Meet category with no row of its own
-- falls back to the channel's `transactional` row (its switch and its quiet hours), and only with
-- neither is push on by default. Quiet hours apply to every Meet kind: none is urgent (§2.8).
CREATE OR REPLACE FUNCTION private.notification_channels(p_user uuid, p_kind public.notification_kind)
RETURNS text[]
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_zone     text := private.user_timezone(p_user);
  v_now      time := (now() AT TIME ZONE v_zone)::time;
  v_urgent   boolean := private.notification_is_urgent(p_kind);
  v_category text := private.notification_category(p_kind);
  v_out      text[] := '{}'::text[];
  v_ch       text;
  v_pref     public.notification_preferences%ROWTYPE;
  v_quiet    boolean;
BEGIN
  FOREACH v_ch IN ARRAY ARRAY['push', 'sms', 'email', 'whatsapp'] LOOP
    SELECT * INTO v_pref FROM public.notification_preferences np
    WHERE np.user_id = p_user AND np.channel = v_ch AND np.category = v_category;
    -- The apps write only `transactional` and `marketing` rows, and the transactional one is
    -- where somebody's "push off" and quiet hours live. A social category with no row of its own
    -- answers to that, or a Meet like would reach a lock screen at 3am for somebody who turned
    -- push off.
    IF NOT FOUND AND v_category <> 'transactional' THEN
      SELECT * INTO v_pref FROM public.notification_preferences np
      WHERE np.user_id = p_user AND np.channel = v_ch AND np.category = 'transactional';
    END IF;

    IF NOT FOUND THEN
      IF v_ch = 'push' THEN v_out := v_out || v_ch; END IF;
      CONTINUE;
    END IF;
    IF NOT v_pref.enabled THEN
      CONTINUE;
    END IF;

    -- A window that wraps midnight (22:00–07:00) is the normal case, so both orderings count.
    v_quiet := v_pref.quiet_start IS NOT NULL AND (
      CASE WHEN v_pref.quiet_start <= v_pref.quiet_end
           THEN v_now >= v_pref.quiet_start AND v_now < v_pref.quiet_end
           ELSE v_now >= v_pref.quiet_start OR v_now < v_pref.quiet_end END);

    IF v_quiet AND NOT v_urgent THEN
      CONTINUE;
    END IF;
    v_out := v_out || v_ch;
  END LOOP;
  RETURN v_out;
END $$;

-- A Meet notification. Writes the inbox row and the outbox event exactly as `private.notify`
-- does, with three differences:
--   * coalescing: nothing is written when the person already has a notification of this kind
--     with this coalesce key inside the window (likes, winks and pokes 3 h; M1-PR6's messages
--     10 min per conversation); the key travels in `params.coalesce`
--   * the social push cap: past `meet.notify.max_social_per_hour` social notifications in the last
--     hour the row is still written, without its push
--   * params are ids only: every value a uuid or a whole number, so a name, an amount or a photo
--     cannot reach the inbox, let alone a lock screen
-- Returns the notification id, or NULL when coalesced away.
CREATE FUNCTION private.meet_notify(
  p_user uuid, p_kind public.notification_kind, p_title_key text, p_body_key text,
  p_params jsonb, p_deep_link text, p_coalesce_key text, p_window interval)
RETURNS bigint
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_params   jsonb := coalesce(p_params, '{}'::jsonb);
  v_channels text[];
  v_cap      integer;
  v_id       bigint;
BEGIN
  IF p_user IS NULL THEN
    RETURN NULL;
  END IF;
  IF p_kind IS NULL OR p_kind::text NOT LIKE 'meet\_%' OR jsonb_typeof(v_params) <> 'object'
     OR (p_coalesce_key IS NOT NULL AND p_coalesce_key !~ '^[a-z_]{1,30}(:[0-9a-f-]{36})?$') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_each(v_params) e
             WHERE NOT ((jsonb_typeof(e.value) = 'string'
                         AND (e.value #>> '{}') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
                        OR (jsonb_typeof(e.value) = 'number'
                            AND (e.value #>> '{}') ~ '^[0-9]{1,18}$'))) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'Meet notification params carry ids only';
  END IF;

  IF p_coalesce_key IS NOT NULL AND p_window IS NOT NULL AND EXISTS (
       SELECT 1 FROM public.notifications n
       WHERE n.user_id = p_user AND n.kind = p_kind AND n.created_at > now() - p_window
         AND n.params ->> 'coalesce' = p_coalesce_key) THEN
    RETURN NULL;
  END IF;
  IF p_coalesce_key IS NOT NULL THEN
    v_params := v_params || jsonb_build_object('coalesce', p_coalesce_key);
  END IF;

  v_channels := private.notification_channels(p_user, p_kind);
  IF private.notification_category(p_kind) = 'social' THEN
    v_cap := greatest(coalesce(private.remote_config_int('meet.notify.max_social_per_hour'), 6), 0);
    IF (SELECT count(*) FROM public.notifications n
        WHERE n.user_id = p_user AND n.created_at > now() - interval '1 hour'
          AND private.notification_category(n.kind) = 'social') >= v_cap THEN
      v_channels := array_remove(v_channels, 'push');
    END IF;
  END IF;

  INSERT INTO public.notifications (user_id, kind, title_key, body_key, params, deep_link)
  VALUES (p_user, p_kind, p_title_key, p_body_key, v_params, p_deep_link)
  RETURNING id INTO v_id;
  PERFORM private.emit_event('user', p_user::text, 'notification.created',
    jsonb_build_object('notification_id', v_id, 'kind', p_kind, 'title_key', p_title_key,
                       'body_key', p_body_key, 'params', v_params,
                       'deep_link', p_deep_link,
                       'channels', to_jsonb(v_channels),
                       'urgent', private.notification_is_urgent(p_kind)));
  RETURN v_id;
END $$;

-- A version string's first three numbers at least another's. Anything that does not start with
-- three numbers is never at least anything, so a device that never said its version gets no
-- Meet push.
CREATE FUNCTION private.app_version_at_least(p_version text, p_min text)
RETURNS boolean
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  WITH a AS (SELECT regexp_match(p_version, '^([0-9]{1,6})\.([0-9]{1,6})\.([0-9]{1,6})') AS v),
       b AS (SELECT regexp_match(p_min, '^([0-9]{1,6})\.([0-9]{1,6})\.([0-9]{1,6})') AS v)
  SELECT coalesce(ARRAY[a.v[1]::integer, a.v[2]::integer, a.v[3]::integer]
                    >= ARRAY[b.v[1]::integer, b.v[2]::integer, b.v[3]::integer]
                  AND a.v IS NOT NULL AND b.v IS NOT NULL,
                  false)
  FROM a, b;
$$;

-- `dispatch_push_targets` (20260922120900) plus the app version for Meet kinds (§2.8, §2.10): a
-- `meet_*` notification goes only to devices on `meet.min_client_version` or later, and never
-- below 1.5.0 whatever that says, so the public 1.4.0 never receives a Meet push. The inbox row
-- is still written; 1.4.0 may show its title key raw, which RB-17 accepts.
--
-- `app_version` is returned so the worker can hold the same floor itself, as a second line.
-- For a Meet kind it also refuses a device whose verdict, where `device-integrity` writes it
-- (`status`), is `fail`. Every other kind keeps the old `verdict` filter unchanged, although that
-- key is never written and so never removes a device (M1-PR3's hand-over): turning a real
-- integrity filter on for errands pushes would silently stop job-critical pushes on the public
-- app for every debug-signed or transiently unverifiable device, which is the owner's call and
-- not this PR's (OD filed in the PR hand-over). `dispatch_push_targets` itself is unchanged and
-- no longer called.
CREATE FUNCTION public.dispatch_push_targets_for_kind(p_user_id uuid, p_kind public.notification_kind)
RETURNS TABLE (device_id uuid, platform public.device_platform, push_token text,
               voip_token text, app_version text)
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT d.id, d.platform, d.push_token, d.voip_token, d.app_version
  FROM public.user_devices d
  WHERE d.user_id = p_user_id
    AND (d.push_token IS NOT NULL OR d.voip_token IS NOT NULL)
    -- Every kind keeps exactly the predicate `dispatch_push_targets` had, so the errands app's
    -- pushes (job-critical ones included, SH-16) go where they went before. Only Meet kinds also
    -- read the key `device-integrity` really writes, as `meet_integrity_failed` does for access.
    AND coalesce(d.integrity_verdict ->> 'verdict', 'unevaluated') <> 'fail'
    AND (p_kind::text NOT LIKE 'meet\_%'
         OR coalesce(d.integrity_verdict ->> 'status', 'unevaluated') <> 'fail')
    AND (p_kind::text NOT LIKE 'meet\_%'
         OR (private.app_version_at_least(d.app_version, '1.5.0')
             AND private.app_version_at_least(d.app_version, coalesce(
                   private.remote_config_json('meet.min_client_version') #>> '{}', '1.5.0'))))
  ORDER BY d.last_seen_at DESC
  LIMIT 20;
$$;

REVOKE ALL ON FUNCTION public.dispatch_push_targets_for_kind(uuid, public.notification_kind)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispatch_push_targets_for_kind(uuid, public.notification_kind)
  TO service_role;

-- ---------------------------------------------------------------------------
-- `meet_get_state.unread`, restated whole from 20261126120200, which answered zeros. Likes the
-- person has not seen and has not answered, and matches still waiting for a first message, each
-- through `meet_reachable` as `meet_matches` is, so a badge never counts somebody the list would
-- hide (a block, a hold, a suspension, a minor or anybody else who lost access, an unmatch), and
-- so never reveals that such a person exists. `chats` is M1-PR6's and `requests` M2's.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_state_unread(p_profile_id uuid)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'chats', 0,
    'likes', (SELECT count(*)::integer
              FROM public.meet_swipes s
              JOIN public.meet_profiles f ON f.id = s.from_profile_id
              WHERE s.to_profile_id = me.id AND s.action = 'like' AND s.seen_by_target_at IS NULL
                AND f.status = 'active'
                AND private.meet_reachable(me.id, f.id, false)
                AND NOT EXISTS (SELECT 1 FROM public.meet_swipes r
                                WHERE r.from_profile_id = me.id
                                  AND r.to_profile_id = s.from_profile_id)),
    'matches', (SELECT count(*)::integer
                FROM public.meet_matches m
                JOIN public.meet_profiles o
                  ON o.id = CASE WHEN m.profile_low = me.id THEN m.profile_high ELSE m.profile_low END
                WHERE (m.profile_low = me.id OR m.profile_high = me.id)
                  AND m.status = 'pending' AND m.expires_at > now()
                  AND private.meet_reachable(me.id, o.id, false)),
    'requests', 0)
  FROM public.meet_profiles me
  WHERE me.id = p_profile_id;
$$;

-- ---------------------------------------------------------------------------
-- Small shared pieces of the verbs.
-- ---------------------------------------------------------------------------

-- Today's counters row for a person, locked: the allowances are checked and spent under it, so
-- two requests at once cannot both take the last like.
CREATE FUNCTION private.meet_lock_counters(p_user uuid, p_day date)
RETURNS public.meet_daily_counters
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_row public.meet_daily_counters%ROWTYPE;
BEGIN
  INSERT INTO public.meet_daily_counters (user_id, day) VALUES (p_user, p_day)
  ON CONFLICT DO NOTHING;
  SELECT * INTO v_row FROM public.meet_daily_counters c
  WHERE c.user_id = p_user AND c.day = p_day
  FOR UPDATE;
  RETURN v_row;
END $$;

-- A daily allowance from config: the `member` figure, never above the `ceiling` when there is one,
-- else the default. M2's VIP figures read the same keys.
CREATE FUNCTION private.meet_allowance(p_key text, p_member_field text, p_default integer)
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH c AS (SELECT private.remote_config_json(p_key) AS v)
  SELECT greatest(0, CASE
    WHEN jsonb_typeof(c.v) = 'number' THEN (c.v #>> '{}')::integer
    WHEN jsonb_typeof(c.v) = 'object' AND jsonb_typeof(c.v -> p_member_field) = 'number' THEN
      least((c.v ->> p_member_field)::integer,
            coalesce(CASE WHEN jsonb_typeof(c.v -> 'ceiling') = 'number'
                          THEN (c.v ->> 'ceiling')::integer END, 2147483647))
    ELSE p_default END)
  FROM c;
$$;

-- The next local midnight for a person, as an instant: when their allowances and today's lists
-- start again.
CREATE FUNCTION private.meet_next_local_midnight(p_user uuid)
RETURNS timestamptz
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT ((private.meet_local_today(p_user) + 1)::timestamp) AT TIME ZONE private.user_timezone(p_user);
$$;

-- ---------------------------------------------------------------------------
-- The daily set (§4.2 meet_daily_set). Built once per local day under the person's advisory lock,
-- from the pool: up to `meet.discovery.admirer_slots` people who already like them first, then
-- whoever was not shown in a set in the last `meet.discovery.reshow_after_days` (as far back as
-- the sets are kept, `meet.retention.daily_set_days`), newcomers, shared interests, recent
-- activity, and a shuffle stable for the day. Three times the size is ranked, then checked
-- against what the pool could not ask, so a few refusals do not shrink the set.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_ensure_daily_set(p_user uuid)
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
                                       r.recent, r.newcomer DESC, r.shared DESC,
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

-- Today's faces: the set in its order, less whoever the person has acted on and whoever has since
-- become unreachable (blocked, held, paused out of discovery, suspended, out of access). An
-- empty answer once the set is done: there is no endless scroll. Browsing needs an active
-- profile (`ERR_MEET_PROFILE_INCOMPLETE`): no profile, no set.
CREATE OR REPLACE FUNCTION public.meet_daily_set()
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  uuid;
  v_set public.meet_daily_sets%ROWTYPE;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_set := private.meet_ensure_daily_set(v_uid);
  RETURN QUERY
  SELECT private.meet_card(v_me, c.id, 'full')
  FROM unnest(v_set.candidates) WITH ORDINALITY c (id, n)
  WHERE NOT (c.id = ANY (v_set.acted))
    AND NOT EXISTS (SELECT 1 FROM public.meet_swipes s
                    WHERE s.from_profile_id = v_me AND s.to_profile_id = c.id
                      AND (s.action = 'like' OR s.pass_until > now()))
    AND EXISTS (SELECT 1 FROM public.meet_profiles t
                WHERE t.id = c.id AND t.discoverable AND t.paused_at IS NULL)
    AND private.meet_reachable(v_me, c.id, true)
  ORDER BY c.n;
END $$;

-- One profile, the full card. Anybody the caller may not view, for whatever reason, is the same
-- `ERR_MEET_PROFILE_NOT_FOUND`: blocked, hidden, held, paused, suspended or missing (no oracle).
-- Opening it adds one to the day's count on the target, with no record of who (D14).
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
  RETURN private.meet_card(v_me, p_profile_id, 'full');
END $$;

-- ---------------------------------------------------------------------------
-- Nearby (§4.2 meet_nearby, §8.6, D20, D21). The pool with activity in the last seven days,
-- optionally one band, ordered by band, then by activity, then by the day's shuffle: never by
-- distance. Each call shows people not yet shown today, appends them to today's list and counts
-- them; at `meet.nearby.max_per_day` the only row is `{refreshes_at}`, the next local midnight.
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- Swipes (§4.2 meet_swipe; meet_match.json transition 1).
-- ---------------------------------------------------------------------------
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
    WHEN p_profile_id = ANY (v_set.candidates) THEN 'set'
    WHEN p_profile_id = ANY (v_set.nearby) THEN 'nearby'
    WHEN EXISTS (SELECT 1 FROM public.meet_swipes s
                 WHERE s.from_profile_id = p_profile_id AND s.to_profile_id = v_me
                   AND s.action = 'like' AND s.like_kind = 'super_interest')
      OR EXISTS (SELECT 1 FROM public.meet_signals g
                 WHERE g.from_profile_id = p_profile_id AND g.to_profile_id = v_me
                   AND g.kind = 'wink' AND g.created_at > now() - interval '7 days') THEN 'likes'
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

-- A wink to anybody the caller may view, a poke to a match only; one of each per pair per day,
-- and a repeat the same day is answered without counting. Visible to the receiver, coalesced with
-- likes in their notifications.
CREATE OR REPLACE FUNCTION public.meet_send_signal(
  p_idempotency_key text, p_profile_id uuid, p_kind text, p_expected_cost integer DEFAULT 0)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_me      uuid;
  v_target  uuid;
  v_day     date;
  v_counter public.meet_daily_counters%ROWTYPE;
  v_limit   integer;
  v_used    integer;
  v_result  jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  IF p_profile_id IS NULL OR p_kind IS NULL OR p_kind NOT IN ('wink', 'poke')
     OR p_expected_cost IS DISTINCT FROM 0 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_send_signal',
    jsonb_build_object('profile_id', p_profile_id, 'kind', p_kind));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  IF private.meet_restricted_until(v_uid, 'likes') IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT mp.user_id INTO v_target FROM public.meet_profiles mp WHERE mp.id = p_profile_id;
  IF v_target IS NULL OR NOT private.meet_may_view(v_me, p_profile_id)
     OR (p_kind = 'poke' AND NOT EXISTS (
           SELECT 1 FROM public.meet_matches m
           WHERE m.profile_low = least(v_me, p_profile_id)
             AND m.profile_high = greatest(v_me, p_profile_id)
             AND m.status IN ('pending', 'active'))) THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  v_day := private.meet_local_today(v_uid);
  v_counter := private.meet_lock_counters(v_uid, v_day);
  IF p_kind = 'wink' THEN
    v_limit := private.meet_allowance('meet.limits.winks_per_day', 'member_free', 10);
    v_used := v_counter.winks;
  ELSE
    v_limit := private.meet_allowance('meet.limits.pokes_per_day', 'member', 20);
    v_used := v_counter.pokes;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.meet_signals g
                 WHERE g.from_profile_id = v_me AND g.to_profile_id = p_profile_id
                   AND g.kind = p_kind AND g.created_on = v_day) THEN
    IF v_used >= v_limit THEN
      RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
    END IF;
    INSERT INTO public.meet_signals (from_profile_id, to_profile_id, kind, created_on)
    VALUES (v_me, p_profile_id, p_kind, v_day);
    UPDATE public.meet_daily_counters c
    SET winks = c.winks + CASE WHEN p_kind = 'wink' THEN 1 ELSE 0 END,
        pokes = c.pokes + CASE WHEN p_kind = 'poke' THEN 1 ELSE 0 END
    WHERE c.user_id = v_uid AND c.day = v_day;
    v_used := v_used + 1;
    PERFORM private.meet_notify(v_target, 'meet_like',
      'notification.meet.' || p_kind || '.title', 'notification.meet.' || p_kind || '.body',
      '{}'::jsonb, '/meet/likes', p_kind, interval '3 hours');
  END IF;

  v_result := jsonb_build_object('remaining', greatest(0, v_limit - v_used), 'wallet', NULL);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- The Likes tab. How many people like the caller (never who: revealing them is M2's), the people
-- who sent a super interest or, in the last week, a wink (both visible to the receiver by design),
-- and how many times the profile was opened today (a number, never a viewer, D14). Reading it
-- counts as seeing the likes, which clears `unread.likes`.
CREATE OR REPLACE FUNCTION public.meet_likes_summary()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_me     uuid;
  v_result jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', false);
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_INCOMPLETE' USING ERRCODE = 'P0001';
  END IF;
  v_result := jsonb_build_object(
    'likes_count', (SELECT count(*)::integer
                    FROM public.meet_swipes s
                    JOIN public.meet_profiles f ON f.id = s.from_profile_id
                    WHERE s.to_profile_id = v_me AND s.action = 'like'
                      AND f.status = 'active'
                      AND private.meet_reachable(v_me, f.id, false)
                      AND NOT EXISTS (SELECT 1 FROM public.meet_swipes r
                                      WHERE r.from_profile_id = v_me
                                        AND r.to_profile_id = s.from_profile_id)),
    'super_interests', (SELECT coalesce(jsonb_agg(private.meet_card(v_me, x.id, 'lite')
                                                  ORDER BY x.at DESC), '[]'::jsonb)
                        FROM (SELECT s.from_profile_id AS id, s.created_at AS at
                              FROM public.meet_swipes s
                              WHERE s.to_profile_id = v_me AND s.action = 'like'
                                AND s.like_kind = 'super_interest'
                                AND NOT EXISTS (SELECT 1 FROM public.meet_swipes r
                                                WHERE r.from_profile_id = v_me
                                                  AND r.to_profile_id = s.from_profile_id)
                              ORDER BY s.created_at DESC
                              LIMIT 50) x
                        WHERE private.meet_may_view(v_me, x.id)),
    'winks', (SELECT coalesce(jsonb_agg(private.meet_card(v_me, x.id, 'lite')
                                        ORDER BY x.at DESC), '[]'::jsonb)
              FROM (SELECT g.from_profile_id AS id, max(g.created_at) AS at
                    FROM public.meet_signals g
                    WHERE g.to_profile_id = v_me AND g.kind = 'wink'
                      AND g.created_at > now() - interval '7 days'
                    GROUP BY g.from_profile_id
                    ORDER BY max(g.created_at) DESC
                    LIMIT 50) x
              WHERE private.meet_may_view(v_me, x.id)),
    'views_today', coalesce((SELECT vc.views FROM public.meet_profile_view_counts vc
                             WHERE vc.profile_id = v_me
                               AND vc.day = private.meet_local_today(v_uid)), 0));
  UPDATE public.meet_swipes s SET seen_by_target_at = now()
  WHERE s.to_profile_id = v_me AND s.action = 'like' AND s.seen_by_target_at IS NULL;
  UPDATE public.meet_signals g SET seen_at = now()
  WHERE g.to_profile_id = v_me AND g.seen_at IS NULL;
  RETURN v_result;
END $$;

-- The caller's live matches: waiting ones first, soonest to expire first, then the engaged ones.
-- A match whose other member is now hidden from the caller (a block, a hold, a suspension, lost
-- access) is left out, and an expired one the sweep has not reached yet too. `conversation_id`
-- is NULL until M1-PR6.
CREATE OR REPLACE FUNCTION public.meet_matches()
RETURNS TABLE (match_id uuid, conversation_id uuid, profile jsonb, status text,
               expires_at timestamptz, engaged boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  uuid;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', false);
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  RETURN QUERY
  SELECT m.id, private.meet_match_conversation(m.id), private.meet_card(v_me, o.other, 'lite'),
         m.status, m.expires_at, m.engaged_at IS NOT NULL
  FROM public.meet_matches m
  CROSS JOIN LATERAL (SELECT CASE WHEN m.profile_low = v_me THEN m.profile_high
                                  ELSE m.profile_low END AS other) o
  WHERE (m.profile_low = v_me OR m.profile_high = v_me)
    AND (m.status = 'active' OR (m.status = 'pending' AND m.expires_at > now()))
    AND private.meet_reachable(v_me, o.other, false)
  ORDER BY (m.status = 'pending') DESC, m.expires_at, m.matched_at DESC;
END $$;

-- Unmatching is permanent (transition 5): the match closes, its conversation closes, and both
-- swipes become passes until 'infinity', so neither is shown the other again, in any list, and a
-- later like between them is refused as not found. A way out, so it is open to anybody who may
-- leave (`meet_require_exit`): suspended, shut out or with outdated guidelines included.
CREATE OR REPLACE FUNCTION public.meet_unmatch(p_idempotency_key text, p_match_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_claim jsonb;
  v_me    uuid;
  v_match public.meet_matches%ROWTYPE;
BEGIN
  PERFORM private.meet_require_exit(v_uid);
  IF p_match_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_unmatch',
    jsonb_build_object('match_id', p_match_id));
  IF v_claim IS NOT NULL THEN
    RETURN;
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT * INTO v_match FROM public.meet_matches m
  WHERE m.id = p_match_id AND (m.profile_low = v_me OR m.profile_high = v_me);
  IF v_match.id IS NOT NULL THEN
    -- The pair's lock, as `meet_swipe` takes it, so a like in flight sees the unmatch.
    PERFORM pg_advisory_xact_lock(hashtextextended(
      v_match.profile_low::text || v_match.profile_high::text, 0));
    SELECT * INTO v_match FROM public.meet_matches m
    WHERE m.id = p_match_id
      AND (m.status = 'active' OR (m.status = 'pending' AND m.expires_at > now()))
    FOR UPDATE;
  END IF;
  IF v_match.id IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_MATCH_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  UPDATE public.meet_matches m
  SET status = 'unmatched', closed_at = now(), closed_by_profile = v_me
  WHERE m.id = v_match.id;
  INSERT INTO public.meet_swipes AS sw (from_profile_id, to_profile_id, action, like_kind,
                                        pass_until, source)
  VALUES (v_match.profile_low, v_match.profile_high, 'pass', NULL, 'infinity', 'profile'),
         (v_match.profile_high, v_match.profile_low, 'pass', NULL, 'infinity', 'profile')
  ON CONFLICT (from_profile_id, to_profile_id) DO UPDATE
  SET action = 'pass', like_kind = NULL, pass_until = 'infinity', created_at = now();
  PERFORM private.meet_close_conversation(v_match.id, 'unmatched');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, NULL);
END $$;

-- ---------------------------------------------------------------------------
-- Sweeps (§2.5). `meet-sweeps` every five minutes: pending matches past their time expire
-- (transition 4, nobody told), and a pending match within `meet.match.reminder_hours_before` of
-- its end gets one reminder to both members (no transition). M1-PR6 and M1-PR7 restate
-- `meet_sweeps` to add theirs. `meet-daily` purges what has a retention.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_expire_matches()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_match uuid;
  v_n     integer := 0;
BEGIN
  FOR v_match IN
    UPDATE public.meet_matches m
    SET status = 'expired', closed_at = now()
    WHERE m.id IN (SELECT x.id FROM public.meet_matches x
                   WHERE x.status = 'pending' AND x.engaged_at IS NULL AND x.expires_at <= now()
                   ORDER BY x.expires_at
                   LIMIT 1000
                   FOR UPDATE SKIP LOCKED)
    RETURNING m.id
  LOOP
    PERFORM private.meet_close_conversation(v_match, 'expired');
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END $$;

CREATE FUNCTION private.meet_match_reminders()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_hours integer := least(23, greatest(1, coalesce(
                       private.remote_config_int('meet.match.reminder_hours_before'), 3)));
  v_match public.meet_matches%ROWTYPE;
  v_n     integer := 0;
BEGIN
  FOR v_match IN
    SELECT * FROM public.meet_matches m
    WHERE m.status = 'pending' AND m.engaged_at IS NULL AND m.reminded_at IS NULL
      AND m.expires_at > now() AND m.expires_at - make_interval(hours => v_hours) <= now()
    ORDER BY m.expires_at
    LIMIT 1000
    FOR UPDATE SKIP LOCKED
  LOOP
    UPDATE public.meet_matches m SET reminded_at = now() WHERE m.id = v_match.id;
    -- Nobody is nudged towards somebody hidden from them.
    IF private.meet_reachable(v_match.profile_low, v_match.profile_high, false)
       AND private.meet_reachable(v_match.profile_high, v_match.profile_low, false) THEN
      PERFORM private.meet_notify(mp.user_id, 'meet_reminder',
                                  'notification.meet.match_reminder.title',
                                  'notification.meet.match_reminder.body',
                                  jsonb_build_object('match_id', v_match.id),
                                  '/meet/matches/' || v_match.id, NULL, NULL)
      FROM public.meet_profiles mp
      WHERE mp.id IN (v_match.profile_low, v_match.profile_high);
      v_n := v_n + 1;
    END IF;
  END LOOP;
  RETURN v_n;
END $$;

CREATE FUNCTION private.meet_sweeps()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  RETURN jsonb_build_object('expired_matches', private.meet_expire_matches(),
                            'match_reminders', private.meet_match_reminders());
END $$;

-- Daily sets after `daily_set_days` (7), view counts after `view_counter_days` (30), counters
-- after two days (they only ever matter today) and signals after thirty. M1-PR6 onwards restate
-- this whole to add their own purges.
CREATE FUNCTION private.meet_daily_maintenance()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_sets     integer;
  v_views    integer;
  v_counters integer;
  v_signals  integer;
BEGIN
  DELETE FROM public.meet_daily_sets s
  WHERE s.set_date < current_date - private.meet_retention_days('daily_set_days', 7);
  GET DIAGNOSTICS v_sets = ROW_COUNT;
  DELETE FROM public.meet_profile_view_counts vc
  WHERE vc.day < current_date - private.meet_retention_days('view_counter_days', 30);
  GET DIAGNOSTICS v_views = ROW_COUNT;
  DELETE FROM public.meet_daily_counters c WHERE c.day < current_date - 2;
  GET DIAGNOSTICS v_counters = ROW_COUNT;
  DELETE FROM public.meet_signals g WHERE g.created_on < current_date - 30;
  GET DIAGNOSTICS v_signals = ROW_COUNT;
  RETURN jsonb_build_object('daily_sets', v_sets, 'view_counts', v_views,
                            'counters', v_counters, 'signals', v_signals);
END $$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('meet-sweeps', '*/5 * * * *', $cron$SELECT private.meet_sweeps()$cron$);
    PERFORM cron.schedule('meet-daily', '10 2 * * *',
      $cron$SELECT private.meet_daily_maintenance()$cron$);
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- What deleting a Meet profile removes, restated whole from 20261126120300 with the person's
-- daily sets (lists of other people's profile ids) and every counter but today's. Swipes,
-- signals, matches and view counts go with the profile row (ON DELETE CASCADE). Today's counters
-- stay until the daily purge, two days at most, so deleting a profile and making another does not
-- reset today's allowances; they hold numbers and nothing else.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_erase_profile(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_profile  uuid;
  v_preserve jsonb;
BEGIN
  IF p_user IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = p_user;
  IF v_profile IS NOT NULL THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object('from', s.src, 'to', s.dst)), '[]'::jsonb)
    INTO v_preserve
    FROM public.meet_report_evidence ev
    JOIN public.meet_reports r ON r.id = ev.report_id,
         unnest(ev.media_sources, ev.media_copies) s (src, dst)
    WHERE r.subject_profile_id = v_profile;
  END IF;
  DELETE FROM public.meet_profiles mp WHERE mp.user_id = p_user;
  DELETE FROM public.meet_discovery_prefs dp WHERE dp.user_id = p_user;
  DELETE FROM public.meet_daily_sets s WHERE s.user_id = p_user;
  DELETE FROM public.meet_daily_counters c
  WHERE c.user_id = p_user AND c.day < private.meet_local_today(p_user);
  IF v_profile IS NOT NULL THEN
    PERFORM private.emit_event('storage', v_profile::text, 'storage.erase_prefix',
      jsonb_build_object('bucket', 'meet-media', 'prefix', v_profile::text || '/',
                         'preserve', v_preserve));
  END IF;
  PERFORM private.emit_event('storage', p_user::text, 'storage.erase_prefix',
    jsonb_build_object('bucket', 'meet-inbox', 'prefix', p_user::text || '/'));
END $$;

-- ---------------------------------------------------------------------------
-- Grants. The client functions keep the grants 20261126120100 gave them (CREATE OR REPLACE leaves
-- them). Every helper here is revoked from the client roles; `dispatch_push_targets_for_kind` is
-- granted to `service_role` above.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.meet_distance_bands(),
  private.meet_band_label(double precision, integer[]),
  private.meet_band_rank(double precision, integer[]),
  private.meet_band_labels(integer[]),
  private.meet_reachable(uuid, uuid, boolean),
  private.meet_pool(uuid, date),
  private.meet_pool_admits(uuid, boolean, uuid, boolean),
  private.meet_card(uuid, uuid, text),
  private.meet_open_conversation(uuid),
  private.meet_match_conversation(uuid),
  private.meet_close_conversation(uuid, text),
  private.meet_close_matches_for_moderation(uuid),
  private.meet_suspensions_close_matches(),
  private.meet_profiles_close_matches(),
  private.notification_category(public.notification_kind),
  private.meet_notify(uuid, public.notification_kind, text, text, jsonb, text, text, interval),
  private.app_version_at_least(text, text),
  private.meet_lock_counters(uuid, date),
  private.meet_allowance(text, text, integer),
  private.meet_next_local_midnight(uuid),
  private.meet_ensure_daily_set(uuid),
  private.meet_expire_matches(),
  private.meet_match_reminders(),
  private.meet_sweeps(),
  private.meet_daily_maintenance()
FROM PUBLIC, anon, authenticated;
