-- Direct payment is gone (owner, 2026-12-15; 20261215130000). Every errand is paid in the app
-- through Flutterwave, the money held until the errand is done and the provider paid out after.
-- What this file holds to:
--   * what only direct payment used no longer exists; the job columns stay for installed apps;
--   * no country can be set to direct again, and the two that were direct have complete packs;
--   * quoting, paying and cancelling treat a job carrying the retired flag like any other;
--   * Ask Suskii is no longer told a payment mode;
--   * an errand with goods money runs end to end in Rwanda, which used to pay directly, as the
--     app runs it: the provider uploads the receipt and files it, cannot say the job is done
--     before that, the customer sees and approves it, earnings, payout; a receipt nobody answers
--     is released by the sweep; nothing bought needs no photo; a job confirmed without a receipt
--     (possible before completion required one) can still file a first one, and only one, and
--     the customer's day to look at a receipt runs from when it was filed; a job disputed before
--     its receipt was filed can still file a first one, which the officer's decision settles on;
--   * the go-live check asks every country for its payment routes, and an SMS provider only
--     where people sign in by phone.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(94);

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
-- What a client is told when a statement fails: the code, and the detail when there is one.
CREATE FUNCTION pg_temp.error_of(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_detail text;
BEGIN
  EXECUTE p_sql;
  RETURN 'no error';
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
  RETURN SQLERRM || coalesce(' (' || nullif(v_detail, '') || ')', '');
END $fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('a1150001-0000-4000-8000-000000000001', '250781150001'),   -- Rwandan customer
  ('a1150002-0000-4000-8000-000000000002', '250781150002'),   -- Rwandan provider
  ('a1150003-0000-4000-8000-000000000003', '250781150003');   -- somebody else
UPDATE public.profiles SET country_code = 'RW', customer_verification = 'verified', language = 'en'
WHERE user_id = 'a1150001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'RW', provider_verification = 'verified'
WHERE user_id = 'a1150002-0000-4000-8000-000000000002';
UPDATE public.profiles SET country_code = 'RW'
WHERE user_id = 'a1150003-0000-4000-8000-000000000003';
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

-- A goods errand confirmed with no receipt, as one could be before completion required it: done
-- and confirmed a day ago, and the receipt it was completed with taken away again.
CREATE FUNCTION pg_temp.confirmed_without_receipt(p_tag text, p_price bigint, p_float bigint)
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
BEGIN
  v_request := pg_temp.agreed_job(p_tag, p_price, p_float);
  PERFORM pg_temp.pay(p_tag, v_request);
  PERFORM pg_temp.start_work(p_tag, v_request);
  PERFORM pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
  PERFORM public.submit_float_receipt('key-nd-rcpt-' || p_tag, v_request, 0, NULL);
  PERFORM public.set_job_status('key-nd-done-' || p_tag, v_request, 'completed_by_provider');
  PERFORM pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
  PERFORM public.confirm_completion('key-nd-conf-' || p_tag, v_request);
  UPDATE public.jobs
  SET item_float_spent_minor = NULL, item_float_receipt_path = NULL,
      completed_at = now() - interval '26 hours', confirmed_at = now() - interval '25 hours'
  WHERE request_id = v_request;
  RETURN v_request;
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
                      'private.may_upload_float_receipt(uuid)',
                      'private.requests_require_float_receipt()',
                      'public.cancel_job(text, uuid, text)', 'public.concierge_begin_turn(uuid, text)',
                      'public.get_payment_quote(uuid, text)',
                      'public.request_float_top_up(text, uuid, bigint, text)',
                      'public.submit_float_receipt(text, uuid, bigint, text)']) f
    ORDER BY f$$,
  $$VALUES ('private.country_pack_gaps(character)', false, false),
           ('private.may_upload_float_receipt(uuid)', true, false),
           ('private.pay_out_settled_jobs(integer)', false, false),
           ('private.requests_require_float_receipt()', false, false),
           ('public.cancel_job(text, uuid, text)', true, false),
           ('public.concierge_begin_turn(uuid, text)', true, false),
           ('public.get_payment_quote(uuid, text)', true, false),
           ('public.request_float_top_up(text, uuid, bigint, text)', true, false),
           ('public.submit_float_receipt(text, uuid, bigint, text)', true, false)$$,
  'the app may call the public functions signed in, the receipts policy its helper, nobody the rest');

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
-- An errand with goods money in Rwanda, start to finish, as the app runs it: a 10,000 RWF job
-- and 5,000 RWF for the goods.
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
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.error_of(format(
    $$SELECT public.set_job_status('key-nd-early-float01', %L, 'completed_by_provider')$$,
    (SELECT id FROM nd WHERE name = 'float'))),
  'ERR_PROOF_REQUIRED (float_receipt)',
  'the provider cannot say the errand is done before saying what the goods cost');
