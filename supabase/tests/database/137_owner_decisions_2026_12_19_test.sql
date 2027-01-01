-- The owner's two answers of 2026-12-19 (ADR-0060). OD-77: a review staff open on a stalled job is
-- decided by somebody else. OD-78: while finance reviews a chargeback on a job, that job's
-- earnings cannot be withdrawn, and are not counted twice once finance takes them back, even when
-- a split dispute decision credited them under a kind a take-back also uses.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(38);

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
-- What a call was refused with, message and detail, so a test can tell one refusal from another.
CREATE FUNCTION pg_temp.refusal(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_message text;
  v_detail  text;
BEGIN
  EXECUTE p_sql;
  RETURN 'no error';
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
  RETURN v_message || ': ' || coalesce(v_detail, '');
END $fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('d7a00001-0000-4000-8000-000000000001', '2348000137001'),   -- customer
  ('d7a00002-0000-4000-8000-000000000002', '2348000137002'),   -- provider, first
  ('d7a00003-0000-4000-8000-000000000003', '2348000137003'),   -- provider, second
  ('d7a00008-0000-4000-8000-000000000008', '2348000137008'),   -- provider, third
  ('d7a00004-0000-4000-8000-000000000004', '2348000137004'),   -- super admin
  ('d7a00005-0000-4000-8000-000000000005', '2348000137005'),   -- super admin, another
  ('d7a00006-0000-4000-8000-000000000006', '2348000137006'),   -- dispute officer, Nigeria
  ('d7a00007-0000-4000-8000-000000000007', '2348000137007');   -- finance officer
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'd7a0000%';
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'd7a00001-0000-4000-8000-000000000001';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id IN ('d7a00002-0000-4000-8000-000000000002', 'd7a00003-0000-4000-8000-000000000003',
                  'd7a00008-0000-4000-8000-000000000008');
INSERT INTO public.provider_profiles (user_id) VALUES
  ('d7a00002-0000-4000-8000-000000000002'), ('d7a00003-0000-4000-8000-000000000003'),
  ('d7a00008-0000-4000-8000-000000000008');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('d7a00004-0000-4000-8000-000000000004', ARRAY['super_admin']::public.admin_role[]),
  ('d7a00005-0000-4000-8000-000000000005', ARRAY['super_admin']::public.admin_role[]),
  ('d7a00007-0000-4000-8000-000000000007', ARRAY['finance_officer']::public.admin_role[]);
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('d7a00006-0000-4000-8000-000000000006', ARRAY['dispute_officer']::public.admin_role[],
   ARRAY['NG']::char(2)[]);
-- Verified bank accounts, old enough that job payouts may use them.
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name,
                                    is_default, verified_at, created_at)
VALUES
  ('d7aa0000-0000-4000-8000-000000000002', 'd7a00002-0000-4000-8000-000000000002', 'NG', 'bank',
   '\x01', '\x11', '058', 'Test Provider One', true, now(), now() - interval '30 days'),
  ('d7aa0000-0000-4000-8000-000000000003', 'd7a00003-0000-4000-8000-000000000003', 'NG', 'bank',
   '\x02', '\x12', '058', 'Test Provider Two', true, now(), now() - interval '30 days');
-- More errands from one customer than an hour normally allows.
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.requests_per_hour', '50', false), ('limits.requests_per_day', '50', false);

CREATE TEMP TABLE od (name text PRIMARY KEY, id uuid);
GRANT ALL ON od TO authenticated, anon, service_role;

CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT id FROM od WHERE name = p_name;
$fn$;
-- A job's share as the payout run computes it. These two read what the provider cannot, so they
-- run with the test's own rights while the test acts as the provider.
CREATE FUNCTION pg_temp.share(p_name text) RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER AS $fn$
  SELECT j.net_minor - coalesce(j.actual_gateway_fee_minor, 0)
  FROM public.jobs j WHERE j.request_id = (SELECT id FROM od WHERE name = p_name);
