-- D16 (fix round 2026-12-22): a payout waits for its money instead of being refused. Waiting uses no
-- try and makes no second payout; only what was never sent may wait or be ended; what was asked when
-- the payout was made is asked again before it goes; the provider is told once; and the alarms.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(87);

\set p1 '\'e14c0002-0000-4000-8000-000000000002\''
\set p2 '\'e14c0003-0000-4000-8000-000000000003\''
\set p3 '\'e14c0005-0000-4000-8000-000000000005\''

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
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
  ('e14c0001-0000-4000-8000-000000000001', '2348000149601'),   -- customer
  (:p1, '2348000149602'),   -- provider, paid for jobs
  (:p2, '2348000149603'),   -- provider, withdrawing
  ('e14c0004-0000-4000-8000-000000000004', '2348000149604'),   -- finance officer, Nigeria
  (:p3, '2348000149605');   -- provider who changes the account
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id::text LIKE 'e14c000%';
UPDATE public.profiles SET provider_verification = 'verified' WHERE user_id IN (:p1, :p2, :p3);
INSERT INTO public.provider_profiles (user_id) VALUES (:p1), (:p2), (:p3);
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e14c0004-0000-4000-8000-000000000004', ARRAY['finance_officer']::public.admin_role[],
   ARRAY['NG']::char(2)[]);
-- Accounts checked long ago, with numbers the database can open. The third provider has three.
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name,
                                    is_default, verified_at, created_at)
SELECT a.id, a.owner, 'NG', 'bank', private.seal('payout_account', a.number, a.id::text),
       private.blind_index('payout_account', a.number), '058', 'Test Provider', a.main,
       now() - interval '59 days', now() - interval '60 days' + a.nth * interval '1 hour'
FROM (VALUES
  ('e14ca000-0000-4000-8000-000000000002'::uuid, :p1::uuid, '0149600002', true, 0),
  ('e14ca000-0000-4000-8000-000000000003', :p2, '0149600003', true, 0),
  ('e14ca000-0000-4000-8000-000000000051', :p3, '0149600051', true, 0),
  ('e14ca000-0000-4000-8000-000000000052', :p3, '0149600052', false, 1),
  ('e14ca000-0000-4000-8000-000000000053', :p3, '0149600053', false, 2)) a (id, owner, number, main, nth);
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
CREATE FUNCTION pg_temp.owed(p_user text) RETURNS bigint LANGUAGE sql STABLE AS $fn$
  SELECT private.available_minor(p_user::uuid, 'provider_earnings', 'NGN');
$fn$;

-- A job agreed at 10,000.00, paid by card, done and recognised, and its payout made by the hourly run.
CREATE FUNCTION pg_temp.paid_out(p_tag text, p_provider text) RETURNS void
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.as_user('e14c0001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-149w-request-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Take the parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-149w-publish-' || p_tag);
  PERFORM pg_temp.as_user(p_provider);
  v_offer := public.create_offer('key-149w-offer-' || p_tag, v_request, 1000000);
  PERFORM pg_temp.as_user('e14c0001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-149w-accept-' || p_tag, v_offer);
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-149w-payment-' || p_tag, v_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-149w-' || p_tag, NULL);
  IF private.capture_payment('flutterwave', 'suskii-149w-' || p_tag, v_amount, 'NGN',
       private.apply_bps(v_amount, 140), 'ch-149w-' || p_tag) <> 'held' THEN
    RAISE EXCEPTION 'payment % was not captured', p_tag;
  END IF;
  UPDATE public.requests SET status = 'confirmed' WHERE id = v_request;
  UPDATE public.jobs SET completed_at = now() - interval '31 days',
    confirmed_at = now() - interval '30 days' WHERE request_id = v_request;
  IF private.recognise_due_earnings() <> 1 OR private.pay_out_settled_jobs() <> 1 THEN
    RAISE EXCEPTION 'job % was not paid out', p_tag;
  END IF;
  PERFORM pg_temp.as_nobody();
  INSERT INTO po VALUES (p_tag, v_request), (p_tag || '_pay', v_payment);
  INSERT INTO po SELECT 'p_' || p_tag, p.id FROM public.payouts p WHERE p.request_id = v_request;
END $fn$;
-- The next hourly run, and the payout it makes for the job. The clock stands still in here, so the
-- payouts there were are put back an hour.
CREATE FUNCTION pg_temp.next_run(p_name text, p_job text) RETURNS integer LANGUAGE plpgsql AS $fn$
DECLARE
  v_made integer;
BEGIN
  UPDATE public.payouts p SET created_at = p.created_at - interval '1 hour',
    settled_at = p.settled_at - interval '1 hour' WHERE p.request_id = pg_temp.id(p_job);
  v_made := private.pay_out_settled_jobs();
  INSERT INTO po SELECT p_name, p.id FROM public.payouts p
  WHERE p.request_id = pg_temp.id(p_job) AND NOT EXISTS (SELECT 1 FROM po WHERE po.id = p.id);
  RETURN v_made;
