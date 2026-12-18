-- Security pass 2026-12-18 (20261218160300): per-person write limits, daily upload counts and a
-- platform-wide geocoding ceiling.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(28);

INSERT INTO auth.users (id, phone) VALUES
  ('e1220000-0000-4000-8000-000000000001', '2348000122001'),
  ('e1220000-0000-4000-8000-000000000002', '2348000122002'),
  ('e1220000-0000-4000-8000-000000000003', '2348000122003');
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e1220000-%';
INSERT INTO public.user_devices (id, user_id, platform, device_fingerprint_hash) VALUES
  ('e122dddd-0000-4000-8000-000000000001', 'e1220000-0000-4000-8000-000000000001', 'android', '\x0122');

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

-- ---------------------------------------------------------------------------------------------
-- 1. The counter
-- ---------------------------------------------------------------------------------------------
SELECT lives_ok($$SELECT private.consume_rate_limit('e1220000-0000-4000-8000-000000000001', 'test.thing', 2, '1 hour')$$,
  'the first of two is counted');
SELECT lives_ok($$SELECT private.consume_rate_limit('e1220000-0000-4000-8000-000000000001', 'test.thing', 2, '1 hour')$$,
  'and the second');
SELECT throws_ok($$SELECT private.consume_rate_limit('e1220000-0000-4000-8000-000000000001', 'test.thing', 2, '1 hour')$$,
  'P0001', 'ERR_RATE_LIMITED', 'the third in the hour is refused');
SELECT is((SELECT hits FROM private.rate_limit_counters
           WHERE subject = 'e1220000-0000-4000-8000-000000000001' AND action = 'test.thing'
             AND window_secs = 3600), 2, 'and a refused attempt is not counted');
SELECT lives_ok($$SELECT private.consume_rate_limit('e1220000-0000-4000-8000-000000000001', 'test.thing', 2, '1 day')$$,
  'a different window counts on its own');
SELECT lives_ok($$SELECT private.consume_rate_limit('e1220000-0000-4000-8000-000000000002', 'test.thing', 2, '1 hour')$$,
  'and so does somebody else');
SELECT lives_ok($$SELECT private.consume_rate_limit('e1220000-0000-4000-8000-000000000001', 'test.thing', NULL, '1 hour')$$,
  'no limit means no limit');

-- ---------------------------------------------------------------------------------------------
-- 2. Writes people make
-- ---------------------------------------------------------------------------------------------
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.tickets_per_day', '2', false),
  ('limits.requests_per_hour', '1', false),
  ('limits.integrity_nonces_per_day', '1', false),
  ('limits.uploads_per_day.avatars', '1', false),
  ('geocode.daily_platform', '2', false);

SELECT pg_temp.act('e1220000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.open_ticket('key-122-ticket-000001', 'payment', 'Where is my refund?')$$,
  'a ticket');
SELECT lives_ok($$SELECT public.open_ticket('key-122-ticket-000002', 'job', 'My provider did not come')$$,
  'a second ticket');
SELECT throws_ok($$SELECT public.open_ticket('key-122-ticket-000003', 'other', 'And another thing')$$,
  'P0001', 'ERR_RATE_LIMITED', 'a third in the day is refused at a limit of two');
RESET ROLE;

SELECT pg_temp.act('e1220000-0000-4000-8000-000000000002');
SELECT lives_ok($$INSERT INTO public.requests (customer_id, country_code, category_id, description, pickup_label, currency)
  VALUES ('e1220000-0000-4000-8000-000000000002', 'NG',
          (SELECT id FROM public.service_categories WHERE active ORDER BY sort_order LIMIT 1),
          'Collect my shoes', 'Yaba', 'NGN')$$, 'a request');
SELECT throws_ok($$INSERT INTO public.requests (customer_id, country_code, category_id, description, pickup_label, currency)
  VALUES ('e1220000-0000-4000-8000-000000000002', 'NG',
          (SELECT id FROM public.service_categories WHERE active ORDER BY sort_order LIMIT 1),
          'Collect my bag', 'Yaba', 'NGN')$$,
  'P0001', 'ERR_RATE_LIMITED', 'a second in the hour is refused at a limit of one');
