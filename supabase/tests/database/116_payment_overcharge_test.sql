-- 20261217120000: a card that paid more than the price is captured at the price and recorded for
-- finance as `customer_overcharged`. The note never changes the capture and only the payment worker
-- and webhook (service_role) can write it.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(12);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('a6c00001-0000-4000-8000-000000000001', '2348000116001'),   -- customer
  ('a6c00002-0000-4000-8000-000000000002', '2348000116002');   -- provider
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'a6c00001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'a6c00002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('a6c00002-0000-4000-8000-000000000002');
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code = 'NG';

-- A 5,000.00 job, checkout opened under `suskii-oc1`: the customer is asked for 5,250.00.
DO $do$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
BEGIN
  PERFORM pg_temp.as_user('a6c00001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-overcharge-req-0001', p_category_key => 'personal_assistance',
    p_description => 'Deliver a parcel to Yaba', p_pickup_label => 'Yaba');
  PERFORM public.publish_request(v_request, 'key-overcharge-pub-0001');
  PERFORM pg_temp.as_user('a6c00002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-overcharge-off-0001', v_request, 500000);
  PERFORM pg_temp.as_user('a6c00001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-overcharge-acc-0001', v_offer);
  SELECT payment_id INTO v_payment FROM public.start_payment('key-overcharge-pay-0001', v_request, 'card', NULL);
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-oc1',
    'https://checkout.flutterwave.com/v3/hosted/pay/oc1');
END $do$;
RESET request.jwt.claims;

SELECT is((SELECT amount_minor FROM public.payments WHERE gateway_reference = 'suskii-oc1'),
  525000::bigint, 'the customer is asked for the price with the service charge');

-- Only the payment functions can write the note.
SELECT ok(has_function_privilege('service_role',
  'public.gateway_record_overcharge(text, text, bigint, char, text)', 'EXECUTE'), 'service_role may record');
SELECT ok(NOT has_function_privilege('authenticated',
  'public.gateway_record_overcharge(text, text, bigint, char, text)', 'EXECUTE'), 'a signed-in user may not');
SELECT ok(NOT has_function_privilege('anon',
  'public.gateway_record_overcharge(text, text, bigint, char, text)', 'EXECUTE'), 'anon may not');

-- The capture goes through at the price, whatever the card paid.
SELECT is(public.gateway_capture_payment('flutterwave', 'suskii-oc1', 525000, 'NGN', 7350, '7001'),
  'held', 'the charge is captured at the price');

SELECT is(public.gateway_record_overcharge('flutterwave', 'suskii-oc1', 525000, 'NGN', '7001'), false,
  'a charge at the price is not an overcharge');
SELECT is(public.gateway_record_overcharge('flutterwave', 'suskii-oc1', 600000, 'GHS', '7001'), false,
  'another currency is the capture''s exception, not this one');
SELECT is(public.gateway_record_overcharge('flutterwave', 'suskii-nobody', 600000, 'NGN', NULL), false,
  'an unknown reference is the capture''s exception, not this one');
SELECT is((SELECT count(*) FROM public.payment_exceptions WHERE reference = 'suskii-oc1'), 0::bigint,
  'nothing recorded so far');

SELECT is(public.gateway_record_overcharge('flutterwave', 'suskii-oc1', 532350, 'NGN', '7001'), true,
  'a card that paid more than the price is recorded');
SELECT is((SELECT jsonb_build_object('kind', kind, 'amount', amount_minor, 'detail', detail)
           FROM public.payment_exceptions WHERE reference = 'suskii-oc1'),
  jsonb_build_object('kind', 'customer_overcharged', 'amount', 532350,
    'detail', jsonb_build_object('expected', 525000, 'excess', 7350, 'charge_id', '7001')),
  'the exception says what was expected and how much more was taken');
SELECT is((SELECT status::text FROM public.payments WHERE gateway_reference = 'suskii-oc1'), 'held',
  'the payment stays held: the note changes nothing about the capture');

SELECT * FROM finish();
ROLLBACK;
