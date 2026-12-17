-- Audit 2026-12-14 B.5: a bid frozen by a pick stays frozen. While the customer negotiates with
-- the provider they picked, the other bids' clocks run out. The sweep leaves them alone and the
-- release gives them a fresh turn, so accepting or countering one must not read the stale clock:
-- accepting still settles the request at the bid's price, and countering is the pick's refusal
-- (ERR_PICK_ACTIVE), not an expiry. The picked thread's own turn, and any bid when nothing is
-- picked, still run out.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(19);

INSERT INTO auth.users (id, phone) VALUES
  ('b1111111-1111-4111-8111-110110110110', '2348000110101'),   -- customer
  ('b2222222-2222-4222-8222-110110110110', '2348000110102'),   -- A, the one picked
  ('b3333333-3333-4333-8333-110110110110', '2348000110103'),   -- B, whose bid is frozen
  ('b4444444-4444-4444-8444-110110110110', '2348000110104');   -- C, never bids
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'b1111111-1111-4111-8111-110110110110';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id IN ('b2222222-2222-4222-8222-110110110110', 'b3333333-3333-4333-8333-110110110110',
                  'b4444444-4444-4444-8444-110110110110');
INSERT INTO public.provider_profiles (user_id, online) VALUES
  ('b2222222-2222-4222-8222-110110110110', true),
  ('b3333333-3333-4333-8333-110110110110', true),
  ('b4444444-4444-4444-8444-110110110110', true);
INSERT INTO public.provider_services (provider_id, category_id)
SELECT x.p, sc.id FROM (VALUES
  ('b2222222-2222-4222-8222-110110110110'::uuid),
  ('b3333333-3333-4333-8333-110110110110'::uuid),
  ('b4444444-4444-4444-8444-110110110110'::uuid)) AS x(p)
JOIN public.service_categories sc ON sc.key = 'shopping';
INSERT INTO public.provider_live_location (provider_id, pos, updated_at)
SELECT x.p, extensions.ST_SetSRID(extensions.ST_MakePoint(3.39, 6.45), 4326)::extensions.geography,
       now()
FROM (VALUES
  ('b2222222-2222-4222-8222-110110110110'::uuid),
  ('b3333333-3333-4333-8333-110110110110'::uuid),
  ('b4444444-4444-4444-8444-110110110110'::uuid)) AS x(p);

CREATE TEMP TABLE fb (name text PRIMARY KEY, val text);
GRANT ALL ON fb TO authenticated, service_role;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT val::uuid FROM fb WHERE name = p_name;
$fn$;
-- A published shopping request with a bid from A and a bid from B; ids saved as <tag>.req,
-- <tag>.oa and <tag>.ob.
CREATE FUNCTION pg_temp.open_request(p_tag text) RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_req uuid;
BEGIN
  PERFORM pg_temp.act('b1111111-1111-4111-8111-110110110110');
  v_req := public.create_request('key-fb-req-' || p_tag || '-00000001', 'shopping',
    'Buy water and bread for the office', 'Shoprite Lekki', p_pickup_lat => 6.45,
    p_pickup_lng => 3.39);
  PERFORM public.publish_request(v_req, 'key-fb-pub-' || p_tag || '-00000001');
  INSERT INTO fb VALUES (p_tag || '.req', v_req::text);
  PERFORM pg_temp.act('b2222222-2222-4222-8222-110110110110');
  INSERT INTO fb VALUES (p_tag || '.oa',
    public.create_offer('key-fb-oa-' || p_tag || '-000000001', v_req, 1300000)::text);
  PERFORM pg_temp.act('b3333333-3333-4333-8333-110110110110');
  INSERT INTO fb VALUES (p_tag || '.ob',
    public.create_offer('key-fb-ob-' || p_tag || '-000000001', v_req, 1400000)::text);
END $fn$;

-- ---------------------------------------------------------------------------
-- 1. During the pick: B's clock runs out, and B's bid is still there to be taken.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.open_request('r1');
SELECT pg_temp.act('b1111111-1111-4111-8111-110110110110');
INSERT INTO fb VALUES ('r1.ca', public.counter_offer('key-fb-ca-r1-000000001', pg_temp.v('r1.oa'),
  1250000)::text);
RESET ROLE;

UPDATE public.offers SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.v('r1.ob');
SELECT private.expire_offers();
SELECT is((SELECT status FROM public.offers WHERE id = pg_temp.v('r1.ob')),
  'pending'::public.offer_status, 'the sweep leaves a frozen bid alone after its clock runs out');

SELECT pg_temp.act('b1111111-1111-4111-8111-110110110110');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.counter_offer('key-fb-cb-r1-000000001', %L, 1300000)$$,
  pg_temp.v('r1.ob')), 'P0001', 'ERR_PICK_ACTIVE',
  'countering a frozen bid is refused for the pick, not reported as expired');
RESET ROLE;

