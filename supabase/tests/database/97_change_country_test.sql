-- The country follows the person (20261203140000): a profile moves to another open country,
-- Meet goes with it, anything still under way in the old country holds the move, and a GPS point
-- names the open country it is in.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(17);

UPDATE public.countries SET status = 'live' WHERE code IN ('NG', 'RW');

INSERT INTO auth.users (id, phone, raw_user_meta_data) VALUES
  ('c9711111-1111-4111-8111-979797979797', '2348000009701', '{"country_code": "NG"}'),
  ('c9722222-2222-4222-8222-979797979797', '2348000009702', '{"country_code": "NG"}');

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

-- A visible Meet profile with an area in Lagos.
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
VALUES ('c9711111-1111-4111-8111-979797979797', 'eligible', '1995-01-01', 1);
INSERT INTO public.meet_profiles (user_id, country_code, first_name)
VALUES ('c9711111-1111-4111-8111-979797979797', 'NG', 'Ada');
CREATE TEMP TABLE ids AS
SELECT mp.id, gen_random_uuid() AS photo FROM public.meet_profiles mp
WHERE mp.user_id = 'c9711111-1111-4111-8111-979797979797';
INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                height, mime, status)
SELECT photo, id, 0, id || '/p/' || photo || '.jpg', id || '/pt/' || photo || '.jpg',
       sha256(convert_to('ada', 'UTF8')), 1080, 1350, 'image/jpeg', 'approved'
FROM ids;
UPDATE public.meet_profiles SET area_geohash = 's14mh', area_set_at = now(),
  area_point = extensions.ST_SetSRID(extensions.ST_PointFromGeoHash('s14mh'), 4326)::extensions.geography
WHERE id = (SELECT id FROM ids);
SELECT is(private.meet_refresh_profile((SELECT id FROM ids)), 'active', 'the profile is active in Nigeria');
INSERT INTO public.meet_daily_sets (user_id, set_date, candidates)
VALUES ('c9711111-1111-4111-8111-979797979797', current_date, '{}');

SELECT ok(NOT has_function_privilege('anon', 'public.change_my_country(text, text)', 'EXECUTE'),
  'nobody signed out can change a country');

SELECT pg_temp.act('c9711111-1111-4111-8111-979797979797');
SET LOCAL ROLE authenticated;
SELECT is(public.country_at_point(-1.9441, 30.0619), 'RW'::char(2), 'a point in Kigali is in Rwanda');
SELECT is(public.country_at_point(6.5244, 3.3792), 'NG'::char(2), 'a point in Lagos is in Nigeria');
SELECT is(public.country_at_point(48.8566, 2.3522), NULL::char(2),
  'a point far from every open country is in none');
SELECT throws_ok($$SELECT public.change_my_country('k-change-country-0001', 'XX')$$, 'P0001',
  'ERR_COUNTRY_NOT_SUPPORTED', 'a country that is not open is refused');
SELECT is(public.change_my_country('k-change-country-0002', 'ng') ->> 'changed', 'false',
  'the country already held is not a change');
SELECT is(public.change_my_country('k-change-country-0003', 'RW'),
  '{"country_code": "RW", "changed": true}'::jsonb, 'the person moves to Rwanda');
SELECT is(public.change_my_country('k-change-country-0003', 'RW'),
  '{"country_code": "RW", "changed": true}'::jsonb, 'a retry replays the same answer');
RESET ROLE;

SELECT is((SELECT country_code FROM public.profiles
           WHERE user_id = 'c9711111-1111-4111-8111-979797979797'), 'RW'::char(2),
  'the profile is in Rwanda');
SELECT is((SELECT country_code::text || ':' || (area_geohash IS NULL)::text || ':' || status
           FROM public.meet_profiles WHERE id = (SELECT id FROM ids)), 'RW:true:pending_review',
  'Meet moves with it and the Lagos area is cleared');
SELECT is((SELECT count(*)::int FROM public.meet_daily_sets
           WHERE user_id = 'c9711111-1111-4111-8111-979797979797'), 0, 'the old deck is gone');
SELECT ok((SELECT action = 'profile.change_country' FROM audit.log
           WHERE target_id = 'c9711111-1111-4111-8111-979797979797' ORDER BY id DESC LIMIT 1),
  'the move is audited');

-- The area arrives in Kigali: a profile that was visible is shown again.
UPDATE public.meet_profiles SET area_geohash = 'kxtku', area_set_at = now(), area_city_code = 'nyarugenge',
  area_point = extensions.ST_SetSRID(extensions.ST_PointFromGeoHash('kxtku'), 4326)::extensions.geography
WHERE id = (SELECT id FROM ids);
SELECT is(private.meet_refresh_profile((SELECT id FROM ids)), 'active', 'active again in Rwanda');
SELECT is((SELECT discoverable FROM public.meet_profiles WHERE id = (SELECT id FROM ids)), true,
  'and visible again, as it was in Nigeria');

-- Something still under way holds the move.
INSERT INTO public.requests (customer_id, country_code, category_id, description, status, pickup_label,
                             currency)
SELECT 'c9722222-2222-4222-8222-979797979797', 'NG', sc.id, 'Buy bread and milk', 'published', 'Home',
       'NGN'
FROM public.service_categories sc ORDER BY sc.id LIMIT 1;
SELECT pg_temp.act('c9722222-2222-4222-8222-979797979797');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.change_my_country('k-change-country-0004', 'RW')$$, 'P0001',
  'ERR_COUNTRY_CHANGE_BLOCKED', 'an open request keeps the person where it was made');
RESET ROLE;
UPDATE public.requests SET status = 'cancelled'
WHERE customer_id = 'c9722222-2222-4222-8222-979797979797';
SELECT pg_temp.act('c9722222-2222-4222-8222-979797979797');
SET LOCAL ROLE authenticated;
SELECT is(public.change_my_country('k-change-country-0005', 'RW') ->> 'changed', 'true',
  'once it is over the person can move');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
