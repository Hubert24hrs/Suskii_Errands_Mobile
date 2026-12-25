-- Money that came in and is not in the books (20261225180000): one page paid twice, a wrong amount, a
-- reference nobody knows. Only a person gives it back, so after an hour it fails the money alarm, which
-- sends an email.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(28);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2')::text, true);
$fn$;
INSERT INTO auth.users (id, phone) VALUES
  ('e1580001-0000-4000-8000-000000000001', '2348000158601'),   -- customer
  ('e1580002-0000-4000-8000-000000000002', '2348000158602'),   -- provider
  ('e1580003-0000-4000-8000-000000000003', '2348000158603');   -- finance officer, Nigeria
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id::text LIKE 'e15800%';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = 'e1580002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('e1580002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e1580003-0000-4000-8000-000000000003', ARRAY['finance_officer']::public.admin_role[], ARRAY['NG']::char(2)[]);
DELETE FROM public.remote_config WHERE key = 'ops.unbooked_payment_alarm_hours';
UPDATE public.payment_exceptions SET resolved_at = now(), resolution = 'test' WHERE resolved_at IS NULL;

CREATE FUNCTION pg_temp.look() RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT public.get_money_alarm() #> '{checks,unbooked_payments}';
$fn$;
CREATE FUNCTION pg_temp.age(p_reference text, p_age interval) RETURNS text LANGUAGE sql AS $fn$
  UPDATE public.payment_exceptions SET created_at = now() - p_age WHERE reference = p_reference;
  SELECT pg_temp.look() ->> 'status';
$fn$;
CREATE FUNCTION pg_temp.report(p_reference text, p_kind text, p_detail jsonb DEFAULT '{}') RETURNS void
LANGUAGE sql AS $fn$
  SELECT private.record_payment_exception(NULL, 'flutterwave', p_reference, p_kind,
    CASE WHEN p_kind <> 'unknown_reference' THEN 5000 END,
    CASE WHEN p_kind <> 'unknown_reference' THEN 'NGN' END, p_detail);
$fn$;
CREATE FUNCTION pg_temp.close_all() RETURNS void LANGUAGE sql AS $fn$
  UPDATE public.payment_exceptions SET resolved_at = now(), resolution = 'test' WHERE resolved_at IS NULL;
$fn$;

SELECT is(pg_temp.look(), '{"status": "ok", "waiting": 0, "by_kind": {}, "sum_minor": {},
                            "oldest_hours": null, "after_hours": 1}'::jsonb, 'nothing waits');

-- ---------------------------------------------------------------------------------------------
-- One page paid twice: a transfer, then a card.
-- ---------------------------------------------------------------------------------------------
CREATE TEMP TABLE paid (id uuid, amount bigint);
DO $$
DECLARE
  v_tag     text := 'twice';
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.as_user('e1580001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-158-request-' || v_tag,
    p_category_key => 'personal_assistance', p_description => 'Take the parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-158-publish-' || v_tag);
  PERFORM pg_temp.as_user('e1580002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-158-offer-' || v_tag, v_request, 1000000);
  PERFORM pg_temp.as_user('e1580001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-158-accept-' || v_tag, v_offer);
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-158-payment-' || v_tag, v_request, 'bank_transfer') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-158-twice', NULL);
  PERFORM set_config('request.jwt.claims', '', true);
  INSERT INTO paid VALUES (v_payment, v_amount);
END $$;
SELECT is(private.capture_payment('flutterwave', 'suskii-158-twice', (SELECT amount FROM paid), 'NGN', 0, 'ch-158-transfer'),
  'held', 'the transfer is booked');
SELECT is(pg_temp.look() ->> 'status', 'ok', 'one payment is one payment');
SELECT is(private.capture_payment('flutterwave', 'suskii-158-twice', (SELECT amount FROM paid), 'NGN', 0, 'ch-158-card'),
  'exception:late_capture', 'a card on the same page is not');
SELECT is(pg_temp.look(), jsonb_build_object('status', 'warn', 'waiting', 1,
    'by_kind', '{"late_capture": 1}'::jsonb, 'sum_minor', jsonb_build_object('NGN', (SELECT amount FROM paid)),
    'oldest_hours', 0, 'after_hours', 1),
  'it warns at once, with how much waits');
SELECT is(pg_temp.age('suskii-158-twice', interval '59 minutes'), 'warn', 'finance has an hour');
SELECT is(pg_temp.age('suskii-158-twice', interval '1 hour'), 'fail', 'and then it fails');
SELECT is(public.get_money_alarm() ->> 'status', 'fail', 'which fails the whole alarm, and that sends the email');
SELECT ok(position((SELECT id::text FROM paid) IN public.get_money_alarm()::text) = 0
          AND position('suskii-158' IN public.get_money_alarm()::text) = 0
          AND position('ch-158' IN public.get_money_alarm()::text) = 0, 'it names no payment and no charge');
SELECT is(private.health_snapshot() #>> '{checks,payment_exceptions,status}', 'warn',
  'the default health check still only warns: a customer''s second payment is no outage');
SELECT pg_temp.as_user('e1580003-0000-4000-8000-000000000003');
SELECT is(public.resolve_payment_exception(
    (SELECT e.id FROM public.payment_exceptions e WHERE e.reference = 'suskii-158-twice'),
    'Returned the card payment on the gateway and told the customer.'), true, 'finance returns it and closes it');
