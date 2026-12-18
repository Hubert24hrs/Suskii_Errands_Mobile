-- The customer service charge (ADR-0040; owner, 2026-12-07). The platform keeps 15% of a job in
-- two halves: 5% the customer pays on top of the price, shown as its own line before paying, and
-- the 10% commission taken from the provider's side. Each side sees only its own half. The
-- platform bears every processing fee, so neither half pays for those.
--
-- The owner's worked example is the spine: a 100,000.00 job costs the customer 105,000.00, the
-- provider is owed 90,000.00, and the platform's 15,000.00 is reported as two streams, less fees.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(84);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
-- A back-office session that entered its TOTP code just now.
CREATE FUNCTION pg_temp.as_admin(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;
-- One account's postings on one job, as stored: debits positive, credits negative.
CREATE FUNCTION pg_temp.posted(p_request uuid, p_type ledger.account_type) RETURNS bigint
LANGUAGE sql STABLE AS $fn$
  SELECT coalesce(sum(e.amount_minor), 0)::bigint
  FROM ledger.entries e
  JOIN ledger.transactions t ON t.id = e.transaction_id
  JOIN ledger.accounts a ON a.id = e.account_id
  WHERE t.request_id = p_request AND a.account_type = p_type;
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('c5c00001-0000-4000-8000-000000000001', '2348000050001'),   -- customer
  ('c5c00002-0000-4000-8000-000000000002', '2348000050002'),   -- provider
  ('c5c00003-0000-4000-8000-000000000003', '2348000050003'),   -- finance officer
  ('c5c00004-0000-4000-8000-000000000004', '2348000050004'),   -- dispute officer
  ('c5c00005-0000-4000-8000-000000000005', '250780050005'),    -- Rwandan customer
  ('c5c00006-0000-4000-8000-000000000006', '250780050006'),    -- Rwandan provider
  ('c5c00007-0000-4000-8000-000000000007', '2348000050007');   -- super admin
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'c5c00001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'c5c00002-0000-4000-8000-000000000002';
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('c5c00003-0000-4000-8000-000000000003', 'c5c00004-0000-4000-8000-000000000004',
                  'c5c00007-0000-4000-8000-000000000007');
UPDATE public.profiles SET country_code = 'RW', customer_verification = 'verified'
WHERE user_id = 'c5c00005-0000-4000-8000-000000000005';
UPDATE public.profiles SET country_code = 'RW', provider_verification = 'verified'
WHERE user_id = 'c5c00006-0000-4000-8000-000000000006';
INSERT INTO public.provider_profiles (user_id) VALUES
  ('c5c00002-0000-4000-8000-000000000002'), ('c5c00006-0000-4000-8000-000000000006');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('c5c00003-0000-4000-8000-000000000003', ARRAY['finance_officer']::public.admin_role[]),
  ('c5c00004-0000-4000-8000-000000000004', ARRAY['dispute_officer']::public.admin_role[]),
  ('c5c00007-0000-4000-8000-000000000007', ARRAY['super_admin']::public.admin_role[]);
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code IN ('NG', 'RW');

CREATE TEMP TABLE sc (name text PRIMARY KEY, id uuid);
GRANT ALL ON sc TO authenticated, anon, service_role;

-- The customer and provider in each country.
CREATE FUNCTION pg_temp.customer(p_country text) RETURNS text LANGUAGE sql IMMUTABLE AS $fn$
  SELECT CASE p_country WHEN 'RW' THEN 'c5c00005-0000-4000-8000-000000000005'
                        ELSE 'c5c00001-0000-4000-8000-000000000001' END;
$fn$;
CREATE FUNCTION pg_temp.provider(p_country text) RETURNS text LANGUAGE sql IMMUTABLE AS $fn$
  SELECT CASE p_country WHEN 'RW' THEN 'c5c00006-0000-4000-8000-000000000006'
                        ELSE 'c5c00002-0000-4000-8000-000000000002' END;
$fn$;

-- Request, offer, acceptance: a job agreed at p_price, with goods money when given.
CREATE FUNCTION pg_temp.agreed_job(p_tag text, p_price bigint, p_float bigint DEFAULT NULL,
                                   p_country text DEFAULT 'NG')
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.as_user(pg_temp.customer(p_country));
  v_request := public.create_request(p_idempotency_key => 'key-sc-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Buy and deliver it across town',
    p_pickup_label => CASE p_country WHEN 'RW' THEN 'Kimironko' ELSE 'Yaba' END,
    p_pickup_lat => CASE p_country WHEN 'RW' THEN -1.9441 ELSE 6.5095 END,
    p_pickup_lng => CASE p_country WHEN 'RW' THEN 30.1256 ELSE 3.3711 END,
    p_item_float_minor => p_float);
  PERFORM public.publish_request(v_request, 'key-sc-pub-' || p_tag);
  PERFORM pg_temp.as_user(pg_temp.provider(p_country));
  v_offer := public.create_offer('key-sc-off-' || p_tag, v_request, p_price);
  PERFORM pg_temp.as_user(pg_temp.customer(p_country));
  PERFORM public.accept_offer('key-sc-acc-' || p_tag, v_offer);
  RETURN v_request;
END $fn$;

-- The customer pays what `start_payment` asks and the gateway verifies it, keeping 1.4%.
CREATE FUNCTION pg_temp.pay(p_tag text, p_request uuid, p_promo text DEFAULT NULL,
                            p_country text DEFAULT 'NG')
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_payment  uuid;
  v_amount   bigint;
  v_currency char(3);
  v_result   text;
BEGIN
  PERFORM pg_temp.as_user(pg_temp.customer(p_country));
  SELECT s.payment_id, s.amount_minor, s.currency INTO v_payment, v_amount, v_currency
  FROM public.start_payment('key-sc-pay-' || p_tag, p_request, 'card', p_promo) s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-sc-' || p_tag,
    'https://checkout.flutterwave.com/v3/hosted/pay/sc-' || p_tag);
  v_result := private.capture_payment('flutterwave', 'suskii-sc-' || p_tag, v_amount, v_currency,
    private.apply_bps(v_amount, 140), 'ch-' || p_tag);
  IF v_result <> 'held' THEN
    RAISE EXCEPTION 'capture returned %', v_result;
  END IF;
  RETURN v_payment;
