-- Fix round 2026-12-22: the officer who already signed a large withdrawal may still refuse it (V17),
-- and a job's payout goes only to an account in a country that uses its currency (V18).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(24);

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
  ('e1470000-0000-4000-8000-000000000001', '2348000147001'),   -- customer
  ('e1470000-0000-4000-8000-000000000002', '2348000147002'),   -- provider, withdrawing
  ('e1470000-0000-4000-8000-000000000003', '2348000147003'),   -- provider, accounts in two countries
  ('e1470000-0000-4000-8000-000000000004', '2348000147004'),   -- provider who moves to Rwanda
  ('e1470000-0000-4000-8000-000000000005', '2348000147005'),   -- finance officer
  ('e1470000-0000-4000-8000-000000000006', '2348000147006');   -- finance officer, Rwanda only
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id::text LIKE 'e1470000-0000-4000-8000-00000000000%';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id IN ('e1470000-0000-4000-8000-000000000002', 'e1470000-0000-4000-8000-000000000003',
                  'e1470000-0000-4000-8000-000000000004');
INSERT INTO public.provider_profiles (user_id) VALUES
  ('e1470000-0000-4000-8000-000000000002'), ('e1470000-0000-4000-8000-000000000003'),
  ('e1470000-0000-4000-8000-000000000004');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e1470000-0000-4000-8000-000000000005', ARRAY['finance_officer']::public.admin_role[], NULL),
  ('e1470000-0000-4000-8000-000000000006', ARRAY['finance_officer']::public.admin_role[],
   ARRAY['RW']::char(2)[]);

INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name,
                                    is_default, verified_at, created_at)
VALUES
  ('e147a000-0000-4000-8000-000000000002', 'e1470000-0000-4000-8000-000000000002', 'NG', 'bank',
   '\x01', '\x1471', '058', 'Test Provider One', true, now(), now() - interval '60 days'),
  ('e147a000-0000-4000-8000-000000000003', 'e1470000-0000-4000-8000-000000000003', 'NG', 'bank',
   '\x02', '\x1472', '058', 'Test Provider Two', false, now(), now() - interval '60 days'),
  ('e147a000-0000-4000-8000-000000000013', 'e1470000-0000-4000-8000-000000000003', 'RW',
   'mobile_money', '\x03', '\x1473', 'MTN', 'Test Provider Two', true, now(),
   now() - interval '30 days');

CREATE TEMP TABLE pw (name text PRIMARY KEY, id uuid);
GRANT ALL ON pw TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT p.id FROM pw p WHERE p.name = p_name;
$fn$;
CREATE FUNCTION pg_temp.earn(p_user text, p_amount bigint, p_key text) RETURNS bigint
LANGUAGE sql AS $fn$
  SELECT ledger.post('adjustment', 'NGN', p_key, jsonb_build_array(
    jsonb_build_object('owner_kind', 'user', 'owner_id', p_user,
                       'account_type', 'provider_earnings', 'amount_minor', -p_amount),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', p_amount)));
$fn$;

-- ---------------------------------------------------------------------------------------------
-- V17. 2,000,000.00 needs two people. One signs, then finds something wrong.
-- ---------------------------------------------------------------------------------------------
SELECT ok(pg_temp.earn('e1470000-0000-4000-8000-000000000002', 300000000, 'key-147-earnings-1') > 0,
  'the provider has 3,000,000.00');
SELECT pg_temp.as_user('e1470000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.request_withdrawal('key-147-withdraw-000001', 'provider_earnings', 200000000,
            'e147a000-0000-4000-8000-000000000002'),
  'awaiting_approval'::public.withdrawal_status, 'and asks for 2,000,000.00, which waits for two people');
RESET ROLE;
INSERT INTO pw SELECT 'wd', w.id FROM public.withdrawals w
WHERE w.user_id = 'e1470000-0000-4000-8000-000000000002';
SELECT pg_temp.as_admin('e1470000-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is(public.approve_withdrawal('key-147-approve-0000001', pg_temp.id('wd'), true),
  'awaiting_approval'::public.withdrawal_status, 'the only officer signs it once');
SELECT throws_ok($$SELECT public.approve_withdrawal('key-147-approve-0000002', pg_temp.id('wd'), true)$$,
  '42501', 'ERR_PERMISSION_DENIED', 'and still cannot be the second signature');
SELECT throws_ok($$SELECT public.approve_withdrawal('key-147-no-answer-0001', pg_temp.id('wd'), NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'nor by sending no answer at all');
RESET ROLE;
SELECT pg_temp.as_admin('e1470000-0000-4000-8000-000000000006');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.approve_withdrawal('key-147-reject-other-01', pg_temp.id('wd'), false,
                     'withdrawal_rejected_other')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'an officer for another country can neither approve nor refuse');
RESET ROLE;
SELECT pg_temp.as_admin('e1470000-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is(public.approve_withdrawal('key-147-reject-00000001', pg_temp.id('wd'), false,
            'withdrawal_name_mismatch'),
  'rejected'::public.withdrawal_status, 'the officer who signed can refuse it');