$fn$;
-- The provider's earnings as the ledger holds them, before anything is set aside.
CREATE FUNCTION pg_temp.earnings(p_user uuid) RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER
AS $fn$
  SELECT coalesce((SELECT -b.balance_minor FROM ledger.balances b
                   JOIN ledger.accounts a ON a.id = b.account_id
                   WHERE a.owner_kind = 'user' AND a.owner_id = p_user
                     AND a.account_type = 'provider_earnings' AND a.currency = 'NGN'), 0);
$fn$;

-- Request, offer, acceptance, and a card payment the gateway captured: a job agreed at
-- 10,000.00 with p_provider, carrying p_float of goods money.
CREATE FUNCTION pg_temp.paid_job(p_tag text, p_provider text, p_float bigint DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.as_user('d7a00001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-od137-request-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Take the parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711,
    p_item_float_minor => p_float);
  PERFORM public.publish_request(v_request, 'key-od137-publish-' || p_tag);
  PERFORM pg_temp.as_user(p_provider);
  v_offer := public.create_offer('key-od137-offer-' || p_tag, v_request, 1000000);
  PERFORM pg_temp.as_user('d7a00001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-od137-accept-' || p_tag, v_offer);
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-od137-payment-' || p_tag, v_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-od-' || p_tag, NULL);
  IF private.capture_payment('flutterwave', 'suskii-od-' || p_tag, v_amount, 'NGN',
       private.apply_bps(v_amount, 140), 'ch-od-' || p_tag) <> 'held' THEN
    RAISE EXCEPTION 'payment % was not captured', p_tag;
  END IF;
  INSERT INTO od VALUES (p_tag, v_request), (p_tag || '_pay', v_payment);
  RETURN v_request;
END $fn$;

-- Two paid jobs with one provider, done and confirmed long ago: `g` bought goods and filed a
-- receipt for 300.00 of it, `o` did not. Both are recognised, so both wait for the payout run.
CREATE FUNCTION pg_temp.two_recognised_jobs(p_g text, p_o text, p_provider text)
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.paid_job(p_g, p_provider, 50000);
  PERFORM pg_temp.paid_job(p_o, p_provider);
  UPDATE public.requests SET status = 'confirmed' WHERE id IN (pg_temp.id(p_g), pg_temp.id(p_o));
  UPDATE public.jobs SET item_float_spent_minor = 30000 WHERE request_id = pg_temp.id(p_g);
  -- Recording the spend stamps the receipt's time, so the clocks are set back after it. The job
  -- with goods money was confirmed first, so the payout run comes to it first.
  UPDATE public.jobs
  SET completed_at = now() - interval '3 days',
      confirmed_at = CASE WHEN request_id = pg_temp.id(p_g) THEN now() - interval '31 days'
                          ELSE now() - interval '30 days' END,
      item_float_submitted_at = CASE WHEN request_id = pg_temp.id(p_g)
                                     THEN now() - interval '3 days' END
  WHERE request_id IN (pg_temp.id(p_g), pg_temp.id(p_o));
  IF private.auto_approve_float_receipts() <> 1 OR private.recognise_due_earnings() <> 2 THEN
    RAISE EXCEPTION 'jobs % and % were not recognised', p_g, p_o;
  END IF;
END $fn$;

-- ---------------------------------------------------------------------------------------------
-- 1. OD-77. A review staff put on a stalled job is decided by somebody other than its opener,
--    a super admin included. The opener can still withdraw it.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.paid_job('sa', 'd7a00002-0000-4000-8000-000000000002');
SELECT pg_temp.paid_job('sb', 'd7a00002-0000-4000-8000-000000000002');
UPDATE public.requests SET status = 'assigned'
WHERE id IN (pg_temp.id('sa'), pg_temp.id('sb')) AND status <> 'assigned';
-- Nothing has happened on either for 50 hours. The trail is append-only, so the test sets its
-- clock back with the guard off, as 128 does. On the first days of a month that is last month,
-- which has no partition in a new database.
CREATE TABLE public.job_events_backdated PARTITION OF public.job_events DEFAULT;
ALTER TABLE public.job_events DISABLE TRIGGER job_events_no_update_delete;
UPDATE public.job_events SET created_at = now() - interval '50 hours'
WHERE request_id IN (pg_temp.id('sa'), pg_temp.id('sb'));
ALTER TABLE public.job_events ENABLE TRIGGER job_events_no_update_delete;

