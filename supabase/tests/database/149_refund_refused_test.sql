-- B1 and D2 (20261222120490): a refund the gateway refuses is never refused in silence. One refused
-- for something that can pass waits, is tried again without using its tries up, and has an alarm;
-- after five days, or refused for anything else, it is on finance's list and the health check fails.
-- And sending one again by hand, which must never be able to pay a customer twice.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(67);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2')::text, true);
$fn$;
INSERT INTO auth.users (id, phone) VALUES
  ('e14c0001-0000-4000-8000-000000000001', '2348000149601'),   -- customer
  ('e14c0002-0000-4000-8000-000000000002', '2348000149602'),   -- provider
  ('e14c0003-0000-4000-8000-000000000003', '2348000149603');   -- finance officer, Nigeria
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id::text LIKE 'e14c00%';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = 'e14c0002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('e14c0002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e14c0003-0000-4000-8000-000000000003', ARRAY['finance_officer']::public.admin_role[], ARRAY['NG']::char(2)[]);
DELETE FROM public.remote_config
WHERE key IN ('ops.outbox_max_age_seconds', 'payout_balance_wait_alarm_hours');
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.requests_per_hour', '50', false), ('limits.requests_per_day', '50', false);
UPDATE private.outbox SET dispatched_at = now() WHERE dispatched_at IS NULL;

CREATE TEMP TABLE v (name text PRIMARY KEY, id uuid);
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT v.id FROM v WHERE v.name = p_name;
$fn$;
-- A job paid by card at 10,000.00, and a refund of 1,000.00 on it: `<tag>_job`, `<tag>_pay`, `<tag>`.
CREATE FUNCTION pg_temp.refund(p_tag text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
  v_amount  bigint;
  v_refund  uuid;
BEGIN
  PERFORM pg_temp.as_user('e14c0001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-149r-request-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Take the parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-149r-publish-' || p_tag);
  PERFORM pg_temp.as_user('e14c0002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-149r-offer-' || p_tag, v_request, 1000000);
  PERFORM pg_temp.as_user('e14c0001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-149r-accept-' || p_tag, v_offer);
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-149r-payment-' || p_tag, v_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-149r-' || p_tag, NULL);
  IF private.capture_payment('flutterwave', 'suskii-149r-' || p_tag, v_amount, 'NGN', 0,
                             'ch-149r-' || p_tag) <> 'held' THEN
    RAISE EXCEPTION 'payment % was not captured', p_tag;
  END IF;
  PERFORM set_config('request.jwt.claims', '', true);
  -- Everything the job announced is somebody else's to send.
  UPDATE private.outbox SET dispatched_at = now() WHERE dispatched_at IS NULL AND aggregate = 'payment'
    AND event_type <> 'refund.requested';
  INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code)
  VALUES (v_payment, v_request, 100000, 'NGN', 'dispute_resolved') RETURNING id INTO v_refund;
  INSERT INTO v VALUES (p_tag, v_refund), (p_tag || '_job', v_request), (p_tag || '_pay', v_payment);
  RETURN v_refund;
END $fn$;
CREATE FUNCTION pg_temp.status(p_tag text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT r.status::text FROM public.refunds r WHERE r.id = pg_temp.id(p_tag);
$fn$;
-- The refund's newest instruction to the worker.
CREATE FUNCTION pg_temp.event(p_tag text) RETURNS private.outbox LANGUAGE sql STABLE AS $fn$
  SELECT o FROM private.outbox o WHERE o.aggregate_id = pg_temp.id(p_tag)::text
    AND o.event_type = 'refund.requested' ORDER BY o.id DESC LIMIT 1;
$fn$;
CREATE FUNCTION pg_temp.problem(p_tag text, p_kind text DEFAULT 'refund_failed')
RETURNS public.payment_exceptions LANGUAGE sql STABLE AS $fn$
  SELECT e FROM public.payment_exceptions e
  WHERE e.reference = 'refund:' || pg_temp.id(p_tag)::text AND e.kind = p_kind;
$fn$;
CREATE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  EXECUTE p_sql;
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;
-- What the worker does for a refund it may send, up to the gateway's answer: 'send', 'hold', 'done',
-- or NULL when the event is not there to claim.
CREATE FUNCTION pg_temp.try(p_tag text) RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.gateway_claim_outbox(ARRAY['payment', 'payout'], 50) c
                 WHERE c.aggregate_id = pg_temp.id(p_tag)::text) THEN
    RETURN NULL;
  END IF;
  RETURN public.gateway_refund_begin(pg_temp.id(p_tag));
