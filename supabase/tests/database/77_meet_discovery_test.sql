-- Meet v5 M1-PR5 (20261126120400): discovery, Nearby, swipes, matches and Meet notifications
-- (design §2.2, §2.8, §3.2.4, §4.2, §8.6; D5, D14, D15, D20, D21; meet_match.json).
--
-- What has to hold: the pool is the one visibility vocabulary (blocks both ways, errand contacts
-- hidden by default, "show me" one way, ages both ways, distance), with nothing that answers
-- "why not" (one not-found for every reason); no profile, no set; a finite set built once a day;
-- Nearby says a band and never a distance, by band and activity, capped; the like allowance, the
-- pass cooldown and a restriction hold likes back; a mutual like is one match with a 24-hour timer
-- and one reminder; expiry, unmatch (for ever), a block and a suspension close it; and the Meet
-- notifications are categorised, coalesced, capped, ids-only and never pushed to the public 1.4.0.
-- The concurrency half (two mutual likes at once) is `supabase/tests/e2e/meet_swipe_e2e.sh`.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(128);

INSERT INTO auth.users (id, phone) VALUES
  ('b7711111-1111-4111-8111-777777777777', '2348000007701'),   -- A: the viewer, a woman
  ('b7722222-2222-4222-8222-777777777777', '2348000007702'),   -- B: matches A
  ('b7733333-3333-4333-8333-777777777777', '2348000007703'),   -- C: A blocks C
  ('b7744444-4444-4444-8444-777777777777', '2348000007704'),   -- D: D blocks A
  ('b7755555-5555-4555-8555-777777777777', '2348000007705'),   -- E: a woman ("show me")
  ('b7766666-6666-4666-8666-777777777777', '2348000007706'),   -- F: older than A's range
  ('b7777777-7777-4777-8777-777777777777', '2348000007707'),   -- G: A older than G's range
  ('b7788888-8888-4888-8888-777777777777', '2348000007708'),   -- H: an errand contact of A
  ('b7799999-9999-4999-8999-777777777777', '2348000007709'),   -- J: paused
  ('b77aaaaa-aaaa-4aaa-8aaa-777777777777', '2348000007710'),   -- K: Abuja, too far
  ('b77bbbbb-bbbb-4bbb-8bbb-777777777777', '2348000007711'),   -- L: on hold
  ('b77ccccc-cccc-4ccc-8ccc-777777777777', '2348000007712'),   -- N: eligible, no profile
  ('b77ddddd-dddd-4ddd-8ddd-777777777777', '2348000007713'),   -- P: about 14 km away
  ('b77eeeee-eeee-4eee-8eee-777777777777', '2348000007714'),   -- Q: likes A, unmatched
  ('b77fffff-ffff-4fff-8fff-777777777777', '2348000007715'),   -- R: likes A, blocks A
  ('b77a1111-1111-4111-8111-777777777777', '2348000007716'),   -- S: suspended mid-match
  ('b77a2222-2222-4222-8222-777777777777', '2348000007717'),   -- T: passed while restricted
  ('b77a3333-3333-4333-8333-777777777777', '2348000007718'),   -- X: push devices
  ('b77a4444-4444-4444-8444-777777777777', '2348000007719');   -- Y: the social push cap
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b77%-777777777777';
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b77%-777777777777';

CREATE FUNCTION pg_temp.act(p_user text)
RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

-- An eligible member with an active, discoverable profile, one approved photo, and activity today.
CREATE FUNCTION pg_temp.member(p_user uuid, p_name text, p_lat double precision,
                               p_lng double precision, p_birth date, p_gender text)
RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', p_birth, 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash,
                                    area_point, area_set_at, area_city_code, last_active_on)
  VALUES (p_user, 'NG', p_name, p_gender, v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day', 'lagos', private.meet_local_today(p_user))
  RETURNING id INTO v_profile;
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                  height, mime, status)
  VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg',
          v_profile || '/pt/' || v_photo || '.jpg', sha256(convert_to(p_name, 'UTF8')), 1080, 1350,
          'image/jpeg', 'approved');
  PERFORM private.meet_refresh_profile(v_profile);
  UPDATE public.meet_profiles SET discoverable = true WHERE id = v_profile;
  RETURN v_profile;
END $fn$;

-- How a call ended: 'ok' or the SQLSTATE and message.
CREATE FUNCTION pg_temp.outcome(p_sql text)
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_state text;
  v_msg   text;
