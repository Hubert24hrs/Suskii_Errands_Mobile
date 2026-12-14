-- Meet v5 M1-PR7 (20261126120600): statuses, icebreaker games and the daily question (design
-- §3.2.6, §4.2 Statuses and Games, §8.2, §8.3; D8, D13, D14; OD-48).
--
-- What has to hold: a status reaches its poster's live matches, and its admirers only when the
-- poster chose that audience, and nobody else: never a stranger, never somebody the poster passed,
-- never across a block or a hold; a photo status needs verification and a person's review (built
-- in M1-PR9 and followed through in 81); profile-text screening applies and a refusal writes nothing; the poster
-- sees a count of viewers and names only the ones they already know; an ended status is expired
-- by the sweep and its files are queued for erasure. A game round's answers stay hidden until both
-- members have answered; the daily question shows a match's answer only after the caller's own.
-- No money: nothing here can cost anything. Reports and moderation reach both new subjects.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(147);

INSERT INTO auth.users (id, phone) VALUES
  ('b7911111-1111-4111-8111-797979797979', '2348000007901'),   -- A: posts statuses
  ('b7922222-2222-4222-8222-797979797979', '2348000007902'),   -- B: A's match
  ('b7933333-3333-4333-8333-797979797979', '2348000007903'),   -- C: likes A (an admirer)
  ('b7944444-4444-4444-8444-797979797979', '2348000007904'),   -- D: likes A, whom A passed
  ('b7955555-5555-4555-8555-797979797979', '2348000007905'),   -- E: a stranger
  ('b7966666-6666-4666-8666-797979797979', '2348000007906'),   -- G: sent A a super interest
  ('b7977777-7777-4777-8777-797979797979', '2348000007907'),   -- K: A's match, then blocks A
  ('b7988888-8888-4888-8888-797979797979', '2348000007908'),   -- P: games
  ('b7999999-9999-4999-8999-797979797979', '2348000007909'),   -- Q: P's match
  ('b79aaaaa-aaaa-4aaa-8aaa-797979797979', '2348000007910'),   -- R: in no conversation with P
  ('b79bbbbb-bbbb-4bbb-8bbb-797979797979', '2348000007911'),   -- T: a game, then a block
  ('b79ccccc-cccc-4ccc-8ccc-797979797979', '2348000007912');   -- U: T's match
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b79%-797979797979';
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b79%-797979797979';

CREATE FUNCTION pg_temp.act(p_user text)
RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

-- An eligible member with an active, discoverable profile, one approved photo, and activity today.
CREATE FUNCTION pg_temp.member(p_user uuid, p_name text, p_lat double precision,
                               p_lng double precision, p_birth date)
RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', p_birth, 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash,
                                    area_point, area_set_at, area_city_code, last_active_on)
  VALUES (p_user, 'NG', p_name, v_cell,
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

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
-- Read from a copy, so it works under the authenticated role too.
CREATE TEMP TABLE uids (name text PRIMARY KEY, user_id text);
GRANT ALL ON uids TO authenticated;
CREATE FUNCTION pg_temp.uid(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT user_id FROM uids WHERE name = p_name;
$fn$;
-- A live match between two members and the conversation it opens.
CREATE FUNCTION pg_temp.pair(p_x text, p_y text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_match uuid;
BEGIN
  INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
  VALUES (least(pg_temp.id(p_x), pg_temp.id(p_y)), greatest(pg_temp.id(p_x), pg_temp.id(p_y)),
          'mutual_like', now() + interval '24 hours')
  RETURNING id INTO v_match;
  RETURN private.meet_open_conversation(v_match);
END $fn$;
-- Whose statuses one person's ring shows, other than their own: `name:count`.
CREATE FUNCTION pg_temp.ring(p_who text) RETURNS text[] LANGUAGE plpgsql AS $fn$
DECLARE
  v_out text[];
BEGIN
  PERFORM pg_temp.act(pg_temp.uid(p_who));
  SELECT coalesce(array_agg((r.profile ->> 'first_name') || ':' || jsonb_array_length(r.statuses)
                            ORDER BY r.profile ->> 'first_name'), '{}')
  INTO v_out
  FROM public.meet_status_ring() r WHERE NOT r.is_me;
  RETURN v_out;
END $fn$;
CREATE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  EXECUTE p_sql;
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;

INSERT INTO ids VALUES
  ('a', pg_temp.member('b7911111-1111-4111-8111-797979797979', 'Ada', 6.4300, 3.4200, '1995-02-02')),
  ('b', pg_temp.member('b7922222-2222-4222-8222-797979797979', 'Bayo', 6.4281, 3.4219, '1994-01-15')),
  ('c', pg_temp.member('b7933333-3333-4333-8333-797979797979', 'Chidi', 6.4400, 3.4300, '1993-07-07')),
  ('d', pg_temp.member('b7944444-4444-4444-8444-797979797979', 'Dele', 6.4500, 3.4200, '1992-03-03')),
  ('e', pg_temp.member('b7955555-5555-4555-8555-797979797979', 'Ese', 6.4350, 3.4250, '1996-06-06')),
  ('g', pg_temp.member('b7966666-6666-4666-8666-797979797979', 'Gbenga', 6.4330, 3.4230, '1996-08-08')),
  ('k', pg_temp.member('b7977777-7777-4777-8777-797979797979', 'Kemi', 6.4340, 3.4240, '1991-09-09')),
  ('p', pg_temp.member('b7988888-8888-4888-8888-797979797979', 'Peju', 6.4360, 3.4260, '1992-12-12')),
  ('q', pg_temp.member('b7999999-9999-4999-8999-797979797979', 'Qudus', 6.4290, 3.4210, '1993-03-03')),
  ('r', pg_temp.member('b79aaaaa-aaaa-4aaa-8aaa-797979797979', 'Remi', 6.4295, 3.4215, '1994-06-06')),
  ('t', pg_temp.member('b79bbbbb-bbbb-4bbb-8bbb-797979797979', 'Tayo', 6.4315, 3.4215, '1993-05-05')),
  ('u', pg_temp.member('b79ccccc-cccc-4ccc-8ccc-797979797979', 'Uche', 6.4305, 3.4205, '1992-02-02'));

INSERT INTO uids SELECT i.name, mp.user_id::text FROM ids i JOIN public.meet_profiles mp ON mp.id = i.id;

-- The relationships statuses are decided by.
INSERT INTO ids VALUES ('conv_ab', pg_temp.pair('a', 'b')), ('conv_ak', pg_temp.pair('a', 'k')),
                       ('conv_pq', pg_temp.pair('p', 'q')), ('conv_tu', pg_temp.pair('t', 'u'));
INSERT INTO public.meet_swipes (from_profile_id, to_profile_id, action, like_kind, source) VALUES
  (pg_temp.id('c'), pg_temp.id('a'), 'like', 'like', 'set'),
  (pg_temp.id('d'), pg_temp.id('a'), 'like', 'like', 'set'),
  (pg_temp.id('g'), pg_temp.id('a'), 'like', 'super_interest', 'set');
INSERT INTO public.meet_swipes (from_profile_id, to_profile_id, action, like_kind, pass_until, source)
VALUES (pg_temp.id('a'), pg_temp.id('d'), 'pass', NULL, now() + interval '30 days', 'set');

-- ---------------------------------------------------------------------------
-- Structure.
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT coalesce(array_agg(t || ':' || r || ':' || p ORDER BY t || ':' || r || ':' || p), '{}')
   FROM unnest(ARRAY['meet_statuses', 'meet_status_views', 'meet_games', 'meet_game_prompts',
                     'meet_game_rounds', 'meet_game_answers', 'meet_daily_questions',
                     'meet_daily_question_answers']) t,
        unnest(ARRAY['anon', 'authenticated', 'service_role']) r,
        unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p
   WHERE has_table_privilege(r, 'public.' || t, p)),
  '{}'::text[], 'no client role, and not the service role, holds any privilege on the eight tables');
SELECT is(
  (SELECT count(*)::int FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relrowsecurity AND c.relforcerowsecurity
     AND c.relname IN ('meet_statuses', 'meet_status_views', 'meet_games', 'meet_game_prompts',
                       'meet_game_rounds', 'meet_game_answers', 'meet_daily_questions',
                       'meet_daily_question_answers')), 8,
  'all eight force row level security');
SELECT is(
  (SELECT coalesce(array_agg(p.proname::text ORDER BY p.proname::text), '{}') FROM pg_proc p
   JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.prosrc ~ 'meet_not_built'
     AND p.proname IN ('meet_post_status', 'meet_delete_status', 'meet_status_ring',
                       'meet_view_status', 'meet_status_viewers', 'meet_game_catalogue',
                       'meet_start_game', 'meet_answer_game', 'meet_get_round',
                       'meet_daily_question', 'meet_answer_daily_question')),
  '{}'::text[], 'the eleven status and game functions are built');
SELECT is(
  (SELECT coalesce(array_agg(x.prompt_key ORDER BY x.prompt_key), '{}')
   FROM (SELECT gp.prompt_key FROM public.meet_game_prompts gp
         GROUP BY gp.prompt_key
         HAVING count(*) <> 2 OR count(DISTINCT gp.game_key) <> 1
             OR count(DISTINCT gp.locale) <> 2
             OR count(DISTINCT coalesce(jsonb_array_length(gp.options), 0)) <> 1) x),
  '{}'::text[], 'every curated prompt exists in en and pcm, in one game, with options that line up');
SELECT is(
  (SELECT coalesce(array_agg(g.key ORDER BY g.key), '{}') FROM public.meet_games g
   WHERE (SELECT count(DISTINCT gp.prompt_key) FROM public.meet_game_prompts gp
          WHERE gp.game_key = g.key AND gp.active) < 6),
  '{}'::text[], 'each game has at least six curated questions');
SELECT is(
  (SELECT coalesce(array_agg(gp.prompt_key || '/' || gp.locale || ': ' || x.t ORDER BY 1), '{}')
   FROM public.meet_game_prompts gp,
        LATERAL (SELECT gp.prompt AS t
                 UNION ALL SELECT jsonb_array_elements_text(coalesce(gp.options, '[]'::jsonb))) x
   WHERE private.meet_screen_text(x.t, 'NG', 'status') ->> 'action' <> 'allow'
      OR private.moderate_text(x.t, 'NG') ->> 'action' <> 'allow'),
  '{}'::text[], 'every prompt and option passes the Meet filter and the errands rules untouched');
SELECT is(
  (SELECT count(*)::int FROM public.meet_game_prompts gp
   WHERE gp.game_key = 'daily_question' AND gp.options IS NULL), 0,
  'the daily question is choice only: no free text reaches a card');
SELECT throws_ok(
  $$INSERT INTO public.meet_game_rounds (conversation_id, game_key, prompt_key, started_by_profile,
      expires_at, cost_cowries)
    VALUES (pg_temp.id('conv_pq'), 'this_or_that', 'tot_tea_coffee', pg_temp.id('p'),
            now() + interval '1 day', 10)$$,
  '23514', NULL, 'no money in M1: a round cannot cost anything');
SELECT is(
  (SELECT count(*)::int FROM public.meet_text_rules r
   WHERE r.category = 'underage' AND r.action = 'hold'
     AND NOT (r.surfaces @> ARRAY['status', 'game_answer'])), 0,
  'the underage hold rules reach statuses and game answers too');

-- ---------------------------------------------------------------------------
-- Posting a status.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000001', 'text', 'Hello all',
    'g1', NULL, NULL, 'matches')$$, 'P0001', 'ERR_FEATURE_UNAVAILABLE',
  'with meet.statuses off, nobody posts');
RESET ROLE;
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.statuses' AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000002', 'text', 'Hello all',
    NULL, NULL, NULL, 'matches')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'a text status needs a background');
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000003', 'text', repeat('a', 201),
    'g1', NULL, NULL, 'matches')$$, '22023', 'ERR_INVALID_ARGUMENT', 'and at most 200 characters');
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000004', 'text', 'Hello all',
    'g1', NULL, NULL, 'everyone')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'there is no audience beyond matches and admirers: no feed (D13)');
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000005', 'photo', NULL, NULL,
    'b7911111-1111-4111-8111-797979797979/11111111-1111-4111-8111-111111111111.jpg',
    'b7911111-1111-4111-8111-797979797979/22222222-2222-4222-8222-222222222222.jpg', 'matches')$$,
  'P0001', 'ERR_MEET_VERIFICATION_REQUIRED', 'a photo status needs a photo-verified profile (D13)');
RESET ROLE;
UPDATE public.meet_profiles SET photo_verified_at = now() WHERE id = pg_temp.id('a');
UPDATE public.remote_config SET value = 'false'
WHERE key = 'meet.status.photo_requires_verified' AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000006', 'photo', NULL, NULL,
    'b7911111-1111-4111-8111-797979797979/11111111-1111-4111-8111-111111111111.jpg',
    'b7911111-1111-4111-8111-797979797979/22222222-2222-4222-8222-222222222222.jpg', 'matches')$$,
  'P0001', 'ERR_UPLOAD_NOT_FOUND',
  'verified, it needs its two inbox files (M1-PR9 built photo statuses; 81 follows one through review)');
