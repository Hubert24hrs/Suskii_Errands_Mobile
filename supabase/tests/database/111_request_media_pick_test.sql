-- Audit 2026-12-14 B.6, the rows (20261215120100): while the customer's pick stands, a request's
-- `request_media` rows are closed to every provider but the picked one, as its photos already were
-- (20261214120100) and its feed card has been since picks began (20261210190000). A provider who
-- bid and was not picked reads none of them until the pick is released, and none once a pick ends
-- in agreement. The customer, the picked (later assigned) provider and staff keep reading them.
-- Where the pick decides a provider's access, the row count is paired with the storage check on
-- the same photo: the row and the object it describes must agree.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(17);

INSERT INTO auth.users (id, phone) VALUES
  ('b6111111-1111-4111-8111-111111111111', '2348000111101'),   -- customer
  ('b6222222-2222-4222-8222-111111111111', '2348000111102'),   -- A: picked first, walks away
  ('b6333333-3333-4333-8333-111111111111', '2348000111103'),   -- B: picked second, gets the job
  ('b6444444-4444-4444-8444-111111111111', '2348000111104');   -- a super admin
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'b6111111-1111-4111-8111-111111111111';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id IN ('b6222222-2222-4222-8222-111111111111', 'b6333333-3333-4333-8333-111111111111');
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id = 'b6444444-4444-4444-8444-111111111111';
INSERT INTO public.provider_profiles (user_id) VALUES
  ('b6222222-2222-4222-8222-111111111111'),
  ('b6333333-3333-4333-8333-111111111111');
-- Both offer the request's own service, so the storage check's feed test admits either of them
-- whenever the pick does.
INSERT INTO public.provider_services (provider_id, category_id)
SELECT x.p, sc.id
FROM unnest(ARRAY['b6222222-2222-4222-8222-111111111111',
                  'b6333333-3333-4333-8333-111111111111']::uuid[]) AS x(p)
CROSS JOIN public.service_categories sc
WHERE sc.key = 'errands_delivery';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('b6444444-4444-4444-8444-111111111111', ARRAY['super_admin']::public.admin_role[], NULL);

CREATE TEMP TABLE pm (name text PRIMARY KEY, val text);
GRANT ALL ON pm TO authenticated, service_role;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT val::uuid FROM pm WHERE name = p_name;
$fn$;

SELECT pg_temp.act('b6111111-1111-4111-8111-111111111111');
SET LOCAL ROLE authenticated;
INSERT INTO pm VALUES ('req', public.create_request('key-111-create-req-0001', 'errands_delivery',
  'Take a parcel to Ikoyi', '12 Admiralty Way', p_pickup_lat => 6.45, p_pickup_lng => 3.39,
  p_media_paths => ARRAY['b6111111-1111-4111-8111-111111111111/parcel.jpg'])::text);
SELECT public.publish_request(pg_temp.v('req'), 'key-111-publish-req-001');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- No pick yet: both bidders are matched and read the row describing the photo on their card.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b6222222-2222-4222-8222-111111111111');
SET LOCAL ROLE authenticated;
INSERT INTO pm VALUES ('oa', public.create_offer('key-111-offer-a-000001', pg_temp.v('req'),
  800000)::text);
SELECT is((SELECT count(*)::int FROM public.request_media WHERE request_id = pg_temp.v('req')), 1,
  'before any pick, a provider who bid reads the media row');
RESET ROLE;

SELECT pg_temp.act('b6333333-3333-4333-8333-111111111111');
SET LOCAL ROLE authenticated;
INSERT INTO pm VALUES ('ob', public.create_offer('key-111-offer-b-000001', pg_temp.v('req'),
  850000)::text);
SELECT is((SELECT count(*)::int FROM public.request_media WHERE request_id = pg_temp.v('req')), 1,
  'and so does the other bidder');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The customer counters A: the pick. From here the request is A's alone.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b6111111-1111-4111-8111-111111111111');
