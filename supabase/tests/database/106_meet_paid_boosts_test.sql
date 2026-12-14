-- Paid Meet boosts (migration 20261210120000, ADR-0047): only service_role credits a purchase, and
-- only from RevenueCat's record of it; the product decides the minutes; a replay, a second record
-- of one store transaction or another person's purchase grants nothing; a paid boost queues behind
-- the one running; a refund takes back what is left; buyers read their own receipts and nobody
-- else's.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(46);

INSERT INTO auth.users (id, phone) VALUES
  ('b6011111-1111-4111-8111-106106106106', '2348000106101'),   -- A: has a Meet profile
  ('b6022222-2222-4222-8222-106106106106', '2348000106102'),   -- B: has a Meet profile
  ('b6033333-3333-4333-8333-106106106106', '2348000106103');   -- C: no Meet profile
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b60%-106106106106';
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.discovery') AND country_code IS NULL;
-- meet.vip's readiness checklist is not what this file tests.
ALTER TABLE public.feature_flags DISABLE TRIGGER feature_flags_meet_readiness;
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible, payload)
VALUES ('meet.vip', NULL, true, 100, true, '{}')
ON CONFLICT (key, country_code) DO UPDATE SET enabled = true, rollout_pct = 100, payload = '{}';
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b60%-106106106106';

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.member(p_user uuid, p_name text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', '1995-02-02', 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash,
                                    area_point, area_set_at, area_city_code, last_active_on)
  VALUES (p_user, 'NG', p_name, 'woman', v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day', 'lagos', private.meet_local_today(p_user))
  RETURNING id INTO v_profile;
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                  height, mime, status)
  VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg',
          v_profile || '/pt/' || v_photo || '.jpg', sha256(convert_to(p_name, 'UTF8')), 1080, 1350,
          'image/jpeg', 'approved');
  PERFORM private.meet_refresh_profile(v_profile);
  RETURN v_profile;
END $fn$;
CREATE TEMP TABLE ids (name text PRIMARY KEY, val text);
GRANT ALL ON ids TO authenticated;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT val FROM ids WHERE name = p_name;
$fn$;
-- RevenueCat's purchase record, as the Edge Function slims it.
CREATE FUNCTION pg_temp.purchase(p_id text, p_ref text, p_product text, p_status text,
                                 p_tx text DEFAULT NULL, p_env text DEFAULT 'sandbox')
RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT jsonb_build_object('id', p_id, 'customer_id', p_ref, 'original_customer_id', NULL,
    'product_id', p_product, 'purchased_at', (extract(epoch FROM now()) * 1000)::bigint,
    'quantity', 1, 'status', p_status, 'environment', p_env, 'store', 'test_store',
    'store_purchase_identifier', coalesce(p_tx, 'tx-' || p_id));
$fn$;
CREATE FUNCTION pg_temp.apply(p_ref text, p_purchase jsonb) RETURNS text LANGUAGE sql AS $fn$
  SELECT public.gateway_meet_boost_purchase_apply(p_ref, p_purchase, 'evt-' || (p_purchase ->> 'id'));
$fn$;
CREATE FUNCTION pg_temp.boost_of(p_rc text) RETURNS public.meet_boosts LANGUAGE sql AS $fn$
  SELECT b.* FROM public.meet_boosts b
  JOIN public.meet_boost_purchases p ON p.boost_id = b.id WHERE p.rc_purchase_id = p_rc;
$fn$;

INSERT INTO ids VALUES
  ('pa', pg_temp.member('b6011111-1111-4111-8111-106106106106', 'Ada')::text),
  ('pb', pg_temp.member('b6022222-2222-4222-8222-106106106106', 'Bisi')::text),
  ('ra', public.gateway_meet_customer_ref_for('b6011111-1111-4111-8111-106106106106')::text),
  ('rb', public.gateway_meet_customer_ref_for('b6022222-2222-4222-8222-106106106106')::text),
  ('rc', public.gateway_meet_customer_ref_for('b6033333-3333-4333-8333-106106106106')::text);