RESET ROLE;
UPDATE public.meet_profiles SET photo_verified_at = NULL WHERE id = pg_temp.id('a');
UPDATE public.remote_config SET value = 'true'
WHERE key = 'meet.status.photo_requires_verified' AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000007', 'photo', NULL, NULL,
    'b7911111-1111-4111-8111-797979797979/11111111-1111-4111-8111-111111111111.jpg',
    'b7911111-1111-4111-8111-797979797979/22222222-2222-4222-8222-222222222222.jpg', 'matches')$$,
  'P0001', 'ERR_MEET_VERIFICATION_REQUIRED',
  'and the config switch cannot take the verification requirement away');
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000008', 'text',
    'call me on 0803 123 4567', 'g1', NULL, NULL, 'matches')$$, 'P0001',
  'ERR_MEET_CONTACT_NOT_ALLOWED', 'a phone number in a status is refused');
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000009', 'text',
    'send me money', 'g2', NULL, NULL, 'matches')$$, 'P0001',
  'ERR_MEET_SOLICITATION_NOT_ALLOWED', 'so is asking for money');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.meet_statuses), 0, 'and neither left a status');
SELECT is((SELECT count(*)::int FROM public.meet_safety_events
           WHERE user_id = 'b7911111-1111-4111-8111-797979797979'), 0,
  'nor a strike: profile text is refused, not punished (§8.2)');
SELECT is((SELECT coalesce(sum(statuses_posted), 0)::int FROM public.meet_daily_counters
           WHERE user_id = 'b7911111-1111-4111-8111-797979797979'), 0,
  'nor used the allowance');

SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
CREATE TEMP TABLE posted AS
SELECT public.meet_post_status('key-79-status-0000010', 'text', 'Sunday jollof is the best jollof',
  'g3', NULL, NULL, 'matches_and_admirers') AS r;
RESET ROLE;
INSERT INTO ids SELECT 'status_1', (r ->> 'status_id')::uuid FROM posted;
SELECT is((SELECT r ->> 'state' FROM posted), 'live', 'a clean text status goes live at once');
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT is(public.meet_post_status('key-79-status-0000010', 'text', 'Sunday jollof is the best jollof',
  'g3', NULL, NULL, 'matches_and_admirers') ->> 'status_id', pg_temp.id('status_1')::text,
  'a replay with the same key returns the same status');
INSERT INTO ids SELECT 'status_2', (public.meet_post_status('key-79-status-0000011', 'text',
  'Only for my matches', 'g4', NULL, NULL, NULL) ->> 'status_id')::uuid;
RESET ROLE;
SELECT is((SELECT audience FROM public.meet_statuses WHERE id = pg_temp.id('status_2')), 'matches',
  'the audience defaults to matches');
SELECT ok((SELECT expires_at BETWEEN now() + interval '23 hours 59 minutes' AND now() + interval '24 hours 1 minute'
           FROM public.meet_statuses WHERE id = pg_temp.id('status_1')),
  'and a status lives meet.status.ttl_hours (24)');

-- ---------------------------------------------------------------------------
-- The audience (D13): matches, admirers when chosen, nobody else.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.ring('b'), ARRAY['Ada:2'], 'A''s match sees both statuses');
SELECT is(pg_temp.ring('c'), ARRAY['Ada:1'],
  'an admirer sees only the one shared with admirers');
SELECT is(pg_temp.ring('g'), ARRAY['Ada:1'], 'so does a super-interest sender, an admirer too');
SELECT is(pg_temp.ring('d'), '{}'::text[], 'somebody A passed sees nothing, though they like A');
SELECT is(pg_temp.ring('e'), '{}'::text[], 'a stranger sees nothing: there is no feed');
SELECT pg_temp.act(pg_temp.uid('a'));
SELECT is((SELECT count(*)::int FROM public.meet_status_ring() WHERE is_me), 1,
  'the poster sees their own first');
SELECT is((SELECT jsonb_array_length(statuses) FROM public.meet_status_ring() WHERE is_me), 2,
  'both of them');
SELECT ok((SELECT bool_and(s ? 'view_count' AND s ? 'state' AND s ? 'audience')
           FROM public.meet_status_ring() r, jsonb_array_elements(r.statuses) s WHERE r.is_me),
  'with their state, audience and a view count');
RESET ROLE;
SELECT pg_temp.act(pg_temp.uid('b'));
SET LOCAL ROLE authenticated;
SELECT ok((SELECT bool_and(NOT (s ? 'view_count') AND NOT (s ? 'audience'))
           FROM public.meet_status_ring() r, jsonb_array_elements(r.statuses) s),
  'a viewer is shown neither the count nor the audience of somebody else''s status');
RESET ROLE;

SELECT pg_temp.act(pg_temp.uid('e'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_view_status(%L)$$, pg_temp.id('status_1')), 'P0001',
  'ERR_MEET_STATUS_NOT_FOUND', 'a stranger naming the status id is told it does not exist');
SELECT pg_temp.act(pg_temp.uid('d'));
SELECT throws_ok(format($$SELECT public.meet_view_status(%L)$$, pg_temp.id('status_1')), 'P0001',
  'ERR_MEET_STATUS_NOT_FOUND', 'and so is somebody A passed');
SELECT pg_temp.act(pg_temp.uid('c'));
SELECT throws_ok(format($$SELECT public.meet_view_status(%L)$$, pg_temp.id('status_2')), 'P0001',
  'ERR_MEET_STATUS_NOT_FOUND', 'an admirer naming a matches-only status gets the same');
SELECT lives_ok(format($$SELECT public.meet_view_status(%L)$$, pg_temp.id('status_1')),
  'the admirer views the one shared with them');
SELECT lives_ok(format($$SELECT public.meet_view_status(%L)$$, pg_temp.id('status_1')),
  'twice is harmless');
SELECT pg_temp.act(pg_temp.uid('b'));
SELECT lives_ok(format($$SELECT public.meet_view_status(%L)$$, pg_temp.id('status_1')), 'B views');
SELECT pg_temp.act(pg_temp.uid('g'));
SELECT lives_ok(format($$SELECT public.meet_view_status(%L)$$, pg_temp.id('status_1')), 'G views');
SELECT pg_temp.act(pg_temp.uid('k'));
SELECT lives_ok(format($$SELECT public.meet_view_status(%L)$$, pg_temp.id('status_1')), 'K views');
SELECT pg_temp.act(pg_temp.uid('a'));
SELECT lives_ok(format($$SELECT public.meet_view_status(%L)$$, pg_temp.id('status_1')),
  'the poster opening their own records nothing');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.meet_status_views WHERE status_id = pg_temp.id('status_1')),
  4, 'four views, one per viewer, none for the poster');

SELECT pg_temp.act(pg_temp.uid('b'));
SET LOCAL ROLE authenticated;
SELECT is((SELECT s ->> 'seen' FROM public.meet_status_ring() r, jsonb_array_elements(r.statuses) s
           WHERE s ->> 'id' = pg_temp.id('status_1')::text), 'true',
  'B''s ring marks the status seen');
SELECT throws_ok(format($$SELECT * FROM public.meet_status_viewers(%L)$$, pg_temp.id('status_1')),
  'P0001', 'ERR_MEET_STATUS_NOT_FOUND', 'only the poster lists viewers');
SELECT pg_temp.act(pg_temp.uid('a'));
SELECT is((SELECT (s ->> 'view_count')::int FROM public.meet_status_ring() r,
                  jsonb_array_elements(r.statuses) s
           WHERE r.is_me AND s ->> 'id' = pg_temp.id('status_1')::text), 4,
  'the poster sees a count of four');