SELECT throws_ok($$SELECT public.approve_withdrawal('key-147-reject-00000002', pg_temp.id('wd'), false,
                     'withdrawal_name_mismatch')$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'once');
RESET ROLE;
SELECT results_eq(
  $$SELECT a.level::int, a.status, a.approved_by::text FROM public.approvals a
    WHERE a.subject_kind = 'withdrawal' AND a.subject_id = pg_temp.id('wd')::text ORDER BY 1$$,
  $$VALUES (1, 'approved', 'e1470000-0000-4000-8000-000000000005'),
           (2, 'rejected', 'e1470000-0000-4000-8000-000000000005')$$,
  'the record keeps both the signature and the refusal');
SELECT is((SELECT count(*)::int FROM public.payouts p WHERE p.withdrawal_id = pg_temp.id('wd')), 0,
  'no money moves');
SELECT pg_temp.as_user('e1470000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.available_balance('provider_earnings', 'NGN'), 300000000::bigint,
  'and the whole amount is the provider''s to withdraw again');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- V18. The account must be in a country that uses the payout's currency.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.as_nobody();
INSERT INTO public.requests (id, customer_id, country_code, category_id, description, pickup_label,
                             currency)
VALUES ('e147b000-0000-4000-8000-000000000001', 'e1470000-0000-4000-8000-000000000001', 'NG',
        (SELECT sc.id FROM public.service_categories sc WHERE sc.active ORDER BY sc.key LIMIT 1),
        'Collect a parcel', 'Yaba', 'NGN');
CREATE FUNCTION pg_temp.payout_to(p_user text, p_currency text) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_id uuid := private.create_payout(p_user::uuid, 'provider_earnings', 100000, p_currency::char(3),
                                     'e147b000-0000-4000-8000-000000000001', NULL);
BEGIN
  RETURN (SELECT p.payout_account_id FROM public.payouts p WHERE p.id = v_id);
END $fn$;
SELECT is(pg_temp.payout_to('e1470000-0000-4000-8000-000000000003', 'NGN'),
  'e147a000-0000-4000-8000-000000000003'::uuid,
  'naira goes to the Nigerian account, though the Rwandan one is the default');
SELECT is(pg_temp.payout_to('e1470000-0000-4000-8000-000000000003', 'RWF'),
  'e147a000-0000-4000-8000-000000000013'::uuid, 'and francs to the Rwandan one');
SELECT throws_ok($$SELECT pg_temp.payout_to('e1470000-0000-4000-8000-000000000003', 'KES')$$,
  'P0001', 'ERR_PAYOUT_ACCOUNT_NOT_FOUND', 'a currency none of their accounts uses has nowhere to go');

