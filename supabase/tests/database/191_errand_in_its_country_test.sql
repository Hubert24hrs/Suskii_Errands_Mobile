-- The places of an errand lie in the errand's country (20261231110000, ADR-0074): what is posted
-- and what stays a draft, that no place inside a country is refused, and that nothing is refused
-- where there is nothing to measure with.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(45);

UPDATE public.countries SET status = 'beta' WHERE code IN ('NG', 'RW') AND status = 'disabled';

INSERT INTO auth.users (id, phone) VALUES
  ('91111111-1111-4111-8111-191191191191', '2348000019101'),   -- orders in Nigeria
  ('92222222-2222-4222-8222-191191191191', '2348000019102'),   -- orders in Rwanda
  ('93333333-3333-4333-8333-191191191191', '2348000019103'),   -- a stranger
  ('94444444-4444-4444-8444-191191191191', '2348000019104'),   -- books errands for later
  ('95555555-5555-4555-8555-191191191191', '2348000019105');   -- orders through Ask Suskii
UPDATE public.profiles SET country_code = CASE WHEN user_id = '92222222-2222-4222-8222-191191191191'
                                               THEN 'RW' ELSE 'NG' END
WHERE user_id::text LIKE '9%-191191191191';

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

SELECT ok(NOT has_function_privilege('anon', f, 'EXECUTE')
          AND NOT has_function_privilege('authenticated', f, 'EXECUTE')
          AND NOT has_function_privilege('service_role', f, 'EXECUTE'),
  'nobody can ask the rule itself')
FROM (SELECT 'private.errand_place_accepted(char, extensions.geography)'::regprocedure AS f) x;
SELECT is((SELECT string_agg(coalesce(country_code, 'every') || '=' || value || '=' || client_visible,
                             ' ' ORDER BY country_code NULLS FIRST)
           FROM public.remote_config WHERE key = 'requests.place_max_km'),
  'every=2500=false NG=350=false RW=100=false', 'the distances, in km, which no app is sent');

-- ---------------------------------------------------------------------------
-- No place inside a country is refused.
-- ---------------------------------------------------------------------------
-- Nigeria is an outline from a small-scale map of the world (public domain), so it gets half a
-- degree (about 55 km) more on every side. The others are the rectangles around them, which hold
-- a good deal of their neighbours too.
CREATE TEMP TABLE land (country char(2) PRIMARY KEY, area geometry NOT NULL, step numeric NOT NULL);
INSERT INTO land VALUES
  ('NG', ST_Buffer(ST_GeomFromText('POLYGON((8.50 4.77, 7.46 4.41, 7.08 4.46, 6.70 4.24, 5.90 4.26,
     5.36 4.89, 5.03 5.61, 4.33 6.27, 3.57 6.26, 2.69 6.26, 2.75 7.87, 2.72 8.51, 2.91 9.14,
     3.22 9.44, 3.71 10.06, 3.60 10.33, 3.80 10.73, 3.57 11.33, 3.61 11.66, 3.68 12.55, 3.97 12.96,
     4.11 13.53, 4.37 13.75, 5.44 13.87, 6.45 13.49, 6.82 13.12, 7.33 13.10, 7.80 13.34, 9.01 12.83,
     9.52 12.85, 10.11 13.28, 10.70 13.25, 10.99 13.39, 11.53 13.33, 12.30 13.04, 13.08 13.60,
     13.32 13.56, 14.00 12.46, 14.18 12.48, 14.58 12.09, 14.47 11.90, 14.42 11.57, 13.57 10.80,
     13.31 10.16, 13.17 9.64, 12.96 9.42, 12.75 8.72, 12.22 8.31, 12.06 7.80, 11.84 7.40,
     11.75 6.98, 11.06 6.64, 10.50 7.06, 10.12 7.04, 9.52 6.45, 9.23 6.44, 8.76 5.48, 8.50 4.77))',
     4326), 0.5), 0.1),
  ('RW', ST_MakeEnvelope(28.85, -2.85, 30.91, -1.04, 4326), 0.05),
  ('CI', ST_MakeEnvelope(-8.61, 4.34, -2.49, 10.74, 4326), 0.5),
  ('GH', ST_MakeEnvelope(-3.27, 4.71, 1.20, 11.18, 4326), 0.5),
  ('KE', ST_MakeEnvelope(33.90, -4.72, 41.91, 5.51, 4326), 0.5),
  ('UG', ST_MakeEnvelope(29.55, -1.49, 35.04, 4.26, 4326), 0.5),
  ('ZA', ST_MakeEnvelope(16.45, -34.84, 32.89, -22.13, 4326), 0.5);

