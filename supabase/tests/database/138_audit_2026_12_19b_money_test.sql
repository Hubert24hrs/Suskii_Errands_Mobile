-- Audit 2026-12-19b (20261219200000): the chargeback hold counts only the job's own chargebacks as
-- taken back (A.1); the payout run settles a job with nothing to pay when nothing is held (A.2) and
-- checks each job again under its lock (A.3); approving a withdrawal refuses while a hold reaches
-- into it (A.4); a settled job records when (A.5).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(20);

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

INSERT INTO auth.users (id, phone) VALUES
  ('d8b00001-0000-4000-8000-000000000001', '2348000138001'),   -- customer
  ('d8b00002-0000-4000-8000-000000000002', '2348000138002'),   -- provider, tipped (A.1)
  ('d8b00003-0000-4000-8000-000000000003', '2348000138003'),   -- provider, a job with no share (A.2)
  ('d8b00004-0000-4000-8000-000000000004', '2348000138004'),   -- provider, withdrawing (A.4)
  ('d8b00007-0000-4000-8000-000000000007', '2348000138007');   -- finance officer, Nigeria
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'd8b0000%';
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'd8b00001-0000-4000-8000-000000000001';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id IN ('d8b00002-0000-4000-8000-000000000002', 'd8b00003-0000-4000-8000-000000000003',
                  'd8b00004-0000-4000-8000-000000000004');
INSERT INTO public.provider_profiles (user_id) VALUES
  ('d8b00002-0000-4000-8000-000000000002'), ('d8b00003-0000-4000-8000-000000000003'),
  ('d8b00004-0000-4000-8000-000000000004');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('d8b00007-0000-4000-8000-000000000007', ARRAY['finance_officer']::public.admin_role[],
   ARRAY['NG']::char(2)[]);
-- Verified bank accounts, old enough that job payouts may use them.
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name,
                                    is_default, verified_at, created_at)
VALUES
  ('d8ba0000-0000-4000-8000-000000000002', 'd8b00002-0000-4000-8000-000000000002', 'NG', 'bank',
   '\x01', '\x21', '058', 'Test Provider One', true, now(), now() - interval '30 days'),
  ('d8ba0000-0000-4000-8000-000000000003', 'd8b00003-0000-4000-8000-000000000003', 'NG', 'bank',
   '\x02', '\x22', '058', 'Test Provider Two', true, now(), now() - interval '30 days'),
  ('d8ba0000-0000-4000-8000-000000000004', 'd8b00004-0000-4000-8000-000000000004', 'NG', 'bank',
   '\x03', '\x23', '058', 'Test Provider Three', true, now(), now() - interval '30 days');
-- More errands from one customer than an hour normally allows, and tips on jobs confirmed a
-- month ago (a tip is refused after `tip_window_days`).
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.requests_per_hour', '50', false), ('limits.requests_per_day', '50', false),
  ('tip_window_days', '60', false);

CREATE TEMP TABLE od (name text PRIMARY KEY, id uuid);
GRANT ALL ON od TO authenticated, anon, service_role;

CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT id FROM od WHERE name = p_name;
$fn$;
-- A job's share as the payout run computes it.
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
  PERFORM pg_temp.as_user('d8b00001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-138-request-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Take the parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711,
    p_item_float_minor => p_float);
  PERFORM public.publish_request(v_request, 'key-138-publish-' || p_tag);
  PERFORM pg_temp.as_user(p_provider);
  v_offer := public.create_offer('key-138-offer-' || p_tag, v_request, 1000000);
  PERFORM pg_temp.as_user('d8b00001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-138-accept-' || p_tag, v_offer);
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-138-payment-' || p_tag, v_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-138-' || p_tag, NULL);
  IF private.capture_payment('flutterwave', 'suskii-138-' || p_tag, v_amount, 'NGN',
       private.apply_bps(v_amount, 140), 'ch-138-' || p_tag) <> 'held' THEN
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

