-- How each country's customers pay (owner, 2026-12-08; 20261208120200). Nigeria: card, bank
-- transfer and USSD, never mobile money. Rwanda: mobile money (MTN MoMo, Airtel Money) and card.
-- The list is the country pack's, the app shows it, `start_payment` enforces it, and a country
-- cannot go live taking payments in the app without one.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(28);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('c5d00001-0000-4000-8000-000000000001', '2348000051001'),   -- Nigerian customer
  ('c5d00002-0000-4000-8000-000000000002', '2348000051002'),   -- Nigerian provider
  ('c5d00003-0000-4000-8000-000000000003', '250780051003'),    -- Rwandan customer
  ('c5d00004-0000-4000-8000-000000000004', '250780051004');    -- Rwandan provider
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'c5d00001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'c5d00002-0000-4000-8000-000000000002';
UPDATE public.profiles SET country_code = 'RW', customer_verification = 'verified'
WHERE user_id = 'c5d00003-0000-4000-8000-000000000003';
UPDATE public.profiles SET country_code = 'RW', provider_verification = 'verified'
WHERE user_id = 'c5d00004-0000-4000-8000-000000000004';
INSERT INTO public.provider_profiles (user_id) VALUES
  ('c5d00002-0000-4000-8000-000000000002'), ('c5d00004-0000-4000-8000-000000000004');
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code IN ('NG', 'RW');

CREATE TEMP TABLE pmx (name text PRIMARY KEY, id uuid);
GRANT ALL ON pmx TO authenticated;

-- Request, offer, acceptance: an agreed job in either country.
CREATE FUNCTION pg_temp.agreed_job(p_tag text, p_country text) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_rw      boolean := p_country = 'RW';
BEGIN
  PERFORM pg_temp.as_user(CASE WHEN v_rw THEN 'c5d00003-0000-4000-8000-000000000003'
                               ELSE 'c5d00001-0000-4000-8000-000000000001' END);
  v_request := public.create_request(p_idempotency_key => 'key-pmx-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Collect a parcel for me',
    p_pickup_label => CASE WHEN v_rw THEN 'Kimironko' ELSE 'Yaba' END,
    p_pickup_lat => CASE WHEN v_rw THEN -1.9441 ELSE 6.5095 END,
    p_pickup_lng => CASE WHEN v_rw THEN 30.1256 ELSE 3.3711 END);
  PERFORM public.publish_request(v_request, 'key-pmx-pub-' || p_tag);
  PERFORM pg_temp.as_user(CASE WHEN v_rw THEN 'c5d00004-0000-4000-8000-000000000004'
                               ELSE 'c5d00002-0000-4000-8000-000000000002' END);
  v_offer := public.create_offer('key-pmx-off-' || p_tag, v_request,
                                 CASE WHEN v_rw THEN 5000 ELSE 500000 END);
  PERFORM pg_temp.as_user(CASE WHEN v_rw THEN 'c5d00003-0000-4000-8000-000000000003'
                               ELSE 'c5d00001-0000-4000-8000-000000000001' END);
  PERFORM public.accept_offer('key-pmx-acc-' || p_tag, v_offer);
  RETURN v_request;
END $fn$;

-- ---------------------------------------------------------------------------
-- The packs.
-- ---------------------------------------------------------------------------
SELECT is((SELECT config -> 'client' -> 'payment_methods' FROM public.countries WHERE code = 'NG'),
  '["bank_transfer", "card", "ussd"]'::jsonb,
  'Nigeria pays by bank transfer, card and USSD, and bank transfer stands first (OD-106)');
SELECT ok(NOT (SELECT config -> 'client' -> 'payment_methods' ? 'mobile_money'
               FROM public.countries WHERE code = 'NG'),
  'and never by mobile money');
SELECT is((SELECT config -> 'server' ->> 'payment_options' FROM public.countries WHERE code = 'NG'),
  'card,banktransfer,ussd', 'which is what the hosted checkout is asked to offer');
SELECT is((SELECT config -> 'client' -> 'payment_methods' FROM public.countries WHERE code = 'RW'),
  '["mobile_money", "card"]'::jsonb, 'Rwanda pays by mobile money and card');
SELECT is((SELECT config -> 'client' -> 'mobile_money_networks' FROM public.countries
           WHERE code = 'RW'),
  '["MTN MoMo", "Airtel Money"]'::jsonb, 'on MTN MoMo and Airtel Money');
SELECT is((SELECT config -> 'server' ->> 'payment_options' FROM public.countries WHERE code = 'RW'),
  'mobilemoneyrwanda,card', 'in Flutterwave''s words');

-- The app reads the list from the bootstrap; the gateway's words stay on the server.
SELECT is(public.get_bootstrap('NG', 'android') #> '{country_pack,client,payment_methods}',
  '["bank_transfer", "card", "ussd"]'::jsonb, 'the app is given Nigeria''s list, in that order');
SELECT is(public.get_bootstrap('RW', 'android') #> '{country_pack,client,mobile_money_networks}',
  '["MTN MoMo", "Airtel Money"]'::jsonb, 'and Rwanda''s networks');
SELECT ok(public.get_bootstrap('NG', 'android')::text NOT LIKE '%banktransfer%',
  'but never the gateway''s own option names');

