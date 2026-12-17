-- Rewind across midnight (migration 20261217130000): a pass made yesterday comes back as a card
-- the member can like or pass today, rather than one every swipe refuses with
-- ERR_MEET_PROFILE_NOT_FOUND (found in the 2026-12-17 staging end-to-end run).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(8);

INSERT INTO auth.users (id, phone) VALUES
  ('b1711111-1111-4111-8111-101010101010', '2348000117101'),   -- A: a woman, seeks men
  ('b1722222-2222-4222-8222-101010101010', '2348000117102'),   -- B
  ('b1733333-3333-4333-8333-101010101010', '2348000117103'),   -- C
  ('b1744444-4444-4444-8444-101010101010', '2348000117104'),   -- D
  ('b1755555-5555-4555-8555-101010101010', '2348000117105');   -- E
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b17%-101010101010';
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.discovery', 'meet.nearby', 'meet.chat') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b17%-101010101010';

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
  ('a', pg_temp.member('b1711111-1111-4111-8111-101010101010', 'Ada', 6.4300, 3.4200, '1995-02-02', 'woman')),
  ('b', pg_temp.member('b1722222-2222-4222-8222-101010101010', 'Bayo', 6.4281, 3.4219, '1994-01-15', 'man')),
  ('c', pg_temp.member('b1733333-3333-4333-8333-101010101010', 'Chidi', 6.4400, 3.4300, '1993-07-07', 'man')),
  ('d', pg_temp.member('b1744444-4444-4444-8444-101010101010', 'Dele', 6.4500, 3.4200, '1992-03-03', 'man')),
  ('e', pg_temp.member('b1755555-5555-4555-8555-101010101010', 'Emeka', 6.4350, 3.4250, '1996-06-06', 'man'));
INSERT INTO public.meet_discovery_prefs (user_id, seeking, age_min, age_max)
VALUES ('b1711111-1111-4111-8111-101010101010', 'men', 18, 40);

-- Yesterday A passed C and D; today's set holds only B.
INSERT INTO public.meet_swipes (from_profile_id, to_profile_id, action, source, pass_until, created_at) VALUES
  (pg_temp.id('a'), pg_temp.id('d'), 'pass', 'set', now() + interval '20 days', now() - interval '21 hours'),
  (pg_temp.id('a'), pg_temp.id('c'), 'pass', 'set', now() + interval '20 days', now() - interval '20 hours');
INSERT INTO public.meet_daily_sets (user_id, set_date, candidates, acted) VALUES
  (pg_temp.uid('a'), private.meet_local_today(pg_temp.uid('a')) - 1,
   ARRAY[pg_temp.id('c'), pg_temp.id('d')], ARRAY[pg_temp.id('c'), pg_temp.id('d')]),
  (pg_temp.uid('a'), private.meet_local_today(pg_temp.uid('a')), ARRAY[pg_temp.id('b')], '{}');
SELECT pg_temp.tier('a', 'gold', true);

SELECT pg_temp.act('b1711111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_rewind('b1170000-0000-4000-8000-000000000001') ->> 'profile_id', pg_temp.id('c')::text,
  'rewind brings back C, passed yesterday');
RESET ROLE;
SELECT ok(EXISTS (SELECT 1 FROM public.meet_daily_sets s
          WHERE s.user_id = pg_temp.uid('a') AND s.set_date = private.meet_local_today(pg_temp.uid('a'))
            AND pg_temp.id('c') = ANY (s.candidates)),
  'C is put into today''s set');
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.meet_swipe('b1170000-0000-4000-8000-000000000002', %L, 'like')$$, pg_temp.id('c')),
  'and A can like C today');
RESET ROLE;
SELECT is((SELECT s.action FROM public.meet_swipes s WHERE s.from_profile_id = pg_temp.id('a')
           AND s.to_profile_id = pg_temp.id('c')), 'like', 'the like is recorded');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_rewind('b1170000-0000-4000-8000-000000000001') ->> 'profile_id', pg_temp.id('c')::text,
  'a retry of the rewind replays and adds nothing');
RESET ROLE;
SELECT is((SELECT cardinality(s.candidates) FROM public.meet_daily_sets s
           WHERE s.user_id = pg_temp.uid('a') AND s.set_date = private.meet_local_today(pg_temp.uid('a'))), 2,
  'today''s set is B and C, C once');

-- With no set for today yet, rewind builds it first and D is in it.
DELETE FROM public.meet_daily_sets WHERE user_id = pg_temp.uid('a')
  AND set_date = private.meet_local_today(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT is(public.meet_rewind('b1170000-0000-4000-8000-000000000003') ->> 'profile_id', pg_temp.id('d')::text,
  'rewind before the deck was opened today brings back D');
SELECT lives_ok(format($$SELECT public.meet_swipe('b1170000-0000-4000-8000-000000000004', %L, 'pass')$$, pg_temp.id('d')),
  'and A can pass D again');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
