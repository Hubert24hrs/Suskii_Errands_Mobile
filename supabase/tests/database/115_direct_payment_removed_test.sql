-- Direct payment is gone (owner, 2026-12-15; 20261215130000). Every errand is paid in the app
-- through Flutterwave, the money held until the errand is done and the provider paid out after.
-- What this file holds to:
--   * what only direct payment used no longer exists; the job columns stay for installed apps;
--   * no country can be set to direct again, and the two that were direct have complete packs;
--   * quoting, paying and cancelling treat a job carrying the retired flag like any other;
--   * Ask Suskii is no longer told a payment mode;
--   * an errand with goods money runs end to end in Rwanda, which used to pay directly: receipt,
--     approval, earnings, payout; and a receipt nobody answers is released by the sweep.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(49);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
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
  ('a1150001-0000-4000-8000-000000000001', '250781150001'),   -- Rwandan customer
  ('a1150002-0000-4000-8000-000000000002', '250781150002');   -- Rwandan provider
UPDATE public.profiles SET country_code = 'RW', customer_verification = 'verified', language = 'en'
WHERE user_id = 'a1150001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'RW', provider_verification = 'verified'
WHERE user_id = 'a1150002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('a1150002-0000-4000-8000-000000000002');

CREATE TEMP TABLE nd (name text PRIMARY KEY, id uuid);
GRANT ALL ON nd TO authenticated;

-- Request, offer, acceptance: a Rwandan errand agreed at p_price, with goods money when given.
CREATE FUNCTION pg_temp.agreed_job(p_tag text, p_price bigint, p_float bigint DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-nd-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Buy a gas refill and bring it',
    p_pickup_label => 'Kimironko', p_pickup_lat => -1.9441, p_pickup_lng => 30.1256,
    p_item_float_minor => p_float);
  PERFORM public.publish_request(v_request, 'key-nd-pub-' || p_tag);
  PERFORM pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-nd-off-' || p_tag, v_request, p_price);
  PERFORM pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-nd-acc-' || p_tag, v_offer);
  RETURN v_request;
END $fn$;

-- The customer pays what `start_payment` asks, by mobile money, and the gateway verifies it.
CREATE FUNCTION pg_temp.pay(p_tag text, p_request uuid) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_payment  uuid;
  v_amount   bigint;
  v_currency char(3);
  v_result   text;
BEGIN
  PERFORM pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
  SELECT s.payment_id, s.amount_minor, s.currency INTO v_payment, v_amount, v_currency
  FROM public.start_payment('key-nd-pay-' || p_tag, p_request, 'mobile_money') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-nd-' || p_tag,
    'https://checkout.flutterwave.com/v3/hosted/pay/nd-' || p_tag);
  v_result := private.capture_payment('flutterwave', 'suskii-nd-' || p_tag, v_amount, v_currency,
    private.apply_bps(v_amount, 140), 'ch-nd-' || p_tag);
  IF v_result <> 'held' THEN
    RAISE EXCEPTION 'capture returned %', v_result;
  END IF;
  RETURN v_payment;
END $fn$;

-- The provider sets off, arrives and starts with the customer's PIN.
CREATE FUNCTION pg_temp.start_work(p_tag text, p_request uuid) RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_pin text;
BEGIN
  PERFORM pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
  PERFORM public.set_job_status('key-nd-enr-' || p_tag, p_request, 'en_route');
  PERFORM public.set_job_status('key-nd-arr-' || p_tag, p_request, 'arrived', 'gps_unavailable');
  PERFORM pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
  v_pin := public.reveal_job_pin(p_request);
  PERFORM pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
  RETURN public.verify_pin('key-nd-pin-' || p_tag, p_request, v_pin) ->> 'status';
END $fn$;

