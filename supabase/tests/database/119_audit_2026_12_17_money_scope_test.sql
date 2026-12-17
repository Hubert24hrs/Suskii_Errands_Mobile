-- Audit 2026-12-17 (20261217150000), the paths 118 does not reach.
-- P.1: a refund is sent at most once; a second attempt is held, not sent; an unknown outcome is a
--      payment exception that fails the health check while the refund stays pending.
-- C.1: disputes and the chats a ticket or a dispute opens are read in the officer's countries only.
-- M.1: a member on a hold cannot like (and so match with) anybody in their set.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(21);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object('method', 'totp',
        'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;
CREATE TEMP TABLE v (name text PRIMARY KEY, id uuid);
GRANT ALL ON v TO authenticated;

UPDATE public.countries SET status = 'beta' WHERE code IN ('NG', 'KE') AND status = 'disabled';
INSERT INTO auth.users (id, phone) VALUES
  ('a9c00001-0000-4000-8000-000000000119', '2348000119001'),   -- customer
  ('a9c00002-0000-4000-8000-000000000119', '2348000119002'),   -- provider
  ('a9c00003-0000-4000-8000-000000000119', '2348000119003'),   -- dispute officer, KE
  ('a9c00004-0000-4000-8000-000000000119', '2348000119004'),   -- dispute officer, NG
  ('a9c00005-0000-4000-8000-000000000119', '2348000119005'),   -- country admin, KE
  ('a9c00006-0000-4000-8000-000000000119', '2348000119006');   -- country admin, NG
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'a9c00001-0000-4000-8000-000000000119';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'a9c00002-0000-4000-8000-000000000119';
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('a9c00004-0000-4000-8000-000000000119', 'a9c00006-0000-4000-8000-000000000119');
UPDATE public.profiles SET country_code = 'KE'
WHERE user_id IN ('a9c00003-0000-4000-8000-000000000119', 'a9c00005-0000-4000-8000-000000000119');
INSERT INTO public.provider_profiles (user_id) VALUES ('a9c00002-0000-4000-8000-000000000119');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('a9c00003-0000-4000-8000-000000000119', ARRAY['dispute_officer']::public.admin_role[], ARRAY['KE']::char(2)[]),
  ('a9c00004-0000-4000-8000-000000000119', ARRAY['dispute_officer']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('a9c00005-0000-4000-8000-000000000119', ARRAY['country_admin']::public.admin_role[], ARRAY['KE']::char(2)[]),
  ('a9c00006-0000-4000-8000-000000000119', ARRAY['country_admin']::public.admin_role[], ARRAY['NG']::char(2)[]);
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code = 'NG';

-- A 5,000.00 job, paid and held (as 116_payment_overcharge_test).
DO $do$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
BEGIN
  PERFORM pg_temp.as_user('a9c00001-0000-4000-8000-000000000119');
  v_request := public.create_request(p_idempotency_key => 'key-119-req-000000001', p_category_key => 'personal_assistance',
    p_description => 'Deliver a parcel to Yaba', p_pickup_label => 'Yaba');
  PERFORM public.publish_request(v_request, 'key-119-pub-000000001');
  PERFORM pg_temp.as_user('a9c00002-0000-4000-8000-000000000119');
  v_offer := public.create_offer('key-119-off-000000001', v_request, 500000);
  PERFORM pg_temp.as_user('a9c00001-0000-4000-8000-000000000119');
  PERFORM public.accept_offer('key-119-acc-000000001', v_offer);
  SELECT payment_id INTO v_payment FROM public.start_payment('key-119-pay-000000001', v_request, 'card', NULL);
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-119',
    'https://checkout.flutterwave.com/v3/hosted/pay/119');
  INSERT INTO v VALUES ('request', v_request), ('payment', v_payment);
END $do$;
RESET request.jwt.claims;
SELECT is(public.gateway_capture_payment('flutterwave', 'suskii-119', 525000, 'NGN', 7350, '7119'),
  'held', 'the job is paid and held');

-- ---------------------------------------------------------------------------
-- P.1
-- ---------------------------------------------------------------------------
WITH x AS (
  INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code)
  SELECT (SELECT id FROM v WHERE name = 'payment'), (SELECT id FROM v WHERE name = 'request'),
         100000, 'NGN', 'item_float_unused'
  RETURNING id)