SELECT pg_temp.as_admin('d7a00004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
INSERT INTO od VALUES ('sa_dispute', public.staff_open_dispute('key-od137-open-sa',
  (SELECT id FROM od WHERE name = 'sa'), 'Nothing has moved in two days'));
RESET ROLE;
SELECT ok(pg_temp.id('sa_dispute') IS NOT NULL, 'a super admin puts a stalled job under review');

SELECT pg_temp.as_admin('d7a00004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.refusal(format($$SELECT public.resolve_dispute('key-od137-res-sa-own', %L,
            'refund_full', 1000000, 'The provider never started')$$, pg_temp.id('sa_dispute'))),
  'ERR_PERMISSION_DENIED: you opened this review: another officer decides it',
  'and cannot decide the review they opened');
RESET ROLE;

SELECT pg_temp.as_admin('d7a00005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT ok(public.resolve_dispute('key-od137-res-sa', (SELECT id FROM od WHERE name = 'sa_dispute'),
            'refund_full', 1000000, 'The provider never started') IS NOT NULL,
  'another super admin decides it');
RESET ROLE;
SELECT is((SELECT d.status::text FROM public.disputes d WHERE d.id = pg_temp.id('sa_dispute')),
  'resolved', 'and the review is resolved');

SELECT pg_temp.as_admin('d7a00006-0000-4000-8000-000000000006');
SET LOCAL ROLE authenticated;
INSERT INTO od VALUES ('sb_dispute', public.staff_open_dispute('key-od137-open-sb',
  (SELECT id FROM od WHERE name = 'sb'), 'Nothing has moved in two days'));
SELECT is(pg_temp.refusal(format($$SELECT public.resolve_dispute('key-od137-res-sb-own', %L,
            'refund_full', 1000000, 'The provider never started')$$, pg_temp.id('sb_dispute'))),
  'ERR_PERMISSION_DENIED: you opened this review: another officer decides it',
  'a dispute officer cannot decide a review they opened either');
SELECT is(public.withdraw_dispute('key-od137-withdraw-sb', (SELECT id FROM od WHERE name = 'sb_dispute')),
  'withdrawn'::public.dispute_status, 'but can still withdraw it');
RESET ROLE;
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('sb')), 'assigned',
  'which returns the job to where it was');

-- ---------------------------------------------------------------------------------------------
-- 2. OD-78. The bank takes back the job with goods money; finance reviews it. That job's share is
--    held out of the balance the provider can withdraw, and the rest can still be withdrawn.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.two_recognised_jobs('g1', 'o1', 'd7a00002-0000-4000-8000-000000000002');

SELECT pg_temp.as_user('d7a00002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.available_balance('provider_earnings', 'NGN'),
  pg_temp.earnings('d7a00002-0000-4000-8000-000000000002'),
  'before any chargeback the provider can withdraw everything recognised');
RESET ROLE;