-- ---------------------------------------------------------------------------
-- What only direct payment used is gone.
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT coalesce(array_agg(f ORDER BY f), '{}')
   FROM unnest(ARRAY['public.confirm_hire(text, uuid)',
                     'public.record_goods_receipt(text, uuid, bigint, text)',
                     'private.close_direct_jobs(integer)',
                     'private.country_payment_mode(bpchar)',
                     'private.refuse_payment_when_direct()',
                     'private.refuse_dispute_when_direct()',
                     'private.requests_require_goods_receipt()']) f
   WHERE to_regprocedure(f) IS NOT NULL),
  '{}'::text[],
  'confirm_hire, record_goods_receipt, the close sweep, the mode lookup and the refusals are gone');
SELECT is(
  (SELECT coalesce(array_agg(t.tgname::text ORDER BY t.tgname), '{}') FROM pg_trigger t
   WHERE t.tgname IN ('payments_refuse_direct', 'disputes_refuse_direct',
                      'requests_require_goods_receipt')),
  '{}'::text[], 'so is every trigger that refused a payment, a dispute or completion');
SELECT ok(to_regclass('public.jobs_direct_confirmed') IS NULL,
  'and the index the close sweep read');
SELECT is((SELECT count(*)::int FROM information_schema.columns
           WHERE table_schema = 'public' AND table_name = 'jobs'
             AND column_name IN ('direct_payment', 'goods_spent_minor', 'goods_receipt_path',
                                 'goods_recorded_at')), 4,
  'the job columns stay until no installed app selects them (expand, then contract)');
-- results_eq runs its query dynamically, so a database without pg_cron never parses cron.job.
SELECT CASE WHEN to_regclass('cron.job') IS NULL THEN skip('pg_cron is not installed here', 1)
  ELSE results_eq(
    $$SELECT count(*)::int FROM cron.job WHERE jobname = 'direct-jobs-close'$$,
    $$VALUES (0)$$, 'nothing is scheduled to close direct jobs')
  END;
SELECT results_eq(
  $$SELECT f, has_function_privilege('authenticated', f, 'EXECUTE'),
           has_function_privilege('anon', f, 'EXECUTE')
    FROM unnest(ARRAY['private.country_pack_gaps(character)', 'private.pay_out_settled_jobs(integer)',
                      'public.cancel_job(text, uuid, text)', 'public.concierge_begin_turn(uuid, text)',
                      'public.get_payment_quote(uuid, text)']) f
    ORDER BY f$$,
  $$VALUES ('private.country_pack_gaps(character)', false, false),
           ('private.pay_out_settled_jobs(integer)', false, false),
           ('public.cancel_job(text, uuid, text)', true, false),
           ('public.concierge_begin_turn(uuid, text)', true, false),
           ('public.get_payment_quote(uuid, text)', true, false)$$,
  'the replaced functions keep their grants: the app may call the three public ones signed in, nobody the rest');

-- ---------------------------------------------------------------------------
-- No country can be set to direct again.
-- ---------------------------------------------------------------------------
SELECT throws_ok(
  $$UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"direct"')
    WHERE code = 'KE'$$,
  '23514', NULL, 'a country cannot be set to direct payment');
SELECT throws_ok(
  $$UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"cash"')
    WHERE code = 'KE'$$,
  '23514', NULL, 'nor to any other way of paying outside the app');
SELECT lives_ok(
  $$UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
    WHERE code = 'KE'$$,
  'in_app is accepted');
SELECT lives_ok(
  $$UPDATE public.countries SET config = config #- '{client,payment_mode}' WHERE code = 'KE'$$,
  'and so is no mode at all, which means the same');
SELECT throws_ok(
  $$UPDATE public.countries SET config = jsonb_set(config, '{client,sign_in_methods}', '["sms"]')
    WHERE code = 'KE'$$,
  '23514', NULL, 'and sign-in methods come from a known list');

SELECT results_eq(
  $$SELECT code::text, private.country_pack_gaps(code) FROM public.countries
    WHERE code IN ('NG', 'RW') ORDER BY code$$,
  $$VALUES ('NG', '{}'::text[]), ('RW', '{}'::text[])$$,
  'Nigeria and Rwanda, both direct before, have complete packs');