CREATE TEMP TABLE pin AS
SELECT l.country, false AS edge, p.at::geography AS at
FROM land l
CROSS JOIN LATERAL generate_series(ST_XMin(l.area)::numeric, ST_XMax(l.area)::numeric, l.step) x
CROSS JOIN LATERAL generate_series(ST_YMin(l.area)::numeric, ST_YMax(l.area)::numeric, l.step) y
CROSS JOIN LATERAL (SELECT ST_SetSRID(ST_MakePoint(x, y), 4326) AS at) p
WHERE ST_Intersects(l.area, p.at)
UNION ALL
SELECT l.country, true, d.geom::geography
FROM land l CROSS JOIN LATERAL ST_DumpPoints(ST_Segmentize(l.area, 0.1)) d;

CREATE FUNCTION pg_temp.refused(p_country text) RETURNS bigint LANGUAGE sql AS $fn$
  SELECT count(*) FILTER (WHERE NOT private.errand_place_accepted(p.country, p.at))
  FROM pin p WHERE p.country = p_country;
$fn$;
-- How far the furthest point of the edge is from the nearest stored city, in km. The edge is where
-- the furthest place is.
CREATE FUNCTION pg_temp.furthest(p_country text) RETURNS numeric LANGUAGE sql AS $fn$
  SELECT round((max((SELECT min(ST_Distance(c.center, p.at)) FROM public.cities c
                     WHERE c.country_code = p.country)) / 1000)::numeric)
  FROM pin p WHERE p.country = p_country AND p.edge;
$fn$;

SELECT cmp_ok((SELECT count(*) FROM pin WHERE country = 'NG'), '>', 9000::bigint,
  'a grid of more than nine thousand places over Nigeria');
SELECT is(pg_temp.refused('NG'), 0::bigint, 'and not one of them is refused');
SELECT cmp_ok(pg_temp.furthest('NG'), '<=', 307::numeric,
  'the furthest is about 306 km from a stored city, as the migration says, so 350 leaves room');
SELECT cmp_ok((SELECT count(*) FROM pin WHERE country = 'RW'), '>', 1500::bigint,
  'a grid of more than fifteen hundred places over Rwanda and what lies around it');
SELECT is(pg_temp.refused('RW'), 0::bigint, 'and not one of them is refused');
SELECT cmp_ok(pg_temp.furthest('RW'), '<=', 87::numeric,
  'the furthest is about 86 km from a stored city, so 100 leaves room');

UPDATE public.remote_config SET value = '200'
WHERE key = 'requests.place_max_km' AND country_code = 'NG';
SELECT cmp_ok(pg_temp.refused('NG'), '>', 100::bigint,
  'the grid would show a distance that is too short: at 200 km places in Nigeria are refused');
UPDATE public.remote_config SET value = '350'
WHERE key = 'requests.place_max_km' AND country_code = 'NG';

SELECT is((SELECT array_agg(c.code::text ORDER BY c.code) FROM public.countries c
           WHERE c.code NOT IN (SELECT l.country FROM land l)), NULL,
  'every country with a pack is measured here; a new one brings its own rectangle and distance');
