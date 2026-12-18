-- Security pass 2026-12-18 (20261218160100, -160200): amounts a client chooses are bounded, a Meet
-- subscription from an unknown store environment gives nothing, and payment webhooks keep only
-- what the platform uses.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(32);

UPDATE public.remote_config SET value = '0' WHERE key = 'service_charge_bps' AND country_code IS NULL;

INSERT INTO auth.users (id, phone) VALUES
  ('e1210000-0000-4000-8000-000000000001', '2348000121001'),   -- customer
  ('e1210000-0000-4000-8000-000000000002', '2348000121002'),   -- provider
  ('e1210000-0000-4000-8000-000000000003', '2348000121003');   -- Meet member
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'e1210000-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'e1210000-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('e1210000-0000-4000-8000-000000000002');

CREATE TEMP TABLE am (name text PRIMARY KEY, id text);
GRANT ALL ON am TO authenticated, service_role;

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

CREATE FUNCTION pg_temp.agreed_job(p_tag text, p_amount bigint) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.act('e1210000-0000-4000-8000-000000000001');
  v_request := public.create_request('key-121-req-' || p_tag, 'personal_assistance',
    'Collect a package', 'Yaba', 'standard', false, NULL, NULL, 6.5095, 3.3711);
  PERFORM public.publish_request(v_request, 'key-121-pub-' || p_tag);
  PERFORM pg_temp.act('e1210000-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-121-off-' || p_tag, v_request, p_amount, NULL);
  PERFORM pg_temp.act('e1210000-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-121-acc-' || p_tag, v_offer);
  RETURN v_request;
END $fn$;

-- ---------------------------------------------------------------------------------------------
-- 1. Offer prices: no cap of its own means the country's highest; no caps at all means no offers
-- ---------------------------------------------------------------------------------------------
DELETE FROM public.pricing_guardrails WHERE country_code IN ('ZA', 'GH');
INSERT INTO am SELECT 'cat' || rn, id::text
FROM (SELECT id, row_number() OVER (ORDER BY key) AS rn
      FROM public.service_categories WHERE active) c WHERE rn <= 3;
INSERT INTO public.pricing_guardrails (country_code, category_id, soft_min_minor, soft_max_minor,
                                       hard_max_minor)
VALUES ('ZA', (SELECT id::uuid FROM am WHERE name = 'cat1'), 100, 500, 1000),
       ('ZA', (SELECT id::uuid FROM am WHERE name = 'cat2'), 100, 500, 5000);

SELECT lives_ok($$SELECT private.offer_guardrail_check('ZA', (SELECT id::uuid FROM am WHERE name = 'cat1'), 1000)$$,
  'an offer at the category''s own cap is accepted');
SELECT throws_ok($$SELECT private.offer_guardrail_check('ZA', (SELECT id::uuid FROM am WHERE name = 'cat1'), 1001)$$,
  'P0001', 'ERR_PRICE_OUT_OF_RANGE', 'and one above it is not');
SELECT lives_ok($$SELECT private.offer_guardrail_check('ZA', (SELECT id::uuid FROM am WHERE name = 'cat3'), 5000)$$,
  'a category with no cap of its own is held to the country''s highest');
SELECT throws_ok($$SELECT private.offer_guardrail_check('ZA', (SELECT id::uuid FROM am WHERE name = 'cat3'), 5001)$$,
  'P0001', 'ERR_PRICE_OUT_OF_RANGE', 'and refused above it');
SELECT throws_ok($$SELECT private.offer_guardrail_check('ZA', NULL, 5001)$$,
  'P0001', 'ERR_PRICE_OUT_OF_RANGE', 'a custom category is held to it too');
SELECT throws_ok($$SELECT private.offer_guardrail_check('GH', (SELECT id::uuid FROM am WHERE name = 'cat1'), 1)$$,
  'P0001', 'ERR_PRICE_OUT_OF_RANGE', 'a country with no caps at all takes no offers');

-- ---------------------------------------------------------------------------------------------
-- 2. Goods money: capped per country
-- ---------------------------------------------------------------------------------------------
INSERT INTO public.requests (id, customer_id, country_code, category_id, description, pickup_label, currency)
VALUES ('e121aaaa-0000-4000-8000-000000000001', 'e1210000-0000-4000-8000-000000000001', 'ZA',
        (SELECT id::uuid FROM am WHERE name = 'cat1'), 'Buy groceries', 'Sandton',
        (SELECT currency_code FROM public.countries WHERE code = 'ZA'));
SELECT throws_ok($$UPDATE public.requests SET item_float_minor = 5001
                   WHERE id = 'e121aaaa-0000-4000-8000-000000000001'$$,
  'P0001', 'ERR_PRICE_OUT_OF_RANGE', 'goods money above the country''s highest offer cap is refused');