SELECT lives_ok(
  format($$INSERT INTO storage.objects (bucket_id, name) VALUES ('receipts', %L)$$,
    (SELECT id FROM nd WHERE name = 'float')::text || '/till.jpg'),
  'the provider uploads the receipt photo into the job''s folder');
SELECT throws_ok(
  format($$INSERT INTO storage.objects (bucket_id, name) VALUES ('receipts', %L)$$,
    'till.jpg'),
  '42501', NULL, 'and nowhere outside a job''s folder');
RESET ROLE;
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$INSERT INTO storage.objects (bucket_id, name) VALUES ('receipts', %L)$$,
    (SELECT id FROM nd WHERE name = 'float')::text || '/mine.jpg'),
  '42501', NULL, 'the customer uploads no receipt');
RESET ROLE;
SELECT pg_temp.as_user('a1150003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$INSERT INTO storage.objects (bucket_id, name) VALUES ('receipts', %L)$$,
    (SELECT id FROM nd WHERE name = 'float')::text || '/forged.jpg'),
  '42501', NULL, 'nor does anybody else');
RESET ROLE;

SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.submit_float_receipt('key-nd-receipt-float01', (SELECT id FROM nd WHERE name = 'float'),
            4200, (SELECT id FROM nd WHERE name = 'float')::text || '/till.jpg'),
  4200::bigint, 'the provider files the receipt: 4,200 RWF of goods');
RESET ROLE;
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is((SELECT item_float_spent_minor || ' ' || item_float_receipt_path FROM public.jobs
           WHERE request_id = (SELECT id FROM nd WHERE name = 'float')),
  '4200 ' || (SELECT id FROM nd WHERE name = 'float')::text || '/till.jpg',
  'the customer sees what the goods cost and where the receipt is');
SELECT is((SELECT count(*)::int FROM storage.objects
           WHERE bucket_id = 'receipts'
             AND name = (SELECT id FROM nd WHERE name = 'float')::text || '/till.jpg'), 1,
  'and can open the photo');
SELECT ok(public.approve_float_receipt('key-nd-approve-float01', (SELECT id FROM nd WHERE name = 'float'))
            IS NOT NULL, 'the customer approves it');
RESET ROLE;
SELECT results_eq(
  format($$SELECT reason_code, amount_minor FROM public.refunds WHERE request_id = %L$$,
    (SELECT id FROM nd WHERE name = 'float')),
  $$VALUES ('item_float_unused', 800::bigint)$$,
  'and the 800 RWF not spent goes back to the customer');
SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$INSERT INTO storage.objects (bucket_id, name) VALUES ('receipts', %L)$$,
    (SELECT id FROM nd WHERE name = 'float')::text || '/again.jpg'),
  '42501', NULL, 'once the goods money is released there is nothing left to upload a receipt for');
SELECT is(public.set_job_status('key-nd-done-float0001', (SELECT id FROM nd WHERE name = 'float'),
            'completed_by_provider'),
  'completed_by_provider'::public.job_status, 'the provider marks the errand done');
RESET ROLE;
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
SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$INSERT INTO storage.objects (bucket_id, name) VALUES ('receipts', %L)$$,
    (SELECT id FROM nd WHERE name = 'stale')::text || '/till.jpg'),
  '42501', NULL, 'a job with no goods money takes no receipt, even from its own provider');
RESET ROLE;
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT refund_minor, fee_minor, currency
           FROM public.cancel_job('key-nd-cancel-stale01', %L, 'changed_mind')$$,
    (SELECT id FROM nd WHERE name = 'stale')),
  $$VALUES (8000::bigint, 0::bigint, 'RWF'::char(3))$$,
  'and cancelling before the provider sets off refunds the price; the customer keeps paying the charge');