END $fn$;
-- And its answer to a refusal that can pass.
CREATE FUNCTION pg_temp.later(p_tag text, p_reason text, p_minutes integer DEFAULT 60)
RETURNS boolean LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM public.gateway_refund_unsent(pg_temp.id(p_tag));
  RETURN public.gateway_defer_outbox((pg_temp.event(p_tag)).id, p_reason, p_minutes);
END $fn$;
CREATE FUNCTION pg_temp.due(p_tag text) RETURNS void LANGUAGE sql AS $fn$
  UPDATE private.outbox SET not_before = now() - interval '1 second' WHERE id = (pg_temp.event(p_tag)).id;
$fn$;
CREATE FUNCTION pg_temp.waiting() RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT public.get_money_alarm() #> '{checks,refunds_waiting}';
$fn$;
CREATE FUNCTION pg_temp.problems() RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT private.health_snapshot() #> '{checks,payment_exceptions}';
$fn$;

-- ---------------------------------------------------------------------------------------------
-- Refused for good.
-- ---------------------------------------------------------------------------------------------
SELECT is(pg_temp.problems(), '{"status": "ok", "open": 0, "refunds_held": 0, "refunds_failed": 0}'::jsonb,
  'nothing is wrong yet');
SELECT pg_temp.refund('no');
SELECT is(pg_temp.try('no'), 'send', 'the worker sends a refund');
SELECT ok(public.gateway_fail_refund(pg_temp.id('no'), 'refund_refused'), 'the gateway refuses it');
SELECT is(pg_temp.status('no'), 'failed', 'it is failed, and still owed: nothing was posted');
SELECT is(to_jsonb(pg_temp.problem('no')) - 'id' - 'created_at',
  jsonb_build_object('payment_id', pg_temp.id('no_pay'), 'gateway', 'flutterwave',
    'reference', 'refund:' || pg_temp.id('no'), 'kind', 'refund_failed', 'amount_minor', 100000,
    'currency', 'NGN', 'resolved_at', NULL, 'resolved_by', NULL, 'resolution', NULL,
    'detail', jsonb_build_object('refund_id', pg_temp.id('no'), 'reason', 'refund_refused',
      'request_id', pg_temp.id('no_job'), 'charge_id', 'ch-149r-no',
      'charge_reference', 'suskii-149r-no')),
  'finance gets a problem that says which refund, which charge and why');
SELECT is(pg_temp.problems(), '{"status": "fail", "open": 1, "refunds_held": 0, "refunds_failed": 1}'::jsonb,
  'and the health check fails while it is open');
SELECT pg_temp.as_user('e14c0003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.payment_exceptions e WHERE e.kind = 'refund_failed'), 1,
  'the finance officer of the country sees it');
RESET ROLE;
SELECT set_config('request.jwt.claims', '', true);

SELECT pg_temp.refund('bank');
SELECT ok(public.gateway_fail_refund(pg_temp.id('bank'), 'charged_back'),
  'one that staff fail because the bank has repaid the customer');
SELECT is(pg_temp.status('bank') || ' ' || ((pg_temp.problem('bank')).id IS NULL)::text, 'failed true',
  'is nobody''s problem: nothing is owed');
SELECT pg_temp.refund('nocharge');
SELECT public.gateway_fail_refund(pg_temp.id('nocharge'), 'ERR_REFUND_NOT_FOUND');
SELECT ok((pg_temp.problem('nocharge')).detail ->> 'why' LIKE '%no charge on a gateway%',
  'one with nothing to send back at the gateway says that');
SELECT pg_temp.refund('unclear');
SELECT public.gateway_fail_refund(pg_temp.id('unclear'), 'gateway_http_502');
SELECT ok((pg_temp.problem('unclear')).detail ->> 'why' LIKE 'It may have been sent all the same.%',
  'and one an older worker called refused after an unclear answer warns of that');

-- ---------------------------------------------------------------------------------------------
-- Sending it again.
-- ---------------------------------------------------------------------------------------------
SELECT ok(NOT has_function_privilege('authenticated', 'private.send_refund_again(uuid, text)', 'EXECUTE')
          AND NOT has_function_privilege('service_role', 'private.send_refund_again(uuid, text)', 'EXECUTE'),
  'neither a signed-in person nor a worker may send a refund again');
SELECT is(pg_temp.err(format('SELECT private.send_refund_again(%L, '' '')', pg_temp.id('no'))),
  'ERR_INVALID_ARGUMENT', 'it asks what was seen on the gateway');
SELECT is(pg_temp.err(format('SELECT private.send_refund_again(%L, ''Looked, not sent.'')', pg_temp.id('no'))),
  'ERR_ILLEGAL_TRANSITION', 'not while its last instruction is still open');