SELECT set_eq(
  format($$SELECT v ->> 'first_name' FROM public.meet_status_viewers(%L) v$$, pg_temp.id('status_1')),
  ARRAY['Bayo', 'Gbenga', 'Kemi'],
  'and by name only the viewers they already know: matches and the super-interest sender (D14)');
SELECT ok((SELECT bool_and(v ? 'viewed_at' AND v ? 'profile_id' AND NOT (v ? 'user_id'))
           FROM public.meet_status_viewers(pg_temp.id('status_1')) v),
  'each as a small card by profile id, never an account id');
RESET ROLE;

-- A block, a hold, a pass: each re-checked at read time.
SELECT pg_temp.act(pg_temp.uid('k'));
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.ring('k'), ARRAY['Ada:2'], 'K, a match, sees A''s statuses');
SELECT pg_temp.act(pg_temp.uid('k'));
SELECT lives_ok(format($$SELECT public.meet_block('key-79-block-k-a-00001', %L)$$, pg_temp.id('a')),
  'K blocks A');
SELECT is(pg_temp.ring('k'), '{}'::text[], 'and sees none of them');
SELECT pg_temp.act(pg_temp.uid('a'));
SELECT is((SELECT (s ->> 'view_count')::int FROM public.meet_status_ring() r,
                  jsonb_array_elements(r.statuses) s
           WHERE r.is_me AND s ->> 'id' = pg_temp.id('status_1')::text), 3,
  'and K''s view is forgotten: A no longer counts it');
SELECT set_eq(
  format($$SELECT v ->> 'first_name' FROM public.meet_status_viewers(%L) v$$, pg_temp.id('status_1')),
  ARRAY['Bayo', 'Gbenga'], 'nor lists them');
RESET ROLE;
UPDATE public.meet_profiles SET hold_reason = 'underage_report', hold_at = now() WHERE id = pg_temp.id('c');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.ring('c'), '{}'::text[],
  'a viewer on a discovery hold (a suspected minor) sees no statuses');
RESET ROLE;
UPDATE public.meet_profiles SET hold_reason = NULL, hold_at = NULL WHERE id = pg_temp.id('c');
INSERT INTO public.meet_swipes (from_profile_id, to_profile_id, action, like_kind, pass_until, source)
VALUES (pg_temp.id('a'), pg_temp.id('g'), 'pass', NULL, now() + interval '30 days', 'set');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.ring('g'), '{}'::text[], 'an admirer the poster passes stops seeing them');
RESET ROLE;
DELETE FROM public.meet_swipes WHERE from_profile_id = pg_temp.id('a') AND to_profile_id = pg_temp.id('g');

-- ---------------------------------------------------------------------------
-- A held status, a report, a decision.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'status_held', (public.meet_post_status('key-79-status-0000012', 'text',
  'Back to jss2 on Monday', 'g5', NULL, NULL, 'matches') ->> 'status_id')::uuid;
SELECT is((SELECT s ->> 'state' FROM public.meet_status_ring() r, jsonb_array_elements(r.statuses) s
           WHERE r.is_me AND s ->> 'id' = pg_temp.id('status_held')::text), 'pending_review',
  'text the underage rules hold waits for a person, and the poster sees that it waits');
RESET ROLE;
SELECT is((SELECT private.meet_case_priority(c.subject_kind, c.labels)::int
           FROM public.moderation_cases c
           WHERE c.subject_kind = 'meet_status' AND c.subject_id = pg_temp.id('status_held')::text
             AND c.status = 'open'), 1,
  'it opens a meet_status case at child-safety priority');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.ring('b'), ARRAY['Ada:2'], 'and nobody else sees it meanwhile');
RESET ROLE;
UPDATE public.moderation_cases SET status = 'overturned', reviewed_at = now()
WHERE subject_kind = 'meet_status' AND subject_id = pg_temp.id('status_held')::text;
SELECT is((SELECT state FROM public.meet_statuses WHERE id = pg_temp.id('status_held')), 'live',
  'overturned, it goes live');

SELECT pg_temp.act(pg_temp.uid('e'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_report('key-79-report-e-00001', 'meet_status', %L,
    'harassment', NULL, false)$$, pg_temp.id('status_1')), 'P0001', 'ERR_MEET_PROFILE_NOT_FOUND',
  'a status is reportable only by somebody in its audience: no oracle');
SELECT pg_temp.act(pg_temp.uid('b'));
INSERT INTO ids SELECT 'report_status', (public.meet_report('key-79-report-b-00001', 'meet_status',
  pg_temp.id('status_1')::text, 'harassment', NULL, false) ->> 'report_id')::uuid;
RESET ROLE;
SELECT is((SELECT ev.snapshot ->> 'body' FROM public.meet_report_evidence ev
           WHERE ev.report_id = pg_temp.id('report_status')),
  'Sunday jollof is the best jollof', 'the report keeps a copy of the text');
SELECT ok((SELECT r.case_id IS NOT NULL FROM public.meet_reports r WHERE r.id = pg_temp.id('report_status'))
          AND EXISTS (SELECT 1 FROM public.moderation_cases c
                      WHERE c.subject_kind = 'meet_status'
                        AND c.subject_id = pg_temp.id('status_1')::text AND c.status = 'open'),
  'and opens a meet_status case');
SELECT is(private.meet_case_content('meet_status', pg_temp.id('status_1')::text) ->> 'text',
  'Sunday jollof is the best jollof', 'which a moderator reads');
UPDATE public.moderation_cases SET status = 'upheld', reviewed_at = now()
WHERE subject_kind = 'meet_status' AND subject_id = pg_temp.id('status_1')::text AND status = 'open';
SELECT is((SELECT state FROM public.meet_statuses WHERE id = pg_temp.id('status_1')), 'removed',
  'upheld, the status comes down');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.ring('c'), '{}'::text[], 'and the admirer no longer sees it');
RESET ROLE;

-- Deleting one's own.
SELECT pg_temp.act(pg_temp.uid('b'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_delete_status('key-79-delete-b-00001', %L)$$,
    pg_temp.id('status_2')), 'P0001', 'ERR_MEET_STATUS_NOT_FOUND',
  'nobody deletes somebody else''s status');
SELECT pg_temp.act(pg_temp.uid('a'));
SELECT lives_ok(format($$SELECT public.meet_delete_status('key-79-delete-a-00001', %L)$$,
    pg_temp.id('status_2')), 'the poster deletes their own');
RESET ROLE;
SELECT is((SELECT state FROM public.meet_statuses WHERE id = pg_temp.id('status_2')), 'removed',
  'and it is down at once');

-- The day's allowance and the restriction.
UPDATE public.remote_config SET value = '3' WHERE key = 'meet.status.max_per_day' AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000013', 'text', 'One more',
    'g1', NULL, NULL, 'matches')$$, 'P0001', 'ERR_MEET_STATUS_LIMIT',
  'three a day: deleting one does not give it back');
