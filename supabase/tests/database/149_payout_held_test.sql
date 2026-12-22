-- Fix round 2026-12-22: a payout refused for a reason of the platform's own is held for staff and
-- never sent again by itself (D1), and a job whose payout failed because of the provider's account
-- waits for that account to change (V10).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(74);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
-- A back-office session whose TOTP code was entered p_age ago.
CREATE FUNCTION pg_temp.as_admin(p_user text, p_age interval DEFAULT '0') RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now() - p_age)::bigint)))::text, true);
$fn$;
CREATE FUNCTION pg_temp.as_nobody() RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims', '', true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('e1490001-0000-4000-8000-000000000001', '2348000149001'),   -- customer
  ('e1490002-0000-4000-8000-000000000002', '2348000149002'),   -- provider, paid for jobs
  ('e1490003-0000-4000-8000-000000000003', '2348000149003'),   -- provider, withdrawing
  ('e1490004-0000-4000-8000-000000000004', '2348000149004'),   -- finance officer, Nigeria
  ('e1490005-0000-4000-8000-000000000005', '2348000149005'),   -- finance officer, Rwanda
  ('e1490006-0000-4000-8000-000000000006', '2348000149006'),   -- support agent
  ('e1490007-0000-4000-8000-000000000007', '2348000149007'),   -- provider and super admin
  ('e1490008-0000-4000-8000-000000000008', '2348000149008');   -- provider whose account is wrong
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id::text LIKE 'e149000%';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id IN ('e1490002-0000-4000-8000-000000000002', 'e1490003-0000-4000-8000-000000000003',
                  'e1490007-0000-4000-8000-000000000007', 'e1490008-0000-4000-8000-000000000008');
INSERT INTO public.provider_profiles (user_id)
SELECT p.user_id FROM public.profiles p
WHERE p.user_id::text LIKE 'e149000%' AND p.provider_verification = 'verified';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e1490004-0000-4000-8000-000000000004', ARRAY['finance_officer']::public.admin_role[],
   ARRAY['NG']::char(2)[]),
  ('e1490005-0000-4000-8000-000000000005', ARRAY['finance_officer']::public.admin_role[],
   ARRAY['RW']::char(2)[]),
  ('e1490006-0000-4000-8000-000000000006', ARRAY['support_agent']::public.admin_role[], NULL),
  ('e1490007-0000-4000-8000-000000000007', ARRAY['super_admin']::public.admin_role[], NULL);
-- Accounts checked long ago, with numbers the database can open.
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name,
                                    is_default, verified_at, created_at)
SELECT a.id, a.owner, 'NG', 'bank', private.seal('payout_account', a.number, a.id::text),
       private.blind_index('payout_account', a.number), '058', a.holder, true,
       now() - interval '59 days', now() - interval '60 days'
FROM (VALUES
  ('e149a000-0000-4000-8000-000000000002'::uuid, 'e1490002-0000-4000-8000-000000000002'::uuid,
   '0149000002', 'Test Provider One'),
  ('e149a000-0000-4000-8000-000000000003', 'e1490003-0000-4000-8000-000000000003',
   '0149000003', 'Test Provider Two'),
  ('e149a000-0000-4000-8000-000000000007', 'e1490007-0000-4000-8000-000000000007',
   '0149000007', 'Test Provider Three'),
  ('e149a000-0000-4000-8000-000000000008', 'e1490008-0000-4000-8000-000000000008',
   '0149000008', 'Test Provider Four')) a (id, owner, number, holder);
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.requests_per_hour', '50', false), ('limits.requests_per_day', '50', false);