RESET ROLE;
SELECT is((SELECT status FROM public.requests WHERE id = (SELECT id FROM nd WHERE name = 'stale')),
  'cancelled'::public.job_status, 'the job is cancelled');
SELECT is((SELECT sum(amount_minor)::bigint FROM public.refunds
           WHERE request_id = (SELECT id FROM nd WHERE name = 'stale')), 8000::bigint,
  'with a refund for all of it but the 400 RWF service charge (ADR-0054)');

-- ---------------------------------------------------------------------------
-- A receipt the customer never answers: a day to look, then released.
-- ---------------------------------------------------------------------------
INSERT INTO nd VALUES ('sweep', pg_temp.agreed_job('sweep001', 6000, 3000));
INSERT INTO nd VALUES ('sweep_pay', pg_temp.pay('sweep001', (SELECT id FROM nd WHERE name = 'sweep')));
SELECT is(pg_temp.start_work('sweep001', (SELECT id FROM nd WHERE name = 'sweep')), 'in_progress',
  'a second errand with goods money is paid and started the same way');
SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.submit_float_receipt('key-nd-receipt-sweep01', (SELECT id FROM nd WHERE name = 'sweep'),
            3000, (SELECT id FROM nd WHERE name = 'sweep')::text || '/till.jpg'),
  3000::bigint, 'the receipt is filed: all 3,000 RWF spent');
SELECT is(public.set_job_status('key-nd-done-sweep0001', (SELECT id FROM nd WHERE name = 'sweep'),
            'completed_by_provider'),
  'completed_by_provider'::public.job_status, 'and the errand marked done');
RESET ROLE;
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

-- Filed before the errand was marked done, as the app asks.
UPDATE public.jobs
SET completed_at = now() - interval '25 hours', item_float_submitted_at = now() - interval '26 hours'
WHERE request_id = (SELECT id FROM nd WHERE name = 'sweep');
SELECT is(private.auto_approve_float_receipts(), 1, 'after a day the receipt is approved on silence');
SELECT results_eq(
  format($$SELECT j.item_float_released_minor,
                  (SELECT count(*)::int FROM public.refunds f WHERE f.request_id = j.request_id)
           FROM public.jobs j WHERE j.request_id = %L$$, (SELECT id FROM nd WHERE name = 'sweep')),
  $$VALUES (3000::bigint, 0)$$, 'the 3,000 RWF reaches the provider and nothing is owed back');
SELECT is(private.recognise_due_earnings(), 1, 'and the earnings follow');

-- ---------------------------------------------------------------------------
-- Nothing bought: a receipt of zero, with no photo, and the whole float goes back.
-- ---------------------------------------------------------------------------
INSERT INTO nd VALUES ('nothing', pg_temp.agreed_job('nothing01', 4000, 1500));
INSERT INTO nd VALUES ('nothing_pay', pg_temp.pay('nothing01', (SELECT id FROM nd WHERE name = 'nothing')));
SELECT is(pg_temp.start_work('nothing01', (SELECT id FROM nd WHERE name = 'nothing')), 'in_progress',
  'an errand whose shop turns out to be shut is paid and started');
SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.submit_float_receipt('key-nd-receipt-nothing1', %L, 900, NULL)$$,
    (SELECT id FROM nd WHERE name = 'nothing')),
  '22023', 'ERR_INVALID_ARGUMENT', 'money spent still needs its receipt');
SELECT is(public.submit_float_receipt('key-nd-receipt-nothing2', (SELECT id FROM nd WHERE name = 'nothing'),
            0, NULL),
  0::bigint, 'nothing spent needs none');
SELECT is(public.set_job_status('key-nd-done-nothing01', (SELECT id FROM nd WHERE name = 'nothing'),
            'completed_by_provider'),
  'completed_by_provider'::public.job_status, 'and the errand can be marked done');
RESET ROLE;
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT ok(public.approve_float_receipt('key-nd-approve-nothing1', (SELECT id FROM nd WHERE name = 'nothing'))
            IS NOT NULL, 'the customer approves the empty receipt');
RESET ROLE;
SELECT results_eq(
  format($$SELECT j.item_float_released_minor, f.reason_code, f.amount_minor
           FROM public.jobs j JOIN public.refunds f ON f.request_id = j.request_id
           WHERE j.request_id = %L$$, (SELECT id FROM nd WHERE name = 'nothing')),
  $$VALUES (0::bigint, 'item_float_unused', 1500::bigint)$$,
  'and all 1,500 RWF go back');