-- ---------------------------------------------------------------------------
-- Structure and grants.
-- ---------------------------------------------------------------------------
SELECT ok((SELECT relrowsecurity AND relforcerowsecurity FROM pg_class
           WHERE oid = 'public.meet_boost_purchases'::regclass), 'purchases have forced RLS');
SELECT ok(NOT has_table_privilege('authenticated', 'public.meet_boost_purchases', 'INSERT')
      AND NOT has_table_privilege('authenticated', 'public.meet_boost_purchases', 'UPDATE')
      AND NOT has_table_privilege('authenticated', 'public.meet_boost_purchases', 'DELETE'),
  'no client writes a purchase');
SELECT ok(NOT has_table_privilege('anon', 'public.meet_boost_purchases', 'SELECT'),
  'nobody signed out reads one');
SELECT ok(NOT has_column_privilege('authenticated', 'public.meet_boost_purchases', 'rc_purchase_id', 'SELECT')
      AND NOT has_column_privilege('authenticated', 'public.meet_boost_purchases', 'store_transaction_id', 'SELECT')
      AND NOT has_column_privilege('authenticated', 'public.meet_boost_purchases', 'last_event_id', 'SELECT'),
  'the store and RevenueCat ids are not client-readable');
SELECT ok(NOT has_function_privilege('authenticated',
  'public.gateway_meet_boost_purchase_apply(text, jsonb, text)', 'EXECUTE')
      AND NOT has_function_privilege('anon',
  'public.gateway_meet_boost_purchase_apply(text, jsonb, text)', 'EXECUTE'),
  'a client cannot credit a boost');
SELECT ok(has_function_privilege('service_role',
  'public.gateway_meet_boost_purchase_apply(text, jsonb, text)', 'EXECUTE'), 'service_role can');

-- ---------------------------------------------------------------------------
-- The product decides the minutes.
-- ---------------------------------------------------------------------------
SELECT results_eq(
  $$SELECT private.meet_boost_product_minutes(p) FROM unnest(ARRAY['meet_boost_30', 'meet_boost_45',
    'meet_boost_60', 'meet_boost_60:x', 'meet_vip_weekly_699', 'meet_boost_90']) WITH ORDINALITY u (p, n)
    ORDER BY n$$,
  $$VALUES (30), (45), (60), (60), (NULL::integer), (NULL::integer)$$,
  'three products map to 30, 45 and 60 minutes; anything else is not a boost');

-- ---------------------------------------------------------------------------
-- Refusals before anything is written.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.apply('$RCAnonymousID:x', pg_temp.purchase('p0', '$RCAnonymousID:x', 'meet_boost_30', 'owned')),
  'unknown_customer', 'a customer we never minted gets nothing');
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p0', pg_temp.v('rb'), 'meet_boost_30', 'owned')),
  'not_owner', 'nor does somebody naming another person''s purchase');
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p0', pg_temp.v('ra'), 'meet_vip_weekly_699', 'owned')),
  'not_a_boost', 'a product that is not a boost credits nothing');
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p0', pg_temp.v('ra'), 'meet_boost_30', 'pending')),
  'unknown_status', 'a status RevenueCat does not document credits nothing');
SELECT throws_ok($$SELECT pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p 0', pg_temp.v('ra'), 'meet_boost_30', 'owned'))$$,
  'P0001', 'ERR_INVALID_ARGUMENT', 'a malformed purchase id is refused');
SELECT is((SELECT count(*)::int FROM public.meet_boost_purchases), 0, 'none of that wrote a row');

-- ---------------------------------------------------------------------------
-- Crediting: once, by RevenueCat's purchase id and by the store transaction.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p1', pg_temp.v('ra'), 'meet_boost_45', 'owned')),
  'credited', 'A''s 45-minute purchase is credited');
