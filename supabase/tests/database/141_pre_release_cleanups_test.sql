-- Before the 1.6.0 release (20261220140000): no voice Ask Suskii, the promos and referrals
-- switches present, a business's people kept in its country, and a feed that shows what the job
-- alert rang for.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(27);

UPDATE public.countries SET status = 'live' WHERE code IN ('NG', 'RW');

INSERT INTO auth.users (id, phone, raw_user_meta_data) VALUES
  ('c1411111-1111-4111-8111-141141141141', '2348000141101', '{"country_code": "NG"}'),  -- customer
  ('c1412222-2222-4222-8222-141141141141', '2348000141102', '{"country_code": "NG"}'),  -- near
  ('c1413333-3333-4333-8333-141141141141', '2348000141103', '{"country_code": "NG"}'),  -- 20 km, told
  ('c1414444-4444-4444-8444-141141141141', '2348000141104', '{"country_code": "NG"}'),  -- 20 km, not told
  ('c1415555-5555-4555-8555-141141141141', '2348000141105', '{"country_code": "NG"}'),  -- in a business
  ('c1416666-6666-4666-8666-141141141141', '2348000141106', '{"country_code": "NG"}'),  -- invited only
  ('c1417777-7777-4777-8777-141141141141', '2348000141107', '{"country_code": "NG"}'),  -- left it
  ('c1418888-8888-4888-8888-141141141141', '2348000141108', '{"country_code": "NG"}'),  -- invited, in RW
  ('c1419999-9999-4999-8999-141141141141', '2348000141109', '{"country_code": "NG"}');  -- member, in RW
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'c1411111-1111-4111-8111-141141141141';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id IN ('c1412222-2222-4222-8222-141141141141', 'c1413333-3333-4333-8333-141141141141',
                  'c1414444-4444-4444-8444-141141141141');
INSERT INTO public.provider_profiles (user_id, online) VALUES
  ('c1412222-2222-4222-8222-141141141141', true),
  ('c1413333-3333-4333-8333-141141141141', true),
  ('c1414444-4444-4444-8444-141141141141', true);
INSERT INTO public.provider_services (provider_id, category_id)
SELECT x.p, sc.id FROM (VALUES
  ('c1412222-2222-4222-8222-141141141141'::uuid, 'shopping'),
  ('c1413333-3333-4333-8333-141141141141'::uuid, 'shopping')) AS x(p, k)
JOIN public.service_categories sc ON sc.key = x.k;
-- The pickup is in Lagos (6.45, 3.39). Two providers are about 20 km north of it.
INSERT INTO public.provider_live_location (provider_id, pos, updated_at) VALUES
  ('c1412222-2222-4222-8222-141141141141',
   extensions.ST_SetSRID(extensions.ST_MakePoint(3.39, 6.45), 4326)::extensions.geography, now()),
  ('c1413333-3333-4333-8333-141141141141',
   extensions.ST_SetSRID(extensions.ST_MakePoint(3.39, 6.63), 4326)::extensions.geography, now()),
  ('c1414444-4444-4444-8444-141141141141',
   extensions.ST_SetSRID(extensions.ST_MakePoint(3.39, 6.63), 4326)::extensions.geography, now());

CREATE TEMP TABLE pc (name text PRIMARY KEY, val text);
GRANT ALL ON pc TO authenticated, service_role;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT val::uuid FROM pc WHERE name = p_name;
$fn$;

-- ---------------------------------------------------------------------------
-- 1. Voice is offered in no language, and the app is told so.
-- ---------------------------------------------------------------------------
SELECT ok((SELECT NOT EXISTS (SELECT 1 FROM jsonb_each(rc.value) l WHERE l.value <> 'false'::jsonb)
           FROM public.remote_config rc
           WHERE rc.key = 'voice_languages' AND rc.country_code IS NULL),
  'no language has voice switched on');
SELECT is(public.get_bootstrap('NG') #>> '{remote_config,voice_languages,en}', 'false',
  'and the bootstrap an app reads says so');

-- The two switches app 1.6.0 reads are present, and an app is told what they say. Both shipped
-- off; 20261222130600 switched referrals on (155_referrals_on_test).
SELECT is((SELECT string_agg(key || ' ' || CASE WHEN enabled THEN 'on' ELSE 'off' END, ', ' ORDER BY key)
           FROM public.feature_flags
           WHERE key IN ('promos', 'referrals') AND country_code IS NULL AND client_visible),
  'promos off, referrals on', 'the promos and referrals switches exist, and the apps are sent both');
SELECT is(public.get_bootstrap('NG') #>> '{feature_flags,promos}', 'false',
  'the bootstrap says promos are off');
SELECT is(public.get_bootstrap('NG') #>> '{feature_flags,referrals}', 'true',
  'and that referrals are on');