END $fn$;

-- ---------------------------------------------------------------------------
-- The terms.
-- ---------------------------------------------------------------------------
SELECT is(private.service_charge_bps('NG'), 500, 'the customer''s service charge is 5%');
SELECT is(private.remote_config_int('commission_rate_bps'), 1000,
  'the provider''s commission is 10%');
SELECT is(private.remote_config_text('gateway_fee_bearer'), 'platform',
  'and the processing fees are the platform''s');
SELECT is((SELECT client_visible FROM public.remote_config
           WHERE key = 'service_charge_bps' AND country_code IS NULL), false,
  'the rate stays on the server: a client is shown amounts, never asked to work them out');

SELECT is(private.proportional_share(500000, 10000000, 10000000), 500000::bigint,
  'all of the price carries all of the charge');
SELECT is(private.proportional_share(500000, 0, 10000000), 0::bigint, 'and none carries none');
SELECT is(private.proportional_share(5, 1, 2) || ' ' || private.proportional_share(7, 1, 2), '2 4',
  'halves round to even, so a run of refunds cannot drift one way');

-- ---------------------------------------------------------------------------
-- The owner's example: a 100,000.00 job.
-- ---------------------------------------------------------------------------
INSERT INTO sc VALUES ('ex', pg_temp.agreed_job('ex000001', 10000000));

SELECT pg_temp.as_user('c5c00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT price_minor, discount_minor, service_charge_bps, service_charge_minor,
                  float_minor, float_surcharge_minor, total_minor, currency
           FROM public.get_payment_quote(%L)$$, (SELECT id FROM sc WHERE name = 'ex')),
  $$VALUES (10000000::bigint, 0::bigint, 500, 500000::bigint, 0::bigint, 0::bigint,
            10500000::bigint, 'NGN'::char(3))$$,
  'before paying, the customer is shown 100,000.00 + a 5,000.00 service charge = 105,000.00');
INSERT INTO sc SELECT 'ex_pay', s.payment_id
FROM public.start_payment('key-sc-pay-ex000001', (SELECT id FROM sc WHERE name = 'ex'), 'card') s;
SELECT is((SELECT s.amount_minor FROM public.start_payment('key-sc-pay-ex000001',
             (SELECT id FROM sc WHERE name = 'ex'), 'card') s), 10500000::bigint,
  'and is asked for exactly that, the key''s retry answering the same');