SELECT public.gateway_complete_outbox((pg_temp.event('no')).id);
SELECT ok(private.send_refund_again(pg_temp.id('no'), 'Looked, not sent.') > 0, 'once it is closed, it goes again');
SELECT is(pg_temp.status('no'), 'pending', 'it is pending');
SELECT is((pg_temp.event('no')).payload,
  (SELECT o.payload FROM private.outbox o WHERE o.aggregate_id = pg_temp.id('no')::text
     AND o.event_type = 'refund.requested' ORDER BY o.id LIMIT 1), 'with the same instruction as the first time');
SELECT is((pg_temp.problem('no')).resolution, 'Sent again. Looked, not sent.', 'and its problem is closed');
SELECT is(pg_temp.problems() ->> 'refunds_failed', '2', 'which leaves the other two');
SELECT is(pg_temp.err(format('SELECT private.send_refund_again(%L, ''Once more.'')', pg_temp.id('no'))),
  'ERR_ILLEGAL_TRANSITION', 'it cannot be asked for twice');
SELECT is(pg_temp.try('no'), 'send', 'the worker sends it, although it had written an attempt down before');
SELECT is(pg_temp.err(format('SELECT private.send_refund_again(%L, ''Once more.'')', pg_temp.id('no'))),
  'ERR_ILLEGAL_TRANSITION', 'and while the worker is sending nobody can take that attempt away');
SELECT public.gateway_fail_refund(pg_temp.id('no'), 'refund_refused');
SELECT ok((pg_temp.problem('no')).resolved_at IS NULL
          AND (pg_temp.problem('no')).detail ? 'reopened_at'
          AND (pg_temp.problem('no')).detail ->> 'previous_resolution' = 'Sent again. Looked, not sent.',
  'refused again for the same reason, the same problem opens again');
SELECT public.gateway_complete_outbox((pg_temp.event('no')).id);
SELECT private.send_refund_again(pg_temp.id('no'), 'Tried on another day.');
SELECT is(pg_temp.try('no'), 'send', 'sent a third time');
SELECT ok(public.gateway_execute_refund(pg_temp.id('no'), 'FLW-REFUND-1') IS NOT NULL, 'and now it is paid');
SELECT public.gateway_complete_outbox((pg_temp.event('no')).id);
SELECT is(pg_temp.err(format('SELECT private.send_refund_again(%L, ''And again.'')', pg_temp.id('no'))),
  'ERR_ILLEGAL_TRANSITION', 'one that is paid never goes again');

-- An unknown outcome, looked up by a person.
SELECT pg_temp.refund('lost');
SELECT is(pg_temp.try('lost'), 'send', 'one more is sent');
SELECT ok(public.gateway_refund_outcome_unknown(pg_temp.id('lost'), 'gateway_http_502'), 'and the answer is unclear');
SELECT public.gateway_fail_outbox((pg_temp.event('lost')).id, 'refund_outcome_unknown', false);
SELECT is(pg_temp.problems() ->> 'refunds_held', '1', 'it is held for a person, not refused');
SELECT private.send_refund_again(pg_temp.id('lost'), 'Not on Flutterwave.');
SELECT is((pg_temp.problem('lost', 'refund_outcome_unknown')).resolution, 'Sent again. Not on Flutterwave.',
  'sending it again closes that problem too');
SELECT is(pg_temp.try('lost'), 'send', 'and it goes');
SELECT public.gateway_execute_refund(pg_temp.id('lost'), 'FLW-REFUND-2');

-- Eight tries that went wrong on our side: nobody is trying any more, unless one is under way.
SELECT pg_temp.refund('stuck');
UPDATE private.outbox SET attempts = 8, claimed_at = now() WHERE id = (pg_temp.event('stuck')).id;
SELECT is(pg_temp.err(format('SELECT private.send_refund_again(%L, ''Relay fixed.'')', pg_temp.id('stuck'))),
  'ERR_ILLEGAL_TRANSITION', 'the last try may still be under way');
SELECT public.gateway_fail_outbox((pg_temp.event('stuck')).id, 'ERR_INTERNAL', true);
SELECT private.send_refund_again(pg_temp.id('stuck'), 'Relay fixed.');
SELECT is((SELECT array_agg(o.dispatched_at IS NULL ORDER BY o.id) FROM private.outbox o
           WHERE o.aggregate_id = pg_temp.id('stuck')::text AND o.event_type = 'refund.requested'),
  ARRAY[false, true], 'the stuck instruction is closed and one new one is open');