END $fn$;

-- The worker is given the payout's instruction: its id, or nothing.
CREATE FUNCTION pg_temp.take(p_name text) RETURNS bigint LANGUAGE sql AS $fn$
  SELECT c.id FROM public.gateway_claim_outbox(ARRAY['payout'], 500) c
  WHERE c.aggregate_id = pg_temp.id(p_name)::text AND c.event_type = 'payout.requested';
$fn$;
-- It finds too little in the balance.
CREATE FUNCTION pg_temp.put_off(p_name text) RETURNS boolean LANGUAGE sql AS $fn$
  SELECT public.gateway_defer_outbox(pg_temp.take(p_name), 'waiting_for_balance', 15);
$fn$;
-- A quarter of an hour later.
CREATE FUNCTION pg_temp.due(p_name text) RETURNS void LANGUAGE sql AS $fn$
  UPDATE private.outbox o SET not_before = now() - interval '1 minute'
  WHERE o.aggregate_id = pg_temp.id(p_name)::text AND o.event_type = 'payout.requested';
$fn$;
-- The worker that has it was cut off six minutes ago.
CREATE FUNCTION pg_temp.cut_off(p_name text) RETURNS void LANGUAGE sql AS $fn$
  UPDATE private.outbox o SET claimed_at = now() - interval '6 minutes'
  WHERE o.aggregate_id = pg_temp.id(p_name)::text AND o.event_type = 'payout.requested';
$fn$;
CREATE FUNCTION pg_temp.answer(p_name text, p_reason text) RETURNS boolean LANGUAGE sql AS $fn$
  SELECT public.gateway_fail_outbox(o.id, p_reason, true) FROM private.outbox o
  WHERE o.aggregate_id = pg_temp.id(p_name)::text AND o.event_type = 'payout.requested';
$fn$;
CREATE FUNCTION pg_temp.older(p_name text, p_by interval) RETURNS void LANGUAGE sql AS $fn$
  UPDATE public.payouts p SET created_at = p.created_at - p_by WHERE p.id = pg_temp.id(p_name);
  UPDATE private.outbox o SET created_at = o.created_at - p_by
  WHERE o.aggregate_id = pg_temp.id(p_name)::text AND o.event_type = 'payout.requested';