SELECT lives_ok($$UPDATE public.requests SET item_float_minor = 5000
                  WHERE id = 'e121aaaa-0000-4000-8000-000000000001'$$, 'and up to it is accepted');
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('item_float_max_minor', 'ZA', '2000', false);
SELECT throws_ok($$UPDATE public.requests SET item_float_minor = 2001
                   WHERE id = 'e121aaaa-0000-4000-8000-000000000001'$$,
  'P0001', 'ERR_PRICE_OUT_OF_RANGE', 'a country''s own goods-money cap wins when it is set');
SELECT lives_ok($$UPDATE public.requests SET description = 'Buy groceries, please'
                  WHERE id = 'e121aaaa-0000-4000-8000-000000000001'$$,
  'an amount already stored is not re-judged by an unrelated edit');
SELECT throws_ok($$INSERT INTO public.requests (customer_id, country_code, category_id, description,
                     pickup_label, currency, item_float_minor)
                   VALUES ('e1210000-0000-4000-8000-000000000001', 'GH',
                     (SELECT id::uuid FROM am WHERE name = 'cat1'), 'Buy groceries', 'Osu',
                     (SELECT currency_code FROM public.countries WHERE code = 'GH'), 100)$$,
  'P0001', 'ERR_PRICE_OUT_OF_RANGE', 'a country with no caps takes no goods money');

-- ---------------------------------------------------------------------------------------------
-- 3. Tips
-- ---------------------------------------------------------------------------------------------
INSERT INTO am VALUES ('r1', pg_temp.agreed_job('r1-000001', 10000));
INSERT INTO am VALUES ('r2', pg_temp.agreed_job('r2-000001', 10000));
UPDATE public.requests SET status = 'confirmed' WHERE id IN (SELECT id::uuid FROM am WHERE name IN ('r1', 'r2'));
UPDATE public.jobs SET confirmed_at = now() WHERE request_id = (SELECT id::uuid FROM am WHERE name = 'r1');
UPDATE public.jobs SET confirmed_at = now() - interval '8 days'
WHERE request_id = (SELECT id::uuid FROM am WHERE name = 'r2');

SELECT pg_temp.act('e1210000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.add_tip('key-121-tip-over-00001', (SELECT id::uuid FROM am WHERE name = 'r1'), 10001)$$,
  'P0001', 'ERR_PRICE_OUT_OF_RANGE', 'a tip is no larger than the job it thanks');
RESET ROLE;
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('tip_max_minor', 'NG', '300', false);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.add_tip('key-121-tip-abs-000001', (SELECT id::uuid FROM am WHERE name = 'r1'), 500)$$,
  'P0001', 'ERR_PRICE_OUT_OF_RANGE', 'nor than a country''s own tip cap when it is set');
RESET ROLE;
DELETE FROM public.remote_config WHERE key = 'tip_max_minor';
SET LOCAL ROLE authenticated;
INSERT INTO am VALUES ('tip1', public.add_tip('key-121-tip-one-000001', (SELECT id::uuid FROM am WHERE name = 'r1'), 500));
SELECT isnt((SELECT id FROM am WHERE name = 'tip1'), NULL, 'a tip within the caps is accepted');
SELECT throws_ok($$SELECT public.add_tip('key-121-tip-two-000001', (SELECT id::uuid FROM am WHERE name = 'r1'), 400)$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'one tip a job');
SELECT is(public.add_tip('key-121-tip-one-000001', (SELECT id::uuid FROM am WHERE name = 'r1'), 500)::text,
  (SELECT id FROM am WHERE name = 'tip1'), 'a retried tip replays rather than tipping twice');
RESET ROLE;
UPDATE public.payments SET status = 'failed' WHERE id = (SELECT id::uuid FROM am WHERE name = 'tip1');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.add_tip('key-121-tip-again-0001', (SELECT id::uuid FROM am WHERE name = 'r1'), 400)$$,
  'a tip whose payment failed can be tried again');