SELECT is((SELECT s.payment_id FROM public.start_payment('key-sc-pay-ex000002',
             (SELECT id FROM sc WHERE name = 'ex'), 'card') s),
  (SELECT id FROM sc WHERE name = 'ex_pay'),
  'a second attempt under a new key reuses the open payment: one charge, never two');
SELECT results_eq(
  format($$SELECT amount_minor, job_amount_minor, service_charge_bps, service_charge_minor
           FROM public.payments WHERE request_id = %L$$, (SELECT id FROM sc WHERE name = 'ex')),
  $$VALUES (10500000::bigint, 10000000::bigint, 500, 500000::bigint)$$,
  'the customer''s payment carries the price and the charge as separate lines');
SELECT is((SELECT count(*)::int FROM public.get_job_earnings(
             ARRAY[(SELECT id FROM sc WHERE name = 'ex')])), 0,
  'and the customer is not given the provider''s commission or net');
RESET ROLE;

SELECT pg_temp.as_user('c5c00002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT * FROM public.get_payment_quote(%L)$$, (SELECT id FROM sc WHERE name = 'ex')),
  'P0001', 'ERR_REQUEST_NOT_FOUND', 'the provider cannot ask what the customer is charged');
SELECT is((SELECT count(*)::int FROM public.payments), 0,
  'nor read the payment, which would show the charge');
SELECT results_eq(
  format($$SELECT agreed_amount_minor, commission_rate_bps, commission_minor, net_minor
           FROM public.get_job_earnings(ARRAY[%L]::uuid[])$$, (SELECT id FROM sc WHERE name = 'ex')),
  $$VALUES (10000000::bigint, 1000, 1000000::bigint, 9000000::bigint)$$,
  'the provider is given the price, the 10% commission and their 90,000.00');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok(
  format($$SELECT * FROM public.get_payment_quote(%L)$$, (SELECT id FROM sc WHERE name = 'ex')),
  '42501', NULL, 'and nobody signed out can ask for a quote at all');
RESET ROLE;

SELECT private.record_gateway_checkout((SELECT id FROM sc WHERE name = 'ex_pay'), 'flutterwave',
  'suskii-sc-ex000001', 'https://checkout.flutterwave.com/v3/hosted/pay/sc-ex000001');
SELECT is(private.capture_payment('flutterwave', 'suskii-sc-ex000001', 10000000, 'NGN', 147000,
            'ch-ex000001'), 'exception:amount_mismatch',
  'a gateway that collected the price alone has not been paid what was asked');
SELECT is(private.capture_payment('flutterwave', 'suskii-sc-ex000001', 10500000, 'NGN', 147000,
            'ch-ex000001'), 'held', 'the verified 105,000.00 is held');
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'ex'), 'held_funds'), 10500000::bigint,
  'the hold covers the whole payment, service charge included');
SELECT is(pg_temp.posted((SELECT id FROM sc WHERE name = 'ex'), 'gateway_fees'), 147000::bigint,
  'the 1,470.00 collection fee is the platform''s cost');
SELECT is((SELECT actual_gateway_fee_minor FROM public.jobs
           WHERE request_id = (SELECT id FROM sc WHERE name = 'ex')), 0::bigint,
  'and none of it is the provider''s');
SELECT is((SELECT count(*)::int FROM public.job_events
           WHERE request_id = (SELECT id FROM sc WHERE name = 'ex')
             AND payload::text ~ '(500000|10500000)'), 0,
  'nothing on the job''s own record, which the provider reads, carries the charge');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'c5c00002-0000-4000-8000-000000000002'
             AND params::text ~ '(500000|10500000)'), 0,
  'and nothing the provider is notified of');

SELECT pg_temp.as_admin('c5c00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is((SELECT held_now_minor FROM public.admin_finance_summary(current_date - 1, current_date,
             'NG') WHERE currency = 'NGN'), 10500000::bigint,
  'finance sees the whole 105,000.00 as held');
RESET ROLE;

