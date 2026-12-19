-- Payouts stuck at the gateway (migration 20261219130000, ADR-0057). A payout the gateway has not
-- answered for 24 hours fails `health?scope=money` until finance has looked the transfer up and
-- recorded that it checked. Nothing here moves a payout or any money.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(35);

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
  ('5b100001-0000-4000-8000-000000000001', '2348000129001'),   -- customer
  ('5b100002-0000-4000-8000-000000000002', '2348000129002'),   -- provider, also a finance officer
  ('5b100003-0000-4000-8000-000000000003', '2348000129003'),   -- finance officer, Nigeria
  ('5b100004-0000-4000-8000-000000000004', '2348000129004'),   -- finance officer, Rwanda
  ('5b100005-0000-4000-8000-000000000005', '2348000129005'),   -- support agent, Nigeria
  ('5b100006-0000-4000-8000-000000000006', '2348000129006');   -- super admin
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('5b100001-0000-4000-8000-000000000001', '5b100002-0000-4000-8000-000000000002',
                  '5b100003-0000-4000-8000-000000000003', '5b100004-0000-4000-8000-000000000004',
                  '5b100005-0000-4000-8000-000000000005', '5b100006-0000-4000-8000-000000000006');
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = '5b100002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('5b100002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('5b100002-0000-4000-8000-000000000002', ARRAY['finance_officer']::public.admin_role[], NULL),
  ('5b100003-0000-4000-8000-000000000003', ARRAY['finance_officer']::public.admin_role[],
   ARRAY['NG']::char(2)[]),
  ('5b100004-0000-4000-8000-000000000004', ARRAY['finance_officer']::public.admin_role[],
   ARRAY['RW']::char(2)[]),
  ('5b100005-0000-4000-8000-000000000005', ARRAY['support_agent']::public.admin_role[],
   ARRAY['NG']::char(2)[]),
  ('5b100006-0000-4000-8000-000000000006', ARRAY['super_admin']::public.admin_role[], NULL);

INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name,
                                    is_default, verified_at)
VALUES ('5b10a000-0000-4000-8000-000000000001', '5b100002-0000-4000-8000-000000000002', 'NG',
        'bank', '\x01', '\x1291', '044', 'Test Provider', true, now());
-- The job the payouts settle.
INSERT INTO public.requests (id, customer_id, country_code, category_id, description, pickup_label,
                             currency)
VALUES ('5b10b000-0000-4000-8000-000000000001', '5b100001-0000-4000-8000-000000000001', 'NG',
        (SELECT id FROM public.service_categories WHERE active ORDER BY key LIMIT 1),
        'Collect a parcel', 'Yaba', 'NGN');

CREATE TEMP TABLE sp (name text PRIMARY KEY, id uuid);
GRANT ALL ON sp TO authenticated, anon, service_role;
CREATE TEMP TABLE chk (name text PRIMARY KEY, at timestamptz);
GRANT ALL ON chk TO authenticated;

-- A payout of 2,250.00 to the provider's bank, made p_hours ago and now in p_status. Once it has
-- left, it has our reference and the gateway's transfer id, `tr-<tag>`.
CREATE FUNCTION pg_temp.payout(p_tag text, p_status public.payout_status, p_hours integer)
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO public.payouts (beneficiary_id, payout_account_id, request_id, source_account,
                              amount_minor, currency, status, gateway, gateway_reference,
                              gateway_transfer_id, created_at, settled_at)
  VALUES ('5b100002-0000-4000-8000-000000000002', '5b10a000-0000-4000-8000-000000000001',
          '5b10b000-0000-4000-8000-000000000001', 'provider_earnings', 225000, 'NGN', p_status,
          CASE WHEN p_status <> 'requested' THEN 'flutterwave' END,
          CASE WHEN p_status <> 'requested' THEN 'suskii-payout-sp-' || p_tag END,
          CASE WHEN p_status <> 'requested' THEN 'tr-' || p_tag END,
          now() - make_interval(hours => p_hours),
          CASE WHEN p_status IN ('succeeded', 'reversed')
               THEN now() - make_interval(hours => p_hours) + interval '2 minutes' END)
  RETURNING id INTO v_id;
  INSERT INTO sp VALUES (p_tag, v_id);
  RETURN v_id;
END $fn$;

-- Stuck: the gateway has not answered for more than a day.
SELECT pg_temp.payout('pd', 'pending', 45);
SELECT pg_temp.payout('lr', 'pending', 40);
SELECT pg_temp.payout('rq', 'requested', 30);
SELECT pg_temp.payout('sb', 'submitted', 26);
-- Not stuck: a young transfer, and three the gateway has answered, however old.
SELECT pg_temp.payout('yg', 'pending', 2);
SELECT pg_temp.payout('ok', 'succeeded', 50);
SELECT pg_temp.payout('fl', 'failed', 50);
SELECT pg_temp.payout('rv', 'reversed', 50);
-- The worker asked the gateway about lr a minute ago and got no final answer.
UPDATE public.payouts SET last_reconciled_at = now() - interval '1 minute'
WHERE id = (SELECT id FROM sp WHERE name = 'lr');