SELECT is((SELECT count(*)::int FROM public.countries
           WHERE code IN ('NG', 'RW')
             AND coalesce(config #>> '{client,payment_mode}', 'in_app') = 'in_app'
             AND config #> '{server,payment_providers}' = '["flutterwave"]'::jsonb
             AND config #> '{server,payout_providers}' = '["flutterwave"]'::jsonb), 2,
  'both take payment in the app and pay providers out through Flutterwave');

-- ---------------------------------------------------------------------------
-- Ask Suskii is no longer told how a country pays: there is one way.
-- ---------------------------------------------------------------------------
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible)
VALUES ('concierge.text', NULL, true, 100, true)
ON CONFLICT (key, country_code) DO UPDATE SET enabled = true, rollout_pct = 100;
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
INSERT INTO nd SELECT 'conversation', id FROM public.concierge_start('key-nd-ask-start-0001');
CREATE TEMP TABLE nd_turn AS
  SELECT public.concierge_begin_turn((SELECT id FROM nd WHERE name = 'conversation'),
                                     'key-nd-ask-turn-00001') AS b;
RESET ROLE;
SELECT is((SELECT b ->> 'enabled' FROM nd_turn), 'true', 'a turn still begins');
SELECT ok((SELECT NOT (b ? 'payment_mode') FROM nd_turn), 'and carries no payment mode');

-- ---------------------------------------------------------------------------
-- An errand with goods money in Rwanda, start to finish: a 10,000 RWF job and 5,000 RWF for
-- the goods.
-- ---------------------------------------------------------------------------
INSERT INTO nd VALUES ('float', pg_temp.agreed_job('float001', 10000, 5000));
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT price_minor, service_charge_minor, float_minor, float_surcharge_minor,
                  total_minor, currency
           FROM public.get_payment_quote(%L)$$, (SELECT id FROM nd WHERE name = 'float')),
  $$VALUES (10000::bigint, 500::bigint, 5000::bigint, 0::bigint, 15500::bigint, 'RWF'::char(3))$$,
  'the customer is quoted the price, the 5% service charge and the goods money: 15,500 RWF');
RESET ROLE;
INSERT INTO nd VALUES ('float_pay', pg_temp.pay('float001', (SELECT id FROM nd WHERE name = 'float')));
SELECT is((SELECT status FROM public.requests WHERE id = (SELECT id FROM nd WHERE name = 'float')),
  'assigned'::public.job_status, 'paid and held, the provider is assigned');
SELECT is(pg_temp.start_work('float001', (SELECT id FROM nd WHERE name = 'float')), 'in_progress',
  'the provider arrives and starts with the PIN');

SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SELECT is(public.submit_float_receipt('key-nd-receipt-float01', (SELECT id FROM nd WHERE name = 'float'),
            4200, (SELECT id FROM nd WHERE name = 'float') || '/receipt.jpg'),
  4200::bigint, 'the provider files a receipt for 4,200 RWF of goods');
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT ok(public.approve_float_receipt('key-nd-approve-float01', (SELECT id FROM nd WHERE name = 'float'))
            IS NOT NULL, 'the customer approves it');
RESET ROLE;
SELECT results_eq(
  format($$SELECT reason_code, amount_minor FROM public.refunds WHERE request_id = %L$$,
    (SELECT id FROM nd WHERE name = 'float')),
  $$VALUES ('item_float_unused', 800::bigint)$$,
  'and the 800 RWF not spent goes back to the customer');

SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SELECT is(public.set_job_status('key-nd-done-float0001', (SELECT id FROM nd WHERE name = 'float'),
            'completed_by_provider'),
  'completed_by_provider'::public.job_status, 'the provider marks the errand done');
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SELECT is(public.confirm_completion('key-nd-confirm-float01', (SELECT id FROM nd WHERE name = 'float')),
  'confirmed'::public.job_status, 'and the customer confirms it');