-- Settled, then paid out.
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM sc WHERE name = 'ex');
UPDATE public.jobs SET confirmed_at = now() - interval '30 days'
WHERE request_id = (SELECT id FROM sc WHERE name = 'ex');
SELECT is(private.recognise_due_earnings(), 1, 'past the dispute window, the job settles');
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'ex'), 'provider_earnings'),
  9000000::bigint, 'the provider is owed 90,000.00: the price less 10%, and no fee');
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'ex'), 'platform_revenue'),
  1000000::bigint, 'the platform earns its 10,000.00 commission');
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'ex'), 'service_charge_revenue'),
  500000::bigint, 'and the 5,000.00 service charge, in an account of its own');
SELECT is(pg_temp.posted((SELECT id FROM sc WHERE name = 'ex'), 'held_funds'), 0::bigint,
  'nothing is left held');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0,
  'every posting balances');
SELECT is((SELECT count(*)::int FROM ledger.reconcile()), 0,
  'and the balances match the entries');

SELECT pg_temp.as_user('c5c00002-0000-4000-8000-000000000002');
INSERT INTO sc VALUES ('acct', public.add_payout_account('key-sc-acct-0000001', 'bank', '058',
  'GTBank', '0123456789', 'Ada Obi'));
SELECT ok(private.record_payout_account_check((SELECT id FROM sc WHERE name = 'acct'), true,
  'ADA OBI', 'matched'), 'the provider''s bank confirms the account');
SELECT is(private.pay_out_settled_jobs(), 1, 'the settled job is paid out');
SELECT is((SELECT amount_minor FROM public.payouts
           WHERE request_id = (SELECT id FROM sc WHERE name = 'ex')), 9000000::bigint,
  'with the 10% already taken: 90,000.00 to the bank');
SELECT is(private.pay_out_settled_jobs(), 0, 'and only once');
SELECT is(private.record_payout_result((SELECT id FROM public.payouts
             WHERE request_id = (SELECT id FROM sc WHERE name = 'ex')), 'succeeded',
           'flutterwave', 'suskii-sc-payout-1', 5375),
  'succeeded'::public.payout_status, 'the transfer lands');
SELECT is((SELECT -b.balance_minor FROM ledger.balances b
           JOIN ledger.accounts a ON a.id = b.account_id
           WHERE a.owner_id = 'c5c00002-0000-4000-8000-000000000002'
             AND a.account_type = 'provider_earnings'), 0::bigint,
  'the provider received all 90,000.00: the 53.75 transfer fee was the platform''s too');

SELECT pg_temp.as_admin('c5c00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT collected_minor, service_charge_minor, commission_revenue_minor,
           service_charge_revenue_minor, processing_fees_minor, net_revenue_minor
    FROM public.admin_finance_summary(current_date - 1, current_date, 'NG')
    WHERE currency = 'NGN'$$,
  $$VALUES (10500000::bigint, 500000::bigint, 1000000::bigint, 500000::bigint, 152375::bigint,
            1347625::bigint)$$,
  'finance sees the two streams apart, the fees, and what is left: 15,000.00 less 1,523.75');
SELECT is((SELECT count(*)::int FROM public.payments), 1,
  'and reads the payment the provider cannot');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- A promo, then a dispute about the same job.
-- ---------------------------------------------------------------------------
INSERT INTO public.promo_codes (code, country_code, currency, discount_kind, discount_value)
VALUES ('SCSAVE10', 'NG', 'NGN', 'percent', 1000);
INSERT INTO sc VALUES ('pr', pg_temp.agreed_job('pr000001', 1000000));
SELECT pg_temp.as_user('c5c00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT price_minor, discount_minor, service_charge_minor, total_minor
           FROM public.get_payment_quote(%L, ' scsave10 ')$$, (SELECT id FROM sc WHERE name = 'pr')),
  $$VALUES (1000000::bigint, 100000::bigint, 50000::bigint, 950000::bigint)$$,
  'a promo comes off the price, and the service charge stays on the price agreed');
SELECT throws_ok(
  format($$SELECT * FROM public.get_payment_quote(%L, 'NOSUCHCODE')$$,
    (SELECT id FROM sc WHERE name = 'pr')),
  'P0001', 'ERR_PROMO_INVALID', 'a code that does not exist is refused before anything is charged');
