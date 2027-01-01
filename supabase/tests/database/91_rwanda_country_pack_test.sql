-- Rwanda's country pack (20261201120000): the currency, the country, its districts, the terms it
-- opens on, and a pack the go-live check finds complete, without disturbing Nigeria.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(24);

-- ---- currency and country ---------------------------------------------------
SELECT is(private.currency_exponent('RWF'), 0::smallint,
  'RWF has no minor unit: 5000 minor units are FRw 5,000');
SELECT is((SELECT name FROM public.currencies WHERE code = 'RWF'), 'Rwandan franc',
  'and is named');
SELECT results_eq(
  $$SELECT currency_code::text, calling_code, default_language, supported_languages
    FROM public.countries WHERE code = 'RW'$$,
  $$VALUES ('RWF', '250', 'en', ARRAY['en'])$$,
  'Rwanda prices in francs, dials +250 and speaks English in the app');

-- ---- service areas ----------------------------------------------------------
SELECT is((SELECT count(*)::int FROM public.cities WHERE country_code = 'RW'), 30,
  'Rwanda''s service areas are its 30 districts');
SELECT is((SELECT count(*)::int FROM public.cities
           WHERE country_code = 'RW' AND timezone <> 'Africa/Kigali'), 0,
  'every district is in Africa/Kigali');
SELECT ok((SELECT bool_and(extensions.ST_Y(center::extensions.geometry) BETWEEN -2.9 AND -1.0
                       AND extensions.ST_X(center::extensions.geometry) BETWEEN 28.8 AND 30.9)
           FROM public.cities WHERE country_code = 'RW'),
  'and every centre is inside Rwanda, latitude before longitude nowhere');
SELECT is((SELECT name FROM public.cities WHERE country_code = 'RW' AND code = 'nyarugenge'),
  'Nyarugenge (Kigali)', 'Kigali''s districts say so');

-- ---- the terms it opens on --------------------------------------------------
-- Direct payment is gone (owner, 2026-12-15; 20261215130000): absent and `in_app` both mean in
-- the app.
SELECT is((SELECT coalesce(config #>> '{client,payment_mode}', 'in_app') FROM public.countries
           WHERE code = 'RW'),
  'in_app', 'customers pay in the app, the money held until the errand is done');
SELECT is((SELECT config #> '{client,sign_in_methods}' FROM public.countries WHERE code = 'RW'),
  '["email", "google"]'::jsonb, 'and sign in by email or Google: there is no SMS vendor in Rwanda');
SELECT results_eq(
  $$SELECT config #> '{server,payment_providers}', config #> '{server,payout_providers}'
    FROM public.countries WHERE code = 'RW'$$,
  $$VALUES ('["flutterwave"]'::jsonb, '["flutterwave"]'::jsonb)$$,
  'through Flutterwave, which also pays the providers');
SELECT is((SELECT config #> '{client,accepted_id_types}' FROM public.countries WHERE code = 'RW'),
  '["national_id", "passport", "drivers_licence", "resident_id", "refugee_id"]'::jsonb,
  'verification accepts the national ID, a passport, a driver''s licence (20261221110000) and the '
  || 'cards of foreign residents and refugees (20261230210600)');
SELECT is(
  (SELECT jsonb_agg(e ->> 'number' ORDER BY ord)
   FROM public.countries c,
        jsonb_array_elements(c.config #> '{client,emergency_numbers}') WITH ORDINALITY AS x(e, ord)
   WHERE c.code = 'RW'),
  '["112", "912", "111", "3512", "116"]'::jsonb,
  'the SOS sheet shows Rwanda''s numbers, the general one first');
-- By type, not by row: version 2 (20261221140000) is published beside version 1, whose rows point
-- at the archived pages.
SELECT is((SELECT count(DISTINCT type)::int FROM public.legal_documents
           WHERE country_code = 'RW' AND type IN ('terms', 'privacy')
             AND url LIKE 'https://suskiierrand.com/en/legal/%' AND published_at <= now()), 2,
  'the terms and privacy policy are the published pages');
SELECT is(private.country_pack_gaps('RW'), '{}'::text[],
  'the pack is complete: going live is only the admins'' approval');
SELECT is((SELECT count(*)::int FROM public.feature_flags WHERE key = 'meet.v5' AND country_code = 'RW'),
  0, 'Rwanda has no Meet override: it follows the global rollout, as Nigeria does (OD-58)');

-- ---- sign-up ----------------------------------------------------------------
-- The migration leaves Rwanda disabled; open it as the admins' approval would.
UPDATE public.countries SET status = 'beta' WHERE code = 'RW';

SELECT is(private.before_user_created_hook('{"user": {"phone": "+250788123456"}}'), '{}'::jsonb,
  'a Rwandan number may sign up once Rwanda is open');

INSERT INTO auth.users (id, phone, raw_user_meta_data) VALUES
  ('a9111111-1111-4111-8111-919191919191', '250788123456', '{}'),
  ('a9122222-2222-4222-8222-919191919191', '2348000000911', '{}');
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('a9133333-3333-4333-8333-919191919191', 'kigali@example.test',
   '{"country_code": "rw", "language": "pcm"}');

SELECT is((SELECT country_code::text FROM public.profiles
           WHERE user_id = 'a9111111-1111-4111-8111-919191919191'),
  'RW', 'a +250 number with no metadata lands in Rwanda');
SELECT is((SELECT country_code::text FROM public.profiles
           WHERE user_id = 'a9122222-2222-4222-8222-919191919191'),
  'NG', 'a +234 number still lands in Nigeria');
SELECT results_eq(
  $$SELECT country_code::text, language FROM public.profiles
    WHERE user_id = 'a9133333-3333-4333-8333-919191919191'$$,
  $$VALUES ('RW', 'en')$$,
  'an email sign-up from Rwanda lands in Rwanda, in English, even asking for Pidgin');

SET LOCAL ROLE anon;
CREATE TEMP TABLE rw_boot AS SELECT public.get_bootstrap('RW', 'android') AS b;
RESET ROLE;
SELECT results_eq(
  $$SELECT b #>> '{country_pack,code}', b #>> '{country_pack,currency,code}',
           b #>> '{country_pack,currency,exponent}',
           coalesce(b #>> '{country_pack,client,payment_mode}', 'in_app')
    FROM rw_boot$$,
  $$VALUES ('RW', 'RWF', '0', 'in_app')$$,
  'bootstrap serves the Rwandan pack: francs with exponent 0, paid in the app');

-- ---- Nigeria is unaffected -----------------------------------------------------
SELECT results_eq(
  $$SELECT currency_code::text, calling_code FROM public.countries WHERE code = 'NG'$$,
  $$VALUES ('NGN', '234')$$, 'Nigeria still prices in naira and dials +234');
SELECT is(private.currency_exponent('NGN'), 2::smallint, 'with kobo');
SELECT is((SELECT count(*)::int FROM public.cities WHERE country_code = 'NG'), 37,
  'and its 37 service areas');
SELECT is((SELECT count(*)::int FROM public.cities WHERE country_code = 'NG'
           AND timezone <> 'Africa/Lagos'), 0, 'all still in Africa/Lagos');

SELECT * FROM finish();
ROLLBACK;