SELECT pg_temp.act('b4444444-4444-4444-8444-110110110110');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.create_offer('key-fb-oc-r1-000000001', %L, 1200000)$$,
  pg_temp.v('r1.req')), 'P0001', 'ERR_REQUEST_ON_HOLD',
  'and nobody else may bid while the pick stands');
RESET ROLE;

SELECT pg_temp.act('b1111111-1111-4111-8111-110110110110');
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.accept_offer('key-fb-acc-r1-000000001', %L)$$,
  pg_temp.v('r1.ob')),
  'the customer can still accept a frozen bid at its price after its clock ran out');
RESET ROLE;
SELECT is((SELECT status FROM public.offers WHERE id = pg_temp.v('r1.ob')),
  'accepted'::public.offer_status, 'the frozen bid wins');
SELECT is((SELECT status::text || '/' || coalesce(status_reason, '') FROM public.offers
           WHERE id = pg_temp.v('r1.ca')),
  'expired/sibling_accepted', 'and the counter to A loses in the same transaction');
SELECT is((SELECT status FROM public.requests WHERE id = pg_temp.v('r1.req')),
  'agreed'::public.job_status, 'the request is agreed');

-- ---------------------------------------------------------------------------
-- 2. The picked thread's own turn still runs out; the sweep that ends it brings B back.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.open_request('r2');
SELECT pg_temp.act('b1111111-1111-4111-8111-110110110110');
INSERT INTO fb VALUES ('r2.ca', public.counter_offer('key-fb-ca-r2-000000001', pg_temp.v('r2.oa'),
  1250000)::text);
RESET ROLE;
UPDATE public.offers SET expires_at = now() - interval '1 minute'
WHERE id IN (pg_temp.v('r2.ca'), pg_temp.v('r2.ob'));

SELECT pg_temp.act('b2222222-2222-4222-8222-110110110110');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.accept_offer('key-fb-acc-a-r2-0000001', %L)$$,
  pg_temp.v('r2.ca')), 'P0001', 'ERR_OFFER_EXPIRED',
  'the picked provider cannot accept a counter whose turn ran out');
RESET ROLE;

SELECT private.expire_offers();
SELECT is((SELECT status FROM public.offers WHERE id = pg_temp.v('r2.ca')),
  'expired'::public.offer_status, 'the sweep expires the turn that ran out');
SELECT is((SELECT picked_thread_id FROM public.requests WHERE id = pg_temp.v('r2.req')), NULL,
  'which releases the pick');
SELECT is((SELECT status FROM public.offers WHERE id = pg_temp.v('r2.ob')),
  'pending'::public.offer_status, 'the frozen bid is not swept in the same run');
SELECT ok((SELECT expires_at > now() FROM public.offers WHERE id = pg_temp.v('r2.ob')),
  'and comes back with a fresh clock');

SELECT pg_temp.act('b1111111-1111-4111-8111-110110110110');
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.accept_offer('key-fb-acc-r2-000000001', %L)$$,
  pg_temp.v('r2.ob')), 'once the pick has ended the customer accepts the bid that came back');
RESET ROLE;
SELECT is((SELECT status FROM public.requests WHERE id = pg_temp.v('r2.req')),
  'agreed'::public.job_status, 'and the request is agreed');

-- ---------------------------------------------------------------------------
-- 3. "Choose another bid" after the frozen bid's clock ran out.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.open_request('r3');
SELECT pg_temp.act('b1111111-1111-4111-8111-110110110110');
INSERT INTO fb VALUES ('r3.ca', public.counter_offer('key-fb-ca-r3-000000001', pg_temp.v('r3.oa'),
  1250000)::text);
RESET ROLE;
UPDATE public.offers SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.v('r3.ob');

SELECT pg_temp.act('b1111111-1111-4111-8111-110110110110');
SET LOCAL ROLE authenticated;
SELECT is(public.release_pick('key-fb-rel-r3-000000001', pg_temp.v('r3.req')), true,
  'the customer chooses another bid');
SELECT lives_ok(format($$SELECT public.accept_offer('key-fb-acc-r3-000000001', %L)$$,
  pg_temp.v('r3.ob')), 'and accepts the bid that was frozen');
RESET ROLE;
SELECT is((SELECT status FROM public.requests WHERE id = pg_temp.v('r3.req')),
  'agreed'::public.job_status, 'which settles the request');

-- ---------------------------------------------------------------------------
-- 4. Nothing picked: a bid whose clock ran out is refused, whether or not the sweep has run.
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.open_request('r4');
RESET ROLE;
UPDATE public.offers SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.v('r4.ob');

SELECT pg_temp.act('b1111111-1111-4111-8111-110110110110');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.accept_offer('key-fb-acc-r4-000000001', %L)$$,
  pg_temp.v('r4.ob')), 'P0001', 'ERR_OFFER_EXPIRED',
  'with no pick standing an expired bid cannot be accepted');
SELECT throws_ok(format($$SELECT public.counter_offer('key-fb-cb-r4-000000001', %L, 1300000)$$,
  pg_temp.v('r4.ob')), 'P0001', 'ERR_OFFER_EXPIRED', 'nor countered');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