BEGIN
  EXECUTE p_sql;
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  RETURN v_state || ' ' || v_msg;
END $fn$;

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.uid(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT mp.user_id::text FROM public.meet_profiles mp WHERE mp.id = (SELECT id FROM ids WHERE name = p_name);
$fn$;
-- Today's set of a person, as profile ids in order.
CREATE FUNCTION pg_temp.set_of(p_name text) RETURNS uuid[] LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(pg_temp.uid(p_name));
  RETURN ARRAY(SELECT (c ->> 'profile_id')::uuid FROM public.meet_daily_set() c);
END $fn$;
-- As if the day had turned: the person's set is built again on the next call.
CREATE FUNCTION pg_temp.new_day(p_name text) RETURNS void LANGUAGE sql AS $fn$
  DELETE FROM public.meet_daily_sets WHERE user_id = pg_temp.uid(p_name)::uuid;
  DELETE FROM public.meet_daily_counters WHERE user_id = pg_temp.uid(p_name)::uuid;
$fn$;

INSERT INTO ids VALUES
  ('a', pg_temp.member('b7711111-1111-4111-8111-777777777777', 'Ada', 6.4300, 3.4200, '1995-02-02', 'woman')),
  ('b', pg_temp.member('b7722222-2222-4222-8222-777777777777', 'Bayo', 6.4281, 3.4219, '1994-01-15', 'man')),
  ('c', pg_temp.member('b7733333-3333-4333-8333-777777777777', 'Chidi', 6.4400, 3.4300, '1993-07-07', 'man')),
  ('d', pg_temp.member('b7744444-4444-4444-8444-777777777777', 'Dele', 6.4500, 3.4200, '1992-03-03', 'man')),
  ('e', pg_temp.member('b7755555-5555-4555-8555-777777777777', 'Ese', 6.4350, 3.4250, '1996-06-06', 'woman')),
  ('f', pg_temp.member('b7766666-6666-4666-8666-777777777777', 'Femi', 6.4320, 3.4220, '1980-05-05', 'man')),
  ('g', pg_temp.member('b7777777-7777-4777-8777-777777777777', 'Gbenga', 6.4330, 3.4230, '1996-08-08', 'man')),
  ('h', pg_temp.member('b7788888-8888-4888-8888-777777777777', 'Hakeem', 6.4340, 3.4240, '1991-09-09', 'man')),
  ('j', pg_temp.member('b7799999-9999-4999-8999-777777777777', 'Jide', 6.4310, 3.4210, '1990-10-10', 'man')),
  ('k', pg_temp.member('b77aaaaa-aaaa-4aaa-8aaa-777777777777', 'Kunle', 9.0700, 7.4900, '1993-11-11', 'man')),
  ('l', pg_temp.member('b77bbbbb-bbbb-4bbb-8bbb-777777777777', 'Lanre', 6.4360, 3.4260, '1992-12-12', 'man')),
  ('p', pg_temp.member('b77ddddd-dddd-4ddd-8ddd-777777777777', 'Peter', 6.5600, 3.4200, '1994-04-04', 'man')),
  ('q', pg_temp.member('b77eeeee-eeee-4eee-8eee-777777777777', 'Qudus', 6.4290, 3.4210, '1993-03-03', 'man')),
  ('r', pg_temp.member('b77fffff-ffff-4fff-8fff-777777777777', 'Remi', 6.4295, 3.4215, '1994-06-06', 'man')),
  ('s', pg_temp.member('b77a1111-1111-4111-8111-777777777777', 'Sola', 6.4305, 3.4205, '1992-02-02', 'man')),
  ('t', pg_temp.member('b77a2222-2222-4222-8222-777777777777', 'Tayo', 6.4315, 3.4215, '1993-05-05', 'man'));
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
VALUES ('b77ccccc-cccc-4ccc-8ccc-777777777777', 'eligible', '1990-01-01', 1);
-- A shows "men", 18 to 40; G shows 18 to 25 (A is 31); everybody else the defaults.
INSERT INTO public.meet_discovery_prefs (user_id, seeking, age_min, age_max) VALUES
  ('b7711111-1111-4111-8111-777777777777', 'men', 18, 40),
  ('b7777777-7777-4777-8777-777777777777', 'everyone', 18, 25);
INSERT INTO public.blocks (blocker_id, blocked_id, source) VALUES
  ('b7711111-1111-4111-8111-777777777777', 'b7733333-3333-4333-8333-777777777777', 'meet'),
  ('b7744444-4444-4444-8444-777777777777', 'b7711111-1111-4111-8111-777777777777', 'meet');
UPDATE public.meet_profiles SET paused_at = now() WHERE id = pg_temp.id('j');
UPDATE public.meet_profiles SET hold_reason = 'moderation', hold_at = now() WHERE id = pg_temp.id('l');

-- A and H did an errand together: A asked, H was the provider (the job-pair fixture of test 74).
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'b7711111-1111-4111-8111-777777777777';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = 'b7788888-8888-4888-8888-777777777777';
INSERT INTO public.provider_profiles (user_id) VALUES ('b7788888-8888-4888-8888-777777777777');
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('errand', public.create_request(
  'key-77-errand-req-000001', 'personal_assistance', 'Queue at the bank for me',
  'GTBank Admiralty', 'standard', false, NULL, NULL, 6.4459, 3.4750));
SELECT public.publish_request((SELECT id FROM ids WHERE name = 'errand'), 'key-77-errand-pub-000001');
RESET ROLE;
SELECT pg_temp.act('b7788888-8888-4888-8888-777777777777');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('errand_offer', public.create_offer(
  'key-77-errand-offer-0001', (SELECT id FROM ids WHERE name = 'errand'), 500000, NULL));
RESET ROLE;
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-77-errand-accept-01', (SELECT id FROM ids WHERE name = 'errand_offer'));
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Structure.
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT coalesce(array_agg(t || ':' || r || ':' || p ORDER BY t || ':' || r || ':' || p), '{}')
   FROM unnest(ARRAY['meet_daily_sets', 'meet_swipes', 'meet_signals', 'meet_daily_counters',
                     'meet_matches', 'meet_profile_view_counts']) t,
        unnest(ARRAY['anon', 'authenticated', 'service_role']) r,
        unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p
   WHERE has_table_privilege(r, 'public.' || t, p)),
  '{}'::text[], 'no client role, and not the service role, holds any privilege on a discovery table');
SELECT is(
  (SELECT count(*)::int FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relrowsecurity AND c.relforcerowsecurity
     AND c.relname IN ('meet_daily_sets', 'meet_swipes', 'meet_signals', 'meet_daily_counters',
                       'meet_matches', 'meet_profile_view_counts')), 6,
  'all six force row level security');
SELECT ok(has_function_privilege('service_role', 'public.dispatch_push_targets_for_kind(uuid, public.notification_kind)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'public.dispatch_push_targets_for_kind(uuid, public.notification_kind)', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'public.dispatch_push_targets_for_kind(uuid, public.notification_kind)', 'EXECUTE'),
  'the push targets for a kind are the notifications worker''s alone');
SELECT is(
  (SELECT coalesce(array_agg(p.proname::text ORDER BY p.proname::text), '{}') FROM pg_proc p
   JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.prosrc ~ 'meet_not_built'
     AND p.proname IN ('meet_daily_set', 'meet_get_profile', 'meet_nearby', 'meet_swipe',
                       'meet_send_signal', 'meet_likes_summary', 'meet_matches', 'meet_unmatch')),
  '{}'::text[], 'the eight discovery and match functions are built');

-- ---------------------------------------------------------------------------
-- Gating: the flag, and no profile, no set.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_daily_set()$$, 'P0001', 'ERR_FEATURE_UNAVAILABLE',
  'with meet.discovery off, no set');
RESET ROLE;
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.discovery', 'meet.nearby') AND country_code IS NULL;

SELECT pg_temp.act('b77ccccc-cccc-4ccc-8ccc-777777777777');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_daily_set()$$, 'P0001', 'ERR_MEET_PROFILE_INCOMPLETE',
  'no profile, no set: nobody browses without one');
SELECT throws_ok($$SELECT public.meet_nearby()$$, 'P0001', 'ERR_MEET_PROFILE_INCOMPLETE',
  'and no Nearby either');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.meet_daily_sets
           WHERE user_id = 'b77ccccc-cccc-4ccc-8ccc-777777777777'), 0, 'and nothing was written for them');

-- Q and R like A before A's day starts, through the API: A is in their sets.
SELECT ok(pg_temp.id('a') = ANY (pg_temp.set_of('q')), 'A is in Q''s set');
SELECT pg_temp.act(pg_temp.uid('q'));
SELECT is(public.meet_swipe('key-77-q-like-a-000001', pg_temp.id('a'), 'like') ->> 'matched', 'false',
  'Q likes A: no match yet');
SELECT ok(pg_temp.id('a') = ANY (pg_temp.set_of('r')), 'A is in R''s set');
SELECT pg_temp.act(pg_temp.uid('r'));
SELECT is(public.meet_swipe('key-77-r-like-a-000001', pg_temp.id('a'), 'like') ->> 'matched', 'false',
  'R likes A');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'b7711111-1111-4111-8111-777777777777' AND kind = 'meet_like'), 1,
  'two likes inside three hours are one meet_like notification: likes coalesce');

