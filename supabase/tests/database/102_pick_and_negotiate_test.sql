-- Pick, then negotiate (20261210190000): who hears about a request, the pick that hides it from
-- everybody else, and the release that brings it and the frozen bids back.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(27);

INSERT INTO auth.users (id, phone) VALUES
  ('c1111111-1111-4111-8111-102102102102', '2348000102101'),   -- customer
  ('c2222222-2222-4222-8222-102102102102', '2348000102102'),   -- A: shopping, offline, old fix
  ('c3333333-3333-4333-8333-102102102102', '2348000102103'),   -- B: errands (related), online
  ('c4444444-4444-4444-8444-102102102102', '2348000102104'),   -- C: cleaning (unrelated)
  ('c5555555-5555-4555-8555-102102102102', '2348000102105'),   -- D: shopping, 80 km away
  ('c6666666-6666-4666-8666-102102102102', '2348000102106');   -- a super admin
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'c1111111-1111-4111-8111-102102102102';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id IN ('c2222222-2222-4222-8222-102102102102', 'c3333333-3333-4333-8333-102102102102',
                  'c4444444-4444-4444-8444-102102102102', 'c5555555-5555-4555-8555-102102102102');
INSERT INTO public.provider_profiles (user_id, online) VALUES
  ('c2222222-2222-4222-8222-102102102102', false),
  ('c3333333-3333-4333-8333-102102102102', true),
  ('c4444444-4444-4444-8444-102102102102', true),
  ('c5555555-5555-4555-8555-102102102102', true);
INSERT INTO public.provider_services (provider_id, category_id)
SELECT x.p, sc.id FROM (VALUES
  ('c2222222-2222-4222-8222-102102102102'::uuid, 'shopping'),
  ('c3333333-3333-4333-8333-102102102102'::uuid, 'errands_delivery'),
  ('c4444444-4444-4444-8444-102102102102'::uuid, 'cleaning_laundry'),
  ('c5555555-5555-4555-8555-102102102102'::uuid, 'shopping')) AS x(p, k)
JOIN public.service_categories sc ON sc.key = x.k;
-- Lagos (6.45, 3.39). A's last fix is a day old: offline providers hear too.
INSERT INTO public.provider_live_location (provider_id, pos, updated_at) VALUES
  ('c2222222-2222-4222-8222-102102102102',
   extensions.ST_SetSRID(extensions.ST_MakePoint(3.40, 6.46), 4326)::extensions.geography,
   now() - interval '1 day'),
  ('c3333333-3333-4333-8333-102102102102',
   extensions.ST_SetSRID(extensions.ST_MakePoint(3.39, 6.45), 4326)::extensions.geography, now()),
  ('c4444444-4444-4444-8444-102102102102',
   extensions.ST_SetSRID(extensions.ST_MakePoint(3.39, 6.45), 4326)::extensions.geography, now()),
  ('c5555555-5555-4555-8555-102102102102',
   extensions.ST_SetSRID(extensions.ST_MakePoint(3.39, 7.17), 4326)::extensions.geography, now());
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('c6666666-6666-4666-8666-102102102102', ARRAY['super_admin']::public.admin_role[], NULL);

CREATE TEMP TABLE pn (name text PRIMARY KEY, val text);
GRANT ALL ON pn TO authenticated, service_role;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT val::uuid FROM pn WHERE name = p_name;
$fn$;

SELECT ok(EXISTS (SELECT 1 FROM public.service_category_related r
                  JOIN public.service_categories a ON a.id = r.category_id AND a.key = 'shopping'
                  JOIN public.service_categories b ON b.id = r.related_id
                   AND b.key = 'errands_delivery'),
  'shopping is related to errands and delivery');

-- ---------------------------------------------------------------------------
-- Publishing tells everyone in range of the service or a related one, online or not.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1111111-1111-4111-8111-102102102102');
SET LOCAL ROLE authenticated;
INSERT INTO pn VALUES ('req', public.create_request('key-pn-req-0000000001', 'shopping',
  'Buy water and paper for the office', 'Shoprite Lekki', p_pickup_lat => 6.45,
  p_pickup_lng => 3.39)::text);
SELECT public.publish_request(pg_temp.v('req'), 'key-pn-pub-0000000001');
RESET ROLE;

SELECT ok(EXISTS (SELECT 1 FROM private.request_fanouts
                  WHERE request_id = pg_temp.v('req')
                    AND provider_id = 'c2222222-2222-4222-8222-102102102102'),
  'an offline provider of the service is told');