-- The whole of it: a job finished in Nigeria, not paid out yet when the provider moves.
CREATE FUNCTION pg_temp.settled_job(p_provider text) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.as_user('e1470000-0000-4000-8000-000000000001');
  v_request := public.create_request('key-147-create-000000001', 'personal_assistance',
    'Take the parcel across town', 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-147-publish-00000001');
  PERFORM pg_temp.as_user(p_provider);
  v_offer := public.create_offer('key-147-offer-0000000001', v_request, 500000);
  PERFORM pg_temp.as_user('e1470000-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-147-accept-000000001', v_offer);
  PERFORM private.mark_paid_held(v_request);
  UPDATE public.requests SET status = 'settlement_pending' WHERE id = v_request;
  UPDATE public.jobs SET commission_minor = 50000, net_minor = 450000,
    confirmed_at = now() - interval '3 days' WHERE request_id = v_request;
  RETURN v_request;
END $fn$;
INSERT INTO pw VALUES ('job', pg_temp.settled_job('e1470000-0000-4000-8000-000000000004'));
SELECT pg_temp.as_nobody();
SELECT ok(pg_temp.earn('e1470000-0000-4000-8000-000000000004', 450000, 'key-147-earnings-2') > 0,
  'the provider is owed 4,500.00');
UPDATE public.profiles SET country_code = 'RW'
WHERE user_id = 'e1470000-0000-4000-8000-000000000004';
INSERT INTO public.payout_accounts (user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name, is_default,
                                    verified_at, created_at)
VALUES ('e1470000-0000-4000-8000-000000000004', 'RW', 'mobile_money', '\x04', '\x1474', 'MTN',
        'Test Provider Three', true, now(), now() - interval '2 days');
SELECT is(private.pay_out_settled_jobs(), 0, 'the hourly run does not send naira to a Rwandan wallet');
SELECT is((SELECT count(*)::int FROM public.payouts p WHERE p.request_id = pg_temp.id('job')), 0,
  'no payout is made');
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('job'))
          || ' ' || (SELECT o.payload ->> 'reason_key' FROM private.outbox o
                     WHERE o.event_type = 'payout.deferred'
                       AND o.aggregate_id = pg_temp.id('job')::text),
  'settlement_pending ERR_PAYOUT_ACCOUNT_NOT_FOUND', 'the job waits, and the record says for what');
SELECT is((SELECT count(*)::int FROM public.notifications n
           WHERE n.user_id = 'e1470000-0000-4000-8000-000000000004'
             AND n.title_key LIKE 'notification.payout.%'), 0, 'and nobody is alerted every hour');

-- They add a Nigerian account. New accounts are on hold for a day.
INSERT INTO public.remote_config (key, value, client_visible)
VALUES ('payouts.new_account_hold_hours', '24', false);
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name, verified_at)
VALUES ('e147a000-0000-4000-8000-000000000004', 'e1470000-0000-4000-8000-000000000004', 'NG', 'bank',
        '\x05', '\x1475', '058', 'Test Provider Three', now());
SELECT throws_ok($$SELECT pg_temp.payout_to('e1470000-0000-4000-8000-000000000004', 'NGN')$$,
  'P0001', 'ERR_PAYOUT_ACCOUNT_ON_HOLD', 'the payout waits for the new account''s hold');
SELECT throws_ok($$SELECT pg_temp.payout_to('e1470000-0000-4000-8000-000000000004', 'KES')$$,
  'P0001', 'ERR_PAYOUT_ACCOUNT_NOT_FOUND', 'which says nothing about a currency that account does not use');
UPDATE public.payout_accounts SET created_at = now() - interval '25 hours'
WHERE id = 'e147a000-0000-4000-8000-000000000004';
SELECT is(private.pay_out_settled_jobs(), 1, 'when the hold is over the next run pays');
SELECT is((SELECT p.payout_account_id FROM public.payouts p WHERE p.request_id = pg_temp.id('job')),
  'e147a000-0000-4000-8000-000000000004'::uuid, 'into the Nigerian account, not the default one');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'and the books balance');

SELECT * FROM finish();
ROLLBACK;