-- ---------------------------------------------------------------------------
-- The set: the visibility vocabulary, set-based.
-- ---------------------------------------------------------------------------
-- With sequential scans priced out, as on a large table, the pool must be answerable from the
-- partial pool indexes: its predicate is theirs.
CREATE FUNCTION pg_temp.explain_pool(p_user uuid) RETURNS SETOF text LANGUAGE plpgsql AS $fn$
DECLARE
  v_line text;
BEGIN
  FOR v_line IN EXECUTE format($q$
    EXPLAIN SELECT t.id
    FROM public.meet_profiles v
    JOIN public.meet_profiles t
      ON t.country_code = v.country_code
     AND t.status = 'active' AND t.discoverable AND t.paused_at IS NULL AND t.hold_reason IS NULL
     AND t.id <> v.id
     AND extensions.ST_DWithin(t.area_point, v.area_point, 50000.0)
    WHERE v.user_id = %L$q$, p_user) LOOP
    RETURN NEXT v_line;
  END LOOP;
END $fn$;
SET LOCAL enable_seqscan = off;
CREATE TEMP TABLE scans AS
SELECT pg_stat_get_xact_numscans('public.meet_profiles_pool'::regclass)
     + pg_stat_get_xact_numscans('public.meet_profiles_pool_area'::regclass) AS n;
CREATE TEMP TABLE a_set AS SELECT pg_temp.set_of('a') AS ids;
CREATE FUNCTION pg_temp.a_ids() RETURNS uuid[] LANGUAGE sql AS $fn$ SELECT ids FROM a_set $fn$;
SELECT ok((SELECT pg_stat_get_xact_numscans('public.meet_profiles_pool'::regclass)
                + pg_stat_get_xact_numscans('public.meet_profiles_pool_area'::regclass)) > (SELECT n FROM scans),
  'building a set scans a partial pool index (design §2.11: the pool is one indexed query)');
SELECT ok(
  (SELECT string_agg(l, E'\n') FROM pg_temp.explain_pool('b7711111-1111-4111-8111-777777777777') l)
    ~ 'meet_profiles_pool',
  'and EXPLAIN of the pool''s predicate uses the pool index');
RESET enable_seqscan;

SELECT set_eq($$SELECT unnest(ids) FROM a_set$$,
  ARRAY[pg_temp.id('b'), pg_temp.id('p'), pg_temp.id('q'), pg_temp.id('r'), pg_temp.id('s'),
        pg_temp.id('t')],
  'A''s set: men in range and reach, less the blocked, the paused, the held, the far and the errand contact');
SELECT set_eq($$SELECT unnest(ids[1:2]) FROM a_set$$, ARRAY[pg_temp.id('q'), pg_temp.id('r')],
  'the two people who already like A take the admirer slots at the top');
SELECT ok(NOT (pg_temp.id('c') = ANY (pg_temp.a_ids()))
          AND NOT (pg_temp.id('a') = ANY (pg_temp.set_of('c'))),
  'a block hides both people from each other (A blocked C)');
SELECT ok(NOT (pg_temp.id('d') = ANY (pg_temp.a_ids()))
          AND NOT (pg_temp.id('a') = ANY (pg_temp.set_of('d'))),
  'whichever way it was made (D blocked A)');
SELECT ok(NOT (pg_temp.id('e') = ANY (pg_temp.a_ids()))
          AND pg_temp.id('a') = ANY (pg_temp.set_of('e')),
  '"show me" works one way: A, showing men, does not see E, and E still sees A');
SELECT ok(NOT (pg_temp.id('a') = ANY (pg_temp.set_of('f')))
          AND NOT (pg_temp.id('a') = ANY (pg_temp.set_of('g'))),
  'ages work both ways: F is outside A''s range and A outside G''s, so neither sees A either');
SELECT ok(NOT (pg_temp.id('a') = ANY (pg_temp.set_of('h'))),
  'errand contacts are hidden from each other by default, both ways');
UPDATE public.meet_profiles SET hide_from_errand_contacts = false WHERE id = pg_temp.id('h');
SELECT pg_temp.new_day('h');
SELECT ok(NOT (pg_temp.id('a') = ANY (pg_temp.set_of('h'))),
  'and still hidden while one of them keeps the default');
UPDATE public.meet_profiles SET hide_from_errand_contacts = false WHERE id = pg_temp.id('a');
SELECT pg_temp.new_day('h');
SELECT ok(pg_temp.id('a') = ANY (pg_temp.set_of('h')),
  'shown only once both have switched it off');
UPDATE public.meet_profiles SET hide_from_errand_contacts = true WHERE id = pg_temp.id('a');

SELECT is(pg_temp.set_of('a'), (SELECT ids FROM a_set), 'the set is the same all day');
SELECT is((SELECT count(*)::int FROM public.meet_daily_sets
           WHERE user_id = 'b7711111-1111-4111-8111-777777777777'), 1, 'and built once');
SELECT is((SELECT set_date FROM public.meet_daily_sets
           WHERE user_id = 'b7711111-1111-4111-8111-777777777777'),
  private.meet_local_today('b7711111-1111-4111-8111-777777777777'), 'for A''s local day');

-- The card: what it says and what it never says.
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
CREATE TEMP TABLE b_card AS
SELECT c FROM public.meet_daily_set() c WHERE c ->> 'profile_id' = pg_temp.id('b')::text;
SELECT is((SELECT array_agg(k ORDER BY k) FROM b_card, jsonb_object_keys(c) k),
  ARRAY['active', 'age', 'area_label', 'basics', 'bio', 'daily_answer', 'distance_band', 'first_name',
        'gender', 'intent', 'interests', 'km', 'languages', 'mood', 'online', 'photos', 'profile_id',
        'prompts', 'shared_interests', 'spotlight', 'super_interest_from_them', 'tags', 'verified',
        'viewer_zodiac', 'vip', 'zodiac'],
  'a card carries the fixture''s fields, whole km and online (ADR-0038), and no point, cell, city code or user id');
SELECT is((SELECT c ->> 'distance_band' || '|' || (c ->> 'area_label') || '|' || (c ->> 'active')
                  || '|' || (c ->> 'age') || '|' || coalesce(c ->> 'gender', 'hidden') FROM b_card),
  'under_5|Lagos|today|32|hidden', 'a band, an area, "today", the age, and gender only when shown');
SELECT is((SELECT jsonb_array_length(c -> 'photos') FROM b_card), 1, 'approved photos only');

-- ---------------------------------------------------------------------------
-- One profile: no oracle.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
SELECT is(public.meet_get_profile(pg_temp.id('b')) ->> 'profile_id', pg_temp.id('b')::text,
  'A opens B''s card');
SELECT is((SELECT views FROM public.meet_profile_view_counts WHERE profile_id = pg_temp.id('b')), 1,
  'and B''s count for the day goes up by one, with nobody recorded (D14)');
