-- A payment that never went through gives its promo back (20261208120300). Without it a customer
-- whose card was declined, or whose payment window closed, could not use the code again: the dead
-- attempt's redemption counted against the per-user limit and the promo's budget for ever.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(20);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('c5e00001-0000-4000-8000-000000000001', '2348000052001'),   -- customer
  ('c5e00002-0000-4000-8000-000000000002', '2348000052002');   -- provider
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'c5e00001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'c5e00002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('c5e00002-0000-4000-8000-000000000002');
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code = 'NG';

-- 10% off, once per customer, from a budget of 1,000.00.
INSERT INTO public.promo_codes (code, country_code, currency, discount_kind, discount_value,
                                budget_minor, per_user_limit)
VALUES ('RETRY10', 'NG', 'NGN', 'percent', 1000, 100000, 1);

CREATE TEMP TABLE prr (name text PRIMARY KEY, id uuid);
GRANT ALL ON prr TO authenticated;

CREATE FUNCTION pg_temp.agreed_job(p_tag text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.as_user('c5e00001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-prr-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Collect a parcel for me',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-prr-pub-' || p_tag);
  PERFORM pg_temp.as_user('c5e00002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-prr-off-' || p_tag, v_request, 500000);
  PERFORM pg_temp.as_user('c5e00001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-prr-acc-' || p_tag, v_offer);
  RETURN v_request;
END $fn$;

CREATE FUNCTION pg_temp.redeemed() RETURNS bigint LANGUAGE sql STABLE AS $fn$
  SELECT count(*) FROM public.promo_redemptions r
  JOIN public.promo_codes c ON c.id = r.promo_id WHERE c.code = 'RETRY10';
$fn$;
CREATE FUNCTION pg_temp.spent() RETURNS bigint LANGUAGE sql STABLE AS $fn$
  SELECT spent_minor FROM public.promo_codes WHERE code = 'RETRY10';
$fn$;
-- Every row in one transaction shares `now()`, so the open attempt is found by its status.
CREATE FUNCTION pg_temp.open_payment(p_request uuid) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT id FROM public.payments
  WHERE request_id = p_request AND kind = 'job' AND status = 'pending';
$fn$;

INSERT INTO prr VALUES ('a', pg_temp.agreed_job('a0000001'));

-- ---------------------------------------------------------------------------
-- The window closes.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('c5e00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is((SELECT s.amount_minor FROM public.start_payment('key-prr-pay-a0000001',
             (SELECT id FROM prr WHERE name = 'a'), 'card', 'RETRY10') s), 475000::bigint,
  'the first attempt takes the promo: 5,000.00 less 500.00, plus the 250.00 service charge');
RESET ROLE;
SELECT is(pg_temp.redeemed(), 1::bigint, 'and records the redemption');
SELECT is(pg_temp.spent(), 50000::bigint, 'against the promo''s budget');

UPDATE public.payments SET expires_at = now() - interval '1 minute'
WHERE request_id = (SELECT id FROM prr WHERE name = 'a') AND status = 'pending';
SELECT ok(private.expire_payments() >= 1, 'the payment window closes');
SELECT is((SELECT status::text FROM public.payments
           WHERE request_id = (SELECT id FROM prr WHERE name = 'a')),
  'failed', 'so the attempt fails');
SELECT is((SELECT status::text FROM public.requests WHERE id = (SELECT id FROM prr WHERE name = 'a')),
  'agreed', 'and the job goes back to agreed');
SELECT is(pg_temp.redeemed(), 0::bigint, 'and the redemption is released');
SELECT is(pg_temp.spent(), 0::bigint, 'with its budget');

SELECT pg_temp.as_user('c5e00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is((SELECT q.discount_minor FROM public.get_payment_quote(
             (SELECT id FROM prr WHERE name = 'a'), 'RETRY10') q), 50000::bigint,
  'the quote offers the code again');
SELECT is((SELECT s.amount_minor FROM public.start_payment('key-prr-pay-a0000002',
             (SELECT id FROM prr WHERE name = 'a'), 'card', 'RETRY10') s), 475000::bigint,
  'and the retry takes it');
RESET ROLE;
SELECT is(pg_temp.redeemed(), 1::bigint, 'one redemption again, not two');

-- ---------------------------------------------------------------------------
-- The gateway declines.
-- ---------------------------------------------------------------------------
SELECT private.record_gateway_checkout(pg_temp.open_payment((SELECT id FROM prr WHERE name = 'a')),
  'flutterwave', 'suskii-prr-a0000002', 'https://checkout.flutterwave.com/v3/hosted/pay/prr-2');
SELECT ok(private.fail_gateway_payment('flutterwave', 'suskii-prr-a0000002', 'card_declined'),
  'a declined card fails the attempt');
SELECT is(pg_temp.redeemed(), 0::bigint, 'and releases the promo too');
SELECT is(pg_temp.spent(), 0::bigint, 'and its budget');

-- ---------------------------------------------------------------------------
-- A payment that goes through keeps it.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('c5e00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is((SELECT s.amount_minor FROM public.start_payment('key-prr-pay-a0000003',
             (SELECT id FROM prr WHERE name = 'a'), 'card', 'RETRY10') s), 475000::bigint,
  'a third attempt takes the promo');
RESET ROLE;
SELECT private.record_gateway_checkout(pg_temp.open_payment((SELECT id FROM prr WHERE name = 'a')),
  'flutterwave', 'suskii-prr-a0000003', 'https://checkout.flutterwave.com/v3/hosted/pay/prr-3');
SELECT is(private.capture_payment('flutterwave', 'suskii-prr-a0000003', 475000, 'NGN',
            private.apply_bps(475000, 140), 'ch-prr-a0000003'), 'held',
  'and is paid');
SELECT is(pg_temp.redeemed(), 1::bigint, 'so the redemption stays');
SELECT is(pg_temp.spent(), 50000::bigint, 'and so does the spend');
SELECT is((SELECT count(*) FROM public.payments
           WHERE request_id = (SELECT id FROM prr WHERE name = 'a') AND status = 'failed'),
  2::bigint, 'the two failed attempts stay on record');

-- The release gives back only what never happened: the code is still used once.
INSERT INTO prr VALUES ('b', pg_temp.agreed_job('b0000001'));
SELECT pg_temp.as_user('c5e00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.start_payment('key-prr-pay-b0000001', %L, 'card', 'RETRY10')$$,
         (SELECT id FROM prr WHERE name = 'b')),
  'P0001', 'ERR_PROMO_INVALID', 'a second job cannot use a code the first one spent');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
