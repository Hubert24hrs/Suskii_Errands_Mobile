-- Audit 2026-12-14 M.3 (migration 20261215120300). Explore's area headers leave out an area with
-- fewer than `meet.map.min_count` people, as the Gold area map does, through the one threshold
-- both ask. Store test purchases (environment `sandbox`) count only while
-- `meet.vip.accept_sandbox` is a JSON true: on in the dev and CI seed, off on a database built
-- from the migrations (checked by supabase/tools/check_production_reference.sql), and off when
-- the row is missing or malformed.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(25);

INSERT INTO auth.users (id, phone) VALUES
  ('b1311111-1111-4111-8111-113113113113', '2348000113101'),   -- A: a woman in Lagos, seeks men
  ('b1322222-2222-4222-8222-113113113113', '2348000113102'),   -- four men who chose Lagos
  ('b1333333-3333-4333-8333-113113113113', '2348000113103'),
  ('b1344444-4444-4444-8444-113113113113', '2348000113104'),
  ('b1355555-5555-4555-8555-113113113113', '2348000113105'),
  ('b1366666-6666-4666-8666-113113113113', '2348000113106'),   -- two who chose Ogun
  ('b1377777-7777-4777-8777-113113113113', '2348000113107'),
  ('b1388888-8888-4888-8888-113113113113', '2348000113108');   -- one who chose Oyo
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b13%-113113113113';
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.discovery', 'meet.nearby', 'meet.chat') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b13%-113113113113';

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
-- Everybody lives within the pool's 50 km of A; the area is the one each member chose.
CREATE FUNCTION pg_temp.member(p_user uuid, p_name text, p_lat double precision,
                               p_lng double precision, p_birth date, p_gender text, p_city text)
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
          now() - interval '1 day', p_city, private.meet_local_today(p_user))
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
-- The area headers as (city_code, count) pairs, in city order.
CREATE FUNCTION pg_temp.heads(p_areas jsonb) RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT coalesce(jsonb_agg(jsonb_build_array(a ->> 'city_code', a -> 'count') ORDER BY a ->> 'city_code'),
                  '[]'::jsonb)
  FROM jsonb_array_elements(p_areas) a;
$fn$;
CREATE FUNCTION pg_temp.set_min_count(p_n integer) RETURNS void LANGUAGE sql AS $fn$
  UPDATE public.remote_config SET value = jsonb_build_object('min_count', p_n)
  WHERE key = 'meet.map' AND country_code IS NULL;
$fn$;
CREATE FUNCTION pg_temp.set_sandbox(p_value jsonb) RETURNS void LANGUAGE sql AS $fn$
  DELETE FROM public.remote_config WHERE key = 'meet.vip.accept_sandbox' AND country_code IS NULL;
  INSERT INTO public.remote_config (key, country_code, value, client_visible)
  SELECT 'meet.vip.accept_sandbox', NULL, p_value, false WHERE p_value IS NOT NULL;
$fn$;
-- RevenueCat's purchase record, as the Edge Function slims it (106_meet_paid_boosts_test).
CREATE FUNCTION pg_temp.purchase(p_id text, p_ref text, p_env text) RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT jsonb_build_object('id', p_id, 'customer_id', p_ref, 'original_customer_id', NULL,
    'product_id', 'meet_boost_30', 'purchased_at', (extract(epoch FROM now()) * 1000)::bigint,
    'quantity', 1, 'status', 'owned', 'environment', p_env, 'store', 'test_store',
    'store_purchase_identifier', 'tx-' || p_id);
$fn$;
CREATE TEMP TABLE got (name text PRIMARY KEY, val jsonb);
GRANT ALL ON got TO authenticated;
CREATE TEMP TABLE refs (name text PRIMARY KEY, ref text);
-- D's boost purchase `p_id`, applied as the Edge Function would.
CREATE FUNCTION pg_temp.apply_boost(p_id text, p_env text) RETURNS text LANGUAGE sql AS $fn$
  SELECT public.gateway_meet_boost_purchase_apply(r.ref, pg_temp.purchase('m3-' || p_id, r.ref, p_env),
                                                  'evt-m3-' || p_id)
  FROM refs r WHERE r.name = 'd';