SELECT is(ARRAY[
    pg_temp.outcome(format('SELECT public.meet_get_profile(%L)', pg_temp.id('c'))),
    pg_temp.outcome(format('SELECT public.meet_get_profile(%L)', pg_temp.id('d'))),
    pg_temp.outcome(format('SELECT public.meet_get_profile(%L)', pg_temp.id('j'))),
    pg_temp.outcome(format('SELECT public.meet_get_profile(%L)', pg_temp.id('l'))),
    pg_temp.outcome(format('SELECT public.meet_get_profile(%L)', pg_temp.id('k'))),
    pg_temp.outcome(format('SELECT public.meet_get_profile(%L)', gen_random_uuid()))],
  array_fill('P0001 ERR_MEET_PROFILE_NOT_FOUND'::text, ARRAY[6]),
  'blocked, blocking, paused, held, far and missing are one answer: no oracle');
-- One's own card tells the caller nothing about anybody else (20261206170000: Account and Basics).
SELECT is(public.meet_get_profile(pg_temp.id('a')) ->> 'profile_id', pg_temp.id('a')::text,
  'A reads her own card');

-- ---------------------------------------------------------------------------
-- Swipes: the pass cooldown, the allowance, a restriction.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
SELECT is(public.meet_swipe('key-77-a-pass-p-000001', pg_temp.id('p'), 'pass') ->> 'matched', 'false',
  'A passes on P');
SELECT ok(NOT (pg_temp.id('p') = ANY (pg_temp.set_of('a'))), 'and P leaves today''s faces');
SELECT ok((SELECT pass_until BETWEEN now() + interval '29 days' AND now() + interval '31 days'
           FROM public.meet_swipes WHERE from_profile_id = pg_temp.id('a') AND to_profile_id = pg_temp.id('p')),
  'for the 30-day cooldown');
SELECT pg_temp.new_day('a');
SELECT ok(NOT (pg_temp.id('p') = ANY (pg_temp.set_of('a'))), 'a new day does not bring P back');
UPDATE public.meet_swipes SET pass_until = now() - interval '1 minute'
WHERE from_profile_id = pg_temp.id('a') AND to_profile_id = pg_temp.id('p');
SELECT pg_temp.new_day('a');
SELECT ok(pg_temp.id('p') = ANY (pg_temp.set_of('a')), 'the cooldown over, P can be shown again');
UPDATE public.meet_profiles SET paused_at = now() WHERE id = pg_temp.id('p');
SELECT ok(NOT (pg_temp.id('p') = ANY (pg_temp.set_of('a')))
          AND pg_temp.outcome(format('SELECT public.meet_get_profile(%L)', pg_temp.id('p')))
                = 'P0001 ERR_MEET_PROFILE_NOT_FOUND'
          AND pg_temp.outcome(format('SELECT public.meet_swipe(%L, %L, %L)', 'key-77-a-like-p-paused',
                                     pg_temp.id('p'), 'like')) = 'P0001 ERR_MEET_PROFILE_NOT_FOUND',
  'somebody in today''s set who pauses leaves it at once: not listed, not openable, not likeable');
UPDATE public.meet_profiles SET paused_at = NULL WHERE id = pg_temp.id('p');

SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
INSERT INTO public.meet_daily_counters (user_id, day, likes)
VALUES ('b7711111-1111-4111-8111-777777777777',
        private.meet_local_today('b7711111-1111-4111-8111-777777777777'), 50)
ON CONFLICT (user_id, day) DO UPDATE SET likes = 50;
SELECT throws_ok(format('SELECT public.meet_swipe(%L, %L, %L)', 'key-77-a-like-t-000001',
                        pg_temp.id('t'), 'like'),
  'P0001', 'ERR_MEET_DAILY_LIMIT', 'the fifty-first like of the day is refused');
SELECT is((SELECT count(*)::int FROM public.meet_swipes
           WHERE from_profile_id = pg_temp.id('a') AND to_profile_id = pg_temp.id('t')), 0,
  'and writes nothing');
UPDATE public.meet_daily_counters SET likes = 0 WHERE user_id = 'b7711111-1111-4111-8111-777777777777';

INSERT INTO public.meet_restrictions (user_id, scope, source, ends_at)
VALUES ('b7711111-1111-4111-8111-777777777777', 'likes', 'moderator', now() + interval '1 day');
SELECT throws_ok(format('SELECT public.meet_swipe(%L, %L, %L)', 'key-77-a-like-t-000002',
                        pg_temp.id('t'), 'like'),
  'P0001', 'ERR_MEET_RESTRICTED', 'a likes restriction holds a like back');
SELECT throws_ok(format('SELECT public.meet_send_signal(%L, %L, %L)', 'key-77-a-wink-t-000001',
                        pg_temp.id('t'), 'wink'),
  'P0001', 'ERR_MEET_RESTRICTED', 'and a wink');
SELECT is(public.meet_swipe('key-77-a-pass-t-000001', pg_temp.id('t'), 'pass') ->> 'matched', 'false',
  'but never a pass: taking somebody out of view is always allowed');
DELETE FROM public.meet_restrictions WHERE user_id = 'b7711111-1111-4111-8111-777777777777';

SELECT is(public.meet_swipe('key-77-a-super-s-00001', pg_temp.id('s'), 'like', 'super_interest') ->> 'matched',
  'false', 'one super interest a day is free');
SELECT throws_ok(format('SELECT public.meet_swipe(%L, %L, %L, %L)', 'key-77-a-super-b-00001',
                        pg_temp.id('b'), 'like', 'super_interest'),
  'P0001', 'ERR_MEET_DAILY_LIMIT', 'a second is refused (M2 prices it)');
SELECT throws_ok(format('SELECT public.meet_swipe(%L, %L, %L, %L, 20)', 'key-77-a-like-b-cost01',
                        pg_temp.id('b'), 'like', 'like'),
  '22023', 'ERR_INVALID_ARGUMENT', 'nothing costs anything in M1, so a client expecting a price is wrong');
SELECT throws_ok(format('SELECT public.meet_swipe(%L, %L, %L)', 'key-77-a-like-k-000001',
                        pg_temp.id('k'), 'like'),
  'P0001', 'ERR_MEET_PROFILE_NOT_FOUND', 'a like reaches only somebody in today''s lists');
SELECT pg_temp.act(pg_temp.uid('s'));
SELECT is((SELECT jsonb_path_query_array(public.meet_likes_summary(), '$.super_interests[*].profile_id')),
  jsonb_build_array(pg_temp.id('a')), 'S sees who sent the super interest, as a small card');

-- ---------------------------------------------------------------------------
-- A mutual like is one pending match with a 24-hour timer.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
SELECT is(public.meet_swipe('key-77-a-like-b-000001', pg_temp.id('b'), 'like') ->> 'matched', 'false',
  'A likes B');