RESET ROLE;
INSERT INTO sc VALUES ('pr_pay',
  pg_temp.pay('pr000001', (SELECT id FROM sc WHERE name = 'pr'), 'SCSAVE10'));
SELECT is((SELECT amount_minor FROM public.payments WHERE id = (SELECT id FROM sc WHERE name = 'pr_pay')),
  950000::bigint, 'the customer is charged what they were quoted');

UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM sc WHERE name = 'pr');
UPDATE public.jobs SET confirmed_at = now() - interval '1 hour'
WHERE request_id = (SELECT id FROM sc WHERE name = 'pr');
SELECT pg_temp.as_user('c5c00001-0000-4000-8000-000000000001');
INSERT INTO sc VALUES ('dsp', public.open_dispute('key-sc-dsp-0000001',
  (SELECT id FROM sc WHERE name = 'pr'), 'wrong_item', 'Half of the order was missing.'));

SELECT pg_temp.as_admin('c5c00004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT refund_minor, service_charge_refund_minor, customer_refund_minor,
                  commission_minor, provider_minor, service_charge_kept_minor, promo_minor
           FROM public.dispute_resolution_quote(%L, 5000)$$, (SELECT id FROM sc WHERE name = 'dsp')),
  $$VALUES (450000::bigint, 50000::bigint, 500000::bigint, 50000::bigint, 450000::bigint,
            0::bigint, 50000::bigint)$$,
  'half back: 4,500.00 of the job and the whole 500.00 charge, so 5,000.00 to the customer (ADR-0054)');
SELECT is(public.resolve_dispute('key-sc-res-0000001', (SELECT id FROM sc WHERE name = 'dsp'),
            'partial_refund', 450000, 'Half the order was missing; half of it returned.'),
  'resolved'::public.dispute_status, 'the officer resolves it as quoted');
RESET ROLE;

SELECT is((SELECT amount_minor FROM public.refunds
           WHERE request_id = (SELECT id FROM sc WHERE name = 'pr')), 500000::bigint,
  'a decision that gives any of the price back returns the whole service charge (ADR-0054)');
SELECT is((SELECT status FROM public.payments WHERE id = (SELECT id FROM sc WHERE name = 'pr_pay')),
  'partially_refunded'::public.payment_status, 'and the payment says partially refunded');
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'pr'), 'provider_earnings'),
  450000::bigint, 'the provider keeps half the agreed price less 10%: the promo is never theirs');
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'pr'), 'service_charge_revenue'),
  0::bigint, 'the platform keeps none of the charge once a decision gives money back');
SELECT is(pg_temp.posted((SELECT id FROM sc WHERE name = 'pr'), 'platform_promo_expense'),
  50000::bigint, 'and funds the promo on that half, so a dispute on a promo job balances');
SELECT is((SELECT (params ->> 'refund_minor')::bigint FROM public.notifications
           WHERE user_id = 'c5c00002-0000-4000-8000-000000000002'
             AND title_key = 'notification.dispute.resolved.title'), 450000::bigint,
  'the provider is told the decision on the job''s price, which says nothing of the charge');
SELECT is((SELECT (params ->> 'refund_minor')::bigint FROM public.notifications
           WHERE user_id = 'c5c00001-0000-4000-8000-000000000001'
             AND title_key = 'notification.dispute.resolved.title'), 500000::bigint,
  'the customer is told what comes back to them');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'it balances');

-- ---------------------------------------------------------------------------
-- Cancellations: a customer who cancels keeps paying the charge (ADR-0054).
-- ---------------------------------------------------------------------------
INSERT INTO sc VALUES ('early', pg_temp.agreed_job('ce000001', 2000000));
SELECT pg_temp.pay('ce000001', (SELECT id FROM sc WHERE name = 'early'));
SELECT pg_temp.as_user('c5c00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT refund_minor, fee_minor FROM public.cancel_job('key-sc-cancel-ce000001', %L,
             'changed_my_mind')$$, (SELECT id FROM sc WHERE name = 'early')),
  $$VALUES (2000000::bigint, 0::bigint)$$,
  'cancelled before the provider sets off: the 20,000.00 comes back and the 1,000.00 charge is kept');
