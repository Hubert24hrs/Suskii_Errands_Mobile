-- M18 and M19 (20261222130300): a person signing up to Meet corrects a wrong area at once, a member
-- who has been shown moves it once in six hours, and the badge counts the message requests waiting,
-- exactly those the inbox shows.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(25);

INSERT INTO auth.users (id, phone) VALUES
  ('e1711111-1111-4111-8111-152152152152', '2348000015201'),   -- A, still signing up
  ('e1722222-2222-4222-8222-152152152152', '2348000015202'),   -- B
  ('e1733333-3333-4333-8333-152152152152', '2348000015203'),   -- C
  ('e1744444-4444-4444-8444-152152152152', '2348000015204'),   -- D
  ('e1755555-5555-4555-8555-152152152152', '2348000015205'),   -- E
  ('e1766666-6666-4666-8666-152152152152', '2348000015206');   -- F
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e17%-152152152152';
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.discovery', 'meet.nearby', 'meet.chat') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id) SELECT id FROM auth.users WHERE id::text LIKE 'e17%-152152152152';
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
SELECT id, 'eligible', '1995-05-05', 1 FROM auth.users WHERE id::text LIKE 'e17%-152152152152';

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.photo(p_profile uuid) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width, height, mime, status)
  SELECT p, p_profile, 0, p_profile || '/p/' || p || '.jpg', p_profile || '/pt/' || p || '.jpg',
         sha256(convert_to(p::text, 'UTF8')), 1080, 1350, 'image/jpeg', 'approved'
  FROM (SELECT gen_random_uuid() AS p) x;
  SELECT private.meet_refresh_profile(p_profile);
$fn$;

INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, last_active_on)
SELECT u.id, 'NG', x.n, 'woman', private.meet_local_today(u.id)
FROM (VALUES ('e1711111', 'Ada'), ('e1722222', 'Bisi'), ('e1733333', 'Chika'), ('e1744444', 'Dupe'),
             ('e1755555', 'Efe'), ('e1766666', 'Funke')) x (u8, n)
JOIN auth.users u ON left(u.id::text, 8) = x.u8;
INSERT INTO ids SELECT lower(left(first_name, 1)), id FROM public.meet_profiles
WHERE user_id::text LIKE 'e17%-152152152152';

-- ---------------------------------------------------------------------------
-- M18: the area.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e1711111-1111-4111-8111-152152152152');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.record_consent('location', true, 'key-152-consent-0000001')$$, 'A allows location');
SELECT lives_ok($$SELECT public.meet_set_area('key-152-area-000000001', 6.447412, 3.470631)$$, 'A picks Lekki');
SELECT lives_ok($$SELECT public.meet_set_area('key-152-area-000000002', 6.5095, 3.3711)$$,
  'and corrects it to Yaba at once, the profile never having been shown');
RESET ROLE;
SELECT is((SELECT status || ':' || area_geohash FROM public.meet_profiles WHERE id = pg_temp.id('a')),
  'draft:' || extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.3711, 6.5095), 4326), 5),
  'the correction is what is kept');
SELECT pg_temp.photo(pg_temp.id('a'));
SELECT is((SELECT status FROM public.meet_profiles WHERE id = pg_temp.id('a')), 'active', 'with a photo A goes live');
SELECT pg_temp.act('e1711111-1111-4111-8111-152152152152');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_set_area('key-152-area-000000003', 6.447412, 3.470631)$$,
  'P0001', 'ERR_MEET_RATE_LIMITED', 'and from then on moves once in six hours');
RESET ROLE;
-- Taking the photo off makes the profile a draft again.
DELETE FROM public.meet_photos WHERE profile_id = pg_temp.id('a');
SELECT is(private.meet_refresh_profile(pg_temp.id('a')), 'draft', 'a profile with no photo is a draft again');
SELECT pg_temp.act('e1711111-1111-4111-8111-152152152152');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_set_area('key-152-area-000000004', 6.447412, 3.470631)$$,
  'P0001', 'ERR_MEET_RATE_LIMITED', 'which does not lift the limit');
RESET ROLE;
UPDATE public.meet_profiles SET area_set_at = now() - interval '361 minutes' WHERE id = pg_temp.id('a');
SELECT pg_temp.act('e1711111-1111-4111-8111-152152152152');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_set_area('key-152-area-000000005', 6.447412, 3.470631)$$, 'after six hours it moves');
RESET ROLE;
-- Moving country clears the area, and the profile is hidden until there is a new one. The time of the
-- last one stays, and the limit with it.
SELECT pg_temp.photo(pg_temp.id('a'));
SELECT pg_temp.act('e1711111-1111-4111-8111-152152152152');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.change_my_country('key-152-country-000001', 'RW')$$, 'A moves to Rwanda');
SELECT throws_ok($$SELECT public.meet_set_area('key-152-area-000000006', -1.9441, 30.0619)$$,
  'P0001', 'ERR_MEET_RATE_LIMITED', 'and waits there too, because the last area is minutes old');
RESET ROLE;
UPDATE public.meet_profiles SET area_set_at = now() - interval '361 minutes' WHERE id = pg_temp.id('a');
SELECT pg_temp.act('e1711111-1111-4111-8111-152152152152');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_set_area('key-152-area-000000009', -1.9441, 30.0619)$$, 'after six hours there is a new one');
RESET ROLE;
SELECT is((SELECT status || ':' || country_code FROM public.meet_profiles WHERE id = pg_temp.id('a')), 'active:RW',
  'which brings the profile back');