SELECT ok(pg_temp.id('a') = ANY (pg_temp.set_of('b')), 'A is in B''s set');
SELECT pg_temp.act(pg_temp.uid('b'));
CREATE TEMP TABLE m_ab AS
SELECT public.meet_swipe('key-77-b-like-a-000001', pg_temp.id('a'), 'like') AS r;
INSERT INTO ids SELECT 'm_ab', (r ->> 'match_id')::uuid FROM m_ab;
SELECT ok((SELECT (r ->> 'matched')::boolean AND r ? 'conversation_id' AND r ? 'expires_at'
                  AND r -> 'wallet' = 'null'::jsonb FROM m_ab),
  'B likes A back: matched, with the match id, its end and no wallet (M2)');
SELECT ok((SELECT status = 'pending' AND origin = 'mutual_like'
                  AND expires_at BETWEEN matched_at + interval '23 hours 59 minutes'
                                     AND matched_at + interval '24 hours 1 minute'
           FROM public.meet_matches WHERE id = pg_temp.id('m_ab')),
  'the match is pending and ends 24 hours after it was made');
SELECT set_eq($$SELECT n.user_id::text || ' ' || n.deep_link FROM public.notifications n
                WHERE n.kind = 'meet_match'
                  AND n.params = jsonb_build_object('match_id', pg_temp.id('m_ab'),
                                                    'coalesce', 'match:' || pg_temp.id('m_ab'))$$,
  ARRAY['b7711111-1111-4111-8111-777777777777 /meet/matches/' || pg_temp.id('m_ab'),
        'b7722222-2222-4222-8222-777777777777 /meet/matches/' || pg_temp.id('m_ab')],
  'both are told once, by deep link, with ids and nothing else');
SELECT is(public.meet_swipe('key-77-b-like-a-000001', pg_temp.id('a'), 'like'), (SELECT r FROM m_ab),
  'a replay with the same key answers the same');
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
SELECT is(public.meet_swipe('key-77-a-like-b-000002', pg_temp.id('b'), 'like') ->> 'match_id',
  pg_temp.id('m_ab')::text, 'liking again finds the same match');
SELECT is((SELECT count(*)::int FROM public.meet_matches
           WHERE profile_low = least(pg_temp.id('a'), pg_temp.id('b'))
             AND profile_high = greatest(pg_temp.id('a'), pg_temp.id('b'))), 1,
  'one match for the pair');
SELECT is((SELECT count(*)::int FROM public.notifications WHERE kind = 'meet_match'), 2,
  'and still one notification each');

SELECT is(public.meet_get_state() -> 'unread', '{"chats": 0, "likes": 2, "matches": 1, "requests": 0}'::jsonb,
  'A''s unread: the two likes not yet seen or answered, and the waiting match');
SELECT is((public.meet_likes_summary() ->> 'likes_count')::int, 2, 'the Likes tab counts them, never names them');
SELECT is((public.meet_get_state() -> 'unread' ->> 'likes')::int, 0, 'and reading it clears them');
SELECT is((SELECT array_agg(match_id) FROM public.meet_matches()), ARRAY[pg_temp.id('m_ab')],
  'meet_matches lists it');

-- ---------------------------------------------------------------------------
-- The reminder and the expiry (transition 4).
-- ---------------------------------------------------------------------------
UPDATE public.meet_matches SET expires_at = now() + interval '2 hours' WHERE id = pg_temp.id('m_ab');
SELECT is(private.meet_match_reminders(), 1, 'three hours before its end, the match gets a reminder');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE kind = 'meet_reminder' AND deep_link = '/meet/matches/' || pg_temp.id('m_ab')), 2,
  'to both members');
SELECT is(private.meet_match_reminders(), 0, 'once');
UPDATE public.meet_matches SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.id('m_ab');
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
SELECT is((SELECT count(*)::int FROM public.meet_matches()), 0,
  'past its end it is no longer listed, even before the sweep');
SELECT is((private.meet_sweeps() ->> 'expired_matches')::int, 1, 'the sweep expires it');
SELECT ok((SELECT status = 'expired' AND closed_at IS NOT NULL FROM public.meet_matches
           WHERE id = pg_temp.id('m_ab')), 'expired, closed');
SELECT throws_ok(format('SELECT public.meet_unmatch(%L, %L)', 'key-77-a-unmatch-b-0001', pg_temp.id('m_ab')),
  'P0001', 'ERR_MEET_MATCH_NOT_FOUND', 'and an expired match cannot be unmatched: it is not there');

-- ---------------------------------------------------------------------------
-- Unmatch is for ever (transition 5).
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
INSERT INTO ids SELECT 'm_aq', (public.meet_swipe('key-77-a-like-q-000001', pg_temp.id('q'), 'like') ->> 'match_id')::uuid;
SELECT ok(pg_temp.id('m_aq') IS NOT NULL, 'A likes Q back: a match');
SELECT lives_ok(format('SELECT public.meet_unmatch(%L, %L)', 'key-77-a-unmatch-q-0001', pg_temp.id('m_aq')),
  'A unmatches Q');
SELECT ok((SELECT status = 'unmatched' AND closed_by_profile = pg_temp.id('a')
           FROM public.meet_matches WHERE id = pg_temp.id('m_aq')), 'unmatched, by A');
SELECT is((SELECT array_agg(pass_until::text ORDER BY from_profile_id) FROM public.meet_swipes
           WHERE (from_profile_id, to_profile_id) IN ((pg_temp.id('a'), pg_temp.id('q')),
                                                       (pg_temp.id('q'), pg_temp.id('a')))),
  ARRAY['infinity', 'infinity'], 'both swipes become passes until infinity');
SELECT pg_temp.new_day('a');
SELECT pg_temp.new_day('q');
SELECT ok(NOT (pg_temp.id('q') = ANY (pg_temp.set_of('a'))) AND NOT (pg_temp.id('a') = ANY (pg_temp.set_of('q'))),
  'neither is shown the other again, on any day');
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
SELECT throws_ok(format('SELECT public.meet_get_profile(%L)', pg_temp.id('q')),
  'P0001', 'ERR_MEET_PROFILE_NOT_FOUND', 'nor can open the other''s card');

-- ---------------------------------------------------------------------------
-- A block and a suspension close a match (transitions 6 and 7).
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
INSERT INTO ids SELECT 'm_ar', (public.meet_swipe('key-77-a-like-r-000001', pg_temp.id('r'), 'like') ->> 'match_id')::uuid;
SELECT pg_temp.act(pg_temp.uid('r'));
SELECT public.meet_block('key-77-r-block-a-00001', pg_temp.id('a'));
SELECT ok((SELECT status = 'closed_block' AND closed_by_profile = pg_temp.id('r')
           FROM public.meet_matches WHERE id = pg_temp.id('m_ar')),
  'R blocks A: the match closes as closed_block');
SELECT pg_temp.act(pg_temp.uid('r'));
SELECT public.meet_unblock('key-77-r-unblock-a-0001', pg_temp.id('a'));
SELECT is((SELECT status FROM public.meet_matches WHERE id = pg_temp.id('m_ar')), 'closed_block',
  'and an unblock restores nothing');