RESET ROLE;
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'early'), 'service_charge_revenue'),
  100000::bigint, 'the platform keeps the whole charge when the customer cancels (ADR-0054)');
SELECT is((SELECT (payload ->> 'refund_minor')::bigint FROM public.job_events
           WHERE request_id = (SELECT id FROM sc WHERE name = 'early') AND to_status = 'cancelled'),
  2000000::bigint, 'the job''s record, which both sides read, says 20,000.00: the job''s terms');

INSERT INTO sc VALUES ('late', pg_temp.agreed_job('cl000001', 2000000));
SELECT pg_temp.pay('cl000001', (SELECT id FROM sc WHERE name = 'late'));
SELECT pg_temp.as_user('c5c00002-0000-4000-8000-000000000002');
SELECT public.set_job_status('key-sc-enroute-000001', (SELECT id FROM sc WHERE name = 'late'),
  'en_route');
SELECT pg_temp.as_user('c5c00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT refund_minor, fee_minor FROM public.cancel_job('key-sc-cancel-cl000001', %L,
             'no_longer_needed')$$, (SELECT id FROM sc WHERE name = 'late')),
  $$VALUES (1800000::bigint, 200000::bigint)$$,
  'cancelled once the provider set off: a 2,000.00 fee, 18,000.00 back, and the charge kept');
RESET ROLE;
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'late'), 'service_charge_revenue'),
  100000::bigint, 'the platform keeps the whole 5%: 1,000.00');
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'late'), 'provider_earnings'),
  180000::bigint, 'and the provider is compensated 1,800.00: the fee less 10%');
SELECT is((SELECT (payload ->> 'refund_minor')::bigint FROM public.job_events
           WHERE request_id = (SELECT id FROM sc WHERE name = 'late') AND to_status = 'cancelled'),
  1800000::bigint, 'and the job''s record says 18,000.00 went back, in the job''s terms');
SELECT is((SELECT (params ->> 'compensation_minor')::bigint FROM public.notifications
           WHERE user_id = 'c5c00002-0000-4000-8000-000000000002'
             AND title_key = 'notification.job.cancelled.title'
             AND params ->> 'request_id' = (SELECT id::text FROM sc WHERE name = 'late')),
  180000::bigint, 'the provider is told their compensation, not the customer''s refund');

INSERT INTO sc VALUES ('byprov', pg_temp.agreed_job('cp000001', 2000000));
SELECT pg_temp.pay('cp000001', (SELECT id FROM sc WHERE name = 'byprov'));
SELECT pg_temp.as_user('c5c00002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is((SELECT refund_minor FROM public.cancel_job('key-sc-cancel-cp000001',
             (SELECT id FROM sc WHERE name = 'byprov'), 'vehicle_broke_down')), 2000000::bigint,
  'a provider who cancels is told 20,000.00 goes back: the job''s terms');
SELECT is((SELECT count(*)::int FROM public.refunds), 0,
  'and reads no refund: what the customer is paid back is the customer''s record');
RESET ROLE;
SELECT is((SELECT amount_minor FROM public.refunds
           WHERE request_id = (SELECT id FROM sc WHERE name = 'byprov')), 2100000::bigint,
  'while the customer is refunded 21,000.00, the charge with it');
SELECT pg_temp.as_user('c5c00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.refunds), 4,
  'the customer reads all four of their refunds');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Chargebacks take the charge back with everything else.
-- ---------------------------------------------------------------------------
INSERT INTO sc VALUES ('cb1', pg_temp.agreed_job('cb000001', 1000000));
INSERT INTO sc VALUES ('cb1_pay', pg_temp.pay('cb000001', (SELECT id FROM sc WHERE name = 'cb1')));
SELECT ok(private.record_chargeback((SELECT id FROM sc WHERE name = 'cb1_pay'), 2500, 'fraud')
          IS NOT NULL, 'a chargeback while the money is still held');
SELECT is(pg_temp.posted((SELECT id FROM sc WHERE name = 'cb1'), 'held_funds'), 0::bigint,
  'releases the whole hold, the service charge with it');