SELECT is((SELECT array_agg(l.country::text) FROM land l
           WHERE l.country NOT IN ('NG', 'RW') AND pg_temp.refused(l.country) > 0), NULL,
  'and no place in any of them is refused, from the few cities they start with');

-- ---------------------------------------------------------------------------
-- Posting by hand.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE place (name text PRIMARY KEY, lat double precision, lng double precision);
INSERT INTO place VALUES ('Lagos', 6.45, 3.40), ('Ibadan', 7.38, 3.95), ('Cotonou', 6.37, 2.42),
  ('Kigali', -1.95, 30.06), ('Goma', -1.67, 29.22), ('Dubai', 25.20, 55.27), ('London', 51.51, -0.13);
CREATE TEMP TABLE er (name text PRIMARY KEY, id uuid);
GRANT ALL ON place, er TO authenticated;

CREATE FUNCTION pg_temp.write_draft(p_name text, p_pickup text, p_drop text DEFAULT NULL,
                                    p_at timestamptz DEFAULT NULL)
RETURNS uuid LANGUAGE sql AS $fn$
  INSERT INTO er
  SELECT p_name, public.create_request('key-pc-create-' || p_name, 'personal_assistance',
    'Collect a parcel', 'At the gate', 'standard', false, NULL, NULL, a.lat, a.lng,
    CASE WHEN p_drop IS NOT NULL THEN 'At the door' END, NULL, b.lat, b.lng, p_at)
  FROM (SELECT 1) one LEFT JOIN place a ON a.name = p_pickup LEFT JOIN place b ON b.name = p_drop
  RETURNING id;
$fn$;
-- `published`, or the refusal with its detail.
CREATE FUNCTION pg_temp.post(p_name text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_detail text;
BEGIN
  RETURN public.publish_request((SELECT e.id FROM er e WHERE e.name = p_name),
                                'key-pc-publish-' || p_name)::text;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
  RETURN btrim(SQLERRM || ' ' || v_detail);
END $fn$;
CREATE FUNCTION pg_temp.post_new(p_name text, p_pickup text, p_drop text DEFAULT NULL)
RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.write_draft(p_name, p_pickup, p_drop);
  RETURN pg_temp.post(p_name);
END $fn$;
CREATE FUNCTION pg_temp.state(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT r.status::text || coalesce(' ' || r.schedule_failed_reason, '')
         || CASE WHEN r.pickup_point IS NULL THEN '' ELSE ' with its pin' END
  FROM public.requests r WHERE r.id = (SELECT e.id FROM er e WHERE e.name = p_name);
$fn$;

SELECT pg_temp.act('91111111-1111-4111-8111-191191191191');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.post_new('home', 'Lagos'), 'published', 'an errand in Lagos is posted');
SELECT is(pg_temp.post_new('dubai', 'Dubai'), 'ERR_PLACE_OUTSIDE_COUNTRY pickup',
  'one with its pickup in Dubai is not, and the refusal names the pickup');
SELECT is(pg_temp.state('dubai'), 'draft with its pin', 'it stays the draft it was');
SELECT is(pg_temp.post('dubai'), 'ERR_PLACE_OUTSIDE_COUNTRY pickup',
  'and trying again with the same key gets the same answer');
SELECT is(pg_temp.post_new('london', 'London'), 'ERR_PLACE_OUTSIDE_COUNTRY pickup',
  'nor one in London');
SELECT is(pg_temp.post_new('kigali', 'Kigali'), 'ERR_PLACE_OUTSIDE_COUNTRY pickup',
  'nor one in the other country Suskii works in: this account orders in Nigeria');
SELECT is(pg_temp.post_new('border', 'Cotonou'), 'published',
  'a town across the border is nobody''s business here: the rule is about far away');
SELECT is(pg_temp.post_new('to-ibadan', 'Lagos', 'Ibadan'), 'published',
  'pickup and drop-off both in Nigeria');
SELECT is(pg_temp.post_new('to-dubai', 'Lagos', 'Dubai'), 'ERR_PLACE_OUTSIDE_COUNTRY destination',
  'a drop-off in Dubai is refused as well, and named');
SELECT is(pg_temp.post_new('far-both', 'London', 'Dubai'), 'ERR_PLACE_OUTSIDE_COUNTRY pickup',
  'with both far away, the pickup is named first');
SELECT is(pg_temp.post_new('no-pins', NULL), 'published', 'an errand without a pin is posted as before');
SELECT is(pg_temp.post_new('only-drop', NULL, 'Dubai'), 'ERR_PLACE_OUTSIDE_COUNTRY destination',
  'the drop-off counts without a pickup pin too');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM private.outbox o
           WHERE o.event_type = 'request.published'
             AND o.payload ->> 'country_code' = 'NG'
             AND o.aggregate_id IN (SELECT e.id::text FROM er e)), 4,
  'providers hear of the four that were posted and of none that was refused');