-- An errands block (block_user) closes the match too, so its unblock cannot hand it back.
WITH x AS (
  INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
  VALUES (least(pg_temp.id('b'), pg_temp.id('e')), greatest(pg_temp.id('b'), pg_temp.id('e')),
          'mutual_like', now() + interval '1 day')
  RETURNING id)
INSERT INTO ids SELECT 'm_be', id FROM x;
SELECT pg_temp.act('b7722222-2222-4222-8222-777777777777');
SELECT public.block_user('b7755555-5555-4555-8555-777777777777');
SELECT ok((SELECT status = 'closed_block' AND closed_by_profile = pg_temp.id('b')
           FROM public.meet_matches WHERE id = pg_temp.id('m_be')),
  'B blocks E from the errands app: the Meet match closes as closed_block');
SELECT public.unblock_user('b7755555-5555-4555-8555-777777777777');
SELECT is((SELECT status FROM public.meet_matches WHERE id = pg_temp.id('m_be')), 'closed_block',
  'and the errands unblock restores nothing');

-- A badge never counts somebody the list would hide.
INSERT INTO public.meet_swipes (from_profile_id, to_profile_id, action, like_kind, source)
VALUES (pg_temp.id('p'), pg_temp.id('e'), 'like', 'like', 'set');
WITH x AS (
  INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
  VALUES (least(pg_temp.id('k'), pg_temp.id('e')), greatest(pg_temp.id('k'), pg_temp.id('e')),
          'mutual_like', now() + interval '1 day')
  RETURNING id)
INSERT INTO ids SELECT 'm_ek', id FROM x;
SELECT is(private.meet_state_unread(pg_temp.id('e')) - 'chats' - 'requests',
  '{"likes": 1, "matches": 1}'::jsonb, 'E''s badge: P''s like and the waiting match with K');
UPDATE public.meet_eligibility SET status = 'revoked', birth_date = NULL
WHERE user_id IN ('b77ddddd-dddd-4ddd-8ddd-777777777777', 'b77aaaaa-aaaa-4aaa-8aaa-777777777777');
SELECT is(private.meet_state_unread(pg_temp.id('e')) - 'chats' - 'requests',
  '{"likes": 0, "matches": 0}'::jsonb,
  'once P and K lose Meet access, neither is counted, though their profiles are still active');
SELECT pg_temp.act('b7755555-5555-4555-8555-777777777777');
SELECT is((public.meet_likes_summary() ->> 'likes_count')::int, 0, 'nor on the Likes tab');
UPDATE public.meet_eligibility SET status = 'eligible',
  birth_date = CASE user_id WHEN 'b77ddddd-dddd-4ddd-8ddd-777777777777' THEN date '1994-04-04'
                            ELSE date '1993-11-11' END
WHERE user_id IN ('b77ddddd-dddd-4ddd-8ddd-777777777777', 'b77aaaaa-aaaa-4aaa-8aaa-777777777777');
DELETE FROM public.meet_swipes WHERE from_profile_id = pg_temp.id('p') AND to_profile_id = pg_temp.id('e');

-- A mistyped daily size falls back to the default rather than breaking everybody's set.
UPDATE public.remote_config SET value = '{"member": "fifteen"}'
WHERE key = 'meet.discovery.daily_size' AND country_code IS NULL;
SELECT pg_temp.new_day('e');
SELECT lives_ok($$SELECT pg_temp.set_of('e')$$, 'a non-numeric meet.discovery.daily_size is ignored');

SELECT pg_temp.act(pg_temp.uid('s'));
SELECT ok(pg_temp.id('a') = ANY (pg_temp.set_of('s')), 'A is in S''s set');
SELECT pg_temp.act(pg_temp.uid('s'));
INSERT INTO ids SELECT 'm_as', (public.meet_swipe('key-77-s-like-a-000001', pg_temp.id('a'), 'like') ->> 'match_id')::uuid;
INSERT INTO public.meet_suspensions (user_id, reason_code, ends_at, decided_by)
VALUES (pg_temp.uid('s')::uuid, 'harassment', now() + interval '7 days', 'b7711111-1111-4111-8111-777777777777');
SELECT is((SELECT status FROM public.meet_matches WHERE id = pg_temp.id('m_as')), 'closed_moderation',
  'S is suspended: the match S made with A closes as closed_moderation');

-- ---------------------------------------------------------------------------
-- Signals.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
SELECT is(public.meet_send_signal('key-77-a-wink-b-000001', pg_temp.id('b'), 'wink') ->> 'remaining', '9',
  'A winks at B: nine of ten left today');
SELECT is(public.meet_send_signal('key-77-a-wink-b-000002', pg_temp.id('b'), 'wink') ->> 'remaining', '9',
  'once a day per person: a second wink is answered and not counted');
SELECT throws_ok(format('SELECT public.meet_send_signal(%L, %L, %L)', 'key-77-a-poke-b-000001',
                        pg_temp.id('b'), 'poke'),
  'P0001', 'ERR_MEET_PROFILE_NOT_FOUND', 'a poke goes to a match only');

-- ---------------------------------------------------------------------------
-- Nearby: bands, never distances; by band and activity; new faces each call; a cap.
-- ---------------------------------------------------------------------------
UPDATE public.meet_swipes SET pass_until = now() - interval '1 minute'
WHERE from_profile_id = pg_temp.id('a') AND to_profile_id = pg_temp.id('t');
UPDATE public.meet_profiles SET last_active_on = current_date - 10 WHERE id = pg_temp.id('b');
SELECT pg_temp.new_day('a');
SELECT pg_temp.act('b7711111-1111-4111-8111-777777777777');
SELECT throws_ok($$SELECT public.meet_nearby('3_7')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'a band that is not one of the configured bands is refused');
CREATE TEMP TABLE near1 AS SELECT c FROM public.meet_nearby('10_25') c;
SELECT is((SELECT array_agg(c ->> 'profile_id') FROM near1), ARRAY[pg_temp.id('p')::text],
  'one band: P, about 14 km away, is in 10_25');
CREATE TEMP TABLE near2 AS SELECT c, row_number() OVER () AS n FROM public.meet_nearby() c;
SELECT is((SELECT array_agg(DISTINCT k ORDER BY k) FROM near2, jsonb_object_keys(c) k),
  ARRAY['active', 'age', 'area_label', 'distance_band', 'first_name', 'km', 'mood', 'online', 'photo',
        'profile_id', 'verified', 'vip'],
  'a Nearby card is small and says a band, km and an area: never a position');
SELECT ok(NOT EXISTS (SELECT 1 FROM near2 WHERE c ->> 'profile_id' = pg_temp.id('p')::text),
  'somebody already shown today is not shown again');
SELECT ok(NOT EXISTS (SELECT 1 FROM near2 WHERE c ->> 'profile_id' = pg_temp.id('b')::text),
  'nor somebody not active in the last seven days');