SELECT ok(EXISTS (SELECT 1 FROM private.request_fanouts
                  WHERE request_id = pg_temp.v('req')
                    AND provider_id = 'c3333333-3333-4333-8333-102102102102'),
  'a provider of a related service is told');
SELECT ok(NOT EXISTS (SELECT 1 FROM private.request_fanouts
                      WHERE request_id = pg_temp.v('req')
                        AND provider_id = 'c4444444-4444-4444-8444-102102102102'),
  'an unrelated service is not');
SELECT ok(NOT EXISTS (SELECT 1 FROM private.request_fanouts
                      WHERE request_id = pg_temp.v('req')
                        AND provider_id = 'c5555555-5555-4555-8555-102102102102'),
  'nor anybody beyond the widest radius');
SELECT ok(EXISTS (SELECT 1 FROM public.notifications n
                  WHERE n.user_id = 'c2222222-2222-4222-8222-102102102102'
                    AND n.kind = 'request_matched'),
  'and the telling is a notification in their inbox');

-- Both bid. A opens the app, which sends a fresh fix.
UPDATE public.provider_live_location SET updated_at = now()
WHERE provider_id = 'c2222222-2222-4222-8222-102102102102';
SELECT pg_temp.act('c2222222-2222-4222-8222-102102102102');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.provider_feed(20, 5000)
           WHERE request_id = pg_temp.v('req')), 1, 'A sees it in the feed');
INSERT INTO pn VALUES ('oa', public.create_offer('key-pn-offer-a-00001', pg_temp.v('req'),
  1300000)::text);
RESET ROLE;
SELECT pg_temp.act('c3333333-3333-4333-8333-102102102102');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.provider_feed(20, 5000)
           WHERE request_id = pg_temp.v('req')), 1, 'B sees it through the related service');
INSERT INTO pn VALUES ('ob', public.create_offer('key-pn-offer-b-00001', pg_temp.v('req'),
  1400000)::text);
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The customer counters A: that is the pick.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1111111-1111-4111-8111-102102102102');
SET LOCAL ROLE authenticated;
INSERT INTO pn VALUES ('ca', public.counter_offer('key-pn-counter-a-001', pg_temp.v('oa'),
  1250000)::text);
RESET ROLE;
SELECT is((SELECT t.provider_id FROM public.requests r
           JOIN public.offer_threads t ON t.id = r.picked_thread_id
           WHERE r.id = pg_temp.v('req')),
  'c2222222-2222-4222-8222-102102102102'::uuid, 'countering A picks A');

SELECT pg_temp.act('c1111111-1111-4111-8111-102102102102');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.counter_offer('key-pn-counter-b-001', %L, 1300000)$$,
  pg_temp.v('ob')), 'P0001', 'ERR_PICK_ACTIVE',
  'while A is picked the customer cannot also haggle with B');
RESET ROLE;

SELECT pg_temp.act('c3333333-3333-4333-8333-102102102102');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.provider_feed(20, 5000)
           WHERE request_id = pg_temp.v('req')), 0, 'the request has left B''s feed');