-- ---------------------------------------------------------------------------
-- Goods dearer than the float: a top-up asked for is a receipt, so the errand can be finished
-- while the customer decides.
-- ---------------------------------------------------------------------------
INSERT INTO nd VALUES ('dear', pg_temp.agreed_job('dear0001', 5000, 2000));
INSERT INTO nd VALUES ('dear_pay', pg_temp.pay('dear0001', (SELECT id FROM nd WHERE name = 'dear')));
SELECT is(pg_temp.start_work('dear0001', (SELECT id FROM nd WHERE name = 'dear')), 'in_progress',
  'an errand whose goods cost more than the float is paid and started');
SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT ok(public.request_float_top_up('key-nd-topup-dear0001', (SELECT id FROM nd WHERE name = 'dear'),
            2600, (SELECT id FROM nd WHERE name = 'dear')::text || '/till.jpg') IS NOT NULL,
  'the provider asks for the 600 RWF difference');
SELECT is(public.set_job_status('key-nd-done-dear00001', (SELECT id FROM nd WHERE name = 'dear'),
            'completed_by_provider'),
  'completed_by_provider'::public.job_status, 'and marks the errand done while the customer decides');
RESET ROLE;
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.error_of(format(
    $$SELECT * FROM public.cancel_job('key-nd-cancel-dear0001', %L, 'changed_mind')$$,
    (SELECT id FROM nd WHERE name = 'dear'))),
  'ERR_JOB_NOT_CANCELLABLE (a goods receipt has been filed)',
  'a top-up asked for is a receipt: the customer cannot cancel the goods away');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Goods receipted and not yet approved are bought: cancelling would refund the whole float and
-- leave the provider paying for them, so it is refused and the way out is a dispute.
-- ---------------------------------------------------------------------------
INSERT INTO nd VALUES ('bought', pg_temp.agreed_job('bought01', 10000, 5000));
INSERT INTO nd VALUES ('bought_pay', pg_temp.pay('bought01', (SELECT id FROM nd WHERE name = 'bought')));
SELECT is(pg_temp.start_work('bought01', (SELECT id FROM nd WHERE name = 'bought')), 'in_progress',
  'an errand with goods money is paid and started');
SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.submit_float_receipt('key-nd-receipt-bought1', (SELECT id FROM nd WHERE name = 'bought'),
            4200, (SELECT id FROM nd WHERE name = 'bought')::text || '/till.jpg'),
  4200::bigint, 'the provider buys 4,200 RWF of goods and files the receipt');
RESET ROLE;
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.error_of(format(
    $$SELECT * FROM public.cancel_job('key-nd-cancel-bought1', %L, 'changed_mind')$$,
    (SELECT id FROM nd WHERE name = 'bought'))),
  'ERR_JOB_NOT_CANCELLABLE (a goods receipt has been filed)',
  'the customer cannot then cancel and take the whole float back');
INSERT INTO nd VALUES ('bought_dispute', public.open_dispute('key-nd-dispute-bought1',
  (SELECT id FROM nd WHERE name = 'bought'), 'wrong_item', 'I no longer want the goods.'));
RESET ROLE;
SELECT ok((SELECT id FROM nd WHERE name = 'bought_dispute') IS NOT NULL,
  'a dispute is open to them instead');
SELECT is((SELECT count(*)::int FROM public.refunds
           WHERE request_id = (SELECT id FROM nd WHERE name = 'bought')), 0, 'and nothing is refunded');
-- The dispute ends, and so does the goods money: settled on the receipt before the officer's
-- decision on the price.
INSERT INTO auth.users (id, phone) VALUES ('a1150004-0000-4000-8000-000000000004', '250781150004');
INSERT INTO public.admin_users (user_id, roles)
VALUES ('a1150004-0000-4000-8000-000000000004', ARRAY['dispute_officer']::public.admin_role[]);
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', 'a1150004-0000-4000-8000-000000000004', 'role', 'authenticated',
    'aal', 'aal2', 'amr', jsonb_build_array(jsonb_build_object(
      'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_dispute('key-nd-resolve-bought1', (SELECT id FROM nd WHERE name = 'bought_dispute'),
            'full_refund', 10000, 'The customer changed their mind after the goods were bought.'),
  'resolved'::public.dispute_status, 'an officer refunds the whole job price');
