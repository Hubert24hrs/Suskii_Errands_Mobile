-- Fix round 2026-12-22, what the wallet tells a provider: a refused withdrawal says why (B18), and a
-- job payout that failed is in the list, once for each cause (V10, the wallet's half).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(21);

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
CREATE FUNCTION pg_temp.as_nobody() RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims', '', true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('e1460000-0000-4000-8000-000000000001', '2348000146001'),   -- customer
  ('e1460000-0000-4000-8000-000000000002', '2348000146002'),   -- provider
  ('e1460000-0000-4000-8000-000000000003', '2348000146003'),   -- another provider
  ('e1460000-0000-4000-8000-000000000004', '2348000146004');   -- finance officer
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id::text LIKE 'e1460000-0000-4000-8000-00000000000%';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id IN ('e1460000-0000-4000-8000-000000000002', 'e1460000-0000-4000-8000-000000000003');
INSERT INTO public.provider_profiles (user_id) VALUES
  ('e1460000-0000-4000-8000-000000000002'), ('e1460000-0000-4000-8000-000000000003');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e1460000-0000-4000-8000-000000000004', ARRAY['finance_officer']::public.admin_role[], NULL);
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name,
                                    is_default, verified_at, created_at)
VALUES ('e146a000-0000-4000-8000-000000000001', 'e1460000-0000-4000-8000-000000000002', 'NG',
        'bank', '\x01', '\x1461', '058', 'Test Provider', true, now(), now() - interval '60 days');

CREATE TEMP TABLE pw (name text PRIMARY KEY, id uuid);
GRANT ALL ON pw TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT p.id FROM pw p WHERE p.name = p_name;
$fn$;
INSERT INTO pw VALUES ('job1', 'e146b000-0000-4000-8000-000000000001'),
                      ('job2', 'e146b000-0000-4000-8000-000000000002');
INSERT INTO public.requests (id, customer_id, country_code, category_id, description, pickup_label,
                             currency)
SELECT p.id, 'e1460000-0000-4000-8000-000000000001', 'NG',
       (SELECT sc.id FROM public.service_categories sc WHERE sc.active ORDER BY sc.key LIMIT 1),
       'Collect a parcel', 'Yaba', 'NGN'
FROM pw p;

