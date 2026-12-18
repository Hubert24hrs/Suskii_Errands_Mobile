-- Audit 2026-12-14 B.6, the rows, and its review (20261215120100). A provider gets a request's
-- photo while its feed card is theirs, and the `request_media` row describing it too once they
-- have bid: never one without the other. The card goes while the customer has picked somebody
-- else and comes back when the pick is released, however that happens; it goes for good when the
-- request closes, however that happens and whatever the pick was doing then. The customer and
-- staff read on their own terms.
-- Every provider check reads the feed, the storage check, the rows and the matched test in one go
-- (pg_temp.card), so any of them drifting from the others fails here.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(49);

INSERT INTO auth.users (id, phone) VALUES
  ('b6111111-1111-4111-8111-111111111111', '2348000111101'),   -- customer
  ('b6222222-2222-4222-8222-111111111111', '2348000111102'),   -- A: errands and delivery
  ('b6333333-3333-4333-8333-111111111111', '2348000111103'),   -- B: errands and delivery
  ('b6444444-4444-4444-8444-111111111111', '2348000111104'),   -- a super admin
  ('b6555555-5555-4555-8555-111111111111', '2348000111105'),   -- C: shopping, a related service
  ('b6666666-6666-4666-8666-111111111111', '2348000111106');   -- N: errands, never bids
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'b6111111-1111-4111-8111-111111111111';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id IN ('b6222222-2222-4222-8222-111111111111', 'b6333333-3333-4333-8333-111111111111',
                  'b6555555-5555-4555-8555-111111111111', 'b6666666-6666-4666-8666-111111111111');
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id = 'b6444444-4444-4444-8444-111111111111';
INSERT INTO public.provider_profiles (user_id) VALUES
  ('b6222222-2222-4222-8222-111111111111'), ('b6333333-3333-4333-8333-111111111111'),
  ('b6555555-5555-4555-8555-111111111111'), ('b6666666-6666-4666-8666-111111111111');
INSERT INTO public.provider_services (provider_id, category_id)
SELECT x.p, sc.id FROM (VALUES
  ('b6222222-2222-4222-8222-111111111111'::uuid, 'errands_delivery'),
  ('b6333333-3333-4333-8333-111111111111'::uuid, 'errands_delivery'),
  ('b6555555-5555-4555-8555-111111111111'::uuid, 'shopping'),
  ('b6666666-6666-4666-8666-111111111111'::uuid, 'errands_delivery')) AS x(p, k)
JOIN public.service_categories sc ON sc.key = x.k;
-- Everybody stands at the pickup, so distance never decides anything below.
INSERT INTO public.provider_live_location (provider_id, pos, updated_at)
SELECT x.p, extensions.ST_SetSRID(extensions.ST_MakePoint(3.39, 6.45), 4326)::extensions.geography,
       now()
FROM unnest(ARRAY['b6222222-2222-4222-8222-111111111111', 'b6333333-3333-4333-8333-111111111111',
                  'b6555555-5555-4555-8555-111111111111',
                  'b6666666-6666-4666-8666-111111111111']::uuid[]) AS x(p);
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('b6444444-4444-4444-8444-111111111111', ARRAY['super_admin']::public.admin_role[], NULL);

CREATE TEMP TABLE pm (name text PRIMARY KEY, val text);
GRANT ALL ON pm TO authenticated, service_role;
CREATE FUNCTION pg_temp.uid(p_who text) RETURNS text LANGUAGE sql IMMUTABLE AS $fn$
  SELECT CASE p_who
    WHEN 'customer' THEN 'b6111111-1111-4111-8111-111111111111'
    WHEN 'A'        THEN 'b6222222-2222-4222-8222-111111111111'
    WHEN 'B'        THEN 'b6333333-3333-4333-8333-111111111111'
    WHEN 'admin'    THEN 'b6444444-4444-4444-8444-111111111111'
    WHEN 'C'        THEN 'b6555555-5555-4555-8555-111111111111'
    WHEN 'N'        THEN 'b6666666-6666-4666-8666-111111111111' END;
