-- 20261223050000: a payment the gateway took without telling us. It is asked about as soon as its half
-- hour is over, and the worker is woken for it although nothing else is going on.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(29);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;

\set cust '\'a1800001-0000-4000-8000-000000000001\''
\set prov '\'a1800002-0000-4000-8000-000000000002\''
INSERT INTO auth.users (id, phone) VALUES (:cust, '2348000180001'), (:prov, '2348000180002');
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified' WHERE user_id = :cust;
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified' WHERE user_id = :prov;
INSERT INTO public.provider_profiles (user_id) VALUES (:prov);
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code = 'NG';

-- An errand agreed at 5,000.00 with its checkout open: 5,250.00 with the 5% service charge.
SELECT pg_temp.as_user(:cust);
CREATE TEMP TABLE t AS SELECT public.create_request(p_idempotency_key => 'key-180-request-01',
  p_category_key => 'personal_assistance', p_description => 'Deliver a parcel to Yaba',
  p_pickup_label => 'Yaba') AS request_id;
SELECT public.publish_request((SELECT request_id FROM t), 'key-180-publish-01');
SELECT pg_temp.as_user(:prov);
CREATE TEMP TABLE o AS
  SELECT public.create_offer('key-180-offer-0001', (SELECT request_id FROM t), 500000) AS offer_id;
SELECT pg_temp.as_user(:cust);
SELECT public.accept_offer('key-180-accept-001', (SELECT offer_id FROM o));
CREATE TEMP TABLE p AS SELECT payment_id
  FROM public.start_payment('key-180-pay-000001', (SELECT request_id FROM t), 'card');
SELECT set_config('request.jwt.claims', NULL, true);
SELECT private.record_gateway_checkout((SELECT payment_id FROM p), 'flutterwave', 'suskii-180',
  'https://checkout.flutterwave.com/v3/hosted/pay/180');

CREATE FUNCTION pg_temp.asked_about() RETURNS boolean LANGUAGE sql AS $fn$
  SELECT EXISTS (SELECT 1 FROM public.gateway_reconcile_candidates(200) c WHERE c.reference = 'suskii-180');
$fn$;
-- The payment as it would stand: how long ago it began, ran out and was last asked about.
CREATE FUNCTION pg_temp.ago(p_begun interval, p_out interval, p_asked interval) RETURNS void
LANGUAGE sql AS $fn$
  UPDATE public.payments SET created_at = now() - p_begun, expires_at = now() - p_out,
                             last_reconciled_at = now() - p_asked
  WHERE gateway_reference = 'suskii-180';
$fn$;
CREATE FUNCTION pg_temp.five_minutes() RETURNS boolean LANGUAGE sql STABLE AS $fn$
  SELECT extract(minute FROM now())::integer % 5 = 0;
$fn$;
CREATE FUNCTION pg_temp.quiet() RETURNS void LANGUAGE sql AS $fn$
  UPDATE private.outbox SET dispatched_at = now() WHERE dispatched_at IS NULL;
$fn$;

-- ---------------------------------------------------------------------------------------------
-- It ran out a minute ago and was last asked about seven minutes before that.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.quiet();
SELECT is(private.gateway_answer_awaited(), true, 'an open payment is something to ask about');
SELECT pg_temp.ago('31 minutes', '1 minute', '8 minutes');
SELECT is(private.expire_payments(), 1, 'its half hour is over');
SELECT is((SELECT status::text || ' ' || failed_reason_key FROM public.payments WHERE gateway_reference = 'suskii-180'),
  'failed payment_ttl_expired', 'and it counts as not paid');
SELECT is(private.payments_worker_due(), true, 'which wakes the worker at once');
SELECT is(pg_temp.asked_about(), true, 'to ask one last time: the customer may have paid in the last minutes');
SELECT pg_temp.quiet();
SELECT public.gateway_mark_reconciled('payment', (SELECT payment_id FROM p));
SELECT is(pg_temp.asked_about(), false, 'once that is answered it rests');
SELECT is(private.gateway_answer_awaited(), false, 'nothing is left to ask');
SELECT is(private.payments_worker_due(), false, 'and the worker sleeps, whatever the minute');