-- The customer tips after the work, and the gateway verifies it, keeping 1.4%.
CREATE FUNCTION pg_temp.tip(p_tag text, p_request uuid, p_amount bigint) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_payment uuid;
BEGIN
  PERFORM pg_temp.as_user('d8b00001-0000-4000-8000-000000000001');
  v_payment := public.add_tip('key-138-tip-payment-' || p_tag, p_request, p_amount);
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-138-tip-' || p_tag,
    NULL);
  IF private.capture_payment('flutterwave', 'suskii-138-tip-' || p_tag, p_amount, 'NGN',
       private.apply_bps(p_amount, 140), 'ch-138-tip-' || p_tag) <> 'held' THEN
    RAISE EXCEPTION 'tip % was not captured', p_tag;
  END IF;
  INSERT INTO od VALUES (p_tag, v_payment);
  RETURN v_payment;
END $fn$;

-- ---------------------------------------------------------------------------------------------
-- A.2 A job whose share is nothing: a dispute decision refunded the customer the whole price, so
--     no commission and no net (less than nothing, had the provider borne the gateway's fee).
--     Nothing is held anywhere and the provider has money from another job: the run settles the
--     job instead of leaving it waiting on every run. First, so that these two are the only jobs
--     the run sees.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.two_recognised_jobs('z2', 'p2', 'd8b00003-0000-4000-8000-000000000003');
UPDATE public.jobs
SET dispute_adjustment_minor = agreed_amount_minor, commission_minor = 0, net_minor = 0
WHERE request_id = pg_temp.id('z2');
SELECT ok(pg_temp.share('z2') <= 0, 'the job has no share to pay');
SELECT is(private.chargeback_reserve_minor('d8b00003-0000-4000-8000-000000000003', 'NGN'), 0::bigint,
  'nothing is held for this provider');
SELECT is(private.pay_out_settled_jobs(), 1, 'the payout run pays one job');
SELECT is((SELECT count(*) FROM public.payouts p WHERE p.request_id = pg_temp.id('p2')), 1::bigint,
  'which is the provider''s job with a share');
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('z2'))
          || ' ' || (SELECT count(*) FROM public.payouts p
                     WHERE p.request_id = pg_temp.id('z2'))::text,
  'settled 0', 'and the job with nothing to pay is settled, with no payout, rather than left waiting');

-- A.5 Settling stamps the job, which the analytics view counts.
SELECT ok((SELECT j.settled_at FROM public.jobs j WHERE j.request_id = pg_temp.id('z2')) IS NOT NULL,
  'the settled job records when it was settled');
SELECT is((SELECT d.jobs_settled FROM analytics.jobs_daily d
           WHERE d.day = (SELECT j.created_at FROM public.jobs j
                          WHERE j.request_id = pg_temp.id('z2'))::date
             AND d.country_code = 'NG' AND d.currency = 'NGN'),
  1::bigint, 'and the daily analytics count it as settled');

-- ---------------------------------------------------------------------------------------------
-- A.1 While finance reviews the chargeback on a job, the bank also takes back the customer's tip
--     on it. The tip leaves the provider's balance; the job's share stays held, all of it.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.two_recognised_jobs('g1', 'o1', 'd8b00002-0000-4000-8000-000000000002');
SELECT pg_temp.tip('t1', pg_temp.id('g1'), 200000);