-- ---------------------------------------------------------------------------------------------
-- 1. The alarm.
-- ---------------------------------------------------------------------------------------------
SELECT is(public.get_money_alarm() ->> 'status', 'fail', 'four stuck payouts fail the money alarm');
SELECT is((public.get_money_alarm() #> '{checks,stuck_payouts}') - 'oldest_hours',
  '{"status": "fail", "stuck": 4, "by_status": {"pending": 2, "requested": 1, "submitted": 1},
    "after_hours": 24}'::jsonb,
  'counted by status: not the young one, and never one the gateway has answered');
SELECT is((public.get_money_alarm() #>> '{checks,stuck_payouts,oldest_hours}')::int, 45,
  'and how long the oldest has waited');
SELECT is(public.get_money_alarm() #>> '{checks,stalled_paid_jobs,status}', 'ok',
  'beside the stalled paid jobs check, which has nothing to say here');
SELECT ok(EXISTS (SELECT 1 FROM private.stuck_payouts(24) s
                  WHERE s.payout_id = (SELECT id FROM sp WHERE name = 'lr')),
  'a payout the worker asked about a minute ago is still stuck: asking is not an answer');
SELECT ok(NOT EXISTS (SELECT 1 FROM sp
                      WHERE position(sp.id::text IN public.get_money_alarm()::text) > 0),
  'counts only: no payout is named');
SELECT is(has_function_privilege('authenticated', 'private.stuck_payouts(integer)', 'EXECUTE'),
  false, 'the list behind the alarm is not callable by an app');
SELECT is(has_function_privilege('anon', 'public.staff_stuck_payouts(integer)', 'EXECUTE')
          OR has_function_privilege('anon', 'public.staff_check_stuck_payout(text, uuid, text)',
                                    'EXECUTE'),
  false, 'and the console''s two functions need somebody signed in');

UPDATE public.remote_config SET value = '0' WHERE key = 'ops.stuck_payout_hours';
SELECT is(public.get_money_alarm() #>> '{checks,stuck_payouts,status}', 'skipped',
  'a threshold of 0 turns the check off');
SELECT is(public.get_money_alarm() ->> 'status', 'ok', 'and the alarm with it');
UPDATE public.remote_config SET value = '24' WHERE key = 'ops.stuck_payout_hours';

-- ---------------------------------------------------------------------------------------------
-- 2. Finance's list, inside the caller's countries.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.as_admin('5b100003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(s.payout_id ORDER BY s.stuck_since)
           FROM public.staff_stuck_payouts() s),
  ARRAY[(SELECT id FROM sp WHERE name = 'pd'), (SELECT id FROM sp WHERE name = 'lr'),
        (SELECT id FROM sp WHERE name = 'rq'), (SELECT id FROM sp WHERE name = 'sb')],
  'finance in Nigeria sees the four, longest-stuck first');
SELECT is((SELECT s.hours_stuck || ' ' || s.status || ' ' || s.gateway || ' '
                  || s.gateway_transfer_id || ' ' || s.amount_minor || ' ' || s.country_code
           FROM public.staff_stuck_payouts() s
           WHERE s.payout_id = (SELECT id FROM sp WHERE name = 'pd')),
  '45 pending flutterwave tr-pd 225000 NG',
  'with how long, where it stopped and the transfer to look up at the gateway');
RESET ROLE;

SELECT pg_temp.as_admin('5b100004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.staff_stuck_payouts()), 0,
  'finance in Rwanda sees none of Nigeria''s');
RESET ROLE;

SELECT pg_temp.as_admin('5b100006-0000-4000-8000-000000000006');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.staff_stuck_payouts()), 4, 'a super admin sees them all');
RESET ROLE;

SELECT pg_temp.as_admin('5b100005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.staff_stuck_payouts()$$, '42501', 'ERR_PERMISSION_DENIED',
  'support cannot list them: payouts are finance''s');
RESET ROLE;

-- Finance, signed in without the second factor.
SELECT pg_temp.as_user('5b100003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.staff_stuck_payouts()$$, '42501', 'ERR_PERMISSION_DENIED',
  'nor finance without a step-up session');
RESET ROLE;

SELECT pg_temp.as_user('5b100001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.staff_stuck_payouts()$$, '42501', 'ERR_PERMISSION_DENIED',
  'a customer cannot list them');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- 3. Checked: finance has looked the transfer up, and the clock restarts.
-- ---------------------------------------------------------------------------------------------
CREATE TEMP TABLE before_check AS
  SELECT (SELECT count(*) FROM ledger.entries) AS entries,
         (SELECT count(*) FROM private.outbox) AS events;

