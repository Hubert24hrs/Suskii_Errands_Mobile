-- Security pass 2026-12-18, data brief items 1-4: what a response carries.
--   1. The provider feed measures from the pickup as the card shows it, in half-kilometre bands.
--   2. A shared trip shows this job's trail, and a position only while the provider is moving
--      or working; a link needs a running job and lives four hours at most.
--   3. Ratings: own and about-me reads, `my_rating`, `provider_reviews` without ids, tag keys.
--   4. Sealed columns are not granted to clients.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(31);

INSERT INTO auth.users (id, phone) VALUES
  ('d8111111-1111-4111-8111-121812181218', '2348000121801'),   -- customer
  ('d8222222-2222-4222-8222-121812181218', '2348000121802'),   -- provider
  ('d8333333-3333-4333-8333-121812181218', '2348000121803');   -- a stranger
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'd8111111-1111-4111-8111-121812181218';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'd8222222-2222-4222-8222-121812181218';
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id = 'd8333333-3333-4333-8333-121812181218';
INSERT INTO public.provider_profiles (user_id) VALUES ('d8222222-2222-4222-8222-121812181218');
INSERT INTO public.provider_services (provider_id, category_id)
SELECT 'd8222222-2222-4222-8222-121812181218', sc.id
FROM public.service_categories sc WHERE sc.key = 'errands_delivery';

CREATE TEMP TABLE ex (name text PRIMARY KEY, val text);
GRANT ALL ON ex TO authenticated, anon;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT val::uuid FROM ex WHERE name = p_name;
$fn$;
-- Put the provider somewhere, freshly.
CREATE FUNCTION pg_temp.stand(p_lat double precision, p_lng double precision) RETURNS void
LANGUAGE sql AS $fn$
  INSERT INTO public.provider_live_location (provider_id, pos, updated_at)
  VALUES ('d8222222-2222-4222-8222-121812181218',
          extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)::extensions.geography,
          now())
  ON CONFLICT (provider_id) DO UPDATE SET pos = excluded.pos, updated_at = now();
$fn$;
-- What the provider's feed says about the request, for a given radius.
CREATE FUNCTION pg_temp.feed_distance(p_radius integer) RETURNS integer LANGUAGE plpgsql AS $fn$
DECLARE v integer;
BEGIN
  PERFORM pg_temp.act('d8222222-2222-4222-8222-121812181218');
  SET LOCAL ROLE authenticated;
  SELECT f.distance_m INTO v FROM public.provider_feed(20, p_radius) f
  WHERE f.request_id = pg_temp.v('r');
  RESET ROLE;
  RETURN v;
END $fn$;