RESET ROLE;
SELECT results_eq(
  format($$SELECT j.item_float_released_minor, r.status::text,
                  (SELECT string_agg(f.reason_code || ' ' || f.amount_minor, ', ' ORDER BY f.reason_code)
                   FROM public.refunds f WHERE f.request_id = j.request_id)
           FROM public.jobs j JOIN public.requests r ON r.id = j.request_id
           WHERE j.request_id = %L$$, (SELECT id FROM nd WHERE name = 'bought')),
  $$VALUES (4200::bigint, 'refunded', 'full_refund 10500, item_float_unused 800')$$,
  'the provider gets back the 4,200 RWF spent, the customer the 800 unspent and the job with its charge');
SELECT is(pg_temp.posted((SELECT id FROM nd WHERE name = 'bought'), 'item_float'), 0::bigint,
  'and nothing is left held as goods money');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0,
  'every posting still balances');

-- ---------------------------------------------------------------------------
-- Confirmed without a receipt, before completion required one: a first receipt, or a first
-- top-up, is still taken; never a second.
-- ---------------------------------------------------------------------------
INSERT INTO nd VALUES ('late', pg_temp.confirmed_without_receipt('late0001', 5000, 2000));
INSERT INTO nd VALUES ('later', pg_temp.confirmed_without_receipt('later001', 5000, 2000));
SELECT is(private.recognise_due_earnings(), 0,
  'two errands confirmed with no receipt wait for their goods money');
SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.submit_float_receipt('key-nd-receipt-late0001', (SELECT id FROM nd WHERE name = 'late'),
            1500, (SELECT id FROM nd WHERE name = 'late')::text || '/till.jpg'),
  1500::bigint, 'the provider files the first receipt on the confirmed errand');
SELECT throws_ok(
  format($$SELECT public.submit_float_receipt('key-nd-receipt-late0002', %L, 2000, %L)$$,
    (SELECT id FROM nd WHERE name = 'late'), (SELECT id FROM nd WHERE name = 'late')::text || '/b.jpg'),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'but not a second: the customer confirmed what they were shown');
SELECT throws_ok(
  format($$SELECT public.request_float_top_up('key-nd-topup-late00001', %L, 2600, %L)$$,
    (SELECT id FROM nd WHERE name = 'late'), (SELECT id FROM nd WHERE name = 'late')::text || '/b.jpg'),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'nor a top-up after it');
INSERT INTO nd VALUES ('later_topup', public.request_float_top_up('key-nd-topup-later0001',
  (SELECT id FROM nd WHERE name = 'later'), 2600, (SELECT id FROM nd WHERE name = 'later')::text || '/till.jpg'));
SELECT ok((SELECT id FROM nd WHERE name = 'later_topup') IS NOT NULL,
  'on the other, the provider asks for a first top-up instead');
RESET ROLE;
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(public.respond_float_top_up('key-nd-decline-later01', (SELECT id FROM nd WHERE name = 'later_topup'),
            false), NULL::uuid, 'which the customer declines: the whole float, and a dispute for the rest');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.jobs
           WHERE request_id IN ((SELECT id FROM nd WHERE name = 'late'),
                                (SELECT id FROM nd WHERE name = 'later'))
             AND item_float_submitted_at > now() - interval '1 minute'), 2,
  'both receipts are stamped when they are filed, the declined top-up''s included');
SELECT is(private.auto_approve_float_receipts(), 0,
  'completed more than a day ago, but filed just now: the customer still gets a day to look');
UPDATE public.jobs SET item_float_submitted_at = now() - interval '25 hours'
WHERE request_id IN ((SELECT id FROM nd WHERE name = 'late'), (SELECT id FROM nd WHERE name = 'later'));
SELECT is(private.auto_approve_float_receipts(), 2, 'a day after filing, the sweep releases both floats');
SELECT is(private.recognise_due_earnings(), 2, 'and both errands'' earnings follow');