$fn$;

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated;
INSERT INTO ids VALUES
  ('a', pg_temp.member('b1311111-1111-4111-8111-113113113113', 'Amaka', 6.4300, 3.4200, '1995-02-02', 'woman', 'lagos')),
  ('b', pg_temp.member('b1322222-2222-4222-8222-113113113113', 'Bayo', 6.4281, 3.4219, '1994-01-15', 'man', 'lagos')),
  ('c', pg_temp.member('b1333333-3333-4333-8333-113113113113', 'Chidi', 6.4400, 3.4300, '1993-07-07', 'man', 'lagos')),
  ('d', pg_temp.member('b1344444-4444-4444-8444-113113113113', 'Dele', 6.4500, 3.4200, '1992-03-03', 'man', 'lagos')),
  ('e', pg_temp.member('b1355555-5555-4555-8555-113113113113', 'Emeka', 6.4350, 3.4250, '1996-06-06', 'man', 'lagos')),
  ('f', pg_temp.member('b1366666-6666-4666-8666-113113113113', 'Femi', 6.6500, 3.3200, '1991-04-04', 'man', 'ogun')),
  ('g', pg_temp.member('b1377777-7777-4777-8777-113113113113', 'Gbenga', 6.6600, 3.3100, '1990-05-05', 'man', 'ogun')),
  ('h', pg_temp.member('b1388888-8888-4888-8888-113113113113', 'Hassan', 6.6000, 3.3600, '1993-08-08', 'man', 'oyo'));
INSERT INTO public.meet_discovery_prefs (user_id, seeking, age_min, age_max)
VALUES ('b1311111-1111-4111-8111-113113113113', 'men', 18, 40);

-- ---------------------------------------------------------------------------
-- Explore's area headers: Lagos has four people, Ogun two, Oyo one.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b1311111-1111-4111-8111-113113113113');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'ex', public.meet_explore();
RESET ROLE;
SELECT is((SELECT pg_temp.heads(val -> 'areas') FROM got WHERE name = 'ex'), '[["lagos", 4]]'::jsonb,
  'Explore heads only the area with at least meet.map.min_count people, with its whole count');
SELECT is((SELECT jsonb_array_length(val -> 'items') FROM got WHERE name = 'ex'), 7,
  'the people in the smaller areas are still shown; only their count is not');

SELECT pg_temp.set_min_count(5);
SELECT pg_temp.act('b1311111-1111-4111-8111-113113113113');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.heads(public.meet_explore() -> 'areas'), '[]'::jsonb,
  'the map''s own setting moves Explore''s threshold: at five, Lagos''s four is not shown either');
RESET ROLE;

SELECT pg_temp.set_min_count(1);
SELECT pg_temp.act('b1311111-1111-4111-8111-113113113113');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.heads(public.meet_explore() -> 'areas'), '[["lagos", 4]]'::jsonb,
  'and no setting takes it under three, as for the map');
RESET ROLE;

SELECT pg_temp.set_min_count(4);
SELECT pg_temp.act('b1311111-1111-4111-8111-113113113113');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.heads(public.meet_explore() -> 'areas'), '[["lagos", 4]]'::jsonb,
  'an area holding exactly the threshold is shown');
RESET ROLE;

-- With Gold, A can open the map too: both show the same areas with the same counts.
INSERT INTO public.meet_subscriptions (user_id, entitlement, gives_access)
VALUES ('b1311111-1111-4111-8111-113113113113', 'gold', true);
SELECT pg_temp.set_min_count(2);
SELECT pg_temp.act('b1311111-1111-4111-8111-113113113113');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'map', jsonb_agg(m) FROM public.meet_area_map() m;
INSERT INTO got SELECT 'ex_gold', public.meet_explore();
RESET ROLE;
SELECT is((SELECT pg_temp.heads(val) FROM got WHERE name = 'map'), '[["lagos", 4]]'::jsonb,
  'the Gold map shows Lagos alone');
SELECT is((SELECT pg_temp.heads(val -> 'areas') FROM got WHERE name = 'ex_gold'),
  (SELECT pg_temp.heads(val) FROM got WHERE name = 'map'),
  'and Explore''s headers show exactly what the map shows');

SELECT pg_temp.set_min_count(4);
SELECT pg_temp.act('b1311111-1111-4111-8111-113113113113');
SET LOCAL ROLE authenticated;
SELECT is((SELECT pg_temp.heads(jsonb_agg(m)) FROM public.meet_area_map() m), '[["lagos", 4]]'::jsonb,
  'the map also shows an area holding exactly the threshold');
RESET ROLE;

-- A asks, Bayo (Lagos) offers, A accepts: errand contacts, and Bayo keeps the default of hiding
-- from them (fixture of 77_meet_v5_discovery_test). Counting him would let A subtract the cards
-- she is shown from the Lagos count and find him.
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'b1311111-1111-4111-8111-113113113113';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = 'b1322222-2222-4222-8222-113113113113';
INSERT INTO public.provider_profiles (user_id) VALUES ('b1322222-2222-4222-8222-113113113113');
SELECT pg_temp.act('b1311111-1111-4111-8111-113113113113');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('errand', public.create_request(
  'key-m3-errand-request-001', 'personal_assistance', 'Queue at the bank for me',
  'GTBank Admiralty', 'standard', false, NULL, NULL, 6.4459, 3.4750));
SELECT public.publish_request((SELECT id FROM ids WHERE name = 'errand'), 'key-m3-errand-publish-001');
RESET ROLE;
SELECT pg_temp.act('b1322222-2222-4222-8222-113113113113');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('errand_offer', public.create_offer(
  'key-m3-errand-offer-0001', (SELECT id FROM ids WHERE name = 'errand'), 500000, NULL));
