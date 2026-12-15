-- Meet Explore (migration 20261206170000, ADR-0038): the spotlight of boosted members, the grid
-- ordered VIP, Gold, Premium, the tabs, presence, km, basics and moods, the Featured row, and the
-- member's daily cap that Gold lifts.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(43);

INSERT INTO auth.users (id, phone) VALUES
  ('b1111111-1111-4111-8111-111111111110', '2348000011101'),   -- A: a woman, seeks men
  ('b1122222-2222-4222-8222-111111111110', '2348000011102'),   -- B
  ('b1133333-3333-4333-8333-111111111110', '2348000011103'),   -- C
  ('b1144444-4444-4444-8444-111111111110', '2348000011104'),   -- D
  ('b1155555-5555-4555-8555-111111111110', '2348000011105');   -- E
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b11%-111111111110';
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.discovery', 'meet.nearby', 'meet.chat') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b11%-111111111110';

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.member(p_user uuid, p_name text, p_lat double precision,
                               p_lng double precision, p_birth date, p_gender text)
RETURNS uuid LANGUAGE plpgsql AS $fn$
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
CREATE FUNCTION pg_temp.outcome(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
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
CREATE FUNCTION pg_temp.uid(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT mp.user_id FROM public.meet_profiles mp WHERE mp.id = (SELECT id FROM ids WHERE name = p_name);
$fn$;
-- A tier held through the store, as the webhook would write it; `false` lapses it.
CREATE FUNCTION pg_temp.tier(p_name text, p_ent text, p_on boolean) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.meet_subscriptions (user_id, entitlement, gives_access)
  VALUES (pg_temp.uid(p_name), p_ent, p_on)
  ON CONFLICT (user_id, entitlement) DO UPDATE SET gives_access = EXCLUDED.gives_access;
$fn$;
CREATE TEMP TABLE got (name text PRIMARY KEY, val jsonb);
GRANT ALL ON got TO authenticated;

INSERT INTO ids VALUES
  ('a', pg_temp.member('b1111111-1111-4111-8111-111111111110', 'Ada', 6.4300, 3.4200, '1995-02-02', 'woman')),
  ('b', pg_temp.member('b1122222-2222-4222-8222-111111111110', 'Bayo', 6.4281, 3.4219, '1994-01-15', 'man')),
  ('c', pg_temp.member('b1133333-3333-4333-8333-111111111110', 'Chidi', 6.4400, 3.4300, '1993-07-07', 'man')),
  ('d', pg_temp.member('b1144444-4444-4444-8444-111111111110', 'Dele', 6.4500, 3.4200, '1992-03-03', 'man')),
  ('e', pg_temp.member('b1155555-5555-4555-8555-111111111110', 'Emeka', 6.4350, 3.4250, '1996-06-06', 'man'));
INSERT INTO public.meet_discovery_prefs (user_id, seeking, age_min, age_max)
VALUES ('b1111111-1111-4111-8111-111111111110', 'men', 18, 40);


-- B is VIP, C Gold, D Premium, E boosted; all men near A, who seeks men.
SELECT pg_temp.tier('b', 'vip', true);
SELECT pg_temp.tier('c', 'gold', true);
SELECT pg_temp.tier('d', 'premium', true);
INSERT INTO public.meet_boosts (profile_id, source, ends_at)
VALUES (pg_temp.id('e'), 'weekly_perk', now() + interval '30 minutes');

SELECT pg_temp.act('b1111111-1111-4111-8111-111111111110');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'ex', public.meet_explore();
RESET ROLE;
SELECT is((SELECT jsonb_path_query_array(val, '$.spotlight[*].profile_id') FROM got WHERE name = 'ex'),
  jsonb_build_array(pg_temp.id('e')), 'the boosted member is the spotlight');
SELECT is((SELECT jsonb_path_query_array(val, '$.items[*].profile_id') FROM got WHERE name = 'ex'),
  jsonb_build_array(pg_temp.id('b'), pg_temp.id('c'), pg_temp.id('d')),
  'below it VIP, then Gold, then Premium, and not the spotlight again');
SELECT ok((SELECT (val #>> '{items,0,km}')::int >= 1 FROM got WHERE name = 'ex'), 'cards say whole km, at least 1');
SELECT ok((SELECT val -> 'items' -> 0 ?& ARRAY['online', 'km', 'intent', 'tags', 'photos', 'area_label', 'vip']
           FROM got WHERE name = 'ex'), 'an Explore card carries what the grid shows');
SELECT is((SELECT val #>> '{areas,0,city_code}' FROM got WHERE name = 'ex'), 'lagos', 'and the areas for the headers');
SELECT ok(EXISTS (SELECT 1 FROM public.meet_presence WHERE user_id = pg_temp.uid('a')), 'calling records presence');
SELECT is((SELECT val #>> '{items,0,online}' FROM got WHERE name = 'ex'), 'false',
  'B has not been seen, so is not online');
SELECT ok(pg_temp.id('b') = ANY (SELECT unnest(nearby) FROM public.meet_daily_sets WHERE user_id = pg_temp.uid('a')),
  'what Explore showed joins today''s Nearby list');
SELECT pg_temp.act('b1111111-1111-4111-8111-111111111110');
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.meet_swipe('b1110000-0000-4000-8000-000000000001', %L, 'like')$$, pg_temp.id('c')),
  'so a like from the grid is an ordinary swipe');
SELECT is((SELECT count(*)::int FROM public.meet_featured()), 1, 'Chats features the one boosted member');
RESET ROLE;
-- Featured on its own, on a fresh day: who it shows can be liked from their profile.
DELETE FROM public.meet_daily_sets WHERE user_id = pg_temp.uid('a');
SELECT pg_temp.act('b1111111-1111-4111-8111-111111111110');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.meet_featured()), 1, 'Featured again, with no Explore today');
RESET ROLE;
SELECT ok(pg_temp.id('e') = ANY (SELECT unnest(nearby) FROM public.meet_daily_sets WHERE user_id = pg_temp.uid('a')),
  'whoever Featured shows joins today''s Nearby list');
SELECT pg_temp.act('b1111111-1111-4111-8111-111111111110');
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.meet_swipe('b1110000-0000-4000-8000-000000000002', %L, 'like')$$, pg_temp.id('e')),
  'so a like from a featured profile is an ordinary swipe');
RESET ROLE;

-- Presence makes B online.
INSERT INTO public.meet_presence (user_id, last_seen_at) VALUES (pg_temp.uid('b'), now());
SELECT pg_temp.act('b1111111-1111-4111-8111-111111111110');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_profile(pg_temp.id('b')) ->> 'online', 'true', 'seen a moment ago reads as online');
SELECT is((SELECT jsonb_path_query_array(public.meet_explore('online'), '$.items[*].profile_id')),
  jsonb_build_array(pg_temp.id('b')), 'the Online tab lists only those recently seen');
RESET ROLE;

-- Same goal.
UPDATE public.meet_profiles SET intent = 'love' WHERE id IN (pg_temp.id('a'), pg_temp.id('d'));
SELECT pg_temp.act('b1111111-1111-4111-8111-111111111110');
SET LOCAL ROLE authenticated;
SELECT is((SELECT jsonb_path_query_array(public.meet_explore('same_goal'), '$.items[*].profile_id')),
  jsonb_build_array(pg_temp.id('d')), 'Same goal is people who want what A wants');
SELECT throws_ok($$SELECT public.meet_explore('everyone')$$, '22023', 'ERR_INVALID_ARGUMENT', 'an unknown tab is refused');
RESET ROLE;

-- A member's daily cap; Gold lifts it.
UPDATE public.remote_config SET value = '0' WHERE key = 'meet.nearby.max_per_day' AND country_code IS NULL;
DELETE FROM public.meet_daily_sets WHERE user_id = pg_temp.uid('e');
DELETE FROM public.meet_daily_counters WHERE user_id = pg_temp.uid('e');
UPDATE public.meet_boosts SET ends_at = now() - interval '1 second', starts_at = now() - interval '1 hour';
SELECT pg_temp.act('b1155555-5555-4555-8555-111111111110');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'cap', public.meet_explore();
RESET ROLE;
SELECT is((SELECT jsonb_array_length(val -> 'items') FROM got WHERE name = 'cap'), 0, 'with no room left a member sees nobody new');
SELECT ok((SELECT val ->> 'refreshes_at' IS NOT NULL FROM got WHERE name = 'cap'), 'and is told when it refreshes');
SELECT pg_temp.tier('e', 'gold', true);
SELECT pg_temp.act('b1155555-5555-4555-8555-111111111110');
SET LOCAL ROLE authenticated;
SELECT ok(jsonb_array_length(public.meet_explore() -> 'items') > 0, 'Gold browses without the cap');
RESET ROLE;

-- Basics and moods.
SELECT pg_temp.act('b1144444-4444-4444-8444-111111111110');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_set_basics('{"ethnicity": "black_african"}')$$, 'P0001', 'ERR_CONSENT_REQUIRED',
  'ethnicity needs the sensitive-data consent');