SELECT pg_temp.act('92222222-2222-4222-8222-191191191191');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.post_new('rw-kigali', 'Kigali'), 'published', 'a Rwandan errand in Kigali is posted');
SELECT is(pg_temp.post_new('rw-goma', 'Goma'), 'published', 'and one just across its border');
SELECT is(pg_temp.post_new('rw-lagos', 'Lagos'), 'ERR_PLACE_OUTSIDE_COUNTRY pickup',
  'but not one in Lagos');
RESET ROLE;

SELECT pg_temp.act('93333333-3333-4333-8333-191191191191');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.post('dubai'), 'ERR_REQUEST_NOT_FOUND',
  'a stranger learns nothing about somebody else''s draft, its place included');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Ask Suskii's card writes the errand and posts it with one tap.
-- ---------------------------------------------------------------------------
-- What the card sends first: `written`, or the refusal with its detail.
CREATE FUNCTION pg_temp.write_card(p_name text, p_pickup text, p_drop text DEFAULT NULL,
                                   p_via text DEFAULT 'concierge')
RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_detail text;
BEGIN
  INSERT INTO er
  SELECT p_name, public.create_request('key-pc-card-' || p_name, 'personal_assistance',
    'Collect a parcel', 'At the gate', 'standard', false, NULL, NULL, a.lat, a.lng,
    CASE WHEN p_drop IS NOT NULL THEN 'At the door' END, NULL, b.lat, b.lng,
    p_created_via => p_via::public.request_channel)
  FROM (SELECT 1) one LEFT JOIN place a ON a.name = p_pickup LEFT JOIN place b ON b.name = p_drop;
  RETURN 'written';
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
  RETURN btrim(SQLERRM || ' ' || v_detail);
END $fn$;

SELECT pg_temp.act('95555555-5555-4555-8555-191191191191');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.write_card('card', 'Dubai'), 'ERR_PLACE_OUTSIDE_COUNTRY pickup',
  'an errand from the card with its pickup in Dubai is refused before it is written');
SELECT is((SELECT count(*)::int FROM public.requests r), 0,
  'so no draft with that pin is left, for the card to post again or for its customer to find');
SELECT is(pg_temp.write_card('card', 'Lagos') || ', ' || pg_temp.post('card'), 'written, published',
  'with the pin moved to Lagos the card posts it, under the key it had');
SELECT is(pg_temp.write_card('card-drop', 'Lagos', 'Dubai'), 'ERR_PLACE_OUTSIDE_COUNTRY destination',
  'a drop-off in Dubai is refused there too, and named');
SELECT is(pg_temp.write_card('card-no-pin', NULL), 'written', 'without a pin the card writes as before');
SELECT is(pg_temp.write_card('web-draft', 'Dubai', NULL, 'web') || ', ' || pg_temp.state('web-draft'),
  'written, draft with its pin', 'and a draft that somebody saves on the website may hold any pin');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The sweep that posts scheduled errands.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('94444444-4444-4444-8444-191191191191');
