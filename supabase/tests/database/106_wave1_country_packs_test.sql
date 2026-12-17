-- The wave-1 packs (20261210130000, ADR-0048): Ghana, Kenya, Uganda, South Africa and Côte
-- d'Ivoire. The currency, the country, Côte d'Ivoire's cities, the terms each opens on, the SOS
-- numbers, Meet following the global rollout, withdrawal limits, Kenyan M-Pesa payout numbers,
-- and a pack the go-live check finds complete, without disturbing Nigeria or Rwanda.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(36);

-- ---- currencies and countries -------------------------------------------------
SELECT is(private.currency_exponent('XOF'), 0::smallint,
  'XOF has no minor unit: 5000 minor units are CFA 5,000');
SELECT is((SELECT name FROM public.currencies WHERE code = 'XOF'), 'West African CFA franc',
  'and is named');
SELECT results_eq(
  $$SELECT code::text, private.currency_exponent(currency_code)::int FROM public.countries
    WHERE code IN ('GH', 'KE', 'UG', 'ZA', 'CI') ORDER BY code$$,
  $$VALUES ('CI', 0), ('GH', 2), ('KE', 2), ('UG', 0), ('ZA', 2)$$,
  'francs and Ugandan shillings are whole; cedis, Kenyan shillings and rand have cents');
SELECT results_eq(
  $$SELECT name, currency_code::text, calling_code, default_language, supported_languages,
           commission_rate_bps
    FROM public.countries WHERE code = 'CI'$$,
  $$VALUES ('Côte d''Ivoire', 'XOF', '225', 'en', ARRAY['en'], 1000)$$,
  'Côte d''Ivoire prices in CFA francs, dials +225, is English in the app, at the 10% commission');

-- ---- Côte d'Ivoire's service areas ---------------------------------------------
SELECT is((SELECT count(*)::int FROM public.cities WHERE country_code = 'CI'), 10,
  'Côte d''Ivoire has ten service areas');
SELECT is((SELECT count(*)::int FROM public.cities
           WHERE country_code = 'CI' AND timezone <> 'Africa/Abidjan'), 0,
  'all in Africa/Abidjan');
SELECT ok((SELECT bool_and(extensions.ST_Y(center::extensions.geometry) BETWEEN 4.3 AND 10.8
                       AND extensions.ST_X(center::extensions.geometry) BETWEEN -8.7 AND -2.4)
           FROM public.cities WHERE country_code = 'CI'),
  'and every centre is inside Côte d''Ivoire, latitude before longitude nowhere');
SELECT is((SELECT name FROM public.cities WHERE country_code = 'CI' AND code = 'abidjan'),
  'Abidjan', 'Abidjan is one of them');