SELECT ok(ledger.post('adjustment', 'NGN', 'key-146-earnings-1', jsonb_build_array(
    jsonb_build_object('owner_kind', 'user', 'owner_id', 'e1460000-0000-4000-8000-000000000002',
                       'account_type', 'provider_earnings', 'amount_minor', -100000000),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', 100000000))) > 0, 'the provider has 1,000,000.00');

-- ---------------------------------------------------------------------------------------------
-- B18. A withdrawal an officer refused says why.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.as_user('e1460000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.request_withdrawal('key-146-withdraw-000001', 'provider_earnings', 60000000,
            'e146a000-0000-4000-8000-000000000001'),
  'awaiting_approval'::public.withdrawal_status, 'they ask for 600,000.00, which waits for an officer');
RESET ROLE;
INSERT INTO pw SELECT 'wd', w.id FROM public.withdrawals w
WHERE w.user_id = 'e1460000-0000-4000-8000-000000000002';
SELECT pg_temp.as_admin('e1460000-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is(public.approve_withdrawal('key-146-reject-00000001', pg_temp.id('wd'), false,
            'withdrawal_name_mismatch'),
  'rejected'::public.withdrawal_status, 'the officer refuses it: the name does not match');
RESET ROLE;
SELECT pg_temp.as_user('e1460000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT t.id, t.status, t.amount_minor, t.rejection_reason_key
    FROM public.my_wallet_transactions('provider_earnings') t WHERE t.kind = 'payout'$$,
  $$SELECT 'withdrawal:' || pg_temp.id('wd'), 'failed', -60000000::bigint, 'withdrawal_name_mismatch'$$,
  'and the wallet gives that reason');
SELECT results_eq(
  $$SELECT t.kind, t.rejection_reason_key FROM public.my_wallet_transactions('provider_earnings') t
    WHERE t.id LIKE 'ledger:%'$$,
  $$VALUES ('credit', NULL::text)$$, 'a line of the ledger carries none');
RESET ROLE;

SELECT pg_temp.as_nobody();
INSERT INTO public.withdrawals (user_id, source_account, payout_account_id, amount_minor, currency,
                                status, rejection_reason_key)
SELECT 'e1460000-0000-4000-8000-000000000002', 'referral_earnings',
       'e146a000-0000-4000-8000-000000000001', v.amount, 'NGN', v.status::public.withdrawal_status,
       v.reason
FROM (VALUES
  (1, 'rejected', 'withdrawal_suspected_fraud'), (2, 'rejected', 'withdrawal_account_invalid'),
  (3, 'rejected', 'withdrawal_rejected_other'), (4, 'rejected', 'chargeback_review'),
  (5, 'rejected', NULL), (6, 'failed', 'withdrawal_account_invalid'), (7, 'failed', NULL),
  (8, 'awaiting_approval', NULL)) v (amount, status, reason);
SELECT pg_temp.as_user('e1460000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT -t.amount_minor::int, t.status, t.rejection_reason_key
    FROM public.my_wallet_transactions('referral_earnings') t ORDER BY 1$$,
  $$VALUES (1, 'failed', 'withdrawal_suspected_fraud'), (2, 'failed', 'withdrawal_account_invalid'),
           (3, 'failed', 'withdrawal_rejected_other'), (4, 'failed', 'withdrawal_rejected_other'),
           (5, 'failed', 'withdrawal_rejected_other'), (6, 'failed', 'withdrawal_account_invalid'),
           (7, 'failed', NULL), (8, 'pending', NULL)$$,
  'only the four reasons the apps have words for leave the server, and one the bank failed has none');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- A job's payout that failed is in the wallet, once for each cause.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.as_nobody();
-- What the hourly run and the worker do between them, p_age ago.
CREATE FUNCTION pg_temp.failed_payout(p_name text, p_job text, p_reason text, p_age interval)
RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_id uuid;
BEGIN
  v_id := private.create_payout('e1460000-0000-4000-8000-000000000002', 'provider_earnings', 495000,
    'NGN', pg_temp.id(p_job), NULL);
  PERFORM private.record_payout_result(v_id, 'failed', 'flutterwave', NULL, 0, p_reason);
  -- Refused for a reason of the platform's own it is held first, until staff release it.
  IF private.payout_is_held(v_id) THEN
    PERFORM private.release_held_payout(v_id, NULL, 'Looked up, and the cause is fixed.');
  END IF;
  UPDATE public.payouts p SET created_at = now() - p_age WHERE p.id = v_id;
  INSERT INTO pw VALUES (p_name, v_id);
END $fn$;
SELECT pg_temp.failed_payout('bad1', 'job1', 'gateway_account_invalid', interval '3 hours');
SELECT pg_temp.failed_payout('bad2', 'job1', 'gateway_account_invalid', interval '2 hours');
SELECT pg_temp.failed_payout('bad3', 'job1', 'gateway_account_invalid', interval '1 hour');
SELECT pg_temp.as_user('e1460000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT t.id, t.kind, t.status, t.amount_minor, t.currency::text, t.reference_id,
           t.description_key, t.created_at, t.rejection_reason_key
    FROM public.my_wallet_transactions('provider_earnings') t WHERE t.id LIKE 'payout:%'$$,
  $$SELECT 'payout:' || pg_temp.id('bad1'), 'payout', 'failed', -495000::bigint, 'NGN',
           pg_temp.id('job1'), 'txnWithdrawal', now() - interval '3 hours', NULL::text$$,
  'three refusals of one account for one job are one line, dated from the first');
RESET ROLE;

SELECT pg_temp.as_nobody();
SELECT pg_temp.failed_payout('bad4', 'job1', 'transfer_failed', interval '50 minutes');
SELECT pg_temp.failed_payout('bad5', 'job2', 'gateway_account_invalid', interval '40 minutes');
SELECT pg_temp.failed_payout('bad6', 'job2', NULL, interval '30 minutes');
SELECT pg_temp.as_user('e1460000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT t.id FROM public.my_wallet_transactions('provider_earnings') t
    WHERE t.id LIKE 'payout:%' ORDER BY t.created_at$$,
  $$SELECT 'payout:' || p.id FROM pw p WHERE p.name IN ('bad1', 'bad4', 'bad5', 'bad6') ORDER BY p.name$$,
  'another cause, another job, or a failure with no reason given is a line of its own');
SELECT results_eq(
  $$SELECT t.id FROM public.my_wallet_transactions('provider_earnings', now() - interval '45 minutes') t
    WHERE t.id LIKE 'payout:%' ORDER BY t.created_at$$,
  $$SELECT 'payout:' || p.id FROM pw p WHERE p.name IN ('bad1', 'bad4') ORDER BY p.name$$,
  'the next page starts below the cursor, and the repeats do not come back on it');
SELECT is((SELECT count(*)::int FROM public.my_wallet_transactions('referral_earnings') t
           WHERE t.id LIKE 'payout:%'), 0, 'they belong to the earnings, not to the referral account');
RESET ROLE;

-- The platform's own trouble is not the provider's failure.
SELECT ok(private.payout_refusal_is_ours(r.key), r.key || ' is the platform''s to fix')
FROM (VALUES ('gateway_insufficient_balance'), ('gateway_not_enabled'), ('gateway_ip_not_allowed'),
             ('gateway_http_401'), ('gateway_relay_unauthorised')) r (key);
SELECT is((SELECT count(*)::int
           FROM (VALUES ('gateway_account_invalid'), ('transfer_refused'), ('transfer_failed'),
                        ('gateway_http_400'), ('gateway_timeout'), (NULL)) r (key)
           WHERE private.payout_refusal_is_ours(r.key) IS DISTINCT FROM false), 0,
  'and nothing else is, a failure with no reason included');
SELECT pg_temp.as_nobody();
SELECT pg_temp.failed_payout('ours1', 'job2', 'gateway_insufficient_balance', interval '10 minutes');
SELECT pg_temp.failed_payout('ours2', 'job2', 'gateway_http_401', interval '5 minutes');
SELECT pg_temp.as_user('e1460000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_wallet_transactions('provider_earnings') t
           WHERE t.id LIKE 'payout:%'), 4,
  'so one that staff released after such a refusal is not listed');