INSERT INTO sc VALUES ('cb2', pg_temp.agreed_job('cb000002', 1000000));
INSERT INTO sc VALUES ('cb2_pay', pg_temp.pay('cb000002', (SELECT id FROM sc WHERE name = 'cb2')));
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM sc WHERE name = 'cb2');
UPDATE public.jobs SET confirmed_at = now() - interval '30 days'
WHERE request_id = (SELECT id FROM sc WHERE name = 'cb2');
SELECT is(private.recognise_due_earnings(), 1, 'a job that settled');
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'cb2'), 'service_charge_revenue'),
  50000::bigint, 'with its 500.00 service charge recognised');
SELECT ok(private.record_chargeback((SELECT id FROM sc WHERE name = 'cb2_pay'), 2500, 'fraud')
          IS NOT NULL, 'is charged back by the customer''s bank');
SELECT is(pg_temp.posted((SELECT id FROM sc WHERE name = 'cb2'), 'service_charge_revenue')
          || ' ' || pg_temp.posted((SELECT id FROM sc WHERE name = 'cb2'), 'platform_revenue'),
  '0 0', 'and the service charge goes back with the commission');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0,
  'every posting balances');

-- ---------------------------------------------------------------------------
-- Goods money: at cost while the platform bears the fees.
-- ---------------------------------------------------------------------------
SELECT is(private.float_fee_surcharge_bps(), 0,
  'while the platform bears the fees, goods money carries no fee surcharge');
INSERT INTO sc VALUES ('shop', pg_temp.agreed_job('sh000001', 200000, 300000));
SELECT pg_temp.as_user('c5c00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT price_minor, service_charge_minor, float_minor, float_surcharge_minor,
                  total_minor
           FROM public.get_payment_quote(%L)$$, (SELECT id FROM sc WHERE name = 'shop')),
  $$VALUES (200000::bigint, 10000::bigint, 300000::bigint, 0::bigint, 510000::bigint)$$,
  'a shopping errand: 5% on the price alone, and the goods money at cost');
RESET ROLE;
INSERT INTO sc VALUES ('shop_pay', pg_temp.pay('sh000001', (SELECT id FROM sc WHERE name = 'shop')));
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'shop'), 'held_funds')
          || ' + ' || -pg_temp.posted((SELECT id FROM sc WHERE name = 'shop'), 'item_float'),
  '210000 + 300000', 'the price and its charge are held, and the goods money beside them');
UPDATE public.requests SET status = 'in_progress' WHERE id = (SELECT id FROM sc WHERE name = 'shop');
SELECT pg_temp.as_user('c5c00002-0000-4000-8000-000000000002');
INSERT INTO sc VALUES ('topup', public.request_float_top_up('key-sc-topup-0000001',
  (SELECT id FROM sc WHERE name = 'shop'), 350000,
  (SELECT id::text || '/receipt.jpg' FROM sc WHERE name = 'shop')));
SELECT pg_temp.as_user('c5c00001-0000-4000-8000-000000000001');
INSERT INTO sc VALUES ('topup_pay', public.respond_float_top_up('key-sc-topup-resp-001',
  (SELECT id FROM sc WHERE name = 'topup'), true));
SELECT is((SELECT amount_minor || ' = ' || float_minor || ' + ' || float_surcharge_minor
                  || ', charge ' || service_charge_minor
           FROM public.payments WHERE id = (SELECT id FROM sc WHERE name = 'topup_pay')),
  '50000 = 50000 + 0, charge 0',
  'a top-up is the 500.00 spent: no surcharge, and no service charge on goods money');
UPDATE public.remote_config SET value = '"provider"'
WHERE key = 'gateway_fee_bearer' AND country_code IS NULL;
SELECT is(private.float_fee_surcharge_bps(), 300,
  'were the provider to bear the fees again, OD-04''s 3% would come back with it');
UPDATE public.remote_config SET value = '"platform"'
WHERE key = 'gateway_fee_bearer' AND country_code IS NULL;

-- ---------------------------------------------------------------------------
-- Rwanda: the franc has no minor unit, and the arithmetic is the same.
-- ---------------------------------------------------------------------------
INSERT INTO sc VALUES ('rw', pg_temp.agreed_job('rw000001', 4500, NULL, 'RW'));
SELECT pg_temp.as_user('c5c00005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT price_minor, service_charge_minor, total_minor, currency
           FROM public.get_payment_quote(%L)$$, (SELECT id FROM sc WHERE name = 'rw')),
  $$VALUES (4500::bigint, 225::bigint, 4725::bigint, 'RWF'::char(3))$$,
  'in Rwanda a 4,500 RWF job is quoted 4,500 + 225 = 4,725 RWF');