RESET ROLE;
UPDATE public.remote_config SET value = '10' WHERE key = 'meet.status.max_per_day' AND country_code IS NULL;
INSERT INTO public.meet_restrictions (user_id, scope, source, reason_code, starts_at, ends_at)
VALUES ('b7911111-1111-4111-8111-797979797979', 'statuses', 'moderator', 'other', now(),
        now() + interval '1 day');
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000014', 'text', 'One more',
    'g1', NULL, NULL, 'matches')$$, 'P0001', 'ERR_MEET_RESTRICTED',
  'a statuses restriction holds posting back');
RESET ROLE;
DELETE FROM public.meet_restrictions WHERE user_id = 'b7911111-1111-4111-8111-797979797979';
UPDATE public.remote_config SET value = '"silver"' WHERE key = 'meet.status.post_min_card' AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_post_status('key-79-status-0000015', 'text', 'One more',
    'g1', NULL, NULL, 'matches')$$, 'P0001', 'ERR_MEET_CARD_REQUIRED',
  'with post_min_card above member (OD-48, once VIP exists), a member cannot post');
RESET ROLE;
UPDATE public.remote_config SET value = '"member"' WHERE key = 'meet.status.post_min_card' AND country_code IS NULL;

-- ---------------------------------------------------------------------------
-- Expiry erases media.
-- ---------------------------------------------------------------------------
INSERT INTO ids VALUES ('status_photo', gen_random_uuid());
INSERT INTO public.meet_statuses (id, profile_id, kind, media_path, thumb_path, audience, state,
                                  created_at, expires_at)
VALUES (pg_temp.id('status_photo'), pg_temp.id('a'), 'photo',
        pg_temp.id('a') || '/s/' || pg_temp.id('status_photo') || '.jpg',
        pg_temp.id('a') || '/s/' || '33333333-3333-4333-8333-333333333333.jpg', 'matches', 'live',
        now() - interval '25 hours', now() - interval '1 hour');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.ring('b'), ARRAY['Ada:1'],
  'a status past its time is not shown, even before the sweep');
RESET ROLE;
SELECT ok(private.meet_sweeps() ->> 'expired_statuses' >= '1', 'meet-sweeps expires it');
SELECT is((SELECT state FROM public.meet_statuses WHERE id = pg_temp.id('status_photo')), 'expired',
  'its state is expired');
SELECT set_eq(
  format($$SELECT o.payload ->> 'path' FROM private.outbox o
           WHERE o.aggregate = 'storage' AND o.event_type = 'storage.erase_object'
             AND o.aggregate_id = %L AND o.payload ->> 'bucket' = 'meet-media'
             AND o.payload ->> 'path' LIKE '%%/s/%%'$$, pg_temp.id('a')),
  ARRAY[pg_temp.id('a') || '/s/' || pg_temp.id('status_photo') || '.jpg',
        pg_temp.id('a') || '/s/33333333-3333-4333-8333-333333333333.jpg'],
  'and both its files are queued for erasure (storage.erase_object)');
SELECT ok((SELECT bool_and(o.payload ->> 'path' ~ '^[0-9a-f-]{36}/(p|pt|s)/[0-9a-f-]{36}\.(jpg|png|webp)$')
           FROM private.outbox o
           WHERE o.event_type = 'storage.erase_object' AND o.aggregate_id = pg_temp.id('a')::text),
  'each a path storage-worker''s allowlist accepts');
UPDATE public.meet_statuses SET created_at = now() - interval '4 days', expires_at = now() - interval '3 days'
WHERE id = pg_temp.id('status_photo');
SELECT ok((private.meet_daily_maintenance() ->> 'statuses')::int >= 1, 'the daily job purges ended statuses');
SELECT is((SELECT count(*)::int FROM public.meet_statuses WHERE id = pg_temp.id('status_photo')), 0,
  'a day after they end');
SELECT ok(EXISTS (SELECT 1 FROM public.meet_statuses WHERE id = pg_temp.id('status_1')),
  'one under no open case: the reported status, decided, stays until its own time');

-- ---------------------------------------------------------------------------
-- Games.
-- ---------------------------------------------------------------------------
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.games', 'meet.chat') AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('p'));
SET LOCAL ROLE authenticated;
SELECT set_eq($$SELECT key || ':' || available || ':' || free_rounds_left || ':' || cost
                FROM public.meet_game_catalogue()$$,
  ARRAY['this_or_that:true:5:0', 'compatibility_quiz:true:5:0', 'light_truth_or_dare:true:5:0'],
  'three games to start in a chat, all free, five rounds a day; the daily question is its own screen');
SELECT throws_ok(format($$SELECT public.meet_start_game('key-79-game-p-000001', %L, 'this_or_that', 10)$$,
    pg_temp.id('conv_pq')), '22023', 'ERR_INVALID_ARGUMENT', 'no price can be paid in M1');
SELECT throws_ok(format($$SELECT public.meet_start_game('key-79-game-p-000002', %L, 'daily_question')$$,
    pg_temp.id('conv_pq')), '22023', 'ERR_INVALID_ARGUMENT', 'the daily question is not a round');
SELECT throws_ok(format($$SELECT public.meet_start_game('key-79-game-p-000003', %L, 'spin_the_bottle')$$,
    pg_temp.id('conv_pq')), '22023', 'ERR_INVALID_ARGUMENT', 'and there is no other game');
SELECT pg_temp.act(pg_temp.uid('r'));
SELECT throws_ok(format($$SELECT public.meet_start_game('key-79-game-r-000001', %L, 'this_or_that')$$,
    pg_temp.id('conv_pq')), 'P0001', 'ERR_MEET_CONVERSATION_NOT_FOUND',
  'nobody outside the conversation starts one in it');
SELECT pg_temp.act(pg_temp.uid('p'));
CREATE TEMP TABLE started AS
SELECT public.meet_start_game('key-79-game-p-000004', pg_temp.id('conv_pq'), 'this_or_that') AS r;
RESET ROLE;
INSERT INTO ids SELECT 'round_1', (r ->> 'round_id')::uuid FROM started;
SELECT ok((SELECT jsonb_array_length(r -> 'options') = 2 AND r ->> 'prompt' IS NOT NULL FROM started),
  'P starts a this-or-that round: a curated prompt and two options');
SELECT is((SELECT m.kind || ':' || (m.payload ->> 'round_id') FROM public.meet_messages m
           WHERE m.conversation_id = pg_temp.id('conv_pq') ORDER BY m.id DESC LIMIT 1),
  'game:' || pg_temp.id('round_1'), 'it appears in the chat as a game message naming the round');
SELECT is((SELECT status FROM public.meet_matches m
           WHERE m.profile_low = least(pg_temp.id('p'), pg_temp.id('q'))
             AND m.profile_high = greatest(pg_temp.id('p'), pg_temp.id('q'))), 'pending',
  'a round is not a message: the match is not engaged by it');