SELECT set_config('request.jwt.claims', '', true);
SELECT is(pg_temp.look() ->> 'status', 'ok', 'and the alarm clears');
SELECT is(private.capture_payment('flutterwave', 'suskii-158-twice', (SELECT amount FROM paid), 'NGN', 0, 'ch-158-card'),
  'exception:late_capture', 'the gateway reports the same card payment once more');
SELECT is(pg_temp.look() ->> 'waiting', '0', 'which was dealt with, so nobody is asked to return it twice');

-- ---------------------------------------------------------------------------------------------
-- What else is money that nobody booked, and what is not.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.report('suskii-158-' || k, k)
FROM unnest(ARRAY['late_capture', 'amount_mismatch', 'currency_mismatch', 'unknown_reference']) k;
SELECT is(pg_temp.look() - 'oldest_hours', '{"status": "warn", "waiting": 4, "after_hours": 1, "sum_minor": {"NGN": 15000},
    "by_kind": {"late_capture": 1, "amount_mismatch": 1, "currency_mismatch": 1, "unknown_reference": 1}}'::jsonb,
  'every payment the books would not take is counted, also one with no amount');
SELECT pg_temp.close_all();
SELECT is(public.gateway_record_overcharge('flutterwave', 'suskii-158-twice', (SELECT amount FROM paid) + 1500, 'NGN', 'ch-158-transfer'),
  true, 'a customer who paid more than the price');
SELECT is(pg_temp.look() - 'oldest_hours', '{"status": "warn", "waiting": 1, "after_hours": 1, "sum_minor": {"NGN": 1500},
    "by_kind": {"customer_overcharged": 1}}'::jsonb, 'counts with the excess, because the price is in the books');
SELECT pg_temp.close_all();
SELECT pg_temp.report('suskii-158-' || k, k)
FROM unnest(ARRAY['refund_outcome_unknown', 'refund_failed', 'chargeback_needs_review', 'chargeback_contest',
                  'earnings_recognise_failed', 'float_release_failed', 'payout_held', 'payout_paid_after_end']) k;
SELECT is(pg_temp.look() ->> 'waiting', '0', 'refunds, chargebacks, earnings and payouts are other questions, and not counted here');
SELECT pg_temp.close_all();

SELECT pg_temp.report('suskii-158-bank', 'late_capture', '{"reason": "charged_back"}');
SELECT is(pg_temp.age('suskii-158-bank', interval '1 hour'), 'fail',
  'one on a payment the bank has taken back counts too: nothing else says that it waits');
SELECT pg_temp.close_all();
SELECT pg_temp.report('suskii-158-nameless', 'late_capture', '{"reason": "charge_id_unknown"}');
SELECT is(pg_temp.age('suskii-158-nameless', interval '23 hours'), 'warn',
  'one whose charge has no name yet closes by itself as a rule, so it has a day');
SELECT is(pg_temp.age('suskii-158-nameless', interval '24 hours'), 'fail', 'and not longer');
SELECT pg_temp.close_all();

-- Reported again after it was closed: the hour starts again.
SELECT pg_temp.report('suskii-158-again', 'late_capture', '{"reason": "charge_id_unknown"}');
SELECT pg_temp.close_all();
UPDATE public.payment_exceptions SET created_at = now() - interval '9 days' WHERE reference = 'suskii-158-again';
SELECT pg_temp.report('suskii-158-again', 'late_capture', '{"reason": "another"}');
SELECT is(pg_temp.look() - ARRAY['by_kind', 'sum_minor'],
  '{"status": "warn", "waiting": 1, "oldest_hours": 0, "after_hours": 1}'::jsonb, 'one that was reopened counts from then');
UPDATE public.payment_exceptions
SET detail = detail || jsonb_build_object('reopened_at', now() - interval '2 hours') WHERE reference = 'suskii-158-again';
SELECT is(pg_temp.look() ->> 'status', 'fail', 'and fails an hour after that');

-- The setting.
INSERT INTO public.remote_config (key, value, client_visible) VALUES ('ops.unbooked_payment_alarm_hours', '6', false);
SELECT is(pg_temp.look() - ARRAY['by_kind', 'sum_minor'],
  '{"status": "warn", "waiting": 1, "oldest_hours": 2, "after_hours": 6}'::jsonb, 'the hours can be changed');
UPDATE public.remote_config SET value = '48' WHERE key = 'ops.unbooked_payment_alarm_hours';
SELECT pg_temp.close_all();
SELECT pg_temp.report('suskii-158-slow', 'late_capture', '{"reason": "charge_id_unknown"}');
SELECT is(pg_temp.age('suskii-158-slow', interval '47 hours'), 'warn', 'and a nameless charge never has less than the others');
UPDATE public.remote_config SET value = '0' WHERE key = 'ops.unbooked_payment_alarm_hours';
SELECT is(pg_temp.look() ->> 'status', 'skipped', '0 switches it off');
SELECT is(public.get_money_alarm() ->> 'status', 'ok', 'and leaves the rest of the alarm alone');
SELECT is(has_function_privilege('authenticated', 'public.get_money_alarm()', 'EXECUTE')
          OR has_function_privilege('anon', 'public.get_money_alarm()', 'EXECUTE'), false, 'no client may ask');

SELECT * FROM finish();
ROLLBACK;