RESET ROLE;
SELECT pg_temp.act('b1311111-1111-4111-8111-113113113113');
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-m3-errand-accept-001', (SELECT id FROM ids WHERE name = 'errand_offer'));
RESET ROLE;
SELECT ok(private.meet_errand_contacts('b1311111-1111-4111-8111-113113113113',
                                       'b1322222-2222-4222-8222-113113113113'),
  'A and Bayo are errand contacts, and Bayo hides from them');

SELECT pg_temp.set_min_count(3);
SELECT pg_temp.act('b1311111-1111-4111-8111-113113113113');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'ex_hidden', public.meet_explore();
INSERT INTO got SELECT 'map_hidden', jsonb_agg(m) FROM public.meet_area_map() m;
RESET ROLE;
SELECT is((SELECT pg_temp.heads(val -> 'areas') FROM got WHERE name = 'ex_hidden'), '[["lagos", 3]]'::jsonb,
  'Explore counts only the people A can be shown: Bayo is not in the Lagos count');
SELECT ok(NOT EXISTS (SELECT 1 FROM got, jsonb_array_elements(val -> 'items') i
                      WHERE name = 'ex_hidden' AND i ->> 'first_name' = 'Bayo')
          AND NOT EXISTS (SELECT 1 FROM got, jsonb_array_elements(val -> 'spotlight') i
                          WHERE name = 'ex_hidden' AND i ->> 'first_name' = 'Bayo'),
  'just as he is not among her cards');
SELECT is((SELECT pg_temp.heads(val) FROM got WHERE name = 'map_hidden'), '[["lagos", 3]]'::jsonb,
  'the map leaves him out the same way');

SELECT pg_temp.set_min_count(4);
SELECT pg_temp.act('b1311111-1111-4111-8111-113113113113');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.heads(public.meet_explore() -> 'areas'), '[]'::jsonb,
  'and the threshold applies to the visible count: three visible of four is under four');
SELECT is((SELECT coalesce(jsonb_agg(m), '[]'::jsonb) FROM public.meet_area_map() m), '[]'::jsonb,
  'on the map too');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Store test purchases. B holds VIP bought in the sandbox, C holds VIP bought for real; D buys
-- boosts.
-- ---------------------------------------------------------------------------
INSERT INTO public.meet_subscriptions (user_id, entitlement, gives_access, environment) VALUES
  ('b1322222-2222-4222-8222-113113113113', 'vip', true, 'sandbox'),
  ('b1333333-3333-4333-8333-113113113113', 'vip', true, 'production');
INSERT INTO refs VALUES
  ('d', public.gateway_meet_customer_ref_for('b1344444-4444-4444-8444-113113113113')::text);

SELECT ok((SELECT value = 'true'::jsonb AND NOT client_visible FROM public.remote_config
           WHERE key = 'meet.vip.accept_sandbox' AND country_code IS NULL),
  'the dev and CI seed lets store test purchases count, and the switch stays a server setting');
SELECT ok(private.meet_is_vip('b1322222-2222-4222-8222-113113113113'),
  'so a sandbox subscription gives its perks here');

SELECT pg_temp.set_sandbox(NULL);
SELECT ok(NOT private.meet_is_vip('b1322222-2222-4222-8222-113113113113'),
  'with no switch at all a sandbox subscription gives nothing');
SELECT ok(private.meet_is_vip('b1333333-3333-4333-8333-113113113113'),
  'while a real one never depends on the switch');
SELECT is(pg_temp.apply_boost('d1', 'sandbox'), 'not_credited',
  'a sandbox boost bought with no switch is not credited');
SELECT is((SELECT not_credited_reason FROM public.meet_boost_purchases WHERE rc_purchase_id = 'm3-d1'),
  'sandbox', 'and says why');
SELECT is(pg_temp.apply_boost('d2', 'production'), 'credited', 'a real boost is credited all the same');

SELECT pg_temp.set_sandbox('"true"');
SELECT ok(NOT private.meet_is_vip('b1322222-2222-4222-8222-113113113113'),
  'only a JSON true opts in: the string "true" does not');
SELECT pg_temp.set_sandbox('"maybe"');
SELECT is(pg_temp.outcome($$SELECT private.meet_is_vip('b1322222-2222-4222-8222-113113113113')$$), 'ok',
  'a malformed switch no longer breaks the entitlement check');
SELECT ok(NOT private.meet_is_vip('b1322222-2222-4222-8222-113113113113'), 'it reads as off');

SELECT pg_temp.set_sandbox('true');
SELECT is(pg_temp.apply_boost('d3', 'sandbox'), 'credited',
  'an environment that opts in credits a sandbox boost');

SELECT * FROM finish();
ROLLBACK;