INSERT INTO v SELECT 'refund', id FROM x;

SELECT ok(NOT has_function_privilege('authenticated', 'public.gateway_refund_begin(uuid)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'public.gateway_refund_outcome_unknown(uuid, text)', 'EXECUTE')
          AND has_function_privilege('service_role', 'public.gateway_refund_begin(uuid)', 'EXECUTE'),
  'only the worker may begin or hold a refund');
SELECT is(public.gateway_refund_begin((SELECT id FROM v WHERE name = 'refund')), 'send', 'the first attempt sends');
SELECT is(public.gateway_refund_begin((SELECT id FROM v WHERE name = 'refund')), 'hold',
  'a second attempt finds the first and holds instead of sending again');
SELECT ok(public.gateway_refund_unsent((SELECT id FROM v WHERE name = 'refund')), 'an attempt our relay refused is forgotten');
SELECT is(public.gateway_refund_begin((SELECT id FROM v WHERE name = 'refund')), 'send', 'so its retry sends');
SELECT ok(public.gateway_refund_outcome_unknown((SELECT id FROM v WHERE name = 'refund'), 'gateway_timeout'),
  'an unknown outcome is recorded');
SELECT is((SELECT count(*)::integer FROM public.payment_exceptions
           WHERE kind = 'refund_outcome_unknown' AND resolved_at IS NULL
             AND reference = 'refund:' || (SELECT id FROM v WHERE name = 'refund')::text), 1,
  'as one open payment exception');
SELECT is((SELECT status::text FROM public.refunds WHERE id = (SELECT id FROM v WHERE name = 'refund')), 'pending',
  'and the refund stays pending: the books still owe it');
SELECT is(public.get_health() #>> '{checks,payment_exceptions,status}', 'fail',
  'and health fails until a person resolves it');

-- ---------------------------------------------------------------------------
-- C.1
-- ---------------------------------------------------------------------------
WITH x AS (
  INSERT INTO public.disputes (request_id, opened_by, reason_code, description, frozen_from, sla_due_at)
  VALUES ((SELECT id FROM v WHERE name = 'request'), 'a9c00001-0000-4000-8000-000000000119',
          'not_delivered', 'The parcel never arrived.', 'assigned', now() + interval '48 hours')
  RETURNING id)
INSERT INTO v SELECT 'dispute', id FROM x;
INSERT INTO public.support_tickets (user_id, request_id, category)
VALUES ('a9c00001-0000-4000-8000-000000000119', (SELECT id FROM v WHERE name = 'request'), 'job');

SELECT pg_temp.as_user('a9c00003-0000-4000-8000-000000000119');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::integer FROM public.dispute_queue(200)
           WHERE id = (SELECT id FROM v WHERE name = 'dispute')), 0, 'a Kenyan dispute officer does not see a Nigerian dispute');