-- ---------------------------------------------------------------------------
-- Disputed after the goods were bought but before the receipt was filed: a first receipt is
-- still taken, and the officer's decision settles the goods money on it rather than on nothing.
-- ---------------------------------------------------------------------------
INSERT INTO nd VALUES ('contested', pg_temp.agreed_job('contest1', 5000, 2000));
INSERT INTO nd VALUES ('contested_pay', pg_temp.pay('contest1', (SELECT id FROM nd WHERE name = 'contested')));
SELECT is(pg_temp.start_work('contest1', (SELECT id FROM nd WHERE name = 'contested')), 'in_progress',
  'an errand with goods money is paid and started');
SELECT pg_temp.as_user('a1150001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
INSERT INTO nd VALUES ('contested_dispute', public.open_dispute('key-nd-dispute-contest1',
  (SELECT id FROM nd WHERE name = 'contested'), 'wrong_item', 'The provider is taking too long.'));
RESET ROLE;
SELECT is((SELECT status::text FROM public.requests WHERE id = (SELECT id FROM nd WHERE name = 'contested')),
  'disputed', 'the customer disputes it while the work is under way');
SELECT pg_temp.as_user('a1150002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.submit_float_receipt('key-nd-receipt-contest1', (SELECT id FROM nd WHERE name = 'contested'),
            1500, (SELECT id FROM nd WHERE name = 'contested')::text || '/till.jpg'),
  1500::bigint, 'the provider, who had already bought the goods, files the receipt during the dispute');
SELECT throws_ok(
  format($$SELECT public.submit_float_receipt('key-nd-receipt-contest2', %L, 2000, %L)$$,
    (SELECT id FROM nd WHERE name = 'contested'), (SELECT id FROM nd WHERE name = 'contested')::text || '/b.jpg'),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'but not a second one while it is disputed');
RESET ROLE;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', 'a1150004-0000-4000-8000-000000000004', 'role', 'authenticated',
    'aal', 'aal2', 'amr', jsonb_build_array(jsonb_build_object(
      'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_dispute('key-nd-resolve-contest1', (SELECT id FROM nd WHERE name = 'contested_dispute'),
            'full_refund', 5000, 'The errand was not finished.'),
  'resolved'::public.dispute_status, 'an officer refunds the whole job price');
RESET ROLE;
SELECT results_eq(
  format($$SELECT j.item_float_released_minor,
                  (SELECT string_agg(f.reason_code || ' ' || f.amount_minor, ', ' ORDER BY f.reason_code)
                   FROM public.refunds f WHERE f.request_id = j.request_id)
           FROM public.jobs j WHERE j.request_id = %L$$, (SELECT id FROM nd WHERE name = 'contested')),
  $$VALUES (1500::bigint, 'full_refund 5250, item_float_unused 500')$$,
  'the provider is reimbursed the 1,500 RWF on the receipt, and only the 500 unspent goes back');

-- ---------------------------------------------------------------------------
-- The go-live check asks every country for its payment routes, and for an SMS provider only
-- where people sign in by phone.
-- ---------------------------------------------------------------------------
UPDATE public.countries SET config = jsonb_set(config, '{server}', '{}'::jsonb) WHERE code = 'RW';
SELECT is(private.country_pack_gaps('RW'),
  ARRAY['config.server.payment_providers', 'config.server.payout_providers'],
  'a country that used to pay directly needs its payment and payout providers, and no SMS provider when people sign in by email and Google');
UPDATE public.countries SET config = config #- '{client,sign_in_methods}' WHERE code = 'RW';
SELECT ok('config.server.sms_providers' = ANY (private.country_pack_gaps('RW')),
  'a country offering phone sign-in needs an SMS provider');
UPDATE public.countries SET config = jsonb_set(config, '{server,sms_providers}', '["console"]')
WHERE code = 'RW';
SELECT ok(NOT ('config.server.sms_providers' = ANY (private.country_pack_gaps('RW'))),
  'and has that gap no longer once it names one');
UPDATE public.countries
SET config = jsonb_set(jsonb_set(config, '{server,payment_providers}', '["console"]'),
                       '{server,payout_providers}', '["console"]')
WHERE code = 'RW';
SELECT is(private.country_pack_gaps('RW'),
  ARRAY['config.server.payment_providers.console_only', 'config.server.payout_providers.console_only'],
  'and may route neither payments nor payouts through the development gateway');

SELECT * FROM finish();
ROLLBACK;