SELECT is(public.meet_set_basics('{"height_cm": 180, "zodiac": "leo", "languages": ["en", "yo"], "ethnicity": "black_african"}', true),
  '{"height_cm": 180, "zodiac": "leo", "ethnicity": "black_african"}'::jsonb, 'with it, the basics are saved');
SELECT throws_ok($$SELECT public.meet_set_basics('{"smoking": "always"}')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'a value outside the list is refused');
SELECT throws_ok($$SELECT public.meet_set_basics('{"phone": "0803"}')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'and so is a field that is not a basic');
SELECT throws_ok($$SELECT public.meet_set_mood('furious')$$, '22023', 'ERR_INVALID_ARGUMENT', 'a mood not in the list is refused');
SELECT is(public.meet_set_mood('vibing') ->> 'mood', 'vibing', 'D sets a mood');
RESET ROLE;
UPDATE public.meet_profiles SET zodiac = 'aries' WHERE id = pg_temp.id('a');
SELECT pg_temp.act('b1111111-1111-4111-8111-111111111110');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'd_full', public.meet_get_profile(pg_temp.id('d'));
RESET ROLE;
SELECT is((SELECT val -> 'languages' FROM got WHERE name = 'd_full'), '["en", "yo"]'::jsonb, 'the profile lists languages');
SELECT is((SELECT val ->> 'zodiac' || '+' || (val ->> 'viewer_zodiac') FROM got WHERE name = 'd_full'), 'leo+aries',
  'and both star signs, for the compatibility card');