-- ---------------------------------------------------------------------------
-- 1. The feed. The pickup is (6.4459, 3.4750); the card shows (6.45, 3.48).
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('d8111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
INSERT INTO ex VALUES ('r', public.create_request('key-1218-ex-create-r-001', 'errands_delivery',
  'Take a parcel to Ikoyi', '12 Admiralty Way', p_pickup_lat => 6.4459, p_pickup_lng => 3.4750,
  p_destination_lat => 6.4531, p_destination_lng => 3.4356)::text);
SELECT public.publish_request(pg_temp.v('r'), 'key-1218-ex-publish-r-01');
RESET ROLE;

SELECT pg_temp.stand(6.45, 3.48);
SELECT is(pg_temp.feed_distance(150), 500,
  'standing on the shown point: the card is there (the radius is whole kilometres) at one band');
SELECT pg_temp.stand(6.4459, 3.4750);
SELECT is(pg_temp.feed_distance(5000), 500,
  'standing on the exact pickup reads the same as standing on the shown point');
SELECT pg_temp.stand(6.45, 3.50);
SELECT is(pg_temp.feed_distance(5000), 2000,
  'two kilometres east of the shown point reads as 2000 m: measured from the shown point, banded');
SELECT is(pg_temp.feed_distance(1500), NULL::integer,
  'and a 1.5 km radius is 2 km, which the shown point is just outside');
SELECT is(pg_temp.feed_distance(2500), 2000, 'while 2.5 km is 3 km, which it is inside');
SELECT is((SELECT count(*)::int FROM (SELECT pg_temp.feed_distance(r) AS d
                                      FROM generate_series(100, 9100, 1000) r) x
           WHERE x.d % 500 <> 0), 0, 'every distance the feed returns is a whole band');

-- ---------------------------------------------------------------------------
-- 2. The shared trip, on a funded job.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('d8222222-2222-4222-8222-121812181218');
SET LOCAL ROLE authenticated;
INSERT INTO ex VALUES ('o', public.create_offer('key-1218-ex-offer-o-0001', pg_temp.v('r'),
  500000, NULL)::text);
RESET ROLE;
SELECT pg_temp.act('d8111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-1218-ex-accept-o-001', pg_temp.v('o'));
RESET ROLE;
SELECT is(private.mark_paid_held(pg_temp.v('r')), 'assigned'::public.job_status,
  'the job is funded and assigned');

SELECT pg_temp.act('d8111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
INSERT INTO ex VALUES ('t', public.create_trip_share('key-1218-ex-share-t-0001', pg_temp.v('r'),
  1440) ->> 'token');
RESET ROLE;
SELECT ok((SELECT l.expires_at <= now() + interval '240 minutes' FROM public.trip_share_links l
           WHERE l.request_id = pg_temp.v('r')), 'a link asked for a day lives four hours');

-- The provider's global position is somewhere else entirely; this job's trail is at the pickup.
SELECT pg_temp.stand(6.60, 3.30);
INSERT INTO public.location_samples (request_id, provider_id, pos)
VALUES (pg_temp.v('r'), 'd8222222-2222-4222-8222-121812181218',
        extensions.ST_SetSRID(extensions.ST_MakePoint(3.4700, 6.4400), 4326)::extensions.geography);

SET LOCAL ROLE anon;
SELECT is((SELECT count(*)::int FROM public.get_shared_trip((SELECT val FROM ex WHERE name = 't'))),
  1, 'while assigned the link shows the job');
SELECT is((SELECT provider_lat FROM public.get_shared_trip((SELECT val FROM ex WHERE name = 't'))),
  NULL::double precision, 'but no position before the provider sets off');
RESET ROLE;

UPDATE public.requests SET status = 'en_route' WHERE id = pg_temp.v('r');
UPDATE public.jobs SET en_route_at = now() + interval '1 second' WHERE request_id = pg_temp.v('r');
SET LOCAL ROLE anon;
SELECT is((SELECT provider_lat FROM public.get_shared_trip((SELECT val FROM ex WHERE name = 't'))),
  NULL::double precision, 'nor then the place they were at before');
RESET ROLE;
UPDATE public.jobs SET en_route_at = now() WHERE request_id = pg_temp.v('r');
SET LOCAL ROLE anon;
SELECT is((SELECT round(provider_lat::numeric, 4)
           FROM public.get_shared_trip((SELECT val FROM ex WHERE name = 't'))),
  6.4400, 'en route, the position is this job''s latest sample');
SELECT isnt((SELECT round(provider_lat::numeric, 2)
             FROM public.get_shared_trip((SELECT val FROM ex WHERE name = 't'))),
  6.60, 'and never the provider''s position outside the job');
RESET ROLE;

-- Straight to the status: the proof rules are another file's business.
ALTER TABLE public.requests DISABLE TRIGGER requests_require_proofs;
UPDATE public.requests SET status = 'completed_by_provider' WHERE id = pg_temp.v('r');
ALTER TABLE public.requests ENABLE TRIGGER requests_require_proofs;
SET LOCAL ROLE anon;
SELECT is((SELECT status FROM public.get_shared_trip((SELECT val FROM ex WHERE name = 't'))),
  'completed_by_provider'::public.job_status, 'once the work is done the viewer sees that');
SELECT is((SELECT provider_lat FROM public.get_shared_trip((SELECT val FROM ex WHERE name = 't'))),
  NULL::double precision, 'without a position');
RESET ROLE;

SELECT pg_temp.act('d8111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.create_trip_share('key-1218-ex-share-t-0002',
    (SELECT val::uuid FROM ex WHERE name = 'r'))$$,
  'P0001', 'ERR_JOB_NOT_FOUND', 'and no new link is made for a job that is no longer running');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 3. Ratings. One published rating each way on the job.
-- ---------------------------------------------------------------------------
INSERT INTO public.ratings (request_id, rater_id, ratee_id, direction, stars, tags, comment,
                            visible_at)
VALUES (pg_temp.v('r'), 'd8111111-1111-4111-8111-121812181218',
        'd8222222-2222-4222-8222-121812181218', 'customer_to_provider', 5,
        ARRAY['ratingTagPunctual'], 'Quick and careful', now() - interval '1 minute'),
       (pg_temp.v('r'), 'd8222222-2222-4222-8222-121812181218',
        'd8111111-1111-4111-8111-121812181218', 'provider_to_customer', 4,
        '{}'::text[], NULL, now() - interval '1 minute');

SELECT pg_temp.act('d8333333-3333-4333-8333-121812181218');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.ratings), 0,
  'a stranger cannot list ratings between other people');