SELECT is(public.gateway_record_chargeback(pg_temp.id('g1_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'a chargeback on the job with goods money goes to finance for review');
SELECT is(private.chargeback_reserve_minor('d7a00002-0000-4000-8000-000000000002', 'NGN'),
  pg_temp.share('g1'), 'the job''s share is held');

SELECT pg_temp.as_user('d7a00002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.available_balance('provider_earnings', 'NGN'),
  pg_temp.earnings('d7a00002-0000-4000-8000-000000000002') - pg_temp.share('g1'),
  'and the balance the provider sees leaves it out');
SELECT throws_ok(format($$SELECT public.request_withdrawal('key-od137-wd-over', 'provider_earnings',
    %s, 'd7aa0000-0000-4000-8000-000000000002')$$,
    pg_temp.earnings('d7a00002-0000-4000-8000-000000000002') - pg_temp.share('g1') + 1),
  'P0001', 'ERR_INSUFFICIENT_BALANCE', 'a withdrawal that reaches into the held share is refused');
SELECT is(public.request_withdrawal('key-od137-wd-rest', 'provider_earnings',
    pg_temp.earnings('d7a00002-0000-4000-8000-000000000002') - pg_temp.share('g1'),
    'd7aa0000-0000-4000-8000-000000000002'),
  'approved'::public.withdrawal_status, 'one for everything else goes through');
RESET ROLE;

-- The provider has now taken out everything but the held share. The other job's money left with
-- that withdrawal; what remains is the held job's, so the payout run pays nothing and marks the
-- other job neither paid out nor paid by the withdrawal until finance has decided.
SELECT is(private.pay_out_settled_jobs(), 0, 'the payout run pays nothing while the review is open');
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('o1'))
          || ' ' || (SELECT count(*) FROM public.payouts p
                     WHERE p.request_id IN (pg_temp.id('o1'), pg_temp.id('g1')))::text,
  'settlement_pending 0', 'and leaves the other job waiting rather than settling it');

SELECT pg_temp.as_admin('d7a00007-0000-4000-8000-000000000007');
SET LOCAL ROLE authenticated;
SELECT ok(public.resolve_payment_exception(
  (SELECT e.id FROM public.payment_exceptions e
   WHERE e.payment_id = (SELECT id FROM od WHERE name = 'g1_pay')
     AND e.kind = 'chargeback_needs_review' AND e.resolved_at IS NULL),
  'Won at the gateway; pay the provider as usual'), 'finance wins the chargeback and resolves it');
RESET ROLE;
SELECT is(private.chargeback_reserve_minor('d7a00002-0000-4000-8000-000000000002', 'NGN'), 0::bigint,
  'which lifts the hold');
SELECT is(private.pay_out_settled_jobs(), 1, 'the next run pays out');
SELECT is((SELECT string_agg(p.request_id::text || ':' || p.amount_minor, ',')
           FROM public.payouts p WHERE p.request_id IN (pg_temp.id('o1'), pg_temp.id('g1'))),
  pg_temp.id('g1')::text || ':' || pg_temp.share('g1'), 'the held job''s share, to the provider''s bank');
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('o1')), 'settled',
  'and the other job is settled: its money left with the withdrawal');

-- ---------------------------------------------------------------------------------------------
-- 3. A provider who withdrew everything before the bank's chargeback arrived. Nothing more can be
--    withdrawn until finance decides; the app shows nothing, never less than nothing. Finance
--    then takes the job's earnings back, and they are not held a second time.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.two_recognised_jobs('g2', 'o2', 'd7a00003-0000-4000-8000-000000000003');
SELECT pg_temp.as_user('d7a00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is(public.request_withdrawal('key-od137-wd-all', 'provider_earnings',
    pg_temp.earnings('d7a00003-0000-4000-8000-000000000003'), 'd7aa0000-0000-4000-8000-000000000003'),
  'approved'::public.withdrawal_status, 'the second provider withdraws everything');
RESET ROLE;
SELECT is(public.gateway_record_chargeback(pg_temp.id('g2_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'then the bank takes back the job with goods money');
SELECT is(private.available_minor('d7a00003-0000-4000-8000-000000000003', 'provider_earnings', 'NGN'),
  -pg_temp.share('g2'), 'the gate now stands below zero by the held share');

SELECT pg_temp.as_user('d7a00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is(public.available_balance('provider_earnings', 'NGN'), 0::bigint,
  'the app shows nothing to withdraw, not a negative amount');
SELECT throws_ok($$SELECT public.request_withdrawal('key-od137-wd-more', 'provider_earnings', 100000,
    'd7aa0000-0000-4000-8000-000000000003')$$,
  'P0001', 'ERR_INSUFFICIENT_BALANCE', 'and any further withdrawal is refused');
RESET ROLE;

SELECT is(private.pay_out_settled_jobs(), 0, 'the payout run pays nothing');
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('o2'))
          || ' ' || (SELECT count(*) FROM public.payouts p
                     WHERE p.request_id IN (pg_temp.id('o2'), pg_temp.id('g2')))::text,
  'settled 0', 'and settles the other job, whose money has already left with the withdrawal');

-- RB-02: finance lost the chargeback and takes the earnings back from the provider against the
-- job, leaving the review open so the job is never paid out.
SELECT ok(ledger.post('adjustment', 'NGN', 'key-od137-takeback-g2', jsonb_build_array(
    jsonb_build_object('owner_kind', 'user', 'owner_id', 'd7a00003-0000-4000-8000-000000000003',
                       'account_type', 'provider_earnings', 'amount_minor', pg_temp.share('g2')),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'chargeback_losses',
                       'amount_minor', -pg_temp.share('g2'))),
  pg_temp.id('g2')) > 0, 'finance takes the job''s earnings back from the provider');