SELECT is((SELECT val ->> 'mood' FROM got WHERE name = 'd_full'), 'vibing', 'and today''s mood');
-- One's own profile: the basics come back, and nothing is counted.
CREATE TEMP TABLE d_views AS
SELECT coalesce(sum(views), 0)::int AS n FROM public.meet_profile_view_counts WHERE profile_id = pg_temp.id('d');
SELECT pg_temp.act('b1144444-4444-4444-8444-111111111110');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'd_own', public.meet_get_profile(pg_temp.id('d'));
RESET ROLE;
SELECT is((SELECT (val #>> '{basics,height_cm}') || '+' || (val ->> 'mood') FROM got WHERE name = 'd_own'), '180+vibing',
  'a member reads their own profile, basics and mood included');
SELECT is((SELECT coalesce(sum(views), 0)::int FROM public.meet_profile_view_counts WHERE profile_id = pg_temp.id('d')),
  (SELECT n FROM d_views), 'and reading it counts no view');
-- D holds Premium: A looked at D's profile above, so D can see her and like her back.
SELECT pg_temp.act('b1144444-4444-4444-8444-111111111110');
SET LOCAL ROLE authenticated;
SELECT ok(EXISTS (SELECT 1 FROM public.meet_profile_visitors() v WHERE v ->> 'profile_id' = pg_temp.id('a')::text),
  'D sees that A visited');
SELECT lives_ok(format($$SELECT public.meet_swipe('b1140000-0000-4000-8000-000000000001', %L, 'like')$$, pg_temp.id('a')),
  'and a like back from the visitors list is an ordinary swipe');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM information_schema.table_privileges
           WHERE grantee IN ('authenticated', 'anon') AND table_name = 'meet_presence'), 0,
  'no client reads presence directly');

-- Send message on a profile: the profile says what is already between the two, because the send
-- refuses a repeat with the not-found it gives a stranger. D holds Premium, so D may write first.
SELECT pg_temp.act('b1144444-4444-4444-8444-111111111110');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_profile(pg_temp.id('a')) -> 'reach', 'null'::jsonb,
  'before D writes, A''s profile carries no request');
INSERT INTO got SELECT 'reach', public.meet_send_reach_request('b1140000-0000-4000-8000-000000000002',
  pg_temp.id('a'), 'Hello Ada, I like your taste in music');
SELECT is(public.meet_get_profile(pg_temp.id('a')) ->> 'reach', 'sent',
  'after it, A''s profile tells D the request is waiting');
RESET ROLE;
SELECT pg_temp.act('b1111111-1111-4111-8111-111111111110');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_profile(pg_temp.id('d')) ->> 'reach', 'received',
  'and D''s profile tells A there is one to answer');
INSERT INTO got SELECT 'accepted', public.meet_respond_reach_request('b1110000-0000-4000-8000-000000000003',
  (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'reach'), true);
SELECT is(public.meet_get_profile(pg_temp.id('d')) ->> 'conversation_id',
  (SELECT val ->> 'conversation_id' FROM got WHERE name = 'accepted'),
  'once A accepts, D''s profile names the chat they now share');
RESET ROLE;
SELECT pg_temp.act('b1144444-4444-4444-8444-111111111110');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_profile(pg_temp.id('a')) ->> 'conversation_id',
  (SELECT val ->> 'conversation_id' FROM got WHERE name = 'accepted'),
  'so does A''s for D');
SELECT is(public.meet_get_profile(pg_temp.id('a')) -> 'reach', 'null'::jsonb,
  'and an answered request waits no longer');
RESET ROLE;
-- A turns C's request down: for the cooldown C's view of A says so, as C's Sent box does.
SELECT pg_temp.act('b1133333-3333-4333-8333-111111111110');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'c_reach', public.meet_send_reach_request('b1130000-0000-4000-8000-000000000004',
  pg_temp.id('a'), 'Hi Ada, coffee this week?');
RESET ROLE;
SELECT pg_temp.act('b1111111-1111-4111-8111-111111111110');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'c_declined', public.meet_respond_reach_request('b1110000-0000-4000-8000-000000000005',
  (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'c_reach'), false);
RESET ROLE;
SELECT pg_temp.act('b1133333-3333-4333-8333-111111111110');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_profile(pg_temp.id('a')) ->> 'reach', 'not_accepted',
  'a request turned down reads as not accepted to the one who sent it');
RESET ROLE;

-- Activity counts: A liked C earlier, so C has one like waiting.
SELECT pg_temp.act('b1133333-3333-4333-8333-111111111110');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_activity_counts() -> 'likes', '1'::jsonb, 'Activity counts the like C has not answered');
SELECT is(public.meet_activity_counts() -> 'can_see_likes', 'true'::jsonb, 'and Gold C may open the list');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