SELECT pg_temp.act(pg_temp.uid('q'));
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_round(pg_temp.id('round_1')) - 'prompt' - 'options' - 'expires_at'
            - 'round_id' - 'conversation_id',
  '{"state": "waiting", "game_key": "this_or_that", "answers": null, "my_answer": null,
    "peer_answered": false, "started_by_me": false}'::jsonb,
  'Q sees the round waiting, nobody has answered');
SELECT pg_temp.act(pg_temp.uid('p'));
SELECT throws_ok(format($$SELECT public.meet_answer_game('key-79-ans-p-0000001', %L, '{"choice": 2}')$$,
    pg_temp.id('round_1')), '22023', 'ERR_INVALID_ARGUMENT', 'a choice outside the options is refused');
SELECT throws_ok(format($$SELECT public.meet_answer_game('key-79-ans-p-0000002', %L, '{"text": "tea"}')$$,
    pg_temp.id('round_1')), '22023', 'ERR_INVALID_ARGUMENT', 'and so is text where a choice is asked');
SELECT is(public.meet_answer_game('key-79-ans-p-0000003', pg_temp.id('round_1'), '{"choice": 0}'),
  '{"state": "waiting", "answers": null}'::jsonb, 'P answers; nothing is revealed');
SELECT throws_ok(format($$SELECT public.meet_answer_game('key-79-ans-p-0000004', %L, '{"choice": 1}')$$,
    pg_temp.id('round_1')), 'P0001', 'ERR_MEET_ROUND_CLOSED', 'an answer cannot be changed');
SELECT pg_temp.act(pg_temp.uid('q'));
SELECT is((public.meet_get_round(pg_temp.id('round_1')) ->> 'peer_answered'), 'true',
  'Q is told P has answered');
SELECT is((public.meet_get_round(pg_temp.id('round_1')) -> 'answers'), 'null'::jsonb,
  'and not what: answers stay hidden until both have answered');
SELECT pg_temp.act(pg_temp.uid('r'));
SELECT throws_ok(format($$SELECT public.meet_get_round(%L)$$, pg_temp.id('round_1')), 'P0001',
  'ERR_MEET_ROUND_NOT_FOUND', 'nobody else can read the round');
SELECT pg_temp.act(pg_temp.uid('q'));
CREATE TEMP TABLE revealed AS
SELECT public.meet_answer_game('key-79-ans-q-0000001', pg_temp.id('round_1'), '{"choice": 1}') AS r;
SELECT is((SELECT r ->> 'state' FROM revealed), 'revealed', 'Q answers and the round is revealed');
SELECT is((SELECT jsonb_agg(a -> 'choice' ORDER BY a ->> 'from_me') FROM revealed,
                  jsonb_array_elements(r -> 'answers') a),
  '[0, 1]'::jsonb, 'both answers, with who gave which');
SELECT pg_temp.act(pg_temp.uid('p'));
SELECT ok((SELECT bool_and(a ->> 'label' IS NOT NULL)
           FROM jsonb_array_elements(public.meet_get_round(pg_temp.id('round_1')) -> 'answers') a),
  'P reads them too, each with its label');
SELECT throws_ok(format($$SELECT public.meet_answer_game('key-79-ans-p-0000005', %L, '{"choice": 1}')$$,
    pg_temp.id('round_1')), 'P0001', 'ERR_MEET_ROUND_CLOSED', 'a revealed round takes no answer');
RESET ROLE;
SELECT ok(EXISTS (SELECT 1 FROM realtime.messages rm
                  WHERE rm.topic = 'meet:' || pg_temp.id('conv_pq')::text AND rm.event = 'meet.game'
                    AND rm.payload ->> 'round_id' = pg_temp.id('round_1')::text
                    AND rm.payload - 'round_id' - 'id' = '{}'::jsonb),
  'the channel is told by round id and nothing else');

-- English only since 2026-12-01 (ADR-0032): nobody's profile can hold Pidgin, so the Pidgin rows
-- are kept but never served, and Q reads the English question.
CREATE TEMP TABLE en_prompt AS
SELECT gp.prompt FROM public.meet_game_prompts gp JOIN public.meet_game_rounds r
  ON r.prompt_key = gp.prompt_key AND gp.locale = 'en' WHERE r.id = pg_temp.id('round_1');
GRANT SELECT ON en_prompt TO authenticated;
SELECT throws_ok($$UPDATE public.profiles SET language = 'pcm'
                   WHERE user_id = 'b7999999-9999-4999-8999-797979797979'$$,
  '22023', 'ERR_LANGUAGE_NOT_SUPPORTED', 'Pidgin is no longer a language a profile can hold');
SELECT pg_temp.act(pg_temp.uid('q'));
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_round(pg_temp.id('round_1')) ->> 'prompt', (SELECT prompt FROM en_prompt),
  'Q reads the question in English');
RESET ROLE;

-- Free text: screened, held text withheld, reports and decisions.
SELECT pg_temp.act(pg_temp.uid('p'));
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'round_2', (public.meet_start_game('key-79-game-p-000005', pg_temp.id('conv_pq'),
  'light_truth_or_dare') ->> 'round_id')::uuid;
SELECT throws_ok(format($$SELECT public.meet_answer_game('key-79-ans-p-0000006', %L,
    '{"text": "text me on 0803 123 4567"}')$$, pg_temp.id('round_2')), 'P0001',
  'ERR_MEET_CONTACT_NOT_ALLOWED', 'a number in an answer is refused');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.meet_game_answers WHERE round_id = pg_temp.id('round_2')), 0,
  'and nothing is written');
SELECT pg_temp.act(pg_temp.uid('p'));
SET LOCAL ROLE authenticated;
SELECT is(public.meet_answer_game('key-79-ans-p-0000007', pg_temp.id('round_2'),
  '{"text": "Egusi soup with pounded yam"}') ->> 'state', 'waiting', 'P answers in words');
SELECT pg_temp.act(pg_temp.uid('q'));
SELECT is(public.meet_answer_game('key-79-ans-q-0000002', pg_temp.id('round_2'),
  '{"text": "Indomie, after jss3 exams"}') ->> 'state', 'revealed',
  'Q''s answer is held by the underage rules, and still counts as an answer');
RESET ROLE;
INSERT INTO ids SELECT 'answer_q', a.id FROM public.meet_game_answers a
WHERE a.round_id = pg_temp.id('round_2') AND a.profile_id = pg_temp.id('q');
INSERT INTO ids SELECT 'answer_p', a.id FROM public.meet_game_answers a
WHERE a.round_id = pg_temp.id('round_2') AND a.profile_id = pg_temp.id('p');
SELECT ok(EXISTS (SELECT 1 FROM public.moderation_cases c
                  WHERE c.subject_kind = 'meet_game_answer'
                    AND c.subject_id = pg_temp.id('answer_q')::text AND c.status = 'open'
                    AND c.labels @> '[{"review": "hold"}]' AND NOT c.labels @> '[{"review": "text"}]'),
  'a meet_game_answer case opens, as a hold its author is never told about');