SELECT is(private.chargeback_reserve_minor('d7a00003-0000-4000-8000-000000000003', 'NGN'), 0::bigint,
  'nothing is held for that job any more');
SELECT is(private.available_minor('d7a00003-0000-4000-8000-000000000003', 'provider_earnings', 'NGN'),
  -pg_temp.share('g2'), 'and the provider owes the share once, not twice');

-- ---------------------------------------------------------------------------------------------
-- 4. A dispute decision that splits the price credits the provider's share under `refund`, a kind
--    a take-back can also use. The bank's chargeback arrives before the payout run, so finance
--    reviews it and the share is held. When finance takes the share back, the credit from the
--    split does not cancel the take-back: the hold ends, and the provider loses the share once.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.paid_job('d3', 'd7a00008-0000-4000-8000-000000000008');
UPDATE public.requests SET status = 'assigned' WHERE id = pg_temp.id('d3') AND status <> 'assigned';
ALTER TABLE public.job_events DISABLE TRIGGER job_events_no_update_delete;
UPDATE public.job_events SET created_at = now() - interval '50 hours'
WHERE request_id = pg_temp.id('d3');
ALTER TABLE public.job_events ENABLE TRIGGER job_events_no_update_delete;

SELECT pg_temp.as_admin('d7a00004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
INSERT INTO od VALUES ('d3_dispute', public.staff_open_dispute('key-od137-open-d3',
  (SELECT id FROM od WHERE name = 'd3'), 'Half of it was done, then nothing for two days'));
RESET ROLE;
SELECT pg_temp.as_admin('d7a00005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_dispute('key-od137-res-d3', (SELECT id FROM od WHERE name = 'd3_dispute'),
    'partial_refund', 500000, 'Half of the work was done.', 'none', 'Half the price comes back.'),
  'resolved'::public.dispute_status, 'another super admin splits the price');
RESET ROLE;
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('d3')),
  'settlement_pending', 'the job waits for the payout run to pay the provider''s half');
SELECT is(pg_temp.earnings('d7a00008-0000-4000-8000-000000000008'), pg_temp.share('d3'),
  'the split credits the provider the share the payout run would pay');

SELECT is(public.gateway_record_chargeback(pg_temp.id('d3_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'the bank''s chargeback arrives before the payout run and goes to finance');
SELECT is(private.chargeback_reserve_minor('d7a00008-0000-4000-8000-000000000008', 'NGN'),
  pg_temp.share('d3'), 'the provider''s half is held');

SELECT ok(ledger.post('adjustment', 'NGN', 'key-od137-takeback-d3', jsonb_build_array(
    jsonb_build_object('owner_kind', 'user', 'owner_id', 'd7a00008-0000-4000-8000-000000000008',
                       'account_type', 'provider_earnings', 'amount_minor', pg_temp.share('d3')),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'chargeback_losses',
                       'amount_minor', -pg_temp.share('d3'))),
  pg_temp.id('d3')) > 0, 'finance loses the chargeback and takes the half back');
SELECT is(private.chargeback_reserve_minor('d7a00008-0000-4000-8000-000000000008', 'NGN'), 0::bigint,
  'the credit from the split does not cancel the take-back: nothing is held');
SELECT is(private.available_minor('d7a00008-0000-4000-8000-000000000008', 'provider_earnings', 'NGN'),
  0::bigint, 'and the provider loses the half once, not twice');

SELECT * FROM finish();
ROLLBACK;