SELECT public.gateway_fail_refund(pg_temp.id('stuck'), 'refund_refused');
SELECT public.gateway_complete_outbox((pg_temp.event('stuck')).id);
SELECT private.open_payment_exception(pg_temp.id('stuck_pay'), 'flutterwave', 'suskii-149r-stuck',
  'chargeback_needs_review', 1000000, 'NGN', jsonb_build_object('request_id', pg_temp.id('stuck_job')));
SELECT is(pg_temp.err(format('SELECT private.send_refund_again(%L, ''Customer asked.'')', pg_temp.id('stuck'))),
  'ERR_CHARGEBACK_NEEDS_REVIEW', 'nothing goes while the customer''s bank is taking the payment back');
UPDATE private.outbox SET dispatched_at = now() WHERE dispatched_at IS NULL AND aggregate = 'payment';
UPDATE public.payment_exceptions SET resolved_at = now(), resolution = 'test' WHERE resolved_at IS NULL;

-- ---------------------------------------------------------------------------------------------
-- Refused for something that can pass.
-- ---------------------------------------------------------------------------------------------
SELECT is(pg_temp.waiting(), '{"status": "ok", "waiting": 0, "by_reason": {}, "sum_minor": {},
                               "oldest_hours": null, "after_hours": 24}'::jsonb, 'no refund waits');
SELECT pg_temp.refund('wait');
SELECT is(private.payments_worker_due(), true, 'the worker is woken for a new refund');
SELECT is(pg_temp.try('wait'), 'send', 'it is sent');
SELECT is(pg_temp.later('wait', 'gateway_insufficient_balance'), true, 'and refused: our balance is short');
SELECT results_eq(
  $$SELECT e.attempts::int, e.claimed_at IS NULL, e.not_before = now() + interval '1 hour', e.last_error, e.dispatched_at IS NULL
    FROM pg_temp.event('wait') e$$,
  $$VALUES (0, true, true, 'gateway_insufficient_balance', true)$$, 'it waits an hour, and the try is handed back');
SELECT is(pg_temp.status('wait') || ' ' || ((pg_temp.problem('wait')).id IS NULL)::text, 'pending true',
  'the refund is pending: it has not failed');
SELECT is(pg_temp.try('wait'), NULL, 'nobody claims it before its time');
SELECT is(private.payments_worker_due(), false, 'and the worker is not woken for it');
SELECT is(private.outbox_stuck_count(), 0, 'it is not stuck');
SELECT pg_temp.due('wait');
SELECT is(private.payments_worker_due(), true, 'an hour later the worker is woken');
SELECT is(pg_temp.try('wait'), 'send', 'and sends it');
DO $$
BEGIN
  FOR i IN 1..12 LOOP
    PERFORM pg_temp.later('wait', 'gateway_insufficient_balance');
    PERFORM pg_temp.due('wait');
    IF pg_temp.try('wait') IS DISTINCT FROM 'send' THEN
      RAISE EXCEPTION 'try % did not go', i;
    END IF;
  END LOOP;
END $$;
SELECT is((pg_temp.event('wait')).attempts::int, 1, 'however often it waits, no try is used up');
SELECT pg_temp.later('wait', 'gateway_insufficient_balance');

-- The alarm.
SELECT is(pg_temp.waiting(), '{"status": "warn", "waiting": 1, "by_reason": {"gateway_insufficient_balance": 1},
                               "sum_minor": {"NGN": 100000}, "oldest_hours": 0, "after_hours": 24}'::jsonb,
  'the money alarm warns of it, with what is missing');
UPDATE private.outbox SET created_at = now() - interval '25 hours' WHERE id = (pg_temp.event('wait')).id;
SELECT is(pg_temp.waiting() ->> 'status', 'fail', 'and fails when it has waited a day');
SELECT is(public.get_money_alarm() ->> 'status', 'fail', 'which fails the whole check');
INSERT INTO public.remote_config (key, value, client_visible) VALUES ('payout_balance_wait_alarm_hours', '48', false);
SELECT is(pg_temp.waiting() ->> 'status', 'warn', 'the hours can be changed');
UPDATE public.remote_config SET value = '0' WHERE key = 'payout_balance_wait_alarm_hours';
UPDATE private.outbox SET created_at = now() WHERE id = (pg_temp.event('wait')).id;
SELECT is(pg_temp.waiting() ->> 'status', 'fail', '0 means at once');
DELETE FROM public.remote_config WHERE key = 'payout_balance_wait_alarm_hours';
CREATE FUNCTION pg_temp.waits_for(p_reason text) RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.due('wait');
  PERFORM pg_temp.try('wait');
  PERFORM pg_temp.later('wait', p_reason);
  RETURN pg_temp.waiting() ->> 'status';