SET LOCAL ROLE authenticated;
SELECT pg_temp.write_draft('due-dubai', 'Dubai', NULL, now() + interval '30 minutes');
SELECT pg_temp.write_draft('due-lagos', 'Lagos', NULL, now() + interval '40 minutes');
RESET ROLE;
SELECT is(private.publish_scheduled_requests(), 1, 'of two scheduled errands that are due, one is posted');
SELECT is(pg_temp.state('due-lagos') || ', ' || pg_temp.state('due-dubai'),
  'published with its pin, draft ERR_PLACE_OUTSIDE_COUNTRY with its pin',
  'the one in Lagos; the one in Dubai stays a draft that says why');
SELECT is(private.publish_scheduled_requests(), 0, 'the next sweep changes nothing');
SELECT is((SELECT string_agg(n.params ->> 'reason_key', ',') FROM public.notifications n
           WHERE n.user_id = '94444444-4444-4444-8444-191191191191'
             AND n.title_key = 'notification.request.scheduled_failed.title'),
  'ERR_PLACE_OUTSIDE_COUNTRY', 'and its customer was told once');

-- ---------------------------------------------------------------------------
-- Where there is nothing to measure with, nothing is refused.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.accepts(p_country text, p_place text) RETURNS boolean LANGUAGE sql AS $fn$
  SELECT private.errand_place_accepted(p_country,
    (SELECT ST_SetSRID(ST_MakePoint(p.lng, p.lat), 4326)::geography FROM place p WHERE p.name = p_place));
$fn$;
CREATE FUNCTION pg_temp.accepts_dubai_at(p_value jsonb) RETURNS boolean LANGUAGE plpgsql AS $fn$
BEGIN
  UPDATE public.remote_config rc SET value = p_value
  WHERE rc.key = 'requests.place_max_km' AND rc.country_code = 'NG';
  RETURN pg_temp.accepts('NG', 'Dubai');
END $fn$;

SELECT ok(pg_temp.accepts('NG', NULL), 'no pin, no refusal');
SELECT is((SELECT array_agg(v ORDER BY v) FROM unnest(ARRAY['0', '-350', '"350"', 'true', 'null', '{}', '[350]',
                                                 '20100', '1e999']) v
           WHERE NOT pg_temp.accepts_dubai_at(v::jsonb)), NULL,
  'zero, less than zero, a number written as text, anything that is no number and a distance as '
  'long as the Earth all refuse nothing');
SELECT is((SELECT array_agg(v ORDER BY v) FROM unnest(ARRAY['350', '350.5', '4000']) v
           WHERE pg_temp.accepts_dubai_at(v::jsonb)), NULL,
  'where a distance does refuse, Dubai is 4,660 km from Nigeria''s nearest city');

DELETE FROM public.remote_config WHERE key = 'requests.place_max_km' AND country_code = 'NG';
SELECT is(ARRAY[pg_temp.accepts('NG', 'Kigali'), pg_temp.accepts('NG', 'Dubai')], ARRAY[true, false],
  'a country with no distance of its own goes by the one for every country');

UPDATE public.cities SET center = NULL WHERE country_code = 'NG' AND code <> 'lagos';
SELECT ok(NOT pg_temp.accepts('NG', 'Dubai'), 'a city that has no position does not open the door');
UPDATE public.cities SET center = NULL WHERE country_code = 'NG';
SELECT ok(pg_temp.accepts('NG', 'Dubai') AND pg_temp.accepts('XX', 'Dubai'),
  'a country without a stored position, or without any city, refuses nothing');

DELETE FROM public.remote_config WHERE key = 'requests.place_max_km';
SELECT pg_temp.act('92222222-2222-4222-8222-191191191191');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.post('rw-lagos'), 'published', 'with the setting gone, errands are posted as before');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