-- ---------------------------------------------------------------------------
-- 2. The feed shows what the provider was told about, however far.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1411111-1111-4111-8111-141141141141');
SET LOCAL ROLE authenticated;
INSERT INTO pc VALUES ('req', public.create_request('key-pc-req-0000000001', 'shopping',
  'Buy water and paper for the office', 'Shoprite Lekki', p_pickup_lat => 6.45,
  p_pickup_lng => 3.39)::text);
SELECT public.publish_request(pg_temp.v('req'), 'key-pc-pub-0000000001');
RESET ROLE;

SELECT ok(EXISTS (SELECT 1 FROM private.request_fanouts
                  WHERE request_id = pg_temp.v('req')
                    AND provider_id = 'c1413333-3333-4333-8333-141141141141'),
  'a provider 20 km away is told about the request');

-- The third provider takes up the service only now, so nobody told them.
INSERT INTO public.provider_services (provider_id, category_id)
SELECT 'c1414444-4444-4444-8444-141141141141', sc.id
FROM public.service_categories sc WHERE sc.key = 'shopping';

SELECT pg_temp.act('c1413333-3333-4333-8333-141141141141');
SET LOCAL ROLE authenticated;
SELECT ok(EXISTS (SELECT 1 FROM public.provider_feed() f WHERE f.request_id = pg_temp.v('req')),
  'and their feed shows it, though it is beyond the feed''s own 5 km');
SELECT ok((SELECT f.distance_m > 15000 FROM public.provider_feed() f
           WHERE f.request_id = pg_temp.v('req')),
  'at its real distance');
RESET ROLE;

SELECT pg_temp.act('c1412222-2222-4222-8222-141141141141');
SET LOCAL ROLE authenticated;
SELECT ok(EXISTS (SELECT 1 FROM public.provider_feed() f WHERE f.request_id = pg_temp.v('req')),
  'a provider beside the pickup sees it as before');
RESET ROLE;

SELECT pg_temp.act('c1414444-4444-4444-8444-141141141141');
SET LOCAL ROLE authenticated;
SELECT ok(NOT EXISTS (SELECT 1 FROM public.provider_feed() f WHERE f.request_id = pg_temp.v('req')),
  'a provider 20 km away who was not told does not');
SELECT ok(EXISTS (SELECT 1 FROM public.provider_feed(20, 30000) f
                  WHERE f.request_id = pg_temp.v('req')),
  'unless they ask for that radius, which the feed has always allowed');
RESET ROLE;

-- Being told does not outlast the feed's other rules.
INSERT INTO public.blocks (blocker_id, blocked_id)
VALUES ('c1411111-1111-4111-8111-141141141141', 'c1413333-3333-4333-8333-141141141141');
SELECT pg_temp.act('c1413333-3333-4333-8333-141141141141');
SET LOCAL ROLE authenticated;
SELECT ok(NOT EXISTS (SELECT 1 FROM public.provider_feed() f WHERE f.request_id = pg_temp.v('req')),
  'a provider the customer has blocked loses it');
RESET ROLE;
DELETE FROM public.blocks WHERE blocker_id = 'c1411111-1111-4111-8111-141141141141';
UPDATE public.requests SET status = 'cancelled' WHERE id = pg_temp.v('req');
SELECT pg_temp.act('c1413333-3333-4333-8333-141141141141');
SET LOCAL ROLE authenticated;
SELECT ok(NOT EXISTS (SELECT 1 FROM public.provider_feed() f WHERE f.request_id = pg_temp.v('req')),
  'and a request that has closed is gone from every feed');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 3. A business's people stay in its country.
-- ---------------------------------------------------------------------------
INSERT INTO public.organizations (id, legal_name, country_code, registration_number_ciphertext,
                                  registration_blind_index, created_by)
VALUES ('c1410000-0000-4000-8000-0000000000aa', 'Lagos Couriers Ltd', 'NG', '\x01', '\x1410aa',
        'c1415555-5555-4555-8555-141141141141'),
       -- A second Lagos business, which has invited nobody here.
       ('c1410000-0000-4000-8000-0000000000bb', 'Ikeja Movers Ltd', 'NG', '\x02', '\x1410bb',
        'c1411111-1111-4111-8111-141141141141');
-- Two people already in Rwanda: one invited, and one a member, which only an account from before
-- 20261220140000 or a hand edit can be.
UPDATE public.profiles SET country_code = 'RW'
WHERE user_id IN ('c1418888-8888-4888-8888-141141141141', 'c1419999-9999-4999-8999-141141141141');
INSERT INTO public.organization_members (organization_id, user_id, role, status, joined_at) VALUES
  ('c1410000-0000-4000-8000-0000000000aa', 'c1415555-5555-4555-8555-141141141141', 'owner',
   'active', now()),
  ('c1410000-0000-4000-8000-0000000000aa', 'c1416666-6666-4666-8666-141141141141', 'worker',
   'invited', NULL),
  ('c1410000-0000-4000-8000-0000000000aa', 'c1417777-7777-4777-8777-141141141141', 'worker',
   'removed', now()),
  ('c1410000-0000-4000-8000-0000000000aa', 'c1418888-8888-4888-8888-141141141141', 'worker',
   'invited', NULL),
  ('c1410000-0000-4000-8000-0000000000aa', 'c1419999-9999-4999-8999-141141141141', 'worker',
   'active', now());