$fn$;
CREATE FUNCTION pg_temp.act(p_who text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.uid(p_who), 'role', 'authenticated', 'aal', 'aal2')::text,
    true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT val::uuid FROM pm WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.path(p_req text) RETURNS text LANGUAGE sql IMMUTABLE AS $fn$
  SELECT 'b6111111-1111-4111-8111-111111111111/' || p_req || '.jpg';
$fn$;

-- The customer publishes an errand with one photo.
CREATE FUNCTION pg_temp.publish(p_req text) RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  -- Uploaded first: create_request checks the photo exists (20261218150400).
  INSERT INTO storage.objects (bucket_id, name) VALUES ('request-media', pg_temp.path(p_req));
  PERFORM pg_temp.act('customer');
  SET LOCAL ROLE authenticated;
  INSERT INTO pm VALUES (p_req, public.create_request('key-111-create-' || p_req,
    'errands_delivery', 'Take a parcel to Ikoyi', '12 Admiralty Way',
    p_pickup_lat => 6.45, p_pickup_lng => 3.39,
    p_media_paths => ARRAY[pg_temp.path(p_req)])::text);
  PERFORM public.publish_request(pg_temp.v(p_req), 'key-111-publish-' || p_req);
  RESET ROLE;
END $fn$;
CREATE FUNCTION pg_temp.bid(p_who text, p_name text, p_req text, p_amount bigint)
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_who);
  SET LOCAL ROLE authenticated;
  INSERT INTO pm VALUES (p_name, public.create_offer('key-111-bid-offer-' || p_name,
    pg_temp.v(p_req), p_amount)::text);
  RESET ROLE;
END $fn$;
-- Either side answers the other's live offer. The customer's first counter is the pick.
CREATE FUNCTION pg_temp.counter(p_who text, p_name text, p_offer text, p_amount bigint)
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_who);
  SET LOCAL ROLE authenticated;
  INSERT INTO pm VALUES (p_name, public.counter_offer('key-111-counter-' || p_name,
    pg_temp.v(p_offer), p_amount)::text);
  RESET ROLE;
END $fn$;