SELECT throws_ok(format($$SELECT public.assign_dispute('key-119-assign-ke-0001', %L,
  'a9c00003-0000-4000-8000-000000000119')$$, (SELECT id FROM v WHERE name = 'dispute')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor take it');
SELECT throws_ok(format($$SELECT public.resolve_dispute('key-119-resolve-ke-001', %L,
  'provider_upheld', 0, 'Delivered, with proof.')$$, (SELECT id FROM v WHERE name = 'dispute')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor resolve it');
RESET ROLE;
SELECT pg_temp.as_user('a9c00003-0000-4000-8000-000000000119');
SELECT ok(NOT private.dispute_scope((SELECT id FROM v WHERE name = 'request')),
  'nor read the job''s chat through it');

SELECT pg_temp.as_user('a9c00004-0000-4000-8000-000000000119');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::integer FROM public.dispute_queue(200)
           WHERE id = (SELECT id FROM v WHERE name = 'dispute')), 1, 'Nigeria''s dispute officer sees it');
RESET ROLE;
SELECT pg_temp.as_user('a9c00004-0000-4000-8000-000000000119');
SELECT ok(private.dispute_scope((SELECT id FROM v WHERE name = 'request')), 'and reads the chat it opens');

SELECT pg_temp.as_user('a9c00005-0000-4000-8000-000000000119');
SELECT ok(NOT private.support_ticket_scope((SELECT id FROM v WHERE name = 'request')),
  'a Kenyan country admin cannot read a Nigerian job''s chat through its ticket');
SELECT pg_temp.as_user('a9c00006-0000-4000-8000-000000000119');
SELECT ok(private.support_ticket_scope((SELECT id FROM v WHERE name = 'request')),
  'Nigeria''s country admin can');
RESET request.jwt.claims;

-- ---------------------------------------------------------------------------
-- M.1
-- ---------------------------------------------------------------------------
INSERT INTO auth.users (id, phone) VALUES
  ('a9c00007-0000-4000-8000-000000000119', '2348000119007'),   -- on a hold
  ('a9c00008-0000-4000-8000-000000000119', '2348000119008'),   -- an adult who liked them
  ('a9c00009-0000-4000-8000-000000000119', '2348000119009');   -- not held: the control
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('a9c00007-0000-4000-8000-000000000119', 'a9c00008-0000-4000-8000-000000000119',
                  'a9c00009-0000-4000-8000-000000000119');
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.discovery') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id) VALUES
  ('a9c00007-0000-4000-8000-000000000119'), ('a9c00008-0000-4000-8000-000000000119'),
  ('a9c00009-0000-4000-8000-000000000119');
DO $do$
DECLARE
  r record;
  v_profile uuid;
  v_photo uuid;
  v_cell text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  FOR r IN SELECT * FROM (VALUES ('held', 'a9c00007-0000-4000-8000-000000000119'::uuid, 'Hana'),
                                 ('adult', 'a9c00008-0000-4000-8000-000000000119'::uuid, 'Ade'),
                                 ('free', 'a9c00009-0000-4000-8000-000000000119'::uuid, 'Funmi')) t(n, u, f)
  LOOP
    INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
    VALUES (r.u, 'eligible', '1995-02-02', 1);
    INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash,
                                      area_point, area_set_at, area_city_code, last_active_on)
    VALUES (r.u, 'NG', r.f, 'woman', v_cell,
            extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
            now() - interval '1 day', 'lagos', private.meet_local_today(r.u))
    RETURNING id INTO v_profile;
    v_photo := gen_random_uuid();
    INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                    height, mime, status)
    VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg',
            v_profile || '/pt/' || v_photo || '.jpg', sha256(convert_to(r.f, 'UTF8')), 1080, 1350,
            'image/jpeg', 'approved');
    PERFORM private.meet_refresh_profile(v_profile);
    UPDATE public.meet_profiles SET discoverable = true WHERE id = v_profile;
    INSERT INTO v VALUES (r.n, v_profile);
  END LOOP;
  -- Today's set holds the adult for both, as the admirer slots would.
  INSERT INTO public.meet_daily_sets (user_id, set_date, candidates)
  SELECT u, private.meet_local_today(u), ARRAY[(SELECT id FROM v WHERE name = 'adult')]
  FROM unnest(ARRAY['a9c00007-0000-4000-8000-000000000119'::uuid,
                    'a9c00009-0000-4000-8000-000000000119'::uuid]) u;
END $do$;
SELECT ok((SELECT status = 'active' FROM public.meet_profiles WHERE id = (SELECT id FROM v WHERE name = 'held')),
  'the members are set up as active');
UPDATE public.meet_profiles SET hold_reason = 'underage_report', hold_at = now()
WHERE id = (SELECT id FROM v WHERE name = 'held');

SELECT pg_temp.as_user('a9c00007-0000-4000-8000-000000000119');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_swipe('key-119-swipe-held-001', %L, 'like', 'like', 0)$$,
  (SELECT id FROM v WHERE name = 'adult')),
  'P0001', 'ERR_MEET_PROFILE_NOT_FOUND', 'a member on a hold cannot like anybody, so cannot match');
RESET ROLE;
SELECT pg_temp.as_user('a9c00009-0000-4000-8000-000000000119');
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.meet_swipe('key-119-swipe-free-001', %L, 'like', 'like', 0)$$,
  (SELECT id FROM v WHERE name = 'adult')), 'a member who is not held still can');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