SELECT pg_temp.as_admin('5b100003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.staff_check_stuck_payout('key-stuckpay-chk-blank', %L, '  ')$$,
                        (SELECT id FROM sp WHERE name = 'pd')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a check says what the gateway said');
INSERT INTO chk VALUES ('pd', public.staff_check_stuck_payout('key-stuckpay-chk-pd01',
  (SELECT id FROM sp WHERE name = 'pd'),
  'Flutterwave dashboard: tr-pd still processing. Asked their support.'));
SELECT ok((SELECT at FROM chk WHERE name = 'pd') <= now(), 'finance records that it checked');
SELECT is(public.staff_check_stuck_payout('key-stuckpay-chk-pd01', (SELECT id FROM sp WHERE name = 'pd'),
            'Flutterwave dashboard: tr-pd still processing. Asked their support.'),
  (SELECT at FROM chk WHERE name = 'pd'), 'the same request answers the same');
SELECT is((SELECT array_agg(s.payout_id ORDER BY s.stuck_since)
           FROM public.staff_stuck_payouts() s),
  ARRAY[(SELECT id FROM sp WHERE name = 'lr'), (SELECT id FROM sp WHERE name = 'rq'),
        (SELECT id FROM sp WHERE name = 'sb')],
  'and the checked payout leaves the list');
SELECT throws_ok(format($$SELECT public.staff_check_stuck_payout('key-stuckpay-chk-ok01', %L, 'Looked')$$,
                        (SELECT id FROM sp WHERE name = 'ok')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'a payout the gateway has answered is not checked');
SELECT throws_ok(format($$SELECT public.staff_check_stuck_payout('key-stuckpay-chk-none', %L, 'Looked')$$,
                        '5b10ffff-0000-4000-8000-000000000000'),
  'P0001', 'ERR_PAYOUT_NOT_FOUND', 'nor one that does not exist');
RESET ROLE;

SELECT is((SELECT count(*)::int FROM private.stuck_payout_checks c
           WHERE c.payout_id = (SELECT id FROM sp WHERE name = 'pd')), 1,
  'and records it once');
SELECT is(public.get_money_alarm() #>> '{checks,stuck_payouts,stuck}', '3',
  'the alarm counts three');
SELECT is((SELECT p.status::text || ' ' || coalesce(p.settled_at::text, '-') || ' '
                  || coalesce(p.failure_reason_key, '-')
           FROM public.payouts p WHERE p.id = (SELECT id FROM sp WHERE name = 'pd')),
  'pending - -', 'a check never changes the payout');
SELECT is((SELECT count(*) FROM ledger.entries) || ' ' || (SELECT count(*) FROM private.outbox),
  (SELECT b.entries || ' ' || b.events FROM before_check b), 'and posts and emits nothing');
SELECT is((SELECT count(*)::int FROM audit.log a WHERE a.action = 'stuck_payout.checked'), 1,
  'the check is in the audit trail');
SELECT ok(NOT EXISTS (SELECT 1 FROM audit.log a WHERE a.action = 'stuck_payout.checked'
                        AND to_jsonb(a)::text LIKE '%Asked their support%'),
  'without the note, which stays in its own table');

SELECT pg_temp.as_admin('5b100004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.staff_check_stuck_payout('key-stuckpay-chk-rw01', %L, 'Looked')$$,
                        (SELECT id FROM sp WHERE name = 'rq')),
  'P0001', 'ERR_PAYOUT_NOT_FOUND', 'finance cannot reach a payout outside its countries');
RESET ROLE;

SELECT pg_temp.as_user('5b100002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.staff_check_stuck_payout('key-stuckpay-chk-pv01', %L, 'Looked')$$,
                        (SELECT id FROM sp WHERE name = 'rq')),
  '42501', 'ERR_PERMISSION_DENIED', 'the provider cannot check their own payout');
RESET ROLE;
-- The same provider, in the finance session their other role gives them.
SELECT pg_temp.as_admin('5b100002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.staff_check_stuck_payout('key-stuckpay-chk-pv02', %L, 'Looked')$$,
                        (SELECT id FROM sp WHERE name = 'rq')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor can a finance officer whose payout it is');
RESET ROLE;

SELECT pg_temp.as_user('5b100001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.staff_check_stuck_payout('key-stuckpay-chk-cu01', %L, 'Looked')$$,
                        (SELECT id FROM sp WHERE name = 'rq')),
  '42501', 'ERR_PERMISSION_DENIED', 'a customer cannot record a check');
RESET ROLE;

-- A day and an hour after the check, the gateway has still not answered.
UPDATE private.stuck_payout_checks SET created_at = now() - interval '25 hours'
WHERE payout_id = (SELECT id FROM sp WHERE name = 'pd');
SELECT is((SELECT floor(extract(epoch FROM now() - s.stuck_since) / 3600)::int || ' '
                  || (s.last_checked_at = now() - interval '25 hours')::text
           FROM private.stuck_payouts(24) s WHERE s.payout_id = (SELECT id FROM sp WHERE name = 'pd')),
  '25 true', 'a check restarts the clock rather than stopping it: a day later the payout is back');
SELECT is(public.get_money_alarm() #>> '{checks,stuck_payouts,stuck}', '4',
  'and the alarm counts it again');

SELECT * FROM finish();
ROLLBACK;