-- What one provider gets of one request: the feed card, the photo (the storage policy's check),
-- the rows describing it, and whether they count as matched.
CREATE FUNCTION pg_temp.card(p_who text, p_req text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_feed    integer;
  v_photo   boolean;
  v_rows    integer;
  v_matched boolean;
BEGIN
  PERFORM pg_temp.act(p_who);
  SET LOCAL ROLE authenticated;
  SELECT count(*)::int INTO v_feed FROM public.provider_feed(100, 50000) f
  WHERE f.request_id = pg_temp.v(p_req);
  v_photo := private.may_read_request_media(pg_temp.path(p_req));
  SELECT count(*)::int INTO v_rows FROM public.request_media rm
  WHERE rm.request_id = pg_temp.v(p_req);
  v_matched := private.is_matched_provider(pg_temp.v(p_req));
  RESET ROLE;
  RETURN format('feed=%s photo=%s rows=%s matched=%s', v_feed, v_photo, v_rows, v_matched);
END $fn$;
CREATE FUNCTION pg_temp.media_rows(p_who text, p_req text) RETURNS integer LANGUAGE plpgsql AS $fn$
DECLARE
  v_rows integer;
BEGIN
  PERFORM pg_temp.act(p_who);
  SET LOCAL ROLE authenticated;
  SELECT count(*)::int INTO v_rows FROM public.request_media rm
  WHERE rm.request_id = pg_temp.v(p_req);
  RESET ROLE;
  RETURN v_rows;
END $fn$;
CREATE FUNCTION pg_temp.picked(p_req text) RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce((SELECT CASE t.provider_id::text WHEN pg_temp.uid('A') THEN 'A'
                                                   WHEN pg_temp.uid('B') THEN 'B'
                                                   WHEN pg_temp.uid('C') THEN 'C' END
                   FROM public.requests r JOIN public.offer_threads t ON t.id = r.picked_thread_id
                   WHERE r.id = pg_temp.v(p_req)), 'nobody');
$fn$;
CREATE FUNCTION pg_temp.state(p_req text) RETURNS text LANGUAGE sql AS $fn$
  SELECT r.status::text || ', picked ' || pg_temp.picked(p_req)
  FROM public.requests r WHERE r.id = pg_temp.v(p_req);
$fn$;

-- ---------------------------------------------------------------------------
-- r1: a pick, its release by a decline, and a second pick that ends in a funded job.
-- ---------------------------------------------------------------------------
SELECT pg_temp.publish('r1');
SELECT pg_temp.bid('A', 'a1', 'r1', 800000);
SELECT pg_temp.bid('B', 'b1', 'r1', 850000);

SELECT is(pg_temp.card('A', 'r1'), 'feed=1 photo=t rows=1 matched=t',
  'before any pick, a provider who bid has the card, the photo and the row');
SELECT is(pg_temp.card('B', 'r1'), 'feed=1 photo=t rows=1 matched=t',
  'and so does the other bidder');
SELECT is(pg_temp.card('N', 'r1'), 'feed=1 photo=t rows=0 matched=f',
  'one who never bid has the card and its photo but not the row: the market is not a table');
SELECT is(pg_temp.card('C', 'r1'), 'feed=1 photo=t rows=0 matched=f',
  'a provider of a related service has the card, and the photo on it loads');

SELECT pg_temp.counter('customer', 'ca1', 'a1', 750000);
SELECT is(pg_temp.picked('r1'), 'A', 'countering A picks A');
SELECT is(pg_temp.card('A', 'r1'), 'feed=1 photo=t rows=1 matched=t',
  'the picked provider keeps all three');
SELECT is(pg_temp.card('B', 'r1'), 'feed=0 photo=f rows=0 matched=f',
  'while A is picked, B loses the card, the photo and the row together');
SELECT is(pg_temp.card('N', 'r1'), 'feed=0 photo=f rows=0 matched=f',
  'as does a provider who never bid');
SELECT is(pg_temp.card('C', 'r1'), 'feed=0 photo=f rows=0 matched=f',
  'and one of a related service');
SELECT is(pg_temp.media_rows('customer', 'r1'), 1,
  'the customer reads their own media during the pick');
SELECT is(pg_temp.media_rows('admin', 'r1'), 1,
  'and so does a super admin: the pick narrows providers, not staff');

SELECT pg_temp.act('A');
SET LOCAL ROLE authenticated;
SELECT public.decline_offer('key-111-decline-ca1', pg_temp.v('ca1'));
RESET ROLE;
SELECT is(pg_temp.picked('r1'), 'nobody', 'a declined pick is released');
SELECT is(pg_temp.card('B', 'r1'), 'feed=1 photo=t rows=1 matched=t',
  'and B has all three again');
SELECT is(pg_temp.card('N', 'r1'), 'feed=1 photo=t rows=0 matched=f',
  'and the card is back for everybody it was taken from');

SELECT pg_temp.counter('customer', 'cb1', 'b1', 800000);
SELECT is(pg_temp.picked('r1'), 'B', 'countering B picks B');
SELECT pg_temp.act('B');
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-111-accept-cb1', pg_temp.v('cb1'));
RESET ROLE;
SELECT is(private.mark_paid_held(pg_temp.v('r1')), 'assigned'::public.job_status,
  'B''s job is funded and assigned');
SELECT is(pg_temp.card('A', 'r1'), 'feed=0 photo=f rows=0 matched=f',
  'once the request has gone to B, A has nothing');
SELECT is(pg_temp.card('N', 'r1'), 'feed=0 photo=f rows=0 matched=f',
  'nor has anybody else');
SELECT is(pg_temp.card('B', 'r1'), 'feed=0 photo=t rows=1 matched=f',
  'the assigned provider reads the photo and the row as a participant; the card has left the market');
SELECT is(pg_temp.media_rows('customer', 'r1'), 1, 'as does the customer');

-- ---------------------------------------------------------------------------
-- r2: the customer accepts another bid while a pick stands, which leaves the pick behind.
-- ---------------------------------------------------------------------------
SELECT pg_temp.publish('r2');
SELECT pg_temp.bid('A', 'a2', 'r2', 800000);
SELECT pg_temp.bid('B', 'b2', 'r2', 850000);
SELECT pg_temp.bid('C', 'c2', 'r2', 900000);
SELECT is(pg_temp.card('C', 'r2'), 'feed=1 photo=t rows=1 matched=t',
  'a bidder from a related service reads the photo on their card as well as the row');

SELECT pg_temp.counter('customer', 'ca2', 'a2', 750000);
SELECT pg_temp.act('customer');
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-111-accept-b2', pg_temp.v('b2'));
RESET ROLE;
SELECT is(pg_temp.state('r2'), 'agreed, picked A',
  'accepting another bid during a pick agrees the request and leaves the pick standing');
SELECT is(pg_temp.card('A', 'r2'), 'feed=0 photo=f rows=0 matched=f',
  'the pick left behind opens nothing: a closed request is nobody''s card');
SELECT is(pg_temp.card('B', 'r2'), 'feed=0 photo=t rows=1 matched=f',
  'the accepted provider reads as a participant');
SELECT is(pg_temp.card('C', 'r2'), 'feed=0 photo=f rows=0 matched=f',
  'and the other bidder has nothing');

-- ---------------------------------------------------------------------------
-- r3: the customer cancels while a pick stands.
-- ---------------------------------------------------------------------------
SELECT pg_temp.publish('r3');
SELECT pg_temp.bid('A', 'a3', 'r3', 800000);
SELECT pg_temp.bid('B', 'b3', 'r3', 850000);
SELECT pg_temp.counter('customer', 'ca3', 'a3', 750000);
SELECT pg_temp.act('customer');
SET LOCAL ROLE authenticated;
SELECT public.cancel_request(pg_temp.v('r3'), 'key-111-cancel-r3-000');
RESET ROLE;
SELECT is(pg_temp.state('r3'), 'cancelled, picked A', 'a cancellation leaves the pick standing too');
SELECT is(pg_temp.card('A', 'r3'), 'feed=0 photo=f rows=0 matched=f',
  'and it opens nothing for the provider it named');
SELECT is(pg_temp.card('B', 'r3'), 'feed=0 photo=f rows=0 matched=f', 'nor for the other bidder');
SELECT is(pg_temp.media_rows('customer', 'r3'), 1, 'the customer still reads their own media');

-- ---------------------------------------------------------------------------
-- r4: the request runs out of time while a pick stands.
-- ---------------------------------------------------------------------------
SELECT pg_temp.publish('r4');
SELECT pg_temp.bid('A', 'a4', 'r4', 800000);
SELECT pg_temp.bid('B', 'b4', 'r4', 850000);
SELECT pg_temp.counter('customer', 'ca4', 'a4', 750000);
UPDATE public.requests SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.v('r4');
SELECT is(pg_temp.card('A', 'r4'), 'feed=0 photo=f rows=0 matched=f',
  'past its expiry the card has gone before the sweep runs, and the photo and the row with it');
SELECT cmp_ok(private.expire_requests(), '>=', 1, 'the sweep expires the request');
SELECT is(pg_temp.state('r4'), 'expired, picked A', 'leaving the pick standing');
SELECT is(pg_temp.card('A', 'r4'), 'feed=0 photo=f rows=0 matched=f',
  'which still opens nothing');

-- ---------------------------------------------------------------------------
-- r5: the customer lets a pick go, on their own turn and on the provider's.
-- ---------------------------------------------------------------------------
SELECT pg_temp.publish('r5');
SELECT pg_temp.bid('A', 'a5', 'r5', 800000);
SELECT pg_temp.bid('B', 'b5', 'r5', 850000);
SELECT pg_temp.counter('customer', 'ca5', 'a5', 750000);
SELECT pg_temp.act('customer');
SET LOCAL ROLE authenticated;
SELECT ok(public.release_pick('key-111-release-r5-first', pg_temp.v('r5')),
  'the customer lets the pick go while their counter waits on the provider');
RESET ROLE;
SELECT is(pg_temp.picked('r5'), 'nobody', 'which releases it');
SELECT is(pg_temp.card('B', 'r5'), 'feed=1 photo=t rows=1 matched=t',
  'and B has all three back');

SELECT pg_temp.counter('customer', 'cb5', 'b5', 800000);
SELECT pg_temp.counter('B', 'b5x', 'cb5', 820000);
SELECT pg_temp.act('customer');
SET LOCAL ROLE authenticated;
SELECT ok(public.release_pick('key-111-release-r5-second', pg_temp.v('r5')),
  'and lets the next pick go while the provider''s answer waits on them');
RESET ROLE;
SELECT is(pg_temp.picked('r5'), 'nobody', 'which releases it directly');
SELECT is(pg_temp.card('A', 'r5'), 'feed=1 photo=t rows=1 matched=t',
  'and A has all three back');

-- ---------------------------------------------------------------------------
-- r6: the pick's turn runs out.
-- ---------------------------------------------------------------------------
SELECT pg_temp.publish('r6');
SELECT pg_temp.bid('A', 'a6', 'r6', 800000);
SELECT pg_temp.bid('B', 'b6', 'r6', 850000);
SELECT pg_temp.counter('customer', 'ca6', 'a6', 750000);
UPDATE public.offers SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.v('ca6');
SELECT cmp_ok(private.expire_offers(), '>=', 1, 'the customer''s counter runs out of time');
SELECT is(pg_temp.picked('r6'), 'nobody', 'which releases the pick');
SELECT is(pg_temp.card('B', 'r6'), 'feed=1 photo=t rows=1 matched=t',
  'and B has all three back');

-- ---------------------------------------------------------------------------
-- r7: the picked provider withdraws their answer.
-- ---------------------------------------------------------------------------
SELECT pg_temp.publish('r7');
SELECT pg_temp.bid('A', 'a7', 'r7', 800000);
SELECT pg_temp.bid('B', 'b7', 'r7', 850000);
SELECT pg_temp.counter('customer', 'ca7', 'a7', 750000);
SELECT pg_temp.counter('A', 'a7x', 'ca7', 780000);
SELECT pg_temp.act('A');
SET LOCAL ROLE authenticated;
SELECT public.withdraw_offer('key-111-withdraw-a7x', pg_temp.v('a7x'));
RESET ROLE;
SELECT is(pg_temp.picked('r7'), 'nobody', 'a pick whose provider withdraws their answer is released');
SELECT is(pg_temp.card('B', 'r7'), 'feed=1 photo=t rows=1 matched=t',
  'and B has all three back');

-- ---------------------------------------------------------------------------
-- r8 and r9: a decline cannot keep a pick standing by naming the server's own reasons. One
-- request each, because a pick that sticks refuses the customer's next counter (ERR_PICK_ACTIVE)
-- and would stop the rest of this file from running.
-- ---------------------------------------------------------------------------
SELECT pg_temp.publish('r8');
SELECT pg_temp.bid('A', 'a8', 'r8', 800000);
SELECT pg_temp.bid('B', 'b8', 'r8', 850000);
SELECT pg_temp.counter('customer', 'ca8', 'a8', 750000);
SELECT pg_temp.act('A');
SET LOCAL ROLE authenticated;
SELECT public.decline_offer('key-111-decline-ca8', pg_temp.v('ca8'), 'sibling_accepted');
RESET ROLE;
SELECT is(pg_temp.state('r8'), 'negotiating, picked nobody',
  'a decline that names sibling_accepted still releases the pick: the server writes that reason only with expired');
SELECT is(pg_temp.card('B', 'r8'), 'feed=1 photo=t rows=1 matched=t',
  'and B has all three back');

SELECT pg_temp.publish('r9');
SELECT pg_temp.bid('B', 'b9', 'r9', 850000);
SELECT pg_temp.bid('C', 'c9', 'r9', 900000);
SELECT pg_temp.counter('customer', 'cb9', 'b9', 800000);
SELECT pg_temp.act('B');
SET LOCAL ROLE authenticated;
SELECT public.decline_offer('key-111-decline-cb9', pg_temp.v('cb9'), 'request_cancelled');
RESET ROLE;
SELECT is(pg_temp.picked('r9'), 'nobody', 'and so does one that names a closed request');
SELECT is(pg_temp.card('C', 'r9'), 'feed=1 photo=t rows=1 matched=t',
  'so C has all three back');

-- A block takes the request away, as the feed does.
SELECT pg_temp.act('customer');
SET LOCAL ROLE authenticated;
SELECT public.block_user(pg_temp.uid('C')::uuid);
RESET ROLE;
SELECT is(pg_temp.card('C', 'r9'), 'feed=0 photo=f rows=0 matched=f',
  'a provider the customer blocks loses the card, the photo and the row together');

SELECT * FROM finish();
ROLLBACK;