SELECT ok((SELECT count(*) FROM near2) > 0
          AND (SELECT bool_and(r.rank_now >= r.rank_before) FROM (
                 SELECT array_position(private.meet_band_labels(private.meet_distance_bands()), c ->> 'distance_band') AS rank_now,
                        lag(array_position(private.meet_band_labels(private.meet_distance_bands()), c ->> 'distance_band'), 1, 0)
                          OVER (ORDER BY n) AS rank_before
                 FROM near2) r),
  'the rest come nearest band first, and within a band by activity, never by distance');
UPDATE public.meet_daily_counters SET nearby_seen = 72
WHERE user_id = 'b7711111-1111-4111-8111-777777777777';
SELECT is((SELECT array_agg(k) FROM public.meet_nearby() c, jsonb_object_keys(c) k),
  ARRAY['refreshes_at'], 'at the day''s cap the only row says when it refreshes');

-- Bands.
SELECT is(ARRAY[private.meet_band_label(0, private.meet_distance_bands()),
                private.meet_band_label(4.9, private.meet_distance_bands()),
                private.meet_band_label(7, private.meet_distance_bands()),
                private.meet_band_label(30, private.meet_distance_bands()),
                private.meet_band_label(60, private.meet_distance_bands())],
  ARRAY['under_5', 'under_5', '5_10', '25_50', 'over_50'], 'the five labels of the default bands');
SELECT is(private.meet_band_label(
            extensions.ST_Distance(
              extensions.ST_PointFromGeoHash(extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5))::extensions.geography,
              extensions.ST_PointFromGeoHash(extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43 + 0.044), 4326), 5))::extensions.geography) / 1000.0,
            private.meet_distance_bands()), 'under_5',
  'two neighbouring cells are in the first band: the smallest band is never finer than the stored cell');
UPDATE public.remote_config SET value = '[2, 10]' WHERE key = 'meet.discovery.distance_bands_km' AND country_code IS NULL;
SELECT is(private.meet_distance_bands(), ARRAY[5, 10, 25, 50],
  'a first band below the cell is not used: the default stands');
UPDATE public.remote_config SET value = '[5, 10, 25, 50, 100]' WHERE key = 'meet.discovery.distance_bands_km' AND country_code IS NULL;
SELECT is(private.meet_distance_bands(), ARRAY[5, 10, 25, 50, 100], 'a valid list is used');
UPDATE public.remote_config SET value = '[5, 10, 25, 50]' WHERE key = 'meet.discovery.distance_bands_km' AND country_code IS NULL;

-- ---------------------------------------------------------------------------
-- Notifications: categories, channels, the push targets, coalescing and the cap.
-- ---------------------------------------------------------------------------
SELECT is(ARRAY[private.notification_category('meet_like'), private.notification_category('meet_match'),
                private.notification_category('meet_message'), private.notification_category('meet_reminder'),
                private.notification_category('meet_account')],
  ARRAY['social', 'social', 'social', 'social_nudges', 'transactional'], 'the Meet kinds and their categories');
SELECT is((SELECT array_agg(DISTINCT private.notification_category(k)) FROM unnest(enum_range(NULL::public.notification_kind)) k
           WHERE k::text NOT LIKE 'meet\_%'), ARRAY['transactional'],
  'every kind that existed before Meet is transactional, so its channels are decided as before');
SELECT lives_ok($$INSERT INTO public.notification_preferences (user_id, channel, category, enabled)
                  VALUES ('b77a3333-3333-4333-8333-777777777777', 'push', 'social', false)$$,
  'a person can switch social pushes off');
SELECT throws_ok($$INSERT INTO public.notification_preferences (user_id, channel, category)
                   VALUES ('b77a3333-3333-4333-8333-777777777777', 'push', 'dating')$$,
  '23514', NULL, 'and the category is still checked');
SELECT is(private.notification_channels('b77a3333-3333-4333-8333-777777777777', 'meet_like'), '{}'::text[],
  'with social pushes off, a like pushes nothing');
SELECT is(private.notification_channels('b77a3333-3333-4333-8333-777777777777', 'job_status'), ARRAY['push'],
  'and a job update still pushes: the transactional row decides it, as before');

INSERT INTO public.user_devices (id, user_id, platform, device_fingerprint_hash, push_token, app_version, last_seen_at) VALUES
  ('b77d0001-0000-4000-8000-777777777777', 'b77a3333-3333-4333-8333-777777777777', 'android', sha256('77-d1'::bytea), 'tok-140', '1.4.0', now()),
  ('b77d0002-0000-4000-8000-777777777777', 'b77a3333-3333-4333-8333-777777777777', 'android', sha256('77-d2'::bytea), 'tok-150', '1.5.0', now() - interval '1 minute'),
  ('b77d0003-0000-4000-8000-777777777777', 'b77a3333-3333-4333-8333-777777777777', 'android', sha256('77-d3'::bytea), 'tok-none', NULL, now() - interval '2 minutes'),
  ('b77d0004-0000-4000-8000-777777777777', 'b77a3333-3333-4333-8333-777777777777', 'android', sha256('77-d4'::bytea), 'tok-162', '1.6.2+30', now() - interval '3 minutes');
SELECT is((SELECT array_agg(push_token ORDER BY push_token) FROM public.dispatch_push_targets_for_kind(
             'b77a3333-3333-4333-8333-777777777777', 'meet_like')),
  ARRAY['tok-150', 'tok-162'], 'a Meet push reaches 1.5.0 and later only: never the public 1.4.0, never an unknown version');
SELECT is((SELECT count(*)::int FROM public.dispatch_push_targets_for_kind(
             'b77a3333-3333-4333-8333-777777777777', 'job_status')), 4,
  'an errands push reaches every device, as before');
UPDATE public.remote_config SET value = '"1.6.0"' WHERE key = 'meet.min_client_version' AND country_code IS NULL;
SELECT is((SELECT array_agg(push_token) FROM public.dispatch_push_targets_for_kind(
             'b77a3333-3333-4333-8333-777777777777', 'meet_match')), ARRAY['tok-162'],
  'meet.min_client_version can raise the floor');
UPDATE public.remote_config SET value = '"1.0.0"' WHERE key = 'meet.min_client_version' AND country_code IS NULL;
SELECT is((SELECT array_agg(push_token ORDER BY push_token) FROM public.dispatch_push_targets_for_kind(
             'b77a3333-3333-4333-8333-777777777777', 'meet_match')), ARRAY['tok-150', 'tok-162'],
  'and cannot lower it below 1.5.0');
UPDATE public.remote_config SET value = '"1.5.0"' WHERE key = 'meet.min_client_version' AND country_code IS NULL;
UPDATE public.user_devices SET integrity_verdict = '{"status": "fail"}' WHERE push_token = 'tok-162';
SELECT is((SELECT array_agg(push_token ORDER BY push_token) FROM public.dispatch_push_targets_for_kind(
             'b77a3333-3333-4333-8333-777777777777', 'meet_like')), ARRAY['tok-150'],
  'a device that failed integrity, as device-integrity records it (status), gets no Meet push');