SELECT lives_ok($$INSERT INTO public.requests (customer_id, country_code, category_id, description, pickup_label, currency)
  VALUES ('e1220000-0000-4000-8000-000000000003', 'NG',
          (SELECT id FROM public.service_categories WHERE active ORDER BY sort_order LIMIT 1),
          'Collect a parcel', 'Yaba', 'NGN')$$,
  'a row that belongs to somebody else is not counted to whoever is signed in');
SELECT set_config('request.jwt.claims', '', true);
SELECT lives_ok($$INSERT INTO public.requests (customer_id, country_code, category_id, description, pickup_label, currency)
  VALUES ('e1220000-0000-4000-8000-000000000002', 'NG',
          (SELECT id FROM public.service_categories WHERE active ORDER BY sort_order LIMIT 1),
          'Collect my coat', 'Yaba', 'NGN')$$,
  'and a write the system makes is not counted at all');

SELECT pg_temp.act('e1220000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.request_integrity_nonce('e122dddd-0000-4000-8000-000000000001', 'go_online')$$,
  'an integrity nonce');
SELECT throws_ok($$SELECT public.request_integrity_nonce('e122dddd-0000-4000-8000-000000000001', 'payment')$$,
  'P0001', 'ERR_RATE_LIMITED', 'a second in the day is refused at a limit of one');
SELECT lives_ok($$SELECT public.request_integrity_nonce('e122dddd-0000-4000-8000-000000000001', 'sos')$$,
  'an SOS never waits on a limit');

-- ---------------------------------------------------------------------------------------------
-- 3. Uploads
-- ---------------------------------------------------------------------------------------------
SELECT lives_ok($$INSERT INTO storage.objects (bucket_id, name)
                  VALUES ('avatars', 'e1220000-0000-4000-8000-000000000001/a.jpg')$$, 'an avatar upload');
SELECT throws_ok($$INSERT INTO storage.objects (bucket_id, name)
                   VALUES ('avatars', 'e1220000-0000-4000-8000-000000000001/b.jpg')$$,
  '42501', NULL, 'a second in the day is refused at a limit of one');
SELECT lives_ok($$INSERT INTO storage.objects (bucket_id, name)
                  VALUES ('request-media', 'e1220000-0000-4000-8000-000000000001/r1/a.jpg')$$,
  'each bucket counts on its own');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- 4. Geocoding: one ceiling for the whole platform
-- ---------------------------------------------------------------------------------------------
SELECT is(public.consume_geocode_quota('e1220000-0000-4000-8000-000000000001'), true, 'one person geocodes');
SELECT is(public.consume_geocode_quota('e1220000-0000-4000-8000-000000000002'), true, 'and another');
SELECT is(public.consume_geocode_quota('e1220000-0000-4000-8000-000000000003'), false,
  'the third call of the day is refused at a platform ceiling of two, whoever makes it');

-- ---------------------------------------------------------------------------------------------
-- 5. The rest of the writes, and housekeeping
-- ---------------------------------------------------------------------------------------------
SELECT has_trigger('public', 'offers', 'offers_rate_limit', 'offers are limited');
SELECT has_trigger('public', 'messages', 'messages_rate_limit', 'errand chat is limited');
SELECT has_trigger('public', 'reports', 'reports_rate_limit', 'reports are limited');
SELECT has_trigger('public', 'calls', 'calls_rate_limit', 'calls are limited');

INSERT INTO private.rate_limit_counters (subject, action, window_secs, window_start, hits)
VALUES ('e1220000-0000-4000-8000-000000000003', 'test.old', 60, now() - interval '3 days', 1);
-- Pruned in one statement and checked in the next: a statement does not see its own function's delete.
CREATE TEMP TABLE pruned AS SELECT private.prune_rate_limit_counters() AS n;
SELECT ok((SELECT n FROM pruned) >= 1
          AND NOT EXISTS (SELECT 1 FROM private.rate_limit_counters WHERE action = 'test.old'),
  'counters older than a day past their window are pruned');

SELECT * FROM finish();
ROLLBACK;