SELECT pg_temp.act('c1415555-5555-4555-8555-141141141141');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.change_my_country('key-pc-country-000001', 'RW')$$, 'P0001',
  'ERR_COUNTRY_CHANGE_BLOCKED', 'a member of a business cannot move out of its country');
RESET ROLE;
SELECT is((SELECT country_code::text FROM public.profiles
           WHERE user_id = 'c1415555-5555-4555-8555-141141141141'), 'NG',
  'and their profile stays where it was');

SELECT pg_temp.act('c1416666-6666-4666-8666-141141141141');
SET LOCAL ROLE authenticated;
SELECT is(public.change_my_country('key-pc-country-000002', 'RW') ->> 'changed', 'true',
  'an invitation not yet accepted holds nobody');
SELECT throws_ok($$SELECT public.accept_organization_invite('key-pc-accept-0000000001',
                     'c1410000-0000-4000-8000-0000000000aa')$$, 'P0001',
  'ERR_ORGANIZATION_COUNTRY_MISMATCH', 'but having moved away, they cannot accept it');
RESET ROLE;
SELECT ok((SELECT m.status = 'invited' FROM public.organization_members m
           WHERE m.user_id = 'c1416666-6666-4666-8666-141141141141')
          AND NOT EXISTS (SELECT 1 FROM public.provider_profiles pp
                          WHERE pp.user_id = 'c1416666-6666-4666-8666-141141141141'
                            AND pp.organization_id IS NOT NULL),
  'and nothing of the membership is written');
SELECT pg_temp.act('c1416666-6666-4666-8666-141141141141');
SET LOCAL ROLE authenticated;
SELECT is(public.change_my_country('key-pc-country-000006', 'NG') ->> 'changed', 'true',
  'they can move back to the business''s country');
SELECT is(public.accept_organization_invite('key-pc-accept-0000000002',
            'c1410000-0000-4000-8000-0000000000aa'), 'worker'::public.business_role,
  'and accept from there, so the country was the only reason');
RESET ROLE;

SELECT pg_temp.act('c1418888-8888-4888-8888-141141141141');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.accept_organization_invite('key-pc-accept-0000000003',
                     'c1410000-0000-4000-8000-0000000000aa')$$, 'P0001',
  'ERR_ORGANIZATION_COUNTRY_MISMATCH', 'nor can somebody invited from another country');
SELECT throws_ok($$SELECT public.accept_organization_invite('key-pc-accept-0000000004',
                     'c1410000-0000-4000-8000-0000000000bb')$$, 'P0001', 'ERR_ORG_NOT_FOUND',
  'and a business that has not invited them is not found, rather than in another country');
RESET ROLE;

-- A member already outside the business's country comes back to it, and goes nowhere else.
UPDATE public.countries SET status = 'live' WHERE code = 'KE';
SELECT pg_temp.act('c1419999-9999-4999-8999-141141141141');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.change_my_country('key-pc-country-000007', 'KE')$$, 'P0001',
  'ERR_COUNTRY_CHANGE_BLOCKED', 'a member in another country cannot move to a third');
SELECT is(public.change_my_country('key-pc-country-000008', 'NG') ->> 'changed', 'true',
  'but can move into the business''s own country');
RESET ROLE;

SELECT pg_temp.act('c1417777-7777-4777-8777-141141141141');
SET LOCAL ROLE authenticated;
SELECT is(public.change_my_country('key-pc-country-000003', 'RW') ->> 'changed', 'true',
  'nor does a membership that has ended');
RESET ROLE;

-- Staying put is not a change, so a member can still be told the country they are in.
SELECT pg_temp.act('c1415555-5555-4555-8555-141141141141');
SET LOCAL ROLE authenticated;
SELECT is(public.change_my_country('key-pc-country-000004', 'NG') ->> 'changed', 'false',
  'asking for the country they are already in is still answered');
RESET ROLE;

UPDATE public.organization_members SET status = 'removed'
WHERE user_id = 'c1415555-5555-4555-8555-141141141141';
SELECT pg_temp.act('c1415555-5555-4555-8555-141141141141');
SET LOCAL ROLE authenticated;
SELECT is(public.change_my_country('key-pc-country-000005', 'RW') ->> 'changed', 'true',
  'once they have left the business they can move');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