SELECT throws_ok(format($$SELECT public.withdraw_offer('key-pn-wd-b-00000001', %L)$$,
  pg_temp.v('ob')) || '; SELECT public.create_offer(''key-pn-offer-b-00002'', '''
  || pg_temp.v('req') || ''', 1350000)', 'P0001', 'ERR_REQUEST_ON_HOLD',
  'and B cannot bid again on it');
RESET ROLE;

SELECT pg_temp.act('c2222222-2222-4222-8222-102102102102');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.provider_feed(20, 5000)
           WHERE request_id = pg_temp.v('req')), 1, 'A, the picked provider, still sees it');
RESET ROLE;

-- B's bid is frozen, not lost: it does not expire while the pick stands.
UPDATE public.offers SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.v('ob');
SELECT private.expire_offers();
SELECT is((SELECT status FROM public.offers WHERE id = pg_temp.v('ob')),
  'pending'::public.offer_status, 'a frozen bid does not age');

-- ---------------------------------------------------------------------------
-- A walks away: the pick is released, B's bid comes back with a fresh clock, B is told.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c2222222-2222-4222-8222-102102102102');
SET LOCAL ROLE authenticated;
SELECT public.decline_offer('key-pn-decline-a-001', pg_temp.v('ca'));
RESET ROLE;
SELECT is((SELECT picked_thread_id FROM public.requests WHERE id = pg_temp.v('req')), NULL,
  'a declined pick is released');
SELECT ok((SELECT o.expires_at >= now() + make_interval(secs => sc.offer_ttl_seconds - 60)
           FROM public.offers o JOIN public.service_categories sc ON sc.key = 'shopping'
           WHERE o.id = pg_temp.v('ob')),
  'B''s bid is live again with a fresh turn of the service''s own length');
SELECT ok(EXISTS (SELECT 1 FROM public.notifications n
                  WHERE n.user_id = 'c3333333-3333-4333-8333-102102102102'
                    AND n.title_key = 'notifRequestReopenedTitle'),
  'B is told the request is open again');
SELECT pg_temp.act('c3333333-3333-4333-8333-102102102102');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.provider_feed(20, 5000)
           WHERE request_id = pg_temp.v('req')), 1, 'and sees it in the feed again');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The customer picks B, then chooses another: released again.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1111111-1111-4111-8111-102102102102');
SET LOCAL ROLE authenticated;
INSERT INTO pn VALUES ('cb', public.counter_offer('key-pn-counter-b-002', pg_temp.v('ob'),
  1300000)::text);
RESET ROLE;
SELECT isnt((SELECT picked_thread_id FROM public.requests WHERE id = pg_temp.v('req')), NULL,
  'countering B picks B');
SELECT pg_temp.act('c1111111-1111-4111-8111-102102102102');
SET LOCAL ROLE authenticated;
SELECT is(public.release_pick('key-pn-release-00001', pg_temp.v('req')), true,
  'the customer can choose another');
RESET ROLE;
SELECT is((SELECT picked_thread_id FROM public.requests WHERE id = pg_temp.v('req')), NULL,
  'and the request is open again');
SELECT is((SELECT status FROM public.offers WHERE id = pg_temp.v('cb')),
  'withdrawn'::public.offer_status, 'their outstanding counter is withdrawn');

-- B's thread is still open (only A declined), so B bids again; a turn that runs out releases
-- the pick too.
SELECT pg_temp.act('c3333333-3333-4333-8333-102102102102');
SET LOCAL ROLE authenticated;
INSERT INTO pn VALUES ('ob2', public.create_offer('key-pn-offer-b-00003', pg_temp.v('req'),
  1280000)::text);
RESET ROLE;
SELECT pg_temp.act('c1111111-1111-4111-8111-102102102102');
SET LOCAL ROLE authenticated;
INSERT INTO pn VALUES ('cb2', public.counter_offer('key-pn-counter-b-003', pg_temp.v('ob2'),
  1200000)::text);
RESET ROLE;
UPDATE public.offers SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.v('cb2');
SELECT private.expire_offers();
SELECT is((SELECT picked_thread_id FROM public.requests WHERE id = pg_temp.v('req')), NULL,
  'a turn that runs out releases the pick');

-- Accepting still settles it, picked or not.
SELECT pg_temp.act('c3333333-3333-4333-8333-102102102102');
SET LOCAL ROLE authenticated;
INSERT INTO pn VALUES ('ob3', public.create_offer('key-pn-offer-b-00004', pg_temp.v('req'),
  1250000)::text);
RESET ROLE;
SELECT pg_temp.act('c1111111-1111-4111-8111-102102102102');
SET LOCAL ROLE authenticated;
SELECT is(public.accept_offer('key-pn-accept-000001', pg_temp.v('ob3')),
  'agreed'::public.job_status, 'the customer can still just accept a bid at its price');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The related list is the super admin's.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1111111-1111-4111-8111-102102102102');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.set_related_categories('key-pn-rel-000000001', 'moving',
  ARRAY['transportation'])$$, '42501', 'ERR_PERMISSION_DENIED', 'a customer cannot edit it');
RESET ROLE;
SELECT pg_temp.act('c6666666-6666-4666-8666-102102102102');
SET LOCAL ROLE authenticated;
SELECT is(public.set_related_categories('key-pn-rel-000000002', 'cleaning_laundry',
  ARRAY['moving']), 1, 'a super admin sets a service''s related list');
RESET ROLE;
SELECT ok(EXISTS (SELECT 1 FROM public.service_category_related r
                  JOIN public.service_categories a ON a.id = r.category_id AND a.key = 'moving'
                  JOIN public.service_categories b ON b.id = r.related_id
                   AND b.key = 'cleaning_laundry'), 'and both directions are kept');

SELECT * FROM finish();
ROLLBACK;