-- ---------------------------------------------------------------------------------------------
-- Nothing else is going on, and the worker is still woken when the next question is due.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.ago('46 minutes', '16 minutes', '14 minutes');
SELECT is(private.gateway_answer_awaited(), false, 'fourteen minutes after the last question: not yet');
SELECT pg_temp.ago('48 minutes', '18 minutes', '16 minutes');
SELECT is(pg_temp.asked_about(), true, 'sixteen minutes after it: again');
SELECT is(private.gateway_answer_awaited(), true, 'the worker is needed for it');
SELECT is(private.payments_worker_due(), pg_temp.five_minutes(), 'and woken at the next five minutes');
SELECT pg_temp.ago('5 hours', '4 hours 30 minutes', '30 minutes');
SELECT is(pg_temp.asked_about() OR private.gateway_answer_awaited(), false, 'after two hours it is hourly');
SELECT pg_temp.ago('5 hours', '4 hours 30 minutes', '61 minutes');
SELECT is(pg_temp.asked_about() AND private.gateway_answer_awaited(), true, 'and still asked');
SELECT pg_temp.ago('23 hours', '22 hours 30 minutes', '22 hours 40 minutes');
SELECT is(pg_temp.asked_about() AND private.gateway_answer_awaited(), true,
  'one the worker never got to is not forgotten');
SELECT pg_temp.ago('25 hours', '24 hours 30 minutes', '24 hours 40 minutes');
SELECT is(pg_temp.asked_about() OR private.gateway_answer_awaited(), false, 'after a day nobody asks any more');

-- A card refused while there is still time: the question is not hurried.
SELECT is(private.failed_payment_due(now() - interval '10 minutes', now() + interval '20 minutes',
                                     now() - interval '6 minutes'), false,
  'a refused card waits for its quarter of an hour');
SELECT is(private.failed_payment_due(now() - interval '1 minute', now() - interval '1 second', NULL), false,
  'and nothing is asked in its first two minutes');
SELECT is(private.failed_payment_due(now() - interval '31 minutes', now() - interval '1 minute', NULL), true,
  'one nobody ever asked about is due');
SELECT is(private.failed_payment_due(now() - interval '16 minutes', NULL, now() - interval '14 minutes'), false,
  'without an end there is only the slow pace');
SELECT is(private.failed_payment_due(now() - interval '20 minutes', NULL, now() - interval '16 minutes'), true,
  'which it keeps');

-- ---------------------------------------------------------------------------------------------
-- The answer is that it was paid.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.ago('48 minutes', '18 minutes', '16 minutes');
SELECT is(private.capture_payment('flutterwave', 'suskii-180', 525000, 'NGN', 7350, '15101'), 'held',
  'the money is taken in although the time was over');
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = (SELECT request_id FROM t)), 'assigned',
  'and the errand goes on');
SELECT pg_temp.quiet();
SELECT is(pg_temp.asked_about() OR private.gateway_answer_awaited(), false, 'nobody asks about it again');

-- Given back: a success was seen, so there is nothing to ask either.
UPDATE public.payments SET status = 'failed', gateway_charge_id = NULL WHERE gateway_reference = 'suskii-180';
SELECT pg_temp.ago('48 minutes', '18 minutes', '16 minutes');
SELECT is(pg_temp.asked_about() AND private.gateway_answer_awaited(), true, 'failed with no charge seen: asked');
INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code)
VALUES ((SELECT payment_id FROM p), (SELECT request_id FROM t), 525000, 'NGN', 'paid_after_close');
SELECT is(pg_temp.asked_about() OR private.gateway_answer_awaited(), false, 'with its refund on the way: not');

-- ---------------------------------------------------------------------------------------------
-- The two helpers are the server's own.
-- ---------------------------------------------------------------------------------------------
SELECT is(has_function_privilege('authenticated', 'private.gateway_answer_awaited()', 'execute'), false,
  'no app may ask whether something is awaited');
SELECT is(has_function_privilege('authenticated',
  'private.failed_payment_due(timestamptz, timestamptz, timestamptz)', 'execute'), false, 'nor when');
SELECT is(has_function_privilege('authenticated', 'public.gateway_reconcile_candidates(integer)', 'execute'), false,
  'and the list of payments to ask about stays the service''s');

SELECT * FROM finish();
ROLLBACK;