CREATE TEMP TABLE po (name text PRIMARY KEY, id uuid);
GRANT ALL ON po TO authenticated, service_role;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT p.id FROM po p WHERE p.name = p_name;
$fn$;
CREATE FUNCTION pg_temp.earn(p_user text, p_amount bigint, p_key text) RETURNS bigint
LANGUAGE sql AS $fn$
  SELECT ledger.post('adjustment', 'NGN', p_key, jsonb_build_array(
    jsonb_build_object('owner_kind', 'user', 'owner_id', p_user,
                       'account_type', 'provider_earnings', 'amount_minor', -p_amount),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', p_amount)));
$fn$;

-- A job agreed at 10,000.00, paid by card, done, and recognised: it waits for the payout run.
CREATE FUNCTION pg_temp.settled_job(p_tag text, p_provider text) RETURNS void
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.as_user('e1490001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-149-request-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Take the parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-149-publish-' || p_tag);
  PERFORM pg_temp.as_user(p_provider);
  v_offer := public.create_offer('key-149-offer-' || p_tag, v_request, 1000000);
  PERFORM pg_temp.as_user('e1490001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-149-accept-' || p_tag, v_offer);
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-149-payment-' || p_tag, v_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-149-' || p_tag, NULL);
  IF private.capture_payment('flutterwave', 'suskii-149-' || p_tag, v_amount, 'NGN',
       private.apply_bps(v_amount, 140), 'ch-149-' || p_tag) <> 'held' THEN
    RAISE EXCEPTION 'payment % was not captured', p_tag;
  END IF;
  UPDATE public.requests SET status = 'confirmed' WHERE id = v_request;
  UPDATE public.jobs SET completed_at = now() - interval '31 days',
    confirmed_at = now() - interval '30 days' WHERE request_id = v_request;
  IF private.recognise_due_earnings() <> 1 THEN
    RAISE EXCEPTION 'job % was not recognised', p_tag;
  END IF;
  PERFORM pg_temp.as_nobody();
  INSERT INTO po VALUES (p_tag, v_request), (p_tag || '_pay', v_payment);
END $fn$;
-- The job's newest payout, by name. The clock stands still in here, so the older ones are put back.
CREATE FUNCTION pg_temp.name_payout(p_name text, p_job text) RETURNS uuid LANGUAGE plpgsql AS $fn$
BEGIN
  INSERT INTO po SELECT p_name, p.id FROM public.payouts p
  WHERE p.request_id = pg_temp.id(p_job) AND p.created_at = now()
    AND NOT EXISTS (SELECT 1 FROM po WHERE po.id = p.id);
  RETURN pg_temp.id(p_name);
END $fn$;
CREATE FUNCTION pg_temp.an_hour_later() RETURNS void LANGUAGE sql AS $fn$
  UPDATE public.payouts p SET created_at = p.created_at - interval '1 hour',
                              settled_at = p.settled_at - interval '1 hour'
  WHERE p.beneficiary_id::text LIKE 'e149000%';
$fn$;
-- The worker takes the payout's instruction, and is told no.
CREATE FUNCTION pg_temp.refused(p_name text, p_reason text, p_retry boolean DEFAULT true) RETURNS boolean
LANGUAGE plpgsql AS $fn$
DECLARE
  v_event bigint;
BEGIN
  SELECT c.id INTO v_event FROM public.gateway_claim_outbox(ARRAY['payout'], 500) c
  WHERE c.aggregate_id = pg_temp.id(p_name)::text AND c.event_type = 'payout.requested';
  IF v_event IS NULL THEN
    RAISE EXCEPTION 'nothing to send for %', p_name;
  END IF;
  RETURN public.gateway_fail_outbox(v_event, p_reason, p_retry);
END $fn$;
CREATE FUNCTION pg_temp.event(p_name text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT (o.dispatched_at IS NOT NULL)::text || ' ' || coalesce(o.last_error, '-')
  FROM private.outbox o
  WHERE o.aggregate_id = pg_temp.id(p_name)::text AND o.event_type = 'payout.requested';
$fn$;
CREATE FUNCTION pg_temp.told(p_user text, p_key text) RETURNS integer LANGUAGE sql STABLE AS $fn$
  SELECT count(*)::int FROM public.notifications n
  WHERE n.user_id::text = p_user AND n.title_key = 'notification.payout.' || p_key || '.title';
$fn$;
CREATE FUNCTION pg_temp.status(p_name text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT p.status::text FROM public.payouts p WHERE p.id = pg_temp.id(p_name);
$fn$;
CREATE FUNCTION pg_temp.payouts_of(p_job text) RETURNS integer LANGUAGE sql STABLE AS $fn$
  SELECT count(*)::int FROM public.payouts p WHERE p.request_id = pg_temp.id(p_job);
$fn$;

-- ---------------------------------------------------------------------------------------------
-- Which refusals hold a payout.
-- ---------------------------------------------------------------------------------------------
SELECT ok(private.payout_refusal_holds(r.key), r.key || ' is held for staff')
FROM (VALUES ('gateway_insufficient_balance'), ('gateway_not_enabled'), ('gateway_ip_not_allowed'),
             ('gateway_http_401'), ('gateway_http_401: a key that was changed')) r (key);
SELECT is((SELECT count(*)::int
           FROM (VALUES ('gateway_timeout'), ('gateway_unreachable'), ('gateway_http_502'),
                        ('gateway_http_429'), ('gateway_relay_unauthorised'), ('gateway_duplicate_reference'),
                        ('gateway_account_invalid'), ('transfer_refused'), ('transfer_failed'),
                        ('ERR_INTERNAL'), (NULL)) r (key)
           WHERE private.payout_refusal_holds(r.key) IS DISTINCT FROM false), 0,
  'and nothing else is: an unclear answer keeps its tries, a wrong account fails the payout');

-- ---------------------------------------------------------------------------------------------
-- D1. A job's payout, refused because the platform's balance is short.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.settled_job('job1', 'e1490002-0000-4000-8000-000000000002');
SELECT is(private.pay_out_settled_jobs(), 1, 'the hourly run makes one payout');
SELECT pg_temp.name_payout('p1', 'job1');
SELECT is((SELECT t.account_number FROM public.gateway_payout_target(pg_temp.id('p1')) t), '0149000002',
  'whose account the worker may open');
SELECT is(public.get_money_alarm() #>> '{checks,held_payouts,status}', 'ok', 'nothing is held yet');
SELECT is(pg_temp.refused('p1', 'gateway_insufficient_balance'), true, 'the gateway refuses the transfer');

SELECT is(pg_temp.status('p1') || ' ' || private.payout_is_held(pg_temp.id('p1'))::text, 'requested true',
  'the payout is held where it is');
SELECT is(pg_temp.event('p1'), 'true gateway_insufficient_balance',
  'its instruction is closed after one try, though the worker asked for another');
SELECT is((SELECT count(*)::int FROM public.gateway_claim_outbox(ARRAY['payout'], 500) c
           WHERE c.event_type = 'payout.requested'), 0, 'so no worker is given it again');
UPDATE private.outbox o SET dispatched_at = NULL, claimed_at = NULL, attempts = 0
WHERE o.aggregate_id = pg_temp.id('p1')::text AND o.event_type = 'payout.requested';
SELECT throws_ok($$SELECT * FROM public.gateway_payout_target(pg_temp.id('p1'))$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'and one that is given it by hand cannot open the account');
SELECT is(pg_temp.refused('p1', 'gateway_timeout'), true, 'whatever it answers then,');
SELECT is(pg_temp.event('p1'), 'true gateway_timeout', 'the instruction is closed again');
SELECT is(private.pay_out_settled_jobs(), 0, 'the next hourly run makes no second payout');
SELECT is(pg_temp.payouts_of('job1'), 1, 'for the job');
SELECT is(private.available_minor('e1490002-0000-4000-8000-000000000002', 'provider_earnings', 'NGN'),
  0::bigint, 'the amount stays set aside');

SELECT results_eq(
  $$SELECT e.payment_id, e.gateway, e.amount_minor, e.detail ->> 'reason', e.detail ->> 'payout_id',
           e.detail ->> 'request_id', e.detail ? 'why', e.resolved_at IS NULL
    FROM public.payment_exceptions e WHERE e.kind = 'payout_held'$$,
  $$SELECT pg_temp.id('job1_pay'), 'flutterwave', p.amount_minor, 'gateway_insufficient_balance',
           p.id::text, pg_temp.id('job1')::text, false, true
    FROM public.payouts p WHERE p.id = pg_temp.id('p1')$$,
  'finance has one open problem that names the payout, the job and the reason');
SELECT is(pg_temp.told('e1490002-0000-4000-8000-000000000002', 'delayed') || ' '
          || pg_temp.told('e1490002-0000-4000-8000-000000000002', 'failed'), '1 0',
  'the provider is told once that it is delayed, not that it failed');
SELECT results_eq(
  $$SELECT a ->> 'status', a #>> '{checks,held_payouts,status}', a #>> '{checks,held_payouts,held}',
           a #>> '{checks,held_payouts,by_reason,gateway_insufficient_balance}',
           a #>> '{checks,held_payouts,oldest_hours}'
    FROM public.get_money_alarm() a$$,
  $$VALUES ('fail', 'fail', '1', '1', '0')$$, 'and the money alarm fails at once');
UPDATE public.payouts SET created_at = now() - interval '3 days' WHERE id = pg_temp.id('p1');
SELECT is((SELECT count(*)::int FROM private.stuck_payouts(24)), 0,
  'the alarm for payouts the gateway has not answered does not count it a second time');

-- The gateway speaks about it again.
SELECT is(private.record_payout_result(pg_temp.id('p1'), 'failed', 'flutterwave', NULL, 0,
            'transfer_failed'), 'requested'::public.payout_status,
  'a failure that arrives later does not end a held payout');
SELECT is(pg_temp.told('e1490002-0000-4000-8000-000000000002', 'delayed') || ' '
          || pg_temp.told('e1490002-0000-4000-8000-000000000002', 'failed'), '1 0', 'or tell anybody anything');

-- Who may release it.
SELECT pg_temp.as_admin('e1490006-0000-4000-8000-000000000006');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.staff_release_payout('key-149-release-support', pg_temp.id('p1'), 'Topped up')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'a support agent may not');
RESET ROLE;
SELECT pg_temp.as_user('e1490002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.staff_release_payout('key-149-release-provider', pg_temp.id('p1'), 'Topped up')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'nor the provider');
RESET ROLE;
SELECT pg_temp.as_admin('e1490005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.staff_release_payout('key-149-release-rwanda-1', pg_temp.id('p1'), 'Topped up')$$,
  'P0001', 'ERR_PAYOUT_NOT_FOUND', 'an officer for another country is told what a wrong id is told');
SELECT throws_ok($$SELECT public.staff_release_payout('key-149-release-rwanda-2',
                     'e149ffff-0000-4000-8000-000000000001', 'Topped up')$$,
  'P0001', 'ERR_PAYOUT_NOT_FOUND', 'which is this');
RESET ROLE;
SELECT pg_temp.as_admin('e1490004-0000-4000-8000-000000000004', '20 minutes');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.staff_release_payout('key-149-release-old-code', pg_temp.id('p1'), 'Topped up')$$,
  'P0001', 'ERR_REAUTH_REQUIRED', 'the officer needs a fresh code');
RESET ROLE;
SELECT pg_temp.as_admin('e1490004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.staff_release_payout('key-149-release-no-note1', pg_temp.id('p1'), '  ok ')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'and has to say what they found');
SELECT is(public.staff_release_payout('key-149-release-0000001', pg_temp.id('p1'),
            'Not on Flutterwave. Balance topped up.'),
  'failed'::public.payout_status, 'then the held payout is ended');
SELECT is(public.staff_release_payout('key-149-release-0000001', pg_temp.id('p1'),
            'Not on Flutterwave. Balance topped up.'),
  'failed'::public.payout_status, 'the same request again gives the same answer');
SELECT throws_ok($$SELECT public.staff_release_payout('key-149-release-0000002', pg_temp.id('p1'), 'Again')$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'and a new one finds nothing held');
RESET ROLE;
SELECT pg_temp.as_nobody();
SELECT results_eq(
  $$SELECT p.failure_reason_key, h.ended_by::text, h.note, e.resolved_by::text, e.resolution
    FROM public.payouts p JOIN private.payout_holds h ON h.payout_id = p.id
    JOIN public.payment_exceptions e ON e.reference = 'payout:' || p.id AND e.kind = 'payout_held'
    WHERE p.id = pg_temp.id('p1')$$,
  $$VALUES ('gateway_insufficient_balance', 'e1490004-0000-4000-8000-000000000004',
            'Not on Flutterwave. Balance topped up.', 'e1490004-0000-4000-8000-000000000004',
            'Not on Flutterwave. Balance topped up.')$$,
  'the platform''s reason stays on the payout, and the problem is closed with the officer''s words');
SELECT results_eq(
  $$SELECT l.actor_id::text, l.after ->> 'reason_key', l.after::text LIKE '%topped%' FROM audit.log l
    WHERE l.action = 'payout.released' AND l.target_id = pg_temp.id('p1')::text$$,
  $$VALUES ('e1490004-0000-4000-8000-000000000004', 'gateway_insufficient_balance', false)$$,
  'the audit log says who, without the note');
SELECT is(pg_temp.told('e1490002-0000-4000-8000-000000000002', 'failed'), 0,
  'the provider is not told that anything failed');
SELECT is(public.get_money_alarm() #>> '{checks,held_payouts,status}', 'ok', 'and the alarm clears');

-- The next run makes a new payout, under a reference of its own.
SELECT pg_temp.an_hour_later();
SELECT is(private.pay_out_settled_jobs(), 1, 'the next hourly run pays the job again');
SELECT isnt(pg_temp.name_payout('p1b', 'job1'), pg_temp.id('p1'), 'with a new payout');
SELECT is(pg_temp.refused('p1b', 'gateway_http_401: a key that was changed', false), true,
  'which is refused for the platform''s key');
SELECT is((SELECT h.reason_key FROM private.payout_holds h WHERE h.payout_id = pg_temp.id('p1b')),
  'gateway_http_401', 'and held, with the reason alone');
SELECT is(pg_temp.told('e1490002-0000-4000-8000-000000000002', 'delayed'), 1,
  'the provider is not told a second time about the same job');
-- An earlier try had reached the gateway after all.
SELECT is(private.record_payout_result(pg_temp.id('p1b'), 'succeeded', 'flutterwave',
            'suskii-payout-' || pg_temp.id('p1b'), 5000, NULL), 'succeeded'::public.payout_status,
  'the gateway says the held payout was paid');
SELECT results_eq(
  $$SELECT private.payout_is_held(pg_temp.id('p1b')), e.resolved_at IS NOT NULL, e.resolved_by IS NULL,
           (SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('job1'))
    FROM public.payment_exceptions e WHERE e.reference = 'payout:' || pg_temp.id('p1b')$$,
  $$VALUES (false, true, true, 'settled')$$, 'so nothing is held any more and the job is settled');
SELECT pg_temp.as_admin('e1490004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.staff_release_payout('key-149-release-0000003', pg_temp.id('p1b'), 'Too late')$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'and nobody can release it into a second payment');
RESET ROLE;
SELECT pg_temp.as_nobody();
SELECT throws_ok($$SELECT * FROM public.gateway_payout_target(pg_temp.id('p1b'))$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'nor is its account opened again');

-- Nobody releases a payout of their own.
SELECT ok(pg_temp.earn('e1490007-0000-4000-8000-000000000007', 500000, 'key-149-earnings-7') > 0,
  'a provider who is also a super admin');
SELECT pg_temp.as_user('e1490007-0000-4000-8000-000000000007');
SET LOCAL ROLE authenticated;
SELECT public.request_withdrawal('key-149-withdraw-own-01', 'provider_earnings', 500000,
  'e149a000-0000-4000-8000-000000000007');
RESET ROLE;
INSERT INTO po SELECT 'own', p.id FROM public.payouts p
WHERE p.beneficiary_id = 'e1490007-0000-4000-8000-000000000007';
SELECT pg_temp.as_nobody();
SELECT is(pg_temp.refused('own', 'gateway_ip_not_allowed'), true, 'has a withdrawal held');
SELECT pg_temp.as_admin('e1490007-0000-4000-8000-000000000007');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.staff_release_payout('key-149-release-own-001', pg_temp.id('own'), 'Mine')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'and cannot release it');
RESET ROLE;
SELECT pg_temp.as_nobody();
DELETE FROM private.payout_holds WHERE payout_id = pg_temp.id('own');   -- out of the way of the counts

-- ---------------------------------------------------------------------------------------------
-- D1. A withdrawal follows the same rule.
-- ---------------------------------------------------------------------------------------------
SELECT ok(pg_temp.earn('e1490003-0000-4000-8000-000000000003', 1500000, 'key-149-earnings-3') > 0,
  'another provider has 15,000.00');
SELECT pg_temp.as_user('e1490003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT public.request_withdrawal('key-149-withdraw-00001', 'provider_earnings', 1000000,
  'e149a000-0000-4000-8000-000000000003');
RESET ROLE;
SELECT pg_temp.as_nobody();
INSERT INTO po SELECT 'wd', w.id FROM public.withdrawals w
WHERE w.user_id = 'e1490003-0000-4000-8000-000000000003';
INSERT INTO po SELECT 'w1', p.id FROM public.payouts p WHERE p.withdrawal_id = pg_temp.id('wd');
SELECT pg_temp.refused('w1', 'gateway_not_enabled');
SELECT is((SELECT w.status::text FROM public.withdrawals w WHERE w.id = pg_temp.id('wd'))
          || ' ' || private.dispatch_approved_withdrawals()::text, 'processing 0',
  'a refused withdrawal waits, and the five-minute run makes no second payout');
SELECT is(private.release_held_payout(pg_temp.id('w1'), NULL, 'Transfers switched on.'),
  'failed'::public.payout_status, 'the database owner releases it');
INSERT INTO po SELECT 'w2', p.id FROM public.payouts p
WHERE p.withdrawal_id = pg_temp.id('wd') AND p.status = 'requested';
SELECT ok(pg_temp.id('w2') IS NOT NULL
          AND (SELECT w.status FROM public.withdrawals w WHERE w.id = pg_temp.id('wd')) = 'processing',
  'and the withdrawal goes out again by itself, as a new payout');
SELECT is(private.available_minor('e1490003-0000-4000-8000-000000000003', 'provider_earnings', 'NGN'),
  500000::bigint, 'its amount set aside once, not twice');
SELECT pg_temp.refused('w2', 'gateway_not_enabled');
-- Their balance falls while it is held.
SELECT pg_temp.earn('e1490003-0000-4000-8000-000000000003', -800000, 'key-149-taken-back-3');
SELECT is(private.release_held_payout(pg_temp.id('w2'), NULL, 'Transfers switched on.'),
  'failed'::public.payout_status, 'released when the balance no longer covers it');
SELECT is((SELECT w.status::text || ' ' || count(p.id) FROM public.withdrawals w
           JOIN public.payouts p ON p.withdrawal_id = w.id WHERE w.id = pg_temp.id('wd') GROUP BY w.status)
          || ' ' || pg_temp.told('e1490003-0000-4000-8000-000000000003', 'failed'), 'failed 2 1',
  'the withdrawal ends, no payout follows, and the provider is told');
SELECT pg_temp.as_user('e1490003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT public.request_withdrawal('key-149-withdraw-00002', 'provider_earnings', 600000,
  'e149a000-0000-4000-8000-000000000003');
RESET ROLE;
SELECT pg_temp.as_nobody();
INSERT INTO po SELECT 'w3', p.id FROM public.payouts p
WHERE p.beneficiary_id = 'e1490003-0000-4000-8000-000000000003' AND p.status = 'requested';
SELECT pg_temp.refused('w3', 'gateway_not_enabled');
SELECT private.release_held_payout(pg_temp.id('w3'), NULL, 'Cannot be fixed this week.', false);
SELECT is((SELECT count(*)::int FROM public.payouts p
           WHERE p.beneficiary_id = 'e1490003-0000-4000-8000-000000000003' AND p.status = 'requested')
          || ' ' || private.available_minor('e1490003-0000-4000-8000-000000000003', 'provider_earnings', 'NGN'),
  '0 700000', 'or the amount is given back instead, for the provider to ask again');

-- ---------------------------------------------------------------------------------------------
-- D1. A transfer the gateway took, and failed later because the platform's balance was short.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.settled_job('job2', 'e1490002-0000-4000-8000-000000000002');
SELECT private.pay_out_settled_jobs();
SELECT pg_temp.name_payout('p2', 'job2');
SELECT private.record_payout_result(pg_temp.id('p2'), 'pending', 'flutterwave',
  'suskii-payout-' || pg_temp.id('p2'));
SELECT is(private.record_payout_result(pg_temp.id('p2'), 'failed', 'flutterwave', NULL, 0,
            'gateway_insufficient_balance'), 'pending'::public.payout_status,
  'a transfer that failed for the platform''s balance is held too');
SELECT is((SELECT e.detail ->> 'why' FROM public.payment_exceptions e
           WHERE e.reference = 'payout:' || pg_temp.id('p2')),
  'The gateway took the transfer and refused it later.', 'and finance is told how far it got');
SELECT is(private.pay_out_settled_jobs(), 0, 'no run makes another');
SELECT private.release_held_payout(pg_temp.id('p2'), NULL, 'Failed on Flutterwave. Topped up.');

-- ---------------------------------------------------------------------------------------------
-- V10. The provider's account is wrong.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.settled_job('bad1', 'e1490008-0000-4000-8000-000000000008');
SELECT pg_temp.settled_job('bad2', 'e1490008-0000-4000-8000-000000000008');
SELECT pg_temp.an_hour_later();
SELECT private.pay_out_settled_jobs();
SELECT pg_temp.name_payout('b1', 'bad1');
SELECT private.record_payout_result(pg_temp.id('b1'), 'failed', 'flutterwave', NULL, 0,
  'gateway_account_invalid');
SELECT is(pg_temp.status('b1') || ' ' || pg_temp.event('b1'), 'failed true gateway_account_invalid',
  'a refusal about the account ends the payout, and its waiting instruction with it');
SELECT pg_temp.name_payout('b2', 'bad2');
SELECT private.record_payout_result(pg_temp.id('b2'), 'failed', 'flutterwave', NULL, 0,
  'gateway_account_invalid');
SELECT is(pg_temp.told('e1490008-0000-4000-8000-000000000008', 'failed'), 1,
  'the provider is told of the account once, not once for every job');
SELECT pg_temp.an_hour_later();
SELECT private.pay_out_settled_jobs();
SELECT is(pg_temp.payouts_of('bad1') || ' ' || pg_temp.payouts_of('bad2'), '1 1',
  'and the hourly run does not try the same account again');
SELECT ok(private.available_minor('e1490008-0000-4000-8000-000000000008', 'provider_earnings', 'NGN') > 0,
  'the money stays theirs to withdraw');
-- Any other failure is not about the account: the next run tries again.
UPDATE public.payouts SET failure_reason_key = 'gateway_amount_limit' WHERE id = pg_temp.id('b2');
SELECT private.pay_out_settled_jobs();
SELECT is(pg_temp.payouts_of('bad1') || ' ' || pg_temp.payouts_of('bad2'), '1 2',
  'a payout that failed for something else is made again');
SELECT pg_temp.name_payout('b2b', 'bad2');
SELECT private.record_payout_result(pg_temp.id('b2b'), 'succeeded', 'flutterwave', 'suskii-149-b2b');
-- The provider changes the account.
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name, verified_at,
                                    created_at)
VALUES ('e149a000-0000-4000-8000-000000000018', 'e1490008-0000-4000-8000-000000000008', 'NG', 'bank',
        '\x01', '\x1498', '044', 'Test Provider Four', now(), now() - interval '2 days');
SELECT pg_temp.an_hour_later();
SELECT private.pay_out_settled_jobs();
SELECT is(pg_temp.payouts_of('bad1'), 1, 'a second account that is not the default changes nothing');
UPDATE public.payout_accounts SET is_default = false WHERE id = 'e149a000-0000-4000-8000-000000000008';
UPDATE public.payout_accounts SET is_default = true WHERE id = 'e149a000-0000-4000-8000-000000000018';
SELECT private.pay_out_settled_jobs();
SELECT is((SELECT p.payout_account_id FROM public.payouts p WHERE p.id = pg_temp.name_payout('b1b', 'bad1')),
  'e149a000-0000-4000-8000-000000000018'::uuid, 'the one they now choose is paid at the next run');
SELECT private.record_payout_result(pg_temp.id('b1b'), 'failed', 'flutterwave', NULL, 0, 'transfer_failed');
SELECT is(pg_temp.told('e1490008-0000-4000-8000-000000000008', 'failed'), 2,
  'a failure of the new account is news, so they are told');
SELECT pg_temp.an_hour_later();
UPDATE public.payout_accounts SET verified_at = now() WHERE id = 'e149a000-0000-4000-8000-000000000018';
SELECT private.pay_out_settled_jobs();
SELECT is(pg_temp.payouts_of('bad1'), 3, 'and an account checked again is tried again');
SELECT pg_temp.name_payout('b1c', 'bad1');
SELECT private.record_payout_result(pg_temp.id('b1c'), 'failed', 'flutterwave', NULL, 0, 'transfer_refused');
UPDATE public.payout_accounts SET verified_at = now() - interval '3 days'
WHERE id = 'e149a000-0000-4000-8000-000000000018';
SELECT pg_temp.earn('e1490008-0000-4000-8000-000000000008',
  -private.available_minor('e1490008-0000-4000-8000-000000000008', 'provider_earnings', 'NGN'),
  'key-149-withdrawn-8');
SELECT private.pay_out_settled_jobs();
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('bad1'))
          || ' ' || pg_temp.payouts_of('bad1'), 'settled 3',
  'a job that waits is still settled once the provider has taken the money another way');

-- ---------------------------------------------------------------------------------------------
-- An instruction that is closed stays closed.
-- ---------------------------------------------------------------------------------------------
SELECT is((SELECT private.fail_outbox(o.id, 'late_answer', true)::text || ' ' ||
                  (SELECT (n.dispatched_at IS NOT NULL)::text FROM private.outbox n WHERE n.id = o.id)
           FROM private.outbox o WHERE o.aggregate_id = pg_temp.id('b1c')::text
             AND o.event_type = 'payout.requested'), 'true true',
  'a worker that answers late does not open it again');
SELECT is((SELECT count(*)::int FROM public.gateway_claim_outbox(ARRAY['payout'], 500) c
           JOIN public.payouts p ON p.id::text = c.aggregate_id
           WHERE c.event_type = 'payout.requested' AND p.status <> 'requested'), 0,
  'and no finished payout is left to send');

SELECT ok(NOT has_function_privilege('anon', 'public.staff_release_payout(text, uuid, text)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated',
                'private.release_held_payout(uuid, uuid, text, boolean)', 'EXECUTE')
          AND NOT has_table_privilege('authenticated', 'private.payout_holds', 'SELECT')
          AND NOT has_table_privilege('anon', 'private.payout_holds', 'SELECT'),
  'the holds are private, and only signed-in staff reach the release');

SELECT * FROM finish();
ROLLBACK;