SELECT is(public.gateway_record_chargeback(pg_temp.id('g1_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'a chargeback on the job with goods money goes to finance for review');
SELECT is(private.chargeback_reserve_minor('d8b00002-0000-4000-8000-000000000002', 'NGN'),
  pg_temp.share('g1'), 'the job''s share is held');
SELECT isnt(public.gateway_record_chargeback(pg_temp.id('t1'), 0, 'gateway_chargeback'),
  NULL::bigint, 'the tip''s chargeback is booked at once');
SELECT is(private.chargeback_reserve_minor('d8b00002-0000-4000-8000-000000000002', 'NGN'),
  pg_temp.share('g1'), 'and the job''s share is still held in full: the tip was not its earnings');
SELECT is(private.available_minor('d8b00002-0000-4000-8000-000000000002', 'provider_earnings', 'NGN'),
  pg_temp.earnings('d8b00002-0000-4000-8000-000000000002') - pg_temp.share('g1'),
  'what the provider can withdraw is the balance after the tip, less the held share');

-- ---------------------------------------------------------------------------------------------
-- A.3 The run's own query sees the jobs as they were when it opened. One session cannot open a
--     review half-way through the run, so the lock and the second check are asserted on the text.
-- ---------------------------------------------------------------------------------------------
SELECT ok(pg_get_functiondef('private.pay_out_settled_jobs(integer)'::regprocedure)
            ~ 'FROM public\.jobs j WHERE j\.request_id = v_row\.request_id FOR UPDATE;\s+CONTINUE WHEN private\.chargeback_review_open\(v_row\.request_id\)',
  'the payout run locks each job and asks about its review again before paying it');

-- ---------------------------------------------------------------------------------------------
-- A.4 A withdrawal that needs an approver, asked for before the bank's chargeback arrived. The
--     hold then reaches into it, so approving it is refused; rejecting it still works.
-- ---------------------------------------------------------------------------------------------
DELETE FROM public.remote_config
WHERE key = 'withdrawal_single_approver_minor' AND country_code = 'NG';
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('withdrawal_single_approver_minor', 'NG', '100000', false);

SELECT pg_temp.two_recognised_jobs('g4', 'o4', 'd8b00004-0000-4000-8000-000000000004');

SELECT pg_temp.as_user('d8b00004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is(public.request_withdrawal('key-138-wd-c4-all', 'provider_earnings',
    pg_temp.earnings('d8b00004-0000-4000-8000-000000000004'), 'd8ba0000-0000-4000-8000-000000000004'),
  'awaiting_approval'::public.withdrawal_status,
  'the provider asks for everything, which waits for an approver');
RESET ROLE;
INSERT INTO od SELECT 'w4', w.id FROM public.withdrawals w
WHERE w.user_id = 'd8b00004-0000-4000-8000-000000000004';

SELECT is(public.gateway_record_chargeback(pg_temp.id('g4_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'then the bank takes back the job with goods money, and finance reviews it');

SELECT pg_temp.as_admin('d8b00007-0000-4000-8000-000000000007');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.approve_withdrawal('key-138-approve-c4-0001', %L, true, NULL)$$,
    pg_temp.id('w4')),
  'P0001', 'ERR_INSUFFICIENT_BALANCE', 'approving it would pay out the held share, so it is refused');
SELECT is((SELECT w.status::text FROM public.withdrawals w WHERE w.id = pg_temp.id('w4')),
  'awaiting_approval', 'and the withdrawal still waits');
SELECT is(public.approve_withdrawal('key-138-approve-c4-0002', pg_temp.id('w4'), false,
    'chargeback_review'),
  'rejected'::public.withdrawal_status, 'rejecting it still works');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- A.4 without a hold. A withdrawal inserted with nobody signed in skips the balance guard on
--     purpose (back office, test fixtures), as the admin console's end-to-end seed inserts one:
--     25,000.00 needing two signatures, for a provider with nothing held. Its approval is
--     unchanged, even though the balance does not cover it.
-- ---------------------------------------------------------------------------------------------
SELECT set_config('request.jwt.claims', '', true);
INSERT INTO public.withdrawals (user_id, source_account, payout_account_id, amount_minor, currency,
                                status, approvals_required)
VALUES ('d8b00003-0000-4000-8000-000000000003', 'provider_earnings',
        'd8ba0000-0000-4000-8000-000000000003', 2500000, 'NGN', 'awaiting_approval', 2);
INSERT INTO od SELECT 'w3', w.id FROM public.withdrawals w
WHERE w.user_id = 'd8b00003-0000-4000-8000-000000000003';
INSERT INTO public.approvals (subject_kind, subject_id, action, payload, requested_by, level)
SELECT 'withdrawal', pg_temp.id('w3')::text, 'withdrawal.approve',
       '{"amount_minor": 2500000, "currency": "NGN"}'::jsonb,
       'd8b00003-0000-4000-8000-000000000003'::uuid, l
FROM generate_series(1, 2) l;
SELECT ok(private.chargeback_reserve_minor('d8b00003-0000-4000-8000-000000000003', 'NGN') = 0
          AND private.available_minor('d8b00003-0000-4000-8000-000000000003', 'provider_earnings',
                                      'NGN') < 0,
  'an operator''s withdrawal the balance does not cover, with nothing held');

SELECT pg_temp.as_admin('d8b00007-0000-4000-8000-000000000007');
SET LOCAL ROLE authenticated;
SELECT is(public.approve_withdrawal('key-138-approve-c3-0001', pg_temp.id('w3'), true, NULL),
  'awaiting_approval'::public.withdrawal_status,
  'the first signature is accepted as before, and the second is still needed');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