SELECT throws_ok($$SELECT public.add_tip('key-121-tip-late-00001', (SELECT id::uuid FROM am WHERE name = 'r2'), 100)$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'a tip more than a week after the job was confirmed is refused');
RESET ROLE;
UPDATE public.jobs SET confirmed_at = now() WHERE request_id = (SELECT id::uuid FROM am WHERE name = 'r2');
UPDATE public.requests SET status = 'closed' WHERE id = (SELECT id::uuid FROM am WHERE name = 'r2');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.add_tip('key-121-tip-closed-001', (SELECT id::uuid FROM am WHERE name = 'r2'), 100)$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'and so is one on a closed job');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- 4. Meet: access only from a store environment we know
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.act('e1210000-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
INSERT INTO am VALUES ('ref', public.meet_billing_customer_ref()::text);
RESET ROLE;
SELECT is(public.gateway_meet_subscription_apply((SELECT id FROM am WHERE name = 'ref'),
  jsonb_build_array(jsonb_build_object('gives_access', true, 'status', 'active', 'store', 'play_store',
    'product_id', 'meet_vip:monthly', 'environment', 'staging',
    'current_period_ends_at', (extract(epoch FROM now() + interval '30 days') * 1000)::bigint)),
  'evt-121-a'), 'none', 'an active item from an unknown store environment gives no access');
SELECT results_eq($$SELECT gives_access, environment FROM public.meet_subscriptions
                    WHERE user_id = 'e1210000-0000-4000-8000-000000000003' AND entitlement = 'vip'$$,
  $$VALUES (false, NULL::text)$$, 'and is stored without it');
SELECT is(public.gateway_meet_subscription_apply((SELECT id FROM am WHERE name = 'ref'),
  jsonb_build_array(
    jsonb_build_object('gives_access', true, 'status', 'active', 'store', 'play_store',
      'product_id', 'meet_vip:monthly', 'environment', 'staging',
      'current_period_ends_at', (extract(epoch FROM now() + interval '60 days') * 1000)::bigint),
    jsonb_build_object('gives_access', true, 'status', 'active', 'store', 'play_store',
      'product_id', 'meet_vip:monthly', 'environment', 'production',
      'current_period_ends_at', (extract(epoch FROM now() + interval '30 days') * 1000)::bigint)),
  'evt-121-b'), 'vip', 'an unknown item does not hide a real one that ends sooner');

-- ---------------------------------------------------------------------------------------------
-- 5. Webhooks: refusals counted; old months dropped only when counsel has set a period
-- ---------------------------------------------------------------------------------------------
SELECT ok(NOT has_function_privilege('authenticated', 'public.gateway_note_invalid_webhook(text)', 'EXECUTE')
          AND has_function_privilege('service_role', 'public.gateway_note_invalid_webhook(text)', 'EXECUTE'),
  'only the service role counts a refused webhook');
SET LOCAL ROLE service_role;
SELECT public.gateway_note_invalid_webhook('flutterwave');
SELECT public.gateway_note_invalid_webhook('flutterwave');
SELECT public.gateway_note_invalid_webhook('Not A Gateway; --');
RESET ROLE;
SELECT results_eq($$SELECT gateway, rejected FROM private.webhook_rejections ORDER BY gateway$$,
  $$VALUES ('flutterwave'::text, 2)$$, 'refusals are counted per gateway, and a malformed name is not');
SELECT is(private.ingest_webhook('flutterwave', 'evt-121-forged', false,
            '{"event": "charge.completed"}'::jsonb), NULL,
  'a receiver deployed before the change cannot store a refused signature either');
SELECT ok(NOT EXISTS (SELECT 1 FROM public.webhook_events WHERE gateway_event_id = 'evt-121-forged')
          AND (SELECT rejected FROM private.webhook_rejections WHERE gateway = 'flutterwave') = 3,
  'it is counted with the rest');
SELECT ok(private.ingest_webhook('flutterwave', 'evt-121-whole', true,
  '{"event": "charge.completed", "data": {"id": 42, "tx_ref": "T-121", "status": "successful",
    "amount": 500, "currency": "NGN", "customer": {"email": "someone@example.invalid"},
    "card": {"first_6digits": "000000"}}}'::jsonb) IS NOT NULL,
  'a verified event that arrives whole is stored');
SELECT ok((SELECT payload #> '{data,customer}' IS NULL AND payload #> '{data,card}' IS NULL
                  AND payload #>> '{data,tx_ref}' = 'T-121' AND payload ? '_stored_sha256'
           FROM public.webhook_events WHERE gateway_event_id = 'evt-121-whole'),
  'minimised on the way in: the customer and the card are gone, the references stay');

CREATE TABLE public.webhook_events_y2020m01 PARTITION OF public.webhook_events
  FOR VALUES FROM ('2020-01-01') TO ('2020-02-01');
INSERT INTO public.webhook_events (gateway, gateway_event_id, signature_valid, payload, received_at)
VALUES ('flutterwave', 'evt-121-old-1', true, '{}', '2020-01-15'),
       ('flutterwave', 'evt-121-old-2', false, '{}', '2020-01-16');
SELECT is(private.drop_expired_webhook_partitions(), 0, 'with no retention period set nothing is dropped');
INSERT INTO public.remote_config (key, value, client_visible) VALUES ('webhook_events.retention_months', '13', false);
SELECT is(private.drop_expired_webhook_partitions(), 0, 'nor while a verified event in the month is unprocessed');
UPDATE public.webhook_events SET processed_at = now() WHERE gateway_event_id = 'evt-121-old-1';
SELECT is(private.drop_expired_webhook_partitions(), 1,
  'once it is processed the month goes, whatever a refused event in it never did');
SELECT hasnt_table('public', 'webhook_events_y2020m01', 'the partition is gone');

SELECT * FROM finish();
ROLLBACK;