SELECT ok((SELECT b.source = 'purchase' AND b.starts_at = now() AND b.ends_at = now() + interval '45 minutes'
                  AND b.profile_id = pg_temp.v('pa')::uuid
           FROM pg_temp.boost_of('p1') b), 'as a 45-minute boost on A''s profile, starting now');
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p1', pg_temp.v('ra'), 'meet_boost_45', 'owned')),
  'already_applied', 'a replayed webhook grants nothing');
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p1-again', pg_temp.v('ra'), 'meet_boost_45', 'owned', 'tx-p1')),
  'duplicate_transaction', 'nor does a second record of the same store transaction');
SELECT is((SELECT count(*)::int FROM public.meet_boosts WHERE profile_id = pg_temp.v('pa')::uuid), 1,
  'A has exactly one boost');
SELECT is(pg_temp.apply(pg_temp.v('rb'), pg_temp.purchase('p1', pg_temp.v('rb'), 'meet_boost_45', 'owned')),
  'owner_mismatch', 'a purchase already credited to A cannot be credited to B');
SELECT is((SELECT p.minutes FROM public.meet_boost_purchases p WHERE p.rc_purchase_id = 'p1'), 45,
  'the minutes come from the product, not from anything sent');

-- A second purchase queues behind the first.
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p2', pg_temp.v('ra'), 'meet_boost_60', 'owned')),
  'credited', 'a second purchase is credited');
SELECT ok((SELECT b.starts_at = now() + interval '45 minutes' AND b.ends_at = now() + interval '105 minutes'
           FROM pg_temp.boost_of('p2') b), 'and starts when the running boost ends');

-- The status the sheet reads.
SELECT pg_temp.act('b6011111-1111-4111-8111-106106106106');
SET LOCAL ROLE authenticated;
SELECT is((public.meet_boost_status() ->> 'active_until')::timestamptz, now() + interval '105 minutes',
  'the sheet sees the boost running to the end of the queued one');
SELECT is((public.meet_boost_status() ->> 'paid_enabled')::boolean, true, 'and that boosts are on sale');
SELECT is((SELECT count(*)::int FROM public.meet_boost_purchases), 2, 'A reads A''s two receipts');
SELECT is((SELECT array_agg(minutes ORDER BY minutes) FROM public.meet_boost_purchases), ARRAY[45, 60],
  'with their minutes');
RESET ROLE;
SELECT pg_temp.act('b6022222-2222-4222-8222-106106106106');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.meet_boost_purchases), 0, 'B reads none of A''s');
SELECT is((public.meet_boost_status() ->> 'active_until'), NULL, 'and B is not boosted');
RESET ROLE;

-- The sale switch closes the button, not the credit.
UPDATE public.remote_config SET value = jsonb_set(value, '{enabled}', 'false')
WHERE key = 'meet.boost.paid' AND country_code IS NULL;
SELECT pg_temp.act('b6011111-1111-4111-8111-106106106106');
SET LOCAL ROLE authenticated;
SELECT is((public.meet_boost_status() ->> 'paid_enabled')::boolean, false, 'switched off, nothing is on sale');
RESET ROLE;
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p3', pg_temp.v('ra'), 'meet_boost_30', 'owned')),
  'credited', 'but a purchase already made is still credited');
UPDATE public.remote_config SET value = jsonb_set(value, '{enabled}', 'true')
WHERE key = 'meet.boost.paid' AND country_code IS NULL;

-- ---------------------------------------------------------------------------
-- Refunds take back what is left.
-- ---------------------------------------------------------------------------
-- p3 is queued after p2 and has not started: it is taken back whole.
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p3', pg_temp.v('ra'), 'meet_boost_30', 'refunded')),
  'refunded', 'a refund of a boost not yet started');