END $fn$;
SELECT is(pg_temp.waits_for('gateway_not_enabled') || pg_temp.waits_for('gateway_ip_not_allowed')
          || pg_temp.waits_for('gateway_http_401') || pg_temp.waits_for('gateway_http_429')
          || pg_temp.waits_for('gateway_insufficient_balance'),
  'failfailfailwarnwarn', 'a setting, an address or a key waits for a person, so it fails at once; the others may pass');

-- The age of the oldest event counts from when it is due.
INSERT INTO public.remote_config (key, value, client_visible) VALUES ('ops.outbox_max_age_seconds', '3600', false);
UPDATE private.outbox SET dispatched_at = now() WHERE dispatched_at IS NULL AND id <> (pg_temp.event('wait')).id;
UPDATE private.outbox SET created_at = now() - interval '4 days' WHERE id = (pg_temp.event('wait')).id;
SELECT is(private.health_snapshot() #> '{checks,outbox}',
  '{"status": "ok", "pending": 1, "oldest_age_seconds": 0}'::jsonb, 'a refund that waits is not a stalled queue');
UPDATE private.outbox SET not_before = now() - interval '4 hours' WHERE id = (pg_temp.event('wait')).id;
SELECT is(private.health_snapshot() #>> '{checks,outbox,status}', 'fail', 'one that is due and not claimed is');

-- Five days.
SELECT is(pg_temp.try('wait'), 'send', 'on the fourth day it is still tried');
SELECT is(pg_temp.later('wait', 'gateway_insufficient_balance'), true, 'and waits again');
UPDATE private.outbox SET created_at = now() - interval '5 days 1 minute' WHERE id = (pg_temp.event('wait')).id;
SELECT pg_temp.due('wait');
SELECT is(pg_temp.try('wait'), 'send', 'after five days it is tried once more');
SELECT is(pg_temp.later('wait', 'gateway_insufficient_balance'), false, 'and then no longer');
SELECT is(pg_temp.status('wait') || ' ' || ((pg_temp.event('wait')).dispatched_at IS NOT NULL)::text, 'failed true',
  'the refund has failed and its instruction is closed');
SELECT results_eq(
  $$SELECT p.detail ->> 'reason', p.detail ->> 'why', p.resolved_at IS NULL FROM pg_temp.problem('wait') p$$,
  $$VALUES ('gateway_insufficient_balance', 'It was tried again and again for five days and refused each time.', true)$$,
  'finance has it on the list');
SELECT is(pg_temp.waiting() ->> 'waiting' || ' ' || (pg_temp.problems() ->> 'status'), '0 fail',
  'one alarm takes over from the other');

-- Recorded by hand while it waited.
SELECT pg_temp.refund('hand');
SELECT pg_temp.try('hand');
SELECT pg_temp.later('hand', 'gateway_insufficient_balance');
SELECT public.gateway_execute_refund(pg_temp.id('hand'), 'FLW-REFUND-3');
SELECT is(pg_temp.waiting() ->> 'waiting', '0', 'a refund that is paid no longer waits');
SELECT pg_temp.due('hand');
SELECT is(pg_temp.try('hand'), 'done', 'and the worker finds nothing to send');
UPDATE private.outbox SET created_at = now() - interval '6 days' WHERE id = (pg_temp.event('hand')).id;
SELECT is(pg_temp.later('hand', 'gateway_insufficient_balance') || ' ' || pg_temp.status('hand'), 'false succeeded',
  'nor does giving up undo it');

-- Who may put an event off, and which.
SELECT ok(has_function_privilege('service_role', 'public.gateway_defer_outbox(bigint, text, integer)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'public.gateway_defer_outbox(bigint, text, integer)', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'public.gateway_defer_outbox(bigint, text, integer)', 'EXECUTE'),
  'only the worker may put an event off');
SELECT is(public.gateway_defer_outbox((pg_temp.event('hand')).id, 'gateway_insufficient_balance', 60), false,
  'a closed event stays closed');
SELECT is(pg_temp.err('SELECT public.gateway_defer_outbox(1, ''gateway_insufficient_balance'', 0)')
          || pg_temp.err('SELECT public.gateway_defer_outbox(1, ''gateway_insufficient_balance'', 1441)')
          || pg_temp.err('SELECT public.gateway_defer_outbox(1, NULL, 60)'),
  'ERR_INVALID_ARGUMENTERR_INVALID_ARGUMENTERR_INVALID_ARGUMENT', 'for a minute to a day, with a reason');

SELECT * FROM finish();
ROLLBACK;