SELECT is((SELECT count(*)::int FROM public.my_rating(pg_temp.v('r'))), 0,
  'and has no rating of their own on the job');
SELECT is((SELECT stars FROM public.provider_reviews('d8222222-2222-4222-8222-121812181218')),
  5::smallint, 'but reads the provider''s published review');
SELECT is((SELECT count(*)::int FROM public.provider_reviews('d8111111-1111-4111-8111-121812181218')),
  0, 'and nothing a provider wrote about a customer');
RESET ROLE;
SELECT is((SELECT array_agg(a.n ORDER BY a.n)
           FROM pg_proc p, unnest(p.proargnames) AS a(n)
           WHERE p.oid = 'public.provider_reviews(uuid, integer, timestamptz)'::regprocedure
             AND a.n NOT LIKE 'p\_%'),
  ARRAY['comment', 'stars', 'tags', 'visible_at']::text[],
  'a review carries no ids, no request and no moderation detail');

SELECT pg_temp.act('d8222222-2222-4222-8222-121812181218');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.ratings), 2,
  'the provider reads their own rating and the published one about them');
RESET ROLE;
SELECT pg_temp.act('d8111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
SELECT is((SELECT stars FROM public.my_rating(pg_temp.v('r'))), 5::smallint,
  'the customer reads their own rating through my_rating');
RESET ROLE;

SELECT throws_ok($$UPDATE public.ratings SET tags = ARRAY['anything at all']
                   WHERE stars = 5 AND request_id = (SELECT val::uuid FROM ex WHERE name = 'r')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a tag is one of the six keys the apps offer');
SELECT lives_ok($$UPDATE public.ratings SET visible_at = now()
                  WHERE request_id = (SELECT val::uuid FROM ex WHERE name = 'r')$$,
  'and the rule does not stand in the way of other updates');

-- ---------------------------------------------------------------------------
-- 4. Sealed columns.
-- ---------------------------------------------------------------------------
SELECT ok(NOT has_column_privilege('authenticated', 'public.organizations',
  'registration_number_ciphertext', 'SELECT'), 'organisations: no registration ciphertext');
SELECT ok(NOT has_column_privilege('authenticated', 'public.organizations',
  'registration_blind_index', 'SELECT'), 'organisations: no registration blind index');
SELECT ok(NOT has_column_privilege('authenticated', 'public.organizations',
  'tax_id_ciphertext', 'SELECT'), 'organisations: no tax id ciphertext');
SELECT ok(has_column_privilege('authenticated', 'public.organizations',
  'registration_masked', 'SELECT'), 'organisations: the masked registration stays');
SELECT ok(NOT has_column_privilege('authenticated', 'public.vehicles', 'plate_ciphertext', 'SELECT')
          AND NOT has_column_privilege('authenticated', 'public.vehicles', 'plate_blind_index', 'SELECT')
          AND has_column_privilege('authenticated', 'public.vehicles', 'plate_masked', 'SELECT'),
  'vehicles: the masked plate only');
SELECT ok(NOT has_column_privilege('authenticated', 'public.trusted_contacts', 'phone_ciphertext', 'SELECT')
          AND NOT has_column_privilege('authenticated', 'public.trusted_contacts', 'phone_blind_index', 'SELECT')
          AND has_column_privilege('authenticated', 'public.trusted_contacts', 'phone_masked', 'SELECT'),
  'trusted contacts: the masked phone only');

SELECT * FROM finish();
ROLLBACK;