SELECT results_eq($$SELECT status, refund_outcome, boost_id IS NULL FROM public.meet_boost_purchases WHERE rc_purchase_id = 'p3'$$,
  $$VALUES ('refunded'::text, 'unused'::text, true)$$, 'deletes the boost and records it unused');
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p3', pg_temp.v('ra'), 'meet_boost_30', 'refunded')),
  'already_applied', 'a replayed refund changes nothing');

-- p1 has been running ten minutes: it ends now.
UPDATE public.meet_boosts SET starts_at = now() - interval '10 minutes', ends_at = now() + interval '35 minutes'
WHERE id = (SELECT boost_id FROM public.meet_boost_purchases WHERE rc_purchase_id = 'p1');
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p1', pg_temp.v('ra'), 'meet_boost_45', 'refunded')),
  'refunded', 'a refund of a running boost');
SELECT ok((SELECT b.ends_at = now() FROM pg_temp.boost_of('p1') b)
      AND (SELECT refund_outcome = 'ended_early' FROM public.meet_boost_purchases WHERE rc_purchase_id = 'p1'),
  'ends it now and records it ended early');

-- p2 has run its course: the refund is recorded and takes nothing back.
UPDATE public.meet_boosts SET starts_at = now() - interval '2 hours', ends_at = now() - interval '1 hour'
WHERE id = (SELECT boost_id FROM public.meet_boost_purchases WHERE rc_purchase_id = 'p2');
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p2', pg_temp.v('ra'), 'meet_boost_60', 'refunded')),
  'refunded', 'a refund after use');
SELECT ok((SELECT b.ends_at = now() - interval '1 hour' FROM pg_temp.boost_of('p2') b)
      AND (SELECT refund_outcome = 'after_use' FROM public.meet_boost_purchases WHERE rc_purchase_id = 'p2'),
  'is recorded as after use and leaves the past alone');

-- A refund RevenueCat reports before we ever credited the purchase blocks it for good.
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p4', pg_temp.v('ra'), 'meet_boost_30', 'refunded')),
  'refunded', 'a refund seen first is recorded');
SELECT is(pg_temp.apply(pg_temp.v('ra'), pg_temp.purchase('p4', pg_temp.v('ra'), 'meet_boost_30', 'owned')),
  'already_applied', 'and a late "owned" read does not credit it');
SELECT is((SELECT boost_id FROM public.meet_boost_purchases WHERE rc_purchase_id = 'p4'), NULL,
  'so no boost exists for it');

-- ---------------------------------------------------------------------------
-- Paid for but not credited: recorded, never silently dropped.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.apply(pg_temp.v('rc'), pg_temp.purchase('p5', pg_temp.v('rc'), 'meet_boost_30', 'owned')),
  'not_credited', 'a buyer with no Meet profile');
SELECT is((SELECT not_credited_reason FROM public.meet_boost_purchases WHERE rc_purchase_id = 'p5'), 'no_profile',
  'is recorded with the reason');
UPDATE public.remote_config SET value = 'false' WHERE key = 'meet.vip.accept_sandbox' AND country_code IS NULL;
SELECT is(pg_temp.apply(pg_temp.v('rb'), pg_temp.purchase('p6', pg_temp.v('rb'), 'meet_boost_30', 'owned')),
  'not_credited', 'a sandbox purchase while sandbox is not accepted');
SELECT is(pg_temp.apply(pg_temp.v('rb'), pg_temp.purchase('p7', pg_temp.v('rb'), 'meet_boost_30', 'owned', NULL, 'production')),
  'credited', 'while a production one is credited');
SELECT is(pg_temp.apply(pg_temp.v('rb'), pg_temp.purchase('p6', pg_temp.v('rb'), 'meet_boost_30', 'refunded')),
  'refunded', 'and refunding one never credited');
SELECT results_eq($$SELECT status, refund_outcome, not_credited_reason FROM public.meet_boost_purchases WHERE rc_purchase_id = 'p6'$$,
  $$VALUES ('refunded'::text, 'unused'::text, NULL::text)$$, 'records it unused');

SELECT * FROM finish();
ROLLBACK;