RESET ROLE;
INSERT INTO sc VALUES ('rw_pay', pg_temp.pay('rw000001', (SELECT id FROM sc WHERE name = 'rw'),
                                             NULL, 'RW'));
SELECT is((SELECT amount_minor || ' ' || currency FROM public.payments
           WHERE id = (SELECT id FROM sc WHERE name = 'rw_pay')), '4725 RWF',
  'and charged exactly that, in francs');
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM sc WHERE name = 'rw');
UPDATE public.jobs SET confirmed_at = now() - interval '30 days'
WHERE request_id = (SELECT id FROM sc WHERE name = 'rw');
SELECT is(private.recognise_due_earnings(), 1, 'the Rwandan job settles');
SELECT is(-pg_temp.posted((SELECT id FROM sc WHERE name = 'rw'), 'provider_earnings')
          || ' ' || -pg_temp.posted((SELECT id FROM sc WHERE name = 'rw'), 'platform_revenue')
          || ' ' || -pg_temp.posted((SELECT id FROM sc WHERE name = 'rw'), 'service_charge_revenue'),
  '4050 450 225', 'the provider is owed 4,050 RWF, and the platform keeps 450 + 225');
INSERT INTO sc VALUES ('rw2', pg_temp.agreed_job('rw000002', 1010, NULL, 'RW'));
SELECT pg_temp.as_user('c5c00005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is((SELECT service_charge_minor || ' ' || total_minor FROM public.get_payment_quote(
             (SELECT id FROM sc WHERE name = 'rw2'))), '50 1060',
  'half a franc rounds to even: 5% of 1,010 RWF is 50, never a fraction of a franc');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- A money rate takes two people to change, for every country.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_admin('c5c00007-0000-4000-8000-000000000007');
SET LOCAL ROLE authenticated;
INSERT INTO sc VALUES ('cfg_rw', public.propose_config_change('key-sc-cfg-rw-000001',
  'remote_config', 'service_charge_bps_rw', '{"value": 400}'::jsonb));
INSERT INTO sc VALUES ('cfg_comm', public.propose_config_change('key-sc-cfg-comm-0001',
  'remote_config', 'commission_rate_bps', '{"value": 1200}'::jsonb));
INSERT INTO sc VALUES ('cfg_ttl', public.propose_config_change('key-sc-cfg-ttl-00001',
  'remote_config', 'payment_ttl_minutes', '{"value": 45}'::jsonb));
RESET ROLE;
SELECT is((SELECT string_agg(target_key || ':' || approvals_required, ' ' ORDER BY target_key)
           FROM public.config_changes
           WHERE id IN (SELECT id FROM sc WHERE name IN ('cfg_rw', 'cfg_comm', 'cfg_ttl'))),
  'commission_rate_bps:2 payment_ttl_minutes:1 service_charge_bps_rw:2',
  'a country''s service charge and the commission need two signatures; a timeout needs one');

-- ---------------------------------------------------------------------------
-- Every job has a checkout, so every job carries the charge; and a country's own rate.
-- ---------------------------------------------------------------------------
-- Direct payment is gone (20261215130000); the flag it left on old jobs changes nothing.
INSERT INTO sc VALUES ('direct', pg_temp.agreed_job('dr000001', 500000));
UPDATE public.jobs SET direct_payment = true
WHERE request_id = (SELECT id FROM sc WHERE name = 'direct');
SELECT pg_temp.as_user('c5c00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT service_charge_minor, total_minor FROM public.get_payment_quote(%L)$$,
    (SELECT id FROM sc WHERE name = 'direct')),
  $$VALUES (25000::bigint, 525000::bigint)$$,
  'a job agreed under the retired direct mode is quoted like any other, service charge included');
RESET ROLE;
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('service_charge_bps_ng', NULL, '300', false);
SELECT is(private.service_charge_bps('NG') || ' ' || private.service_charge_bps('RW'), '300 500',
  'a country can set its own rate, and the others keep the default');

SELECT * FROM finish();
ROLLBACK;