-- ---------------------------------------------------------------------------
-- What the server accepts.
-- ---------------------------------------------------------------------------
SELECT is(private.country_offers_payment_method('NG', 'card')
          AND private.country_offers_payment_method('NG', 'bank_transfer')
          AND private.country_offers_payment_method('NG', 'ussd'), true,
  'Nigeria takes card, bank transfer and USSD');
SELECT is(private.country_offers_payment_method('NG', 'mobile_money'), false,
  'and refuses mobile money');
SELECT is(private.country_offers_payment_method('RW', 'mobile_money')
          AND private.country_offers_payment_method('RW', 'card'), true,
  'Rwanda takes mobile money and card');
SELECT is(private.country_offers_payment_method('RW', 'ussd')
          OR private.country_offers_payment_method('RW', 'bank_transfer'), false,
  'and nothing its gateway cannot collect there (OD-66)');
SELECT is(private.country_offers_payment_method('NG', 'paypal')
          OR private.country_offers_payment_method('GH', 'paypal'), false,
  'a method no app knows is refused everywhere');
-- Ghana names its own list since 20261210130000; take it away to see a pack without one.
UPDATE public.countries
SET config = jsonb_set(config, '{client}', (config -> 'client') - 'payment_methods')
WHERE code = 'GH';
SELECT is(private.country_offers_payment_method('GH', 'mobile_money'), true,
  'a pack with no list yet restricts only the spelling');

INSERT INTO pmx VALUES ('ng', pg_temp.agreed_job('ng000001', 'NG'));
INSERT INTO pmx VALUES ('rw', pg_temp.agreed_job('rw000001', 'RW'));

SELECT pg_temp.as_user('c5d00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.start_payment('key-pmx-pay-ng-momo00001', %L, 'mobile_money')$$,
         (SELECT id FROM pmx WHERE name = 'ng')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a Nigerian customer cannot start a mobile money payment');
SELECT is((SELECT status::text FROM public.requests WHERE id = (SELECT id FROM pmx WHERE name = 'ng')),
  'agreed', 'and nothing moved');
SELECT is((SELECT s.status::text FROM public.start_payment('key-pmx-pay-ng-ussd000001',
             (SELECT id FROM pmx WHERE name = 'ng'), 'ussd') s), 'pending',
  'USSD is accepted');
SELECT is((SELECT method FROM public.payments WHERE request_id = (SELECT id FROM pmx WHERE name = 'ng')),
  'ussd', 'and recorded on the payment');
RESET ROLE;

SELECT pg_temp.as_user('c5d00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.start_payment('key-pmx-pay-rw-bank00001', %L, 'bank_transfer')$$,
         (SELECT id FROM pmx WHERE name = 'rw')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a Rwandan customer cannot choose a bank transfer');
SELECT is((SELECT s.amount_minor FROM public.start_payment('key-pmx-pay-rw-momo00001',
             (SELECT id FROM pmx WHERE name = 'rw'), 'mobile_money') s), 5250::bigint,
  'mobile money is accepted, for the price and the service charge in whole francs');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Going live needs a list, and only known methods.
-- ---------------------------------------------------------------------------
SELECT ok(NOT ('config.client.payment_methods' = ANY (private.country_pack_gaps('NG'))
               OR 'config.client.payment_methods.unknown' = ANY (private.country_pack_gaps('NG'))),
  'Nigeria''s list is complete');
SELECT ok(NOT ('config.client.payment_methods' = ANY (private.country_pack_gaps('RW'))),
  'and so is Rwanda''s');

UPDATE public.countries
SET config = coalesce(config, '{}'::jsonb)
             || jsonb_build_object('client', coalesce(config -> 'client', '{}'::jsonb)
                  || '{"payment_mode": "in_app"}'::jsonb)
WHERE code = 'GH';
SELECT ok('config.client.payment_methods' = ANY (private.country_pack_gaps('GH')),
  'a country taking payments in the app with no list is not ready');
UPDATE public.countries
SET config = jsonb_set(config, '{client,payment_methods}', '[]') WHERE code = 'GH';
SELECT ok('config.client.payment_methods' = ANY (private.country_pack_gaps('GH')),
  'nor with an empty one');
UPDATE public.countries
SET config = jsonb_set(config, '{client,payment_methods}', '["card", "paypal"]') WHERE code = 'GH';
SELECT ok('config.client.payment_methods.unknown' = ANY (private.country_pack_gaps('GH'))
          AND NOT 'config.client.payment_methods' = ANY (private.country_pack_gaps('GH')),
  'a method no app knows is its own gap');
UPDATE public.countries
SET config = jsonb_set(config, '{client,payment_methods}', '["mobile_money", "card", "bank_transfer"]')
WHERE code = 'GH';
SELECT ok(NOT ('config.client.payment_methods' = ANY (private.country_pack_gaps('GH'))
               OR 'config.client.payment_methods.unknown' = ANY (private.country_pack_gaps('GH'))),
  'a later country names its own and is ready on that count');
-- Direct payment is gone (20261215130000): a pack that names no mode pays in the app too.
UPDATE public.countries
SET config = jsonb_set(config, '{client}',
                       (config -> 'client') - 'payment_methods' - 'payment_mode')
WHERE code = 'GH';
SELECT ok('config.client.payment_methods' = ANY (private.country_pack_gaps('GH')),
  'and a pack that names no payment mode still needs a list, since it pays in the app');

SELECT * FROM finish();
ROLLBACK;