-- ---- the terms they open on ------------------------------------------------------
SELECT is((SELECT count(*)::int FROM public.countries
           WHERE code IN ('GH', 'KE', 'UG', 'ZA', 'CI')
             AND coalesce(config #>> '{client,payment_mode}', 'in_app') = 'in_app'
             AND config #> '{client,sign_in_methods}' = '["email", "google"]'::jsonb
             AND config #> '{server,payment_providers}' = '["flutterwave"]'::jsonb
             AND config #> '{server,payout_providers}' = '["flutterwave"]'::jsonb), 5,
  'all five take payment in the app through Flutterwave and sign in by email or Google');
SELECT results_eq(
  $$SELECT code::text, config #> '{client,payment_methods}', config #>> '{server,payment_options}'
    FROM public.countries WHERE code IN ('GH', 'KE', 'UG', 'ZA', 'CI') ORDER BY code$$,
  $$VALUES ('CI', '["card"]'::jsonb, 'card'),
           ('GH', '["card"]'::jsonb, 'card'),
           ('KE', '["mobile_money", "card"]'::jsonb, 'mpesa,card'),
           ('UG', '["mobile_money", "card"]'::jsonb, 'mobilemoneyuganda,card'),
           ('ZA', '["card"]'::jsonb, 'card')$$,
  'each offers only what Flutterwave documents without contradiction there');
SELECT is((SELECT config #> '{client,mobile_money_networks}' FROM public.countries WHERE code = 'KE'),
  '["M-Pesa"]'::jsonb, 'Kenya''s network is M-Pesa');
SELECT is((SELECT config #> '{client,mobile_money_networks}' FROM public.countries WHERE code = 'UG'),
  '["MTN MoMo", "Airtel Money"]'::jsonb, 'Uganda''s are MTN and Airtel');
SELECT ok(private.country_offers_payment_method('KE', 'mobile_money')
          AND NOT private.country_offers_payment_method('GH', 'mobile_money')
          AND NOT private.country_offers_payment_method('ZA', 'bank_transfer')
          AND NOT private.country_offers_payment_method('CI', 'mobile_money'),
  'and the server refuses a method a pack does not name');
SELECT is((SELECT config #> '{server,mobile_money_operators}' FROM public.countries WHERE code = 'KE'),
  '[{"id": "mpesa", "name": "M-Pesa", "code": "MPS"}]'::jsonb,
  'Kenyan providers can be paid by M-Pesa, Flutterwave''s MPS');
SELECT is((SELECT count(*)::int FROM public.countries
           WHERE code IN ('GH', 'UG', 'ZA', 'CI') AND config #> '{server,mobile_money_operators}' IS NOT NULL),
  0, 'and nowhere else yet: those payout codes are not documented');
SELECT is((SELECT config #> '{client,accepted_id_types}' FROM public.countries WHERE code = 'CI'),
  '["national_id", "passport"]'::jsonb, 'Côte d''Ivoire accepts the national ID and a passport');

-- ---- SOS ---------------------------------------------------------------------------
CREATE TEMP TABLE sos AS
SELECT c.code::text AS code, jsonb_agg(e ->> 'number' ORDER BY ord) AS numbers
FROM public.countries c,
     jsonb_array_elements(c.config #> '{client,emergency_numbers}') WITH ORDINALITY AS x(e, ord)
WHERE c.code IN ('GH', 'KE', 'UG', 'ZA', 'CI')
GROUP BY c.code;
SELECT is((SELECT numbers FROM sos WHERE code = 'GH'), '["112", "191", "192", "0551000900"]'::jsonb,
  'Ghana: 112 first, then police, fire and the DOVVSU helpline');
SELECT is((SELECT numbers FROM sos WHERE code = 'KE'), '["999", "112", "1199", "1195", "116"]'::jsonb,
  'Kenya: 999 and 112, the Red Cross, the GBV line and the child helpline');
SELECT is((SELECT numbers FROM sos WHERE code = 'UG'), '["999", "112", "116"]'::jsonb,
  'Uganda: 999 and 112 and Sauti 116');
SELECT is((SELECT numbers FROM sos WHERE code = 'ZA'), '["112", "10111", "10177", "0800428428", "116"]'::jsonb,
  'South Africa: 112, SAPS, ambulance, the GBV Command Centre and Childline');
SELECT is((SELECT numbers FROM sos WHERE code = 'CI'), '["170", "180", "185", "116"]'::jsonb,
  'Côte d''Ivoire: police, fire, SAMU and the child helpline');
SELECT is((SELECT count(*)::int FROM public.countries c,
                  jsonb_array_elements(c.config #> '{client,emergency_numbers}') e
           WHERE c.code IN ('GH', 'KE', 'UG', 'ZA', 'CI')
             AND e ->> 'label_key' NOT IN ('emergencyGeneral', 'emergencyPolice', 'emergencyAmbulance',
                                           'emergencyFire', 'emergencyGbv', 'emergencyChildHelpline')),
  0, 'every label is one the apps already translate');

-- ---- legal pages, Meet and the go-live check -----------------------------------------
SELECT is((SELECT count(*)::int FROM public.legal_documents
           WHERE country_code IN ('GH', 'KE', 'UG', 'ZA', 'CI')
             AND type IN ('terms', 'privacy', 'meet_guidelines', 'child_safety')
             AND url LIKE 'https://suskiierrand.com/en/legal/%' AND published_at <= now()), 20,
  'terms, privacy, the Meet guidelines and the child-safety page are the published pages');
SELECT is((SELECT array_agg(code::text ORDER BY code) FROM public.countries
           WHERE code IN ('GH', 'KE', 'UG', 'ZA', 'CI') AND private.country_pack_gaps(code) = '{}'),
  ARRAY['CI', 'GH', 'KE', 'UG', 'ZA'],
  'every pack is complete: going live is only the admins'' approval');
SELECT is((SELECT count(*)::int FROM public.feature_flags
           WHERE key = 'meet.v5' AND country_code IN ('GH', 'KE', 'UG', 'ZA', 'CI')), 0,
  'none has a Meet override: they follow the global rollout, as Rwanda does');
SELECT ok(private.meet_country_ready('GH') AND private.meet_country_ready('KE')
          AND private.meet_country_ready('UG') AND private.meet_country_ready('ZA')
          AND private.meet_country_ready('CI'),
  'and each is ready for it: photos approved automatically, both pages published');

-- ---- withdrawal limits ----------------------------------------------------------------
SELECT results_eq(
  $$SELECT c.code::text,
           private.withdrawal_limit_minor('min_withdrawal_minor', c.code),
           private.withdrawal_limit_minor('withdrawal_single_approver_minor', c.code),
           private.withdrawal_limit_minor('withdrawal_second_approver_minor', c.code)
    FROM public.countries c WHERE c.code IN ('GH', 'KE', 'UG', 'ZA', 'CI') ORDER BY c.code$$,
  $$VALUES ('CI', 500::bigint, 200000::bigint, 1000000::bigint),
           ('GH', 2000, 500000, 2000000),
           ('KE', 20000, 5000000, 20000000),
           ('UG', 5000, 2000000, 8000000),
           ('ZA', 10000, 1000000, 5000000)$$,
  'each country has its own withdrawal limits, in its own minor units');

-- ---- a Kenyan M-Pesa payout account ------------------------------------------------------
UPDATE public.countries SET status = 'beta' WHERE code IN ('KE', 'GH');
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('a1061111-1111-4111-8111-106106106106', 'nairobi@example.test', '{"country_code": "ke"}'),
  ('a1062222-2222-4222-8222-106106106106', 'accra@example.test',   '{"country_code": "gh"}');
SELECT results_eq(
  $$SELECT country_code::text FROM public.profiles
    WHERE user_id IN ('a1061111-1111-4111-8111-106106106106', 'a1062222-2222-4222-8222-106106106106')
    ORDER BY user_id = 'a1062222-2222-4222-8222-106106106106'$$,
  $$VALUES ('KE'), ('GH')$$,
  'an email sign-up from Kenya lands in Kenya, and one from Ghana in Ghana');

SELECT set_config('request.jwt.claims',
  '{"sub": "a1061111-1111-4111-8111-106106106106", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
SELECT ok(public.add_payout_account('key-w1-acct-ke-0000001', 'mobile_money', 'MPS', 'M-Pesa',
            '0712 345 678', 'Wanjiku Kamau') IS NOT NULL,
  'a Kenyan provider adds an M-Pesa number in its local form');
SELECT throws_ok($$SELECT public.add_payout_account('key-w1-acct-ke-0000002', 'mobile_money',
    'MPS', 'M-Pesa', '+254 712 345 678', 'Wanjiku Kamau')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'which is the same account as its international form');
SELECT ok(public.add_payout_account('key-w1-acct-ke-0000003', 'mobile_money', 'MPS', 'M-Pesa',
            '0110 123 456', 'Wanjiku Kamau', false) IS NOT NULL,
  'a newer 01 number works too');
SELECT throws_ok($$SELECT public.add_payout_account('key-w1-acct-ke-0000004', 'mobile_money',
    'MPS', 'M-Pesa', '0612345678', 'Wanjiku Kamau')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'a number that is not a Kenyan mobile is refused');
SELECT throws_ok($$SELECT public.add_payout_account('key-w1-acct-ke-0000005', 'mobile_money',
    'MTN', 'MTN', '0712345679', 'Wanjiku Kamau')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'and so is an operator Kenya does not pay out to');
RESET ROLE;

SELECT set_config('request.jwt.claims',
  '{"sub": "a1062222-2222-4222-8222-106106106106", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.add_payout_account('key-w1-acct-gh-0000001', 'mobile_money',
    'MTN', 'MTN', '233241234567', 'Kofi Mensah')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'Ghana has no mobile money payout until Flutterwave''s codes are settled (RB-04)');
RESET ROLE;

-- ---- Nigeria and Rwanda are unaffected ---------------------------------------------------
SELECT results_eq(
  $$SELECT code::text, currency_code::text, calling_code FROM public.countries
    WHERE code IN ('NG', 'RW') ORDER BY code$$,
  $$VALUES ('NG', 'NGN', '234'), ('RW', 'RWF', '250')$$,
  'Nigeria and Rwanda keep their currencies and calling codes');
SELECT is((SELECT count(*)::int FROM public.cities WHERE country_code IN ('NG', 'RW')), 67,
  'and their 37 and 30 service areas');

SELECT * FROM finish();
ROLLBACK;