UPDATE public.jobs SET confirmed_at = now() - interval '25 hours'
WHERE request_id = (SELECT id FROM nd WHERE name = 'float');
SELECT is(private.recognise_due_earnings(), 1, 'past the dispute window the earnings are recognised');
SELECT is((SELECT status FROM public.requests WHERE id = (SELECT id FROM nd WHERE name = 'float')),
  'settlement_pending'::public.job_status, 'and the job waits for its payout');
SELECT is(
  -pg_temp.posted((SELECT id FROM nd WHERE name = 'float'), 'provider_earnings')
  || ' ' || -pg_temp.posted((SELECT id FROM nd WHERE name = 'float'), 'platform_revenue')
  || ' ' || -pg_temp.posted((SELECT id FROM nd WHERE name = 'float'), 'service_charge_revenue')
  || ' ' || pg_temp.posted((SELECT id FROM nd WHERE name = 'float'), 'held_funds')
  || ' ' || pg_temp.posted((SELECT id FROM nd WHERE name = 'float'), 'item_float'),
  '13200 1000 500 0 0',
  'the provider is owed 9,000 RWF and the 4,200 spent, the platform keeps 1,000 + 500, nothing stays held');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'every posting balances');

SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
INSERT INTO nd VALUES ('account', public.add_payout_account('key-nd-account-000001', 'mobile_money',
  'MTN', 'MTN MoMo', '0781150002', 'Jean Habimana'));
SELECT ok(private.record_payout_account_check((SELECT id FROM nd WHERE name = 'account'), true,
  'JEAN HABIMANA', 'matched'), 'the provider''s MTN MoMo number is confirmed');
SELECT is(private.pay_out_settled_jobs(), 1, 'the settled job is paid out');
SELECT is((SELECT amount_minor FROM public.payouts
           WHERE request_id = (SELECT id FROM nd WHERE name = 'float')), 9000::bigint,
  'with the 10% taken: 9,000 RWF');
SELECT is(private.available_minor('a1150002-0000-4000-8000-000000000002', 'provider_earnings', 'RWF'),
  4200::bigint, 'the 4,200 RWF spent on the goods is the provider''s to withdraw');

-- ---------------------------------------------------------------------------
-- The flag direct payment left on old jobs changes nothing: quoted, paid and cancelled in the app.
-- ---------------------------------------------------------------------------
INSERT INTO nd VALUES ('stale', pg_temp.agreed_job('stale001', 8000));
UPDATE public.jobs SET direct_payment = true WHERE request_id = (SELECT id FROM nd WHERE name = 'stale');
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT service_charge_minor, total_minor FROM public.get_payment_quote(%L)$$,
    (SELECT id FROM nd WHERE name = 'stale')),
  $$VALUES (400::bigint, 8400::bigint)$$, 'a flagged job is quoted like any other');
RESET ROLE;
INSERT INTO nd VALUES ('stale_pay', pg_temp.pay('stale001', (SELECT id FROM nd WHERE name = 'stale')));
SELECT is((SELECT status FROM public.requests WHERE id = (SELECT id FROM nd WHERE name = 'stale')),
  'assigned'::public.job_status, 'its payment is taken and held');
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT refund_minor, fee_minor, currency
           FROM public.cancel_job('key-nd-cancel-stale01', %L, 'changed_mind')$$,
    (SELECT id FROM nd WHERE name = 'stale')),
  $$VALUES (8400::bigint, 0::bigint, 'RWF'::char(3))$$,
  'and cancelling before the provider sets off refunds all of it, service charge included');
RESET ROLE;
SELECT is((SELECT status FROM public.requests WHERE id = (SELECT id FROM nd WHERE name = 'stale')),
  'cancelled'::public.job_status, 'the job is cancelled');
SELECT is((SELECT sum(amount_minor)::bigint FROM public.refunds
           WHERE request_id = (SELECT id FROM nd WHERE name = 'stale')), 8400::bigint,
  'with a refund for the whole payment');