SELECT is((SELECT count(*)::int FROM public.dispatch_push_targets_for_kind(
             'b77a3333-3333-4333-8333-777777777777', 'job_status')), 4,
  'but an errands push, a job-critical one included, still reaches it: the public app is unchanged');
SELECT is((SELECT count(*)::int FROM public.dispatch_push_targets_for_kind(
             'b77a3333-3333-4333-8333-777777777777', 'offer_received')), 4,
  'and so does a routine errands push');

-- The apps write only `transactional` and `marketing` rows: a Meet kind with no row of its own
-- answers to the transactional one (T has no preference rows yet).
SELECT is(private.notification_channels('b77a2222-2222-4222-8222-777777777777', 'meet_like'), ARRAY['push'],
  'with no preference rows at all, a like pushes');
INSERT INTO public.notification_preferences (user_id, channel, category, enabled)
VALUES ('b77a2222-2222-4222-8222-777777777777', 'push', 'transactional', false);
SELECT is(ARRAY[private.notification_channels('b77a2222-2222-4222-8222-777777777777', 'meet_like'),
                private.notification_channels('b77a2222-2222-4222-8222-777777777777', 'meet_reminder')],
  ARRAY['{}'::text[], '{}'::text[]],
  'somebody who turned push off gets no Meet push, social or nudge, though no social row exists');
UPDATE public.notification_preferences
SET enabled = true,
    quiet_start = ((now() AT TIME ZONE private.user_timezone('b77a2222-2222-4222-8222-777777777777'))::time - interval '1 hour')::time,
    quiet_end = ((now() AT TIME ZONE private.user_timezone('b77a2222-2222-4222-8222-777777777777'))::time + interval '1 hour')::time
WHERE user_id = 'b77a2222-2222-4222-8222-777777777777' AND channel = 'push' AND category = 'transactional';
SELECT is(private.notification_channels('b77a2222-2222-4222-8222-777777777777', 'meet_match'), '{}'::text[],
  'and somebody inside their quiet hours gets no Meet push');
SELECT is(private.notification_channels('b77a2222-2222-4222-8222-777777777777', 'job_status'), ARRAY['push'],
  'while an urgent errands push still goes through them, as before');
INSERT INTO public.notification_preferences (user_id, channel, category, enabled)
VALUES ('b77a2222-2222-4222-8222-777777777777', 'push', 'social', true);
SELECT is(private.notification_channels('b77a2222-2222-4222-8222-777777777777', 'meet_like'), ARRAY['push'],
  'a social row of its own, when the app writes one, decides instead');

SELECT throws_ok($$SELECT private.meet_notify('b77a4444-4444-4444-8444-777777777777', 'meet_like',
                     'notification.meet.like.title', 'notification.meet.like.body',
                     '{"first_name": "Ada"}', '/meet/likes', NULL, NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a Meet notification carries ids only: a name is refused');
SELECT throws_ok($$SELECT private.meet_notify('b77a4444-4444-4444-8444-777777777777', 'job_status',
                     't.k', 'b.k', '{}', NULL, NULL, NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'and only Meet kinds go through it');
SELECT is((SELECT count(*)::int FROM generate_series(1, 6) i
           WHERE private.meet_notify('b77a4444-4444-4444-8444-777777777777', 'meet_match',
                   'notification.meet.match.title', 'notification.meet.match.body',
                   jsonb_build_object('match_id', gen_random_uuid()), '/meet/matches', NULL, NULL) IS NOT NULL), 6,
  'six social notifications in an hour are written');
SELECT ok(private.meet_notify('b77a4444-4444-4444-8444-777777777777', 'meet_match',
            'notification.meet.match.title', 'notification.meet.match.body', '{}', '/meet/matches', NULL, NULL) IS NOT NULL,
  'a seventh social notification in the hour is still written');
SELECT ok((SELECT NOT (o.payload -> 'channels' ? 'push') FROM private.outbox o
               WHERE o.aggregate = 'user' AND o.aggregate_id = 'b77a4444-4444-4444-8444-777777777777'
                 AND o.event_type = 'notification.created' ORDER BY o.id DESC LIMIT 1)
          AND (SELECT count(*) = 6 FROM private.outbox o
               WHERE o.aggregate = 'user' AND o.aggregate_id = 'b77a4444-4444-4444-8444-777777777777'
                 AND o.payload -> 'channels' ? 'push'),
  'but without its push (meet.notify.max_social_per_hour), the first six with theirs');
SELECT ok(private.meet_notify('b77a4444-4444-4444-8444-777777777777', 'meet_like', 'notification.meet.like.title',
            'notification.meet.like.body', '{}', '/meet/likes', 'like', interval '3 hours') IS NOT NULL
          AND private.meet_notify('b77a4444-4444-4444-8444-777777777777', 'meet_like', 'notification.meet.like.title',
            'notification.meet.like.body', '{}', '/meet/likes', 'like', interval '3 hours') IS NULL,
  'a second like inside the window is coalesced away');

-- ---------------------------------------------------------------------------
-- Erasure and retention.
-- ---------------------------------------------------------------------------
SELECT private.meet_erase_profile('b7711111-1111-4111-8111-777777777777');
SELECT ok(NOT EXISTS (SELECT 1 FROM public.meet_daily_sets WHERE user_id = 'b7711111-1111-4111-8111-777777777777')
          AND NOT EXISTS (SELECT 1 FROM public.meet_swipes WHERE from_profile_id = pg_temp.id('a') OR to_profile_id = pg_temp.id('a'))
          AND NOT EXISTS (SELECT 1 FROM public.meet_matches WHERE pg_temp.id('a') IN (profile_low, profile_high))
          AND EXISTS (SELECT 1 FROM public.meet_daily_counters WHERE user_id = 'b7711111-1111-4111-8111-777777777777'),
  'deleting the profile removes its sets, swipes and matches, and keeps today''s counters so a new profile does not reset them');
INSERT INTO public.meet_daily_sets (user_id, set_date, candidates)
VALUES ('b7722222-2222-4222-8222-777777777777', current_date - 30, '{}');
SELECT cmp_ok((private.meet_daily_maintenance() ->> 'daily_sets')::int, '>=', 1,
  'the daily job purges sets past meet.retention.daily_set_days');
SELECT ok(NOT EXISTS (SELECT 1 FROM public.meet_daily_sets WHERE set_date = current_date - 30),
  'and the old set is gone');
SELECT CASE WHEN to_regclass('cron.job') IS NULL THEN skip('pg_cron is not installed here', 1)
  ELSE results_eq(
    $$SELECT count(*)::int FROM cron.job WHERE jobname IN ('meet-sweeps', 'meet-daily')$$,
    $$VALUES (2)$$, 'meet-sweeps and meet-daily are scheduled')
  END;

SELECT * FROM finish();
ROLLBACK;