-- Moving country also clears the mark of having been live, for a profile others are shown. A match can
-- still be opened, with the distance on it, so somebody who has one keeps the limit.
UPDATE public.meet_profiles SET discoverable = true WHERE id = pg_temp.id('a');
INSERT INTO public.meet_matches (profile_low, profile_high, origin, status, engaged_at, expires_at)
SELECT least(pg_temp.id('a'), pg_temp.id('b')), greatest(pg_temp.id('a'), pg_temp.id('b')), 'mutual_like',
       'active', now(), now() + interval '1 day';
SELECT pg_temp.act('e1711111-1111-4111-8111-152152152152');
SET LOCAL ROLE authenticated;
SELECT public.change_my_country('key-152-country-000002', 'NG');
RESET ROLE;
DELETE FROM public.meet_photos WHERE profile_id = pg_temp.id('a');
SELECT is((SELECT private.meet_refresh_profile(mp.id) || ':' || (mp.newcomer_until IS NULL)
           FROM public.meet_profiles mp WHERE mp.id = pg_temp.id('a')), 'draft:true', 'A moves back, and takes the photo off');
UPDATE public.meet_profiles SET area_set_at = now() - interval '361 minutes' WHERE id = pg_temp.id('a');
SELECT pg_temp.act('e1711111-1111-4111-8111-152152152152');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_set_area('key-152-area-000000007', 6.447412, 3.470631)$$, 'sets the area in Nigeria again');
SELECT throws_ok($$SELECT public.meet_set_area('key-152-area-000000008', 6.5095, 3.3711)$$,
  'P0001', 'ERR_MEET_RATE_LIMITED', 'and, with a match, cannot go on moving it although the profile is a draft');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- M19: the requests on the badge.
-- ---------------------------------------------------------------------------
UPDATE public.meet_profiles mp
SET area_geohash = c.cell, area_set_at = now() - interval '1 day', area_city_code = 'lagos',
    area_point = extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(c.cell), 4326)::extensions.geography
FROM (SELECT extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5) AS cell) c
WHERE mp.id IN (SELECT id FROM ids WHERE name <> 'a');
SELECT pg_temp.photo(id) FROM ids WHERE name <> 'a';

SELECT pg_temp.act('e1722222-2222-4222-8222-152152152152');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_state() #> '{unread,requests}', '0'::jsonb, 'B has no request');
RESET ROLE;
INSERT INTO public.meet_reach_requests (from_profile_id, to_profile_id, body, status, responded_at, created_at, expires_at) VALUES
  (pg_temp.id('c'), pg_temp.id('b'), 'Hello', 'pending', NULL, now(), now() + interval '7 days'),
  (pg_temp.id('d'), pg_temp.id('b'), 'Hi there', 'pending', NULL, now(), now() + interval '7 days'),
  (pg_temp.id('e'), pg_temp.id('b'), 'Too late', 'pending', NULL, now() - interval '8 days', now() - interval '1 day'),
  (pg_temp.id('f'), pg_temp.id('b'), 'Answered', 'declined', now(), now() - interval '1 day', now() + interval '6 days'),
  (pg_temp.id('b'), pg_temp.id('c'), 'From B', 'pending', NULL, now(), now() + interval '7 days');
SELECT pg_temp.act('e1722222-2222-4222-8222-152152152152');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_state() #> '{unread,requests}', '2'::jsonb,
  'two wait: one that ran out, one answered and one B sent are not counted');
SELECT is((SELECT count(*)::int FROM public.meet_reach_requests('inbox')), 2, 'which is what the inbox shows');
RESET ROLE;
UPDATE public.meet_profiles SET paused_at = now() WHERE id = pg_temp.id('d');
SELECT pg_temp.act('e1722222-2222-4222-8222-152152152152');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_state() #>> '{unread,requests}' || ':' || (SELECT count(*) FROM public.meet_reach_requests('inbox')),
  '1:1', 'a sender who paused leaves both');
RESET ROLE;
INSERT INTO public.blocks (blocker_id, blocked_id, source)
VALUES ('e1722222-2222-4222-8222-152152152152', 'e1733333-3333-4333-8333-152152152152', 'meet');
SELECT pg_temp.act('e1722222-2222-4222-8222-152152152152');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_state() #>> '{unread,requests}' || ':' || (SELECT count(*) FROM public.meet_reach_requests('inbox')),
  '0:0', 'and so does one B blocked');
RESET ROLE;
UPDATE public.meet_profiles SET paused_at = NULL WHERE id = pg_temp.id('d');
SELECT pg_temp.act('e1722222-2222-4222-8222-152152152152');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_state() #> '{unread,requests}', '1'::jsonb, 'D is back');
SELECT lives_ok(format($$SELECT public.meet_respond_reach_request('key-152-respond-000001', %L, false)$$,
  (SELECT r ->> 'request_id' FROM public.meet_reach_requests('inbox') r)), 'B says no');
SELECT is(public.meet_get_state() #> '{unread,requests}', '0'::jsonb, 'and the badge clears');
RESET ROLE;
SELECT is((SELECT private.meet_state_unread(pg_temp.id('c')) ->> 'requests'), '0',
  'a request from somebody who blocked its receiver is not counted either');

SELECT * FROM finish();
ROLLBACK;