SET LOCAL ROLE authenticated;
INSERT INTO pm VALUES ('ca', public.counter_offer('key-111-counter-a-0001', pg_temp.v('oa'),
  750000)::text);
RESET ROLE;
SELECT is((SELECT t.provider_id FROM public.requests r
           JOIN public.offer_threads t ON t.id = r.picked_thread_id
           WHERE r.id = pg_temp.v('req')),
  'b6222222-2222-4222-8222-111111111111'::uuid, 'countering A picks A');

SELECT pg_temp.act('b6333333-3333-4333-8333-111111111111');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.request_media WHERE request_id = pg_temp.v('req')), 0,
  'while A is picked, B reads no media row of the request');
SELECT ok(NOT private.may_read_request_media('b6111111-1111-4111-8111-111111111111/parcel.jpg'),
  'which agrees with the photo itself, already closed to B during the pick');
RESET ROLE;

SELECT pg_temp.act('b6222222-2222-4222-8222-111111111111');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.request_media WHERE request_id = pg_temp.v('req')), 1,
  'the picked provider still reads the row');
SELECT ok(private.may_read_request_media('b6111111-1111-4111-8111-111111111111/parcel.jpg'),
  'and the photo');
RESET ROLE;

SELECT pg_temp.act('b6111111-1111-4111-8111-111111111111');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.request_media WHERE request_id = pg_temp.v('req')), 1,
  'the customer reads their own media during the pick');
RESET ROLE;

SELECT pg_temp.act('b6444444-4444-4444-8444-111111111111');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.request_media WHERE request_id = pg_temp.v('req')), 1,
  'and so does a super admin: the pick narrows providers, not staff');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- A declines the counter: the pick is released and the request reopens to B.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b6222222-2222-4222-8222-111111111111');
SET LOCAL ROLE authenticated;
SELECT public.decline_offer('key-111-decline-ca-001', pg_temp.v('ca'));
RESET ROLE;
SELECT is((SELECT picked_thread_id FROM public.requests WHERE id = pg_temp.v('req')), NULL,
  'a declined pick is released');

SELECT pg_temp.act('b6333333-3333-4333-8333-111111111111');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.request_media WHERE request_id = pg_temp.v('req')), 1,
  'after the release B reads the media row again');
SELECT ok(private.may_read_request_media('b6111111-1111-4111-8111-111111111111/parcel.jpg'),
  'and the photo again');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The customer picks B, B accepts the counter and the job is funded. A pick that ends in
-- agreement is never released, so the request stays B's alone.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b6111111-1111-4111-8111-111111111111');
SET LOCAL ROLE authenticated;
INSERT INTO pm VALUES ('cb', public.counter_offer('key-111-counter-b-0001', pg_temp.v('ob'),
  800000)::text);
RESET ROLE;
SELECT is((SELECT t.provider_id FROM public.requests r
           JOIN public.offer_threads t ON t.id = r.picked_thread_id
           WHERE r.id = pg_temp.v('req')),
  'b6333333-3333-4333-8333-111111111111'::uuid, 'countering B picks B');

SELECT pg_temp.act('b6333333-3333-4333-8333-111111111111');
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-111-accept-cb-0001', pg_temp.v('cb'));
RESET ROLE;
SELECT is(private.mark_paid_held(pg_temp.v('req')), 'assigned'::public.job_status,
  'B''s job is funded and assigned');

SELECT pg_temp.act('b6222222-2222-4222-8222-111111111111');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.request_media WHERE request_id = pg_temp.v('req')), 0,
  'once B''s pick ends in agreement, A reads no media row');
SELECT ok(NOT private.may_read_request_media('b6111111-1111-4111-8111-111111111111/parcel.jpg'),
  'which agrees with the photo');
RESET ROLE;

SELECT pg_temp.act('b6333333-3333-4333-8333-111111111111');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.request_media WHERE request_id = pg_temp.v('req')), 1,
  'the assigned provider reads it');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