SELECT pg_temp.act(pg_temp.uid('p'));
SET LOCAL ROLE authenticated;
SELECT is((SELECT a ->> 'text' || '|' || (a ->> 'withheld')
           FROM jsonb_array_elements(public.meet_get_round(pg_temp.id('round_2')) -> 'answers') a
           WHERE NOT (a ->> 'from_me')::boolean), NULL,
  'P sees Q answered, with the held text withheld');
SELECT is((SELECT (a ->> 'withheld')::boolean
           FROM jsonb_array_elements(public.meet_get_round(pg_temp.id('round_2')) -> 'answers') a
           WHERE NOT (a ->> 'from_me')::boolean), true, 'marked withheld');
SELECT pg_temp.act(pg_temp.uid('q'));
SELECT is((SELECT a ->> 'text'
           FROM jsonb_array_elements(public.meet_get_round(pg_temp.id('round_2')) -> 'answers') a
           WHERE (a ->> 'from_me')::boolean), 'Indomie, after jss3 exams',
  'while Q reads their own as written');
RESET ROLE;
UPDATE public.moderation_cases SET status = 'overturned', reviewed_at = now()
WHERE subject_kind = 'meet_game_answer' AND subject_id = pg_temp.id('answer_q')::text;
SELECT is((SELECT moderation FROM public.meet_game_answers WHERE id = pg_temp.id('answer_q')), 'clean',
  'overturned, the hold is lifted');

SELECT pg_temp.act(pg_temp.uid('r'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_report('key-79-report-r-00001', 'meet_game_answer', %L,
    'harassment', NULL, false)$$, pg_temp.id('answer_p')), 'P0001', 'ERR_MEET_PROFILE_NOT_FOUND',
  'only the other member can report an answer');
SELECT pg_temp.act(pg_temp.uid('q'));
INSERT INTO ids SELECT 'report_answer', (public.meet_report('key-79-report-q-00001', 'meet_game_answer',
  pg_temp.id('answer_p')::text, 'harassment', NULL, false) ->> 'report_id')::uuid;
RESET ROLE;
SELECT is((SELECT ev.snapshot ->> 'text' FROM public.meet_report_evidence ev
           WHERE ev.report_id = pg_temp.id('report_answer')), 'Egusi soup with pounded yam',
  'Q reports P''s answer, and the report keeps a copy');
SELECT is(private.meet_case_content('meet_game_answer', pg_temp.id('answer_p')::text) ->> 'text',
  'Egusi soup with pounded yam', 'its case shows the moderator the answer');
UPDATE public.moderation_cases SET status = 'upheld', reviewed_at = now()
WHERE subject_kind = 'meet_game_answer' AND subject_id = pg_temp.id('answer_p')::text AND status = 'open';
SELECT is((SELECT moderation FROM public.meet_game_answers WHERE id = pg_temp.id('answer_p')), 'removed',
  'upheld, the answer is removed');
SELECT pg_temp.act(pg_temp.uid('q'));
SET LOCAL ROLE authenticated;
SELECT is((SELECT a ->> 'text'
           FROM jsonb_array_elements(public.meet_get_round(pg_temp.id('round_2')) -> 'answers') a
           WHERE NOT (a ->> 'from_me')::boolean), NULL, 'and Q no longer reads it');
RESET ROLE;

-- The day's free rounds, expiry, a block, a restriction.
UPDATE public.remote_config SET value = '2' WHERE key = 'meet.games.free_rounds_per_day' AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('p'));
SET LOCAL ROLE authenticated;
SELECT set_eq($$SELECT key || ':' || available || ':' || coalesce(locked_reason, '-')
                FROM public.meet_game_catalogue()$$,
  ARRAY['this_or_that:false:daily_limit', 'compatibility_quiz:false:daily_limit',
        'light_truth_or_dare:false:daily_limit'],
  'after the day''s free rounds the catalogue says so');
SELECT throws_ok(format($$SELECT public.meet_start_game('key-79-game-p-000006', %L, 'compatibility_quiz')$$,
    pg_temp.id('conv_pq')), 'P0001', 'ERR_MEET_DAILY_LIMIT', 'and a third round is refused');
SELECT pg_temp.act(pg_temp.uid('q'));
INSERT INTO ids SELECT 'round_3', (public.meet_start_game('key-79-game-q-000001', pg_temp.id('conv_pq'),
  'compatibility_quiz') ->> 'round_id')::uuid;
RESET ROLE;
SELECT ok((SELECT count(DISTINCT r.prompt_key) = count(*) FROM public.meet_game_rounds r
           WHERE r.conversation_id = pg_temp.id('conv_pq')),
  'the allowance is each person''s own, and no prompt repeats in a conversation while others are left');
UPDATE public.meet_game_rounds SET expires_at = now() - interval '1 minute'
WHERE id = pg_temp.id('round_3');
SELECT pg_temp.act(pg_temp.uid('p'));
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_round(pg_temp.id('round_3')) ->> 'state', 'expired',
  'a waiting round past its time reads expired before the sweep');
SELECT throws_ok(format($$SELECT public.meet_answer_game('key-79-ans-p-0000008', %L, '{"choice": 0}')$$,
    pg_temp.id('round_3')), 'P0001', 'ERR_MEET_ROUND_CLOSED', 'and takes no answer');
RESET ROLE;
SELECT ok((private.meet_sweeps() ->> 'expired_rounds')::int >= 1, 'meet-sweeps expires it');
SELECT is((SELECT state FROM public.meet_game_rounds WHERE id = pg_temp.id('round_3')), 'expired',
  'for good');

SELECT pg_temp.act(pg_temp.uid('t'));
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'round_tu', (public.meet_start_game('key-79-game-t-000001', pg_temp.id('conv_tu'),
  'this_or_that') ->> 'round_id')::uuid;
SELECT pg_temp.act(pg_temp.uid('u'));
SELECT lives_ok(format($$SELECT public.meet_block('key-79-block-u-t-00001', %L)$$, pg_temp.id('t')),
  'U blocks T');
RESET ROLE;
SELECT is((SELECT state FROM public.meet_game_rounds WHERE id = pg_temp.id('round_tu')), 'expired',
  'a block closes the conversation and its waiting round (transition 6)');
SELECT pg_temp.act(pg_temp.uid('t'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_get_round(%L)$$, pg_temp.id('round_tu')), 'P0001',
  'ERR_MEET_ROUND_NOT_FOUND', 'and the blocked member cannot read it');
RESET ROLE;
UPDATE public.remote_config SET value = '5' WHERE key = 'meet.games.free_rounds_per_day' AND country_code IS NULL;
INSERT INTO public.meet_restrictions (user_id, scope, source, reason_code, starts_at, ends_at)
VALUES ('b7999999-9999-4999-8999-797979797979', 'messages', 'auto_contact', 'other', now(),
        now() + interval '1 day');