SELECT is((SELECT count(*)::int FROM public.payouts p
           WHERE p.id IN (pg_temp.id('ours1'), pg_temp.id('ours2')) AND p.status = 'failed'), 2,
  'though its payout is over');
RESET ROLE;
SELECT pg_temp.as_nobody();
SELECT pg_temp.failed_payout('back1', 'job2', 'charged_back', interval '4 minutes');
SELECT pg_temp.as_user('e1460000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_wallet_transactions('provider_earnings') t
           WHERE t.id LIKE 'payout:%'), 4,
  'nor is one that ended with a chargeback: nothing is wrong with the account, and the money is not back');

-- A withdrawal the bank failed is already a line, so its payout is not a second one.
SELECT public.request_withdrawal('key-146-withdraw-000002', 'provider_earnings', 1000000,
  'e146a000-0000-4000-8000-000000000001');
RESET ROLE;
INSERT INTO pw SELECT 'wd2', w.id FROM public.withdrawals w
WHERE w.user_id = 'e1460000-0000-4000-8000-000000000002' AND w.amount_minor = 1000000;
SELECT private.record_payout_result(p.id, 'failed', 'flutterwave', NULL, 0, 'transfer_failed')
FROM public.payouts p WHERE p.withdrawal_id = pg_temp.id('wd2');
SELECT pg_temp.as_user('e1460000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT t.id, t.status, t.rejection_reason_key
    FROM public.my_wallet_transactions('provider_earnings') t WHERE t.amount_minor = -1000000$$,
  $$SELECT 'withdrawal:' || pg_temp.id('wd2'), 'failed', NULL::text$$,
  'a withdrawal the bank failed is one line, with no reason because nobody refused it');
RESET ROLE;

SELECT pg_temp.as_user('e1460000-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_wallet_transactions('provider_earnings')), 0,
  'and another provider sees none of it');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