-- ---------------------------------------------------------------------------
-- A receipt the customer never answers: held while unfiled, a day to look, then released.
-- ---------------------------------------------------------------------------
INSERT INTO nd VALUES ('sweep', pg_temp.agreed_job('sweep001', 6000, 3000));
INSERT INTO nd VALUES ('sweep_pay', pg_temp.pay('sweep001', (SELECT id FROM nd WHERE name = 'sweep')));
SELECT is(pg_temp.start_work('sweep001', (SELECT id FROM nd WHERE name = 'sweep')), 'in_progress',
  'a second errand with goods money is paid and started the same way');
SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SELECT is(public.set_job_status('key-nd-done-sweep0001', (SELECT id FROM nd WHERE name = 'sweep'),
            'completed_by_provider'),
  'completed_by_provider'::public.job_status, 'the provider marks it done before filing a receipt');
UPDATE public.jobs SET completed_at = now() - interval '25 hours'
WHERE request_id = (SELECT id FROM nd WHERE name = 'sweep');
SELECT is(private.auto_approve_float_receipts(), 0,
  'with no receipt filed, no goods money is released, however long it waits');
SELECT is(public.submit_float_receipt('key-nd-receipt-sweep01', (SELECT id FROM nd WHERE name = 'sweep'),
            3000, (SELECT id FROM nd WHERE name = 'sweep') || '/receipt.jpg'),
  3000::bigint, 'the receipt arrives: all 3,000 RWF spent');
UPDATE public.jobs SET completed_at = now() - interval '1 hour'
WHERE request_id = (SELECT id FROM nd WHERE name = 'sweep');
SELECT is(private.auto_approve_float_receipts(), 0, 'the customer has a day to look at it');

SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SELECT is(public.confirm_completion('key-nd-confirm-sweep01', (SELECT id FROM nd WHERE name = 'sweep')),
  'confirmed'::public.job_status, 'the customer confirms the errand but leaves the receipt');
UPDATE public.jobs SET confirmed_at = now() - interval '25 hours'
WHERE request_id = (SELECT id FROM nd WHERE name = 'sweep');
SELECT is(private.recognise_due_earnings(), 0, 'earnings wait while the goods money is unreleased');
SELECT is((SELECT string_agg(o.payload ->> 'reason_key', ',') FROM private.outbox o
           WHERE o.aggregate_id = (SELECT id FROM nd WHERE name = 'sweep')::text
             AND o.event_type = 'earnings.recognise_failed'),
  'ERR_ITEM_FLOAT_PENDING', 'and the sweep says why');

UPDATE public.jobs SET completed_at = now() - interval '25 hours'
WHERE request_id = (SELECT id FROM nd WHERE name = 'sweep');
SELECT is(private.auto_approve_float_receipts(), 1, 'after a day the receipt is approved on silence');
SELECT results_eq(
  format($$SELECT j.item_float_released_minor,
                  (SELECT count(*)::int FROM public.refunds f WHERE f.request_id = j.request_id)
           FROM public.jobs j WHERE j.request_id = %L$$, (SELECT id FROM nd WHERE name = 'sweep')),
  $$VALUES (3000::bigint, 0)$$, 'the 3,000 RWF reaches the provider and nothing is owed back');
SELECT is(private.recognise_due_earnings(), 1, 'and the earnings follow');

-- ---------------------------------------------------------------------------
-- The go-live check no longer excuses a country from its payment routes.
-- ---------------------------------------------------------------------------
UPDATE public.countries
SET config = jsonb_set(config, '{server}',
                       (config -> 'server') - 'payment_providers' - 'payout_providers')
WHERE code = 'RW';
SELECT is(private.country_pack_gaps('RW'),
  ARRAY['config.server.payment_providers', 'config.server.payout_providers'],
  'a country that used to pay directly needs its payment and payout providers like any other');
UPDATE public.countries
SET config = jsonb_set(jsonb_set(config, '{server,payment_providers}', '["console"]'),
                       '{server,payout_providers}', '["console"]')
WHERE code = 'RW';
SELECT is(private.country_pack_gaps('RW'),
  ARRAY['config.server.payment_providers.console_only', 'config.server.payout_providers.console_only'],
  'and may route neither through the development gateway');

SELECT * FROM finish();
ROLLBACK;