$fn$;
CREATE FUNCTION pg_temp.event(p_name text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT concat_ws(' ', CASE WHEN o.dispatched_at IS NULL THEN 'open' ELSE 'closed' END,
                   CASE WHEN o.claimed_at IS NOT NULL THEN 'taken' END, o.attempts, o.last_error)
  FROM private.outbox o
  WHERE o.aggregate_id = pg_temp.id(p_name)::text AND o.event_type = 'payout.requested';
$fn$;
CREATE FUNCTION pg_temp.payout(p_name text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT concat_ws(' ', p.status, p.failure_reason_key,
                   CASE WHEN private.payout_is_held(p.id) THEN 'held' END)
  FROM public.payouts p WHERE p.id = pg_temp.id(p_name);
$fn$;
CREATE FUNCTION pg_temp.told(p_user text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT count(*) FILTER (WHERE n.title_key = 'notification.payout.delayed.title') || ' delayed, '
         || count(*) FILTER (WHERE n.title_key LIKE 'notification.payout.failed.title'
                                OR n.title_key LIKE 'notification.withdrawal.rejected.title') || ' failed'
  FROM public.notifications n WHERE n.user_id::text = p_user;
$fn$;
CREATE FUNCTION pg_temp.waiting() RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT concat_ws(' ', c ->> 'status', c ->> 'waiting', c ->> 'sum_minor', c ->> 'oldest_hours')
  FROM (SELECT public.get_money_alarm() #> '{checks,payouts_waiting_for_balance}' AS c) a;
$fn$;
CREATE FUNCTION pg_temp.number(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT t.account_number FROM public.gateway_payout_target(pg_temp.id(p_name)) t;
$fn$;
CREATE FUNCTION pg_temp.review(p_tag text) RETURNS void LANGUAGE sql AS $fn$
  SELECT private.open_payment_exception(pg_temp.id(p_tag || '_pay'), 'flutterwave', 'suskii-149w-' || p_tag,
    'chargeback_needs_review', 1000000, 'NGN', jsonb_build_object('request_id', pg_temp.id(p_tag)));
$fn$;

-- ---------------------------------------------------------------------------------------------
-- Waiting: no try, no second payout, and the alarm.
-- ---------------------------------------------------------------------------------------------
SELECT is(pg_temp.waiting(), 'ok 0 {}', 'nothing waits');
SELECT pg_temp.paid_out('job1', :p1);
SELECT is(pg_temp.put_off('p_job1'), true, 'the balance is too low, so the worker puts the payout off');
SELECT is(pg_temp.event('p_job1'), 'open 0 waiting_for_balance', 'which uses up no try');
SELECT is((SELECT o.not_before FROM private.outbox o WHERE o.aggregate_id = pg_temp.id('p_job1')::text),
  now() + interval '15 minutes', 'and it comes back in a quarter of an hour,');
SELECT is(pg_temp.take('p_job1'), NULL, 'not before');
SELECT is(private.pay_out_settled_jobs() || ' ' || pg_temp.payout('p_job1') || ' ' || pg_temp.owed(:p1),
  '0 requested 0', 'the hourly run makes no second payout, and the amount stays set aside');
SELECT is(pg_temp.waiting(), (SELECT format('warn 1 {"NGN": %s} 0', p.amount_minor) FROM public.payouts p
                              WHERE p.id = pg_temp.id('p_job1')),
  'the money alarm warns from the first one, with the sum in its currency');
SELECT is(pg_temp.told(:p1), '0 delayed, 0 failed', 'the provider is not told yet');

SELECT pg_temp.older('p_job1', '23 hours');
SELECT pg_temp.due('p_job1');
SELECT is(pg_temp.put_off('p_job1'), true, 'it is asked for again and again');
SELECT is(pg_temp.event('p_job1') || ', ' || pg_temp.told(:p1) || ', ' || split_part(pg_temp.waiting(), ' ', 1),
  'open 0 waiting_for_balance, 0 delayed, 0 failed, warn', 'and for a day nothing else happens');
SELECT pg_temp.older('p_job1', '1 hour');
SELECT is((SELECT concat_ws(' ', a ->> 'status', a #>> '{checks,payouts_waiting_for_balance,status}',
                            a #>> '{checks,payouts_waiting_for_balance,oldest_hours}',
                            a #>> '{checks,payouts_waiting_for_balance,after_hours}')
           FROM public.get_money_alarm() a), 'fail fail 24 24', 'after 24 hours the money alarm fails');
SELECT pg_temp.due('p_job1');
SELECT pg_temp.put_off('p_job1');
SELECT is(pg_temp.told(:p1), '1 delayed, 0 failed', 'and at the next try the provider is told that it is delayed');
SELECT results_eq(
  $$SELECT n.kind::text, n.body_key, n.deep_link, n.params ->> 'payout_id', (n.params ->> 'amount_minor')::bigint,
           n.params ->> 'currency' FROM public.notifications n
    WHERE n.title_key = 'notification.payout.delayed.title'$$,
  $$SELECT 'system', 'notification.payout.delayed.body', '/earnings', p.id::text, p.amount_minor, 'NGN'
    FROM public.payouts p WHERE p.id = pg_temp.id('p_job1')$$, 'in the words of a held payout');
SELECT pg_temp.due('p_job1');
SELECT pg_temp.put_off('p_job1');
SELECT is(pg_temp.told(:p1), '1 delayed, 0 failed', 'once');
SELECT pg_temp.older('p_job1', '2 days');
SELECT is((SELECT count(*)::int FROM private.stuck_payouts(24)), 0,
  'the alarm for payouts the gateway has not answered does not count it a second time');
-- What a deploy asks for. Nothing else is undelivered, and ops has set how old an instruction may get.
UPDATE private.outbox o SET dispatched_at = now()
WHERE o.dispatched_at IS NULL AND o.aggregate_id <> pg_temp.id('p_job1')::text;
INSERT INTO public.remote_config (key, value, client_visible) VALUES ('ops.outbox_max_age_seconds', '300', false)
ON CONFLICT (key, country_code) DO UPDATE SET value = excluded.value;
SELECT is(private.health_snapshot() #> '{checks,outbox}', '{"status": "ok", "pending": 1, "oldest_age_seconds": 0}',
  'nor does the default health check grow old with it, after three days');

-- The money has arrived, three days later.
SELECT pg_temp.due('p_job1');
SELECT ok(pg_temp.take('p_job1') IS NOT NULL, 'the worker is given it once more');
SELECT is(pg_temp.number('p_job1'), '0149600002', 'and may open the account');
SELECT is(pg_temp.event('p_job1') || ', ' || pg_temp.waiting(), 'open taken 1 account_opened, ok 0 {}',
  'which is written down first: from here on it may have been sent, so it does not wait any more');
SELECT private.record_payout_result(pg_temp.id('p_job1'), 'pending', 'flutterwave',
  'suskii-payout-' || pg_temp.id('p_job1'));
SELECT private.complete_outbox(o.id) FROM private.outbox o
WHERE o.aggregate_id = pg_temp.id('p_job1')::text AND o.event_type = 'payout.requested';
SELECT is(split_part(pg_temp.waiting(), ' ', 1) || ' ' || (SELECT count(*) FROM private.stuck_payouts(24)), 'ok 0',
  'sent, it does not wait any more, and it is not late yet although it was made three days ago');
UPDATE private.outbox o SET not_before = now() - interval '25 hours'
WHERE o.aggregate_id = pg_temp.id('p_job1')::text AND o.event_type = 'payout.requested';
SELECT results_eq($$SELECT s.payout_id, s.stuck_since FROM private.stuck_payouts(24) s$$,
  $$SELECT pg_temp.id('p_job1'), now() - interval '25 hours'$$, 'it is once the gateway has been silent for a day');
SELECT private.record_payout_result(pg_temp.id('p_job1'), 'succeeded', 'flutterwave', NULL, 5000);
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('job1')), 'settled', 'and it is paid');

-- Another number of hours.
INSERT INTO public.remote_config (key, value, client_visible) VALUES ('payout_balance_wait_alarm_hours', '0', false);
SELECT pg_temp.paid_out('job2', :p1);
SELECT pg_temp.put_off('p_job2');
SELECT is(split_part(pg_temp.waiting(), ' ', 1) || ', ' || pg_temp.told(:p1), 'fail, 2 delayed, 0 failed',
  'with 0 hours the alarm fails and the provider is told at once, once more for another job');
DELETE FROM public.remote_config WHERE key = 'payout_balance_wait_alarm_hours';
SELECT is(split_part(pg_temp.waiting(), ' ', 1), 'warn', 'without the row it is 24 again');

-- ---------------------------------------------------------------------------------------------
-- Only a payout that was never sent may wait.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.due('p_job2');
SELECT public.gateway_fail_outbox(pg_temp.take('p_job2'), 'gateway_timeout', true);
SELECT is(pg_temp.event('p_job2') || ', ' || split_part(pg_temp.waiting(), ' ', 1), 'open 1 gateway_timeout, ok',
  'one that was sent and had no answer does not wait');
SELECT is(private.hold_waiting_payout(pg_temp.id('p_job2')), false, 'nobody can end it as one that was never sent');
SELECT throws_ok($$SELECT pg_temp.put_off('p_job2')$$, 'P0001', 'ERR_ILLEGAL_TRANSITION',
  'and at its second try it cannot be put off, however low the balance');
SELECT ok(pg_temp.take('p_job2') IS NOT NULL, 'the worker has it for the second time');
SELECT pg_temp.review('job2');
SELECT is(pg_temp.number('p_job2'), '0149600002',
  'and is not stopped: the first try may have gone through, and the same reference cannot be paid twice');
UPDATE public.payment_exceptions SET resolved_at = now(), resolution = 'Won' WHERE payment_id = pg_temp.id('job2_pay');
SELECT private.record_payout_result(pg_temp.id('p_job2'), 'succeeded', 'flutterwave', 'suskii-149w-2', 0);

-- A worker that died after it had the account, and somebody who sets the tries back by hand.
SELECT pg_temp.paid_out('job8', :p1);
SELECT pg_temp.put_off('p_job8');
SELECT pg_temp.due('p_job8');
SELECT pg_temp.take('p_job8');
SELECT pg_temp.number('p_job8');
UPDATE private.outbox o SET attempts = 0, claimed_at = NULL
WHERE o.aggregate_id = pg_temp.id('p_job8')::text AND o.event_type = 'payout.requested';
SELECT is(private.hold_waiting_payout(pg_temp.id('p_job8')) || ' ' || pg_temp.payout('p_job8'), 'false requested',
  'once its account was given out a payout is not ended as one that was never sent, whatever the count of tries says');
SELECT throws_ok($$SELECT pg_temp.put_off('p_job8')$$, 'P0001', 'ERR_ILLEGAL_TRANSITION', 'nor can it wait again');
SELECT private.record_payout_result(pg_temp.id('p_job8'), 'succeeded', 'flutterwave', 'suskii-149w-8', 0);

SELECT pg_temp.paid_out('job3', :p1);
SELECT pg_temp.take('p_job3');
SELECT throws_ok($$SELECT public.gateway_defer_outbox(o.id, 'gateway_timeout', 15) FROM private.outbox o
                   WHERE o.aggregate_id = pg_temp.id('p_job3')::text AND o.event_type = 'payout.requested'$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'a payout is put off for the balance and for nothing else');

-- ---------------------------------------------------------------------------------------------
-- Ending one that waits.
-- ---------------------------------------------------------------------------------------------
SELECT is(private.hold_waiting_payout(pg_temp.id('p_job3')), false, 'a payout that has not waited is not ended this way');
SELECT public.gateway_defer_outbox(o.id, 'waiting_for_balance', 15) FROM private.outbox o
WHERE o.aggregate_id = pg_temp.id('p_job3')::text AND o.event_type = 'payout.requested';
SELECT pg_temp.due('p_job3');
SELECT pg_temp.take('p_job3');
SELECT is(private.hold_waiting_payout(pg_temp.id('p_job3')) || ' ' || pg_temp.payout('p_job3') || ', '
          || pg_temp.event('p_job3'), 'false requested, open taken 1 waiting_for_balance',
  'nor one that a worker has at this moment: it may be sending it');
-- The worker opens the account, and a second one that still had the payout answers late.
SELECT pg_temp.number('p_job3');
SELECT pg_temp.answer('p_job3', 'waiting_for_balance');
SELECT is(pg_temp.event('p_job3') || ' ' || private.hold_waiting_payout(pg_temp.id('p_job3')) || ', '
          || pg_temp.waiting(), 'open 1 account_opened false, ok 0 {}',
  'nor one whose account was opened: no late answer makes it wait again');
SELECT pg_temp.answer('p_job3', 'gateway_timeout');
SELECT pg_temp.take('p_job3');
SELECT is(pg_temp.event('p_job3'), 'open taken 2 gateway_timeout', 'and from there on each try counts');
SELECT private.record_payout_result(pg_temp.id('p_job3'), 'succeeded', 'flutterwave', 'suskii-149w-3', 0);

-- A worker that found an older database gives it back this way: a try was used up, and nothing says
-- that the payout was put off.
SELECT pg_temp.paid_out('job9', :p1);
SELECT pg_temp.take('p_job9');
SELECT pg_temp.answer('p_job9', 'waiting_for_balance');
SELECT is(pg_temp.event('p_job9') || ' ' || private.hold_waiting_payout(pg_temp.id('p_job9')) || ', '
          || pg_temp.waiting(), 'open 1 waiting_for_balance false, ok 0 {}',
  'nor one that was never put off, whatever its reason says');
SELECT private.record_payout_result(pg_temp.id('p_job9'), 'succeeded', 'flutterwave', 'suskii-149w-9', 0);

SELECT pg_temp.paid_out('job4', :p1);
SELECT pg_temp.put_off('p_job4');
SELECT is(private.hold_waiting_payout(pg_temp.id('p_job4')), true, 'one that waits is taken away from the worker');
SELECT is(pg_temp.payout('p_job4') || ', ' || pg_temp.event('p_job4') || ', ' || pg_temp.told(:p1),
  'requested held, closed 0 waiting_for_balance, 3 delayed, 0 failed', 'held for staff, and the provider is told');
SELECT results_eq(
  $$SELECT e.detail ->> 'reason', e.detail ->> 'why', e.resolved_at IS NULL FROM public.payment_exceptions e
    WHERE e.reference = 'payout:' || pg_temp.id('p_job4')$$,
  $$VALUES ('gateway_insufficient_balance',
            'It was waiting for the balance and was never sent, so it can be released as it is.', true)$$,
  'finance reads that there is nothing to look for at the gateway');
SELECT is(pg_temp.waiting() || ', ' || (public.get_money_alarm() #>> '{checks,held_payouts,held}'), 'ok 0 {}, 1',
  'the alarm counts it as held and not as waiting');
SELECT pg_temp.due('p_job4');
SELECT is(pg_temp.take('p_job4'), NULL, 'and no worker is given it again');
SELECT pg_temp.as_admin('e14c0004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is(public.staff_release_payout('key-149w-release-00001', pg_temp.id('p_job4'), 'Paid another way.'),
  'failed'::public.payout_status, 'finance releases it in the console');
RESET ROLE;
SELECT pg_temp.as_nobody();
SELECT is(pg_temp.next_run('p_job4b', 'job4'), 1, 'and the next hourly run makes a new one');
SELECT is(pg_temp.payout('p_job4b'), 'requested', 'which is sent like any other');
SELECT pg_temp.older('p_job4b', '25 hours');
SELECT pg_temp.put_off('p_job4b');
SELECT is(split_part(pg_temp.waiting(), ' ', 1) || ', ' || pg_temp.told(:p1), 'fail, 3 delayed, 0 failed',
  'it waits as well, and the provider hears no second time about the same job');
-- The company pays by hand meanwhile.
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES ('payouts.by_hand', 'NG', 'true', false);
SELECT private.hold_waiting_payout(pg_temp.id('p_job4b'));
SELECT private.release_held_payout(pg_temp.id('p_job4b'), NULL, 'To be paid by hand.');
SELECT pg_temp.next_run('p_job4c', 'job4');
SELECT is((SELECT p.gateway || ' ' || p.status FROM public.payouts p WHERE p.id = pg_temp.id('p_job4c')) || ', '
          || pg_temp.told(:p1), 'manual requested, 3 delayed, 0 failed', 'a payout that waits becomes one paid by hand like this');
DELETE FROM public.remote_config WHERE key = 'payouts.by_hand';
SELECT private.record_payout_result(pg_temp.id('p_job4c'), 'succeeded', 'manual', 'GTB 1496');

-- Held or ended while the worker has it: there is nothing to put off.
SELECT pg_temp.paid_out('job5', :p1);
SELECT pg_temp.take('p_job5');
SELECT private.hold_payout(pg_temp.id('p_job5'), 'gateway_not_enabled');
SELECT is(public.gateway_defer_outbox(o.id, 'waiting_for_balance', 15), false, 'one that staff hold does not wait')
FROM private.outbox o WHERE o.aggregate_id = pg_temp.id('p_job5')::text AND o.event_type = 'payout.requested';
SELECT is(pg_temp.event('p_job5') || ', ' || pg_temp.waiting(), 'closed 1 waiting_for_balance, ok 0 {}',
  'its instruction is closed');
SELECT private.release_held_payout(pg_temp.id('p_job5'), NULL, 'Transfers switched on.');

-- ---------------------------------------------------------------------------------------------
-- What has changed since the payout was made.
-- ---------------------------------------------------------------------------------------------
SELECT is(pg_temp.next_run('p_job5b', 'job5'), 1, 'a new payout for that job');
SELECT pg_temp.put_off('p_job5b');
SELECT pg_temp.review('job5');
SELECT pg_temp.due('p_job5b');
SELECT pg_temp.take('p_job5b');
SELECT is(pg_temp.number('p_job5b'), NULL,
  'the customer''s bank asked for the payment back while the payout waited: its account is not opened');
SELECT is(pg_temp.payout('p_job5b') || ', ' || pg_temp.event('p_job5b') || ', ' || pg_temp.told(:p1),
  'failed gateway_insufficient_balance, closed 1 gateway_insufficient_balance, 4 delayed, 0 failed',
  'it is ended without having been sent, and nobody is told that anything failed');
SELECT is((SELECT h.note FROM private.payout_holds h WHERE h.payout_id = pg_temp.id('p_job5b')),
  'It waited for the balance and was never sent. Taken back: chargeback_review.', 'the reason is kept');
SELECT is((SELECT count(*)::int FROM audit.log l WHERE l.reason_code = 'payout:' || pg_temp.id('p_job5b')), 0,
  'the account was not opened');
-- What the worker does when it is given no account.
SELECT is(public.gateway_record_payout_result(pg_temp.id('p_job5b'), 'failed', NULL, NULL, 0,
            'ERR_PAYOUT_ACCOUNT_NOT_FOUND')::text || ' ' || pg_temp.payout('p_job5b') || ', ' || pg_temp.told(:p1),
  'failed failed gateway_insufficient_balance, 4 delayed, 0 failed', 'and the worker''s own ending changes nothing');
SELECT is(pg_temp.next_run('none', 'job5'), 0, 'while finance decides, the hourly run pays nothing');
UPDATE public.payment_exceptions SET resolved_at = now(), resolution = 'Won' WHERE payment_id = pg_temp.id('job5_pay');
SELECT is(pg_temp.next_run('p_job5c', 'job5'), 1, 'and once the bank has given up, it pays the job');
-- A payout that never waited is as fresh as it was before.
SELECT pg_temp.review('job5');
SELECT ok(pg_temp.take('p_job5c') IS NOT NULL AND pg_temp.number('p_job5c') = '0149600002',
  'one that has not waited is not asked about again');
UPDATE public.payment_exceptions SET resolved_at = now(), resolution = 'Won' WHERE payment_id = pg_temp.id('job5_pay');
SELECT private.record_payout_result(pg_temp.id('p_job5c'), 'succeeded', 'flutterwave', 'suskii-149w-5', 0);

-- The chargeback is booked in full while the payout waits.
SELECT pg_temp.paid_out('job6', :p1);
SELECT pg_temp.put_off('p_job6');
SELECT ok(public.gateway_record_chargeback(pg_temp.id('job6_pay'), 0, 'fraud') IS NOT NULL, 'the bank takes a payment back');
SELECT pg_temp.due('p_job6');
SELECT pg_temp.take('p_job6');
SELECT is(pg_temp.number('p_job6'), NULL, 'so its payout is not sent');
SELECT is(pg_temp.next_run('none6', 'job6'), 0, 'nor another made for it');
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('job6')) || ' ' || pg_temp.owed(:p1),
  'settled 0', 'the job is closed; the provider owes nothing and is owed nothing');

-- A withdrawal, and the balance behind it falls.
SELECT pg_temp.earn(:p2, 1500000, 'key-149w-earnings-1');
SELECT pg_temp.as_user(:p2);
SET LOCAL ROLE authenticated;
SELECT public.request_withdrawal('key-149w-withdraw-0001', 'provider_earnings', 1000000,
  'e14ca000-0000-4000-8000-000000000003');
RESET ROLE;
SELECT pg_temp.as_nobody();
INSERT INTO po SELECT 'wd', w.id FROM public.withdrawals w WHERE w.user_id = :p2;
INSERT INTO po SELECT 'w1', p.id FROM public.payouts p WHERE p.withdrawal_id = pg_temp.id('wd');
SELECT is(pg_temp.put_off('w1') || ' ' || (SELECT w.status FROM public.withdrawals w WHERE w.id = pg_temp.id('wd'))
          || ' ' || private.dispatch_approved_withdrawals() || ' ' || pg_temp.owed(:p2), 'true processing 0 500000',
  'a withdrawal waits as well: no second payout, and its amount set aside once');
SELECT pg_temp.earn(:p2, -600000, 'key-149w-taken-back-1');
SELECT pg_temp.due('w1');
SELECT pg_temp.take('w1');
SELECT is(pg_temp.number('w1'), NULL, 'it is not sent when the balance behind it is gone');
SELECT is((SELECT w.status::text FROM public.withdrawals w WHERE w.id = pg_temp.id('wd')) || ' ' || pg_temp.owed(:p2)
          || ', ' || pg_temp.told(:p2), 'failed 900000, 0 delayed, 1 failed',
  'the withdrawal ends, the provider is told, and can ask for what there is');

-- ---------------------------------------------------------------------------------------------
-- The provider removes the account the payout waits for.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.paid_out('job7', :p3);
SELECT pg_temp.put_off('p_job7');
SELECT pg_temp.as_user(:p3);
SET LOCAL ROLE authenticated;
SELECT public.archive_payout_account('e14ca000-0000-4000-8000-000000000051');
RESET ROLE;
SELECT pg_temp.as_nobody();
SELECT is(pg_temp.payout('p_job7') || ', ' || pg_temp.event('p_job7') || ', ' || pg_temp.told(:p3),
  'failed gateway_account_invalid, closed 0 waiting_for_balance, 0 delayed, 1 failed',
  'the payout ends with the account it would have gone to');
UPDATE public.payout_accounts SET is_default = false WHERE id = 'e14ca000-0000-4000-8000-000000000053';
UPDATE public.payout_accounts SET is_default = true WHERE id = 'e14ca000-0000-4000-8000-000000000052';
SELECT pg_temp.next_run('p_job7b', 'job7');
SELECT is((SELECT right(p.payout_account_id::text, 2) FROM public.payouts p WHERE p.id = pg_temp.id('p_job7b')), '52',
  'and the next hourly run pays the account they have next');
-- The same while a worker has it, which then finds too little.
SELECT pg_temp.take('p_job7b');
SELECT pg_temp.as_user(:p3);
SET LOCAL ROLE authenticated;
SELECT public.archive_payout_account('e14ca000-0000-4000-8000-000000000052');
RESET ROLE;
SELECT pg_temp.as_nobody();
SELECT is(pg_temp.payout('p_job7b') || ', ' || pg_temp.event('p_job7b'), 'requested, open taken 1',
  'one that a worker has is left alone: it may be on its way');
SELECT is(public.gateway_defer_outbox(o.id, 'waiting_for_balance', 15), true, 'the worker puts it off')
FROM private.outbox o WHERE o.aggregate_id = pg_temp.id('p_job7b')::text AND o.event_type = 'payout.requested';
SELECT pg_temp.due('p_job7b');
SELECT pg_temp.take('p_job7b');
SELECT is(pg_temp.number('p_job7b'), NULL, 'and when the money is there, nothing goes to the account that was removed');
SELECT is((SELECT h.note FROM private.payout_holds h WHERE h.payout_id = pg_temp.id('p_job7b')),
  'It waited for the balance and was never sent. Taken back: account_not_verified.', 'it is taken back');
SELECT pg_temp.next_run('p_job7c', 'job7');
SELECT is((SELECT right(p.payout_account_id::text, 2) FROM public.payouts p WHERE p.id = pg_temp.id('p_job7c')), '53',
  'and the job is paid to the account that is left');
SELECT is((SELECT count(*)::int FROM public.payouts p WHERE p.request_id = pg_temp.id('job7')
           AND p.status IN ('requested', 'submitted', 'pending', 'succeeded')), 1, 'once');

-- ---------------------------------------------------------------------------------------------
-- A worker that was cut off, or met an error, before it opened the account. Nothing was sent, so the
-- payout still waits, and the next worker asks everything again.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.paid_out('job10', :p1);
SELECT pg_temp.put_off('p_job10');
SELECT pg_temp.due('p_job10');
SELECT pg_temp.take('p_job10');
SELECT pg_temp.cut_off('p_job10');
SELECT ok(pg_temp.take('p_job10') IS NOT NULL, 'the worker was cut off, so another one is given the payout');
SELECT is(pg_temp.event('p_job10') || ', ' || split_part(pg_temp.waiting(), ' {', 1), 'open taken 1 waiting_for_balance, warn 1',
  'as a first try, so that it looks at the balance, and the alarm still counts it');
SELECT pg_temp.answer('p_job10', 'ERR_INTERNAL');
SELECT is(pg_temp.event('p_job10') || ', ' || split_part(pg_temp.waiting(), ' {', 1), 'open 1 waiting_for_balance, warn 1',
  'nor does an error before the account is opened change that');
SELECT pg_temp.review('job10');
SELECT pg_temp.take('p_job10');
SELECT is(pg_temp.number('p_job10'), NULL, 'a chargeback that came under review meanwhile still stops it');
SELECT is((SELECT h.note FROM private.payout_holds h WHERE h.payout_id = pg_temp.id('p_job10')),
  'It waited for the balance and was never sent. Taken back: chargeback_review.', 'and it is taken back');
UPDATE public.payment_exceptions SET resolved_at = now(), resolution = 'Won' WHERE payment_id = pg_temp.id('job10_pay');

SELECT is(pg_temp.next_run('p_job10b', 'job10'), 1, 'the next one for that job');
SELECT pg_temp.put_off('p_job10b');
SELECT pg_temp.due('p_job10b');
SELECT pg_temp.take('p_job10b');
SELECT pg_temp.cut_off('p_job10b');
SELECT pg_temp.earn(:p1, -900000, 'key-149w-taken-back-2');
SELECT pg_temp.take('p_job10b');
SELECT is(pg_temp.number('p_job10b'), NULL, 'neither is it sent when the provider''s balance is gone');
SELECT is((SELECT h.note FROM private.payout_holds h WHERE h.payout_id = pg_temp.id('p_job10b')),
  'It waited for the balance and was never sent. Taken back: balance_short.', 'for that reason');
SELECT pg_temp.earn(:p1, 900000, 'key-149w-given-back-2');
SELECT is(pg_temp.next_run('p_job10c', 'job10'), 1, 'the third one for that job');
SELECT pg_temp.put_off('p_job10c');
SELECT is(private.hold_waiting_payout(pg_temp.id('p_job10c')), true, 'one that was put off can be ended,');
SELECT private.release_held_payout(pg_temp.id('p_job10c'), NULL, 'Sent again.');
SELECT pg_temp.next_run('p_job10d', 'job10');
SELECT pg_temp.put_off('p_job10d');
SELECT pg_temp.due('p_job10d');
SELECT pg_temp.take('p_job10d');
SELECT pg_temp.answer('p_job10d', 'ERR_INTERNAL');
SELECT is(private.hold_waiting_payout(pg_temp.id('p_job10d')), true, 'also after a try that met an error before the account was opened');

SELECT pg_temp.paid_out('job11', :p3);
SELECT pg_temp.put_off('p_job11');
SELECT pg_temp.due('p_job11');
SELECT pg_temp.take('p_job11');
SELECT pg_temp.as_user(:p3);
SET LOCAL ROLE authenticated;
SELECT public.archive_payout_account('e14ca000-0000-4000-8000-000000000053');
RESET ROLE;
SELECT pg_temp.as_nobody();
SELECT pg_temp.cut_off('p_job11');
SELECT pg_temp.take('p_job11');
SELECT is(pg_temp.number('p_job11'), NULL, 'nor does it go to an account its owner removed meanwhile');

-- ---------------------------------------------------------------------------------------------
-- Who may do what.
-- ---------------------------------------------------------------------------------------------
SELECT is((SELECT count(*)::int FROM (VALUES
             ('private.balance_wait_alarm_hours()'), ('private.waiting_payouts()'),
             ('private.stop_waiting_payout(uuid)'), ('private.tell_payout_delayed(uuid)'),
             ('private.hold_waiting_payout(uuid)'), ('private.take_back_waiting_payout(uuid)'),
             ('public.gateway_defer_outbox(bigint, text, integer)'), ('public.gateway_payout_target(uuid)')) f (sig),
           (VALUES ('anon'), ('authenticated')) r (name)
           WHERE has_function_privilege(r.name, f.sig, 'EXECUTE')), 0, 'no app and no signed-in person reaches any of it');
SELECT is((SELECT count(*)::int FROM ledger.reconcile()), 0, 'and the books agree');

SELECT * FROM finish();
ROLLBACK;