SELECT pg_temp.act(pg_temp.uid('q'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_start_game('key-79-game-q-000002', %L, 'this_or_that')$$,
    pg_temp.id('conv_pq')), 'P0001', 'ERR_MEET_RESTRICTED',
  'somebody restricted from messaging cannot start a round either');
RESET ROLE;
-- An answer reaches the other member, so it passes a message's gates (review finding on PR #127).
SELECT pg_temp.act(pg_temp.uid('p'));
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'round_4', (public.meet_start_game('key-79-game-p-000007', pg_temp.id('conv_pq'),
  'light_truth_or_dare') ->> 'round_id')::uuid;
INSERT INTO ids SELECT 'round_5', (public.meet_start_game('key-79-game-p-000008', pg_temp.id('conv_pq'),
  'this_or_that') ->> 'round_id')::uuid;
SELECT pg_temp.act(pg_temp.uid('q'));
SELECT throws_ok(format($$SELECT public.meet_answer_game('key-79-ans-q-0000003', %L,
    '{"text": "restricted but talking freely"}')$$, pg_temp.id('round_4')), 'P0001',
  'ERR_MEET_RESTRICTED', 'nor answer one in words');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.meet_game_answers WHERE round_id = pg_temp.id('round_4')), 0,
  'and the refused answer is not written');
SELECT pg_temp.act(pg_temp.uid('q'));
SET LOCAL ROLE authenticated;
SELECT is(public.meet_answer_game('key-79-ans-q-0000004', pg_temp.id('round_5'), '{"choice": 1}')
            ->> 'state', 'waiting',
  'a choice is a curated label, so a messages restriction does not hold it back');
RESET ROLE;
DELETE FROM public.meet_restrictions WHERE user_id = 'b7999999-9999-4999-8999-797979797979';
UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.chat' AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('q'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_answer_game('key-79-ans-q-0000005', %L,
    '{"text": "Dancing at my cousin''s wedding"}')$$, pg_temp.id('round_4')), 'P0001',
  'ERR_FEATURE_UNAVAILABLE', 'with Meet chat switched off a round takes no answer');
RESET ROLE;
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.chat' AND country_code IS NULL;
CREATE TEMP TABLE pq_expiry AS
SELECT m.id, m.expires_at FROM public.meet_matches m
WHERE m.profile_low = least(pg_temp.id('p'), pg_temp.id('q'))
  AND m.profile_high = greatest(pg_temp.id('p'), pg_temp.id('q'));
UPDATE public.meet_matches m SET expires_at = now() - interval '1 minute'
FROM pq_expiry e WHERE m.id = e.id;
SELECT pg_temp.act(pg_temp.uid('q'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_answer_game('key-79-ans-q-0000006', %L,
    '{"text": "Dancing at my cousin''s wedding"}')$$, pg_temp.id('round_4')), 'P0001',
  'ERR_MEET_ROUND_CLOSED', 'nor on a pending match past its time that the sweep has not reached');
RESET ROLE;
UPDATE public.meet_matches m SET expires_at = e.expires_at FROM pq_expiry e WHERE m.id = e.id;
SELECT pg_temp.act(pg_temp.uid('q'));
SET LOCAL ROLE authenticated;
SELECT is(public.meet_answer_game('key-79-ans-q-0000007', pg_temp.id('round_4'),
    '{"text": "Dancing at my cousin''s wedding"}') ->> 'state', 'waiting',
  'with every gate open again the same answer is taken');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The daily question.
-- ---------------------------------------------------------------------------
UPDATE public.profiles SET language = 'en' WHERE user_id = 'b7999999-9999-4999-8999-797979797979';
SELECT pg_temp.act(pg_temp.uid('p'));
SET LOCAL ROLE authenticated;
CREATE TEMP TABLE dq_p AS SELECT public.meet_daily_question() AS r;
SELECT ok((SELECT r ->> 'prompt' IS NOT NULL AND jsonb_array_length(r -> 'options') >= 2
                  AND r -> 'my_answer' = 'null'::jsonb AND r -> 'match_answers' = '[]'::jsonb
           FROM dq_p), 'today''s question, unanswered, no match answers');
SELECT pg_temp.act(pg_temp.uid('q'));
SELECT is(public.meet_daily_question() ->> 'prompt', (SELECT r ->> 'prompt' FROM dq_p),
  'everybody in the country gets the same question');
SELECT throws_ok($$SELECT public.meet_answer_daily_question('key-79-dq-q-000001', '{"choice": 9}')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a choice outside the options is refused');
SELECT lives_ok($$SELECT public.meet_answer_daily_question('key-79-dq-q-000002', '{"choice": 0}')$$,
  'Q answers');
SELECT throws_ok($$SELECT public.meet_answer_daily_question('key-79-dq-q-000003', '{"choice": 1}')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'once: nobody reads their matches'' answers and then changes theirs');
SELECT pg_temp.act(pg_temp.uid('p'));
SELECT is(public.meet_daily_question() -> 'match_answers', '[]'::jsonb,
  'P, who has not answered, sees none of their matches'' answers');
SELECT is(public.meet_get_profile(pg_temp.id('q')) -> 'daily_answer', 'null'::jsonb,
  'nor Q''s on Q''s card');
SELECT lives_ok($$SELECT public.meet_answer_daily_question('key-79-dq-p-000001', '{"choice": 1}')$$,
  'P answers');
SELECT is((SELECT jsonb_agg((a -> 'profile' ->> 'first_name') || ':' || (a ->> 'choice'))
           FROM jsonb_array_elements(public.meet_daily_question() -> 'match_answers') a),
  '["Qudus:0"]'::jsonb, 'now P sees Q''s answer');
SELECT is(public.meet_get_profile(pg_temp.id('q')) -> 'daily_answer',
  jsonb_build_object('prompt', (SELECT r ->> 'prompt' FROM dq_p),
                     'answer', (SELECT r -> 'options' ->> 0 FROM dq_p)),
  'and on Q''s card, as {prompt, answer} (fixtures/meet/daily-set.json)');
SELECT pg_temp.act(pg_temp.uid('r'));
SELECT is(public.meet_daily_question() -> 'match_answers', '[]'::jsonb,
  'somebody who is not a match sees nobody''s answer');
RESET ROLE;
SELECT is(
  (SELECT count(*)::int FROM private.outbox o
   WHERE o.aggregate <> 'moderation' AND o.payload::text ~ 'Egusi|jollof|Indomie'),
  0, 'no status text or answer travels in a notification or storage event (a held answer''s case '
     'carries its own copy, as a held chat message''s does)');
SELECT private.meet_erase_profile('b7999999-9999-4999-8999-797979797979');
SELECT is((SELECT count(*)::int FROM public.meet_daily_question_answers
           WHERE user_id = 'b7999999-9999-4999-8999-797979797979'), 0,
  'deleting a Meet profile takes the daily answers with it');

SELECT * FROM finish();
ROLLBACK;
