-- Audit 2026-12-14, A.4 (20261215120400): Flutterwave's hosted checkout stays open after a declined
-- card, so a customer can be declined and then pay on the same checkout. The decline ends our
-- attempt; the success that follows must still fund the job when nothing else has, and otherwise
-- go back to the customer in full. It must never be parked with nothing done about it.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(70);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('a4c00001-0000-4000-8000-000000000001', '2348000114001'),   -- customer
  ('a4c00002-0000-4000-8000-000000000002', '2348000114002');   -- provider
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'a4c00001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'a4c00002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('a4c00002-0000-4000-8000-000000000002');
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code = 'NG';
INSERT INTO public.promo_codes (code, country_code, currency, discount_kind, discount_value,
                                budget_minor, per_user_limit)
VALUES ('A4RETRY', 'NG', 'NGN', 'percent', 1000, 1000000, 5);

CREATE TEMP TABLE a4 (name text PRIMARY KEY, id uuid);
GRANT ALL ON a4 TO authenticated, anon, service_role;

-- One attempt: `start_payment`, then the checkout the worker would open, under our own tx_ref.
CREATE FUNCTION pg_temp.attempt(p_request uuid, p_tag text, p_promo text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_payment uuid;
BEGIN
  PERFORM pg_temp.as_user('a4c00001-0000-4000-8000-000000000001');
  SELECT payment_id INTO v_payment
  FROM public.start_payment('key-a4-pay-' || p_tag, p_request, 'card', p_promo);
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-' || p_tag,
    'https://checkout.flutterwave.com/v3/hosted/pay/' || p_tag);
  RETURN v_payment;
END $fn$;

-- A 5,000.00 job: the customer is asked for 5,250.00 with the 5% service charge.
CREATE FUNCTION pg_temp.agreed_job(p_tag text, p_promo text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.as_user('a4c00001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-a4-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Deliver a parcel to Yaba',
    p_pickup_label => 'Yaba');
  PERFORM public.publish_request(v_request, 'key-a4-pub-' || p_tag);
  PERFORM pg_temp.as_user('a4c00002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-a4-off-' || p_tag, v_request, 500000);
  PERFORM pg_temp.as_user('a4c00001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-a4-acc-' || p_tag, v_offer);
  PERFORM pg_temp.attempt(v_request, p_tag, p_promo);
  RETURN v_request;
END $fn$;

CREATE FUNCTION pg_temp.req(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT id FROM a4 WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.req_status(p_name text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT r.status::text FROM public.requests r WHERE r.id = (SELECT id FROM a4 WHERE name = p_name);
$fn$;
CREATE FUNCTION pg_temp.pay(p_reference text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT id FROM public.payments WHERE gateway = 'flutterwave' AND gateway_reference = p_reference;
$fn$;

-- ---------------------------------------------------------------------------
-- Declined, then the retry on the same checkout succeeds.
-- ---------------------------------------------------------------------------
INSERT INTO a4 VALUES ('a', pg_temp.agreed_job('a4000001'));
SELECT ok(private.fail_gateway_payment('flutterwave', 'suskii-a4000001', 'gateway_declined'),
  'the first card is declined and the attempt ends');
SELECT is(pg_temp.req_status('a'), 'agreed', 'so the job is waiting for a payment again');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000001', 525000, 'NGN', 7000, '9001'),
  'held', 'the retry on the same checkout succeeds: the money is held, not parked for finance');
SELECT is(pg_temp.req_status('a'), 'assigned', 'and the job is funded and assigned');
SELECT is((SELECT status::text || ':' || coalesce(failed_reason_key, '-') || ':'
                  || gateway_charge_id
           FROM public.payments WHERE gateway_reference = 'suskii-a4000001'),
  'held:-:9001', 'the attempt is held, its decline cleared, the charge a refund would need kept');
SELECT is((SELECT count(*)::int FROM public.job_events
           WHERE request_id = pg_temp.req('a') AND from_status = 'agreed'
             AND to_status = 'payment_pending' AND actor_kind = 'system'
             AND reason_code = 'payment_paid_after_failure'), 1,
  'the job''s record says why it went back to waiting for this payment');
SELECT is((SELECT count(*)::int FROM ledger.transactions
           WHERE kind = 'payment_captured'
             AND idempotency_key = 'payment:' || pg_temp.pay('suskii-a4000001')::text), 1,
  'posting 1a is written once');
SELECT is((SELECT count(*)::int FROM public.payment_exceptions WHERE reference = 'suskii-a4000001'),
  0, 'and nothing waits for finance');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000001', 525000, 'NGN', 7000, '9001'),
  'already_held', 'the success''s retry changes nothing');
SELECT is(private.fail_gateway_payment('flutterwave', 'suskii-a4000001', 'gateway_declined'), false,
  'a late webhook about the declined attempt cannot undo the payment');

-- ---------------------------------------------------------------------------
-- The window closes, then the money arrives: through the webhook's own door.
-- ---------------------------------------------------------------------------
INSERT INTO a4 VALUES ('b', pg_temp.agreed_job('a4000002'));
UPDATE public.payments SET expires_at = now() - interval '1 minute'
WHERE gateway_reference = 'suskii-a4000002';
SELECT ok(private.expire_payments() >= 1, 'the payment window closes before the money arrives');
SELECT is((SELECT status::text FROM public.payments WHERE gateway_reference = 'suskii-a4000002'),
  'failed', 'so the attempt has failed');
SET LOCAL ROLE service_role;
SELECT is(public.gateway_capture_payment('flutterwave', 'suskii-a4000002', 525000, 'NGN', 7000,
            '9002'), 'held', 'paid all the same: held');
RESET ROLE;
SELECT is(pg_temp.req_status('b'), 'assigned', 'and the job is funded');

-- ---------------------------------------------------------------------------
-- The customer opened a new attempt before the old one's success arrived.
-- ---------------------------------------------------------------------------
INSERT INTO a4 VALUES ('c', pg_temp.agreed_job('a4000003'));
SELECT ok(private.fail_gateway_payment('flutterwave', 'suskii-a4000003', 'gateway_declined'),
  'a card is declined');
INSERT INTO a4 VALUES ('c2', pg_temp.attempt(pg_temp.req('c'), 'a4000013'));
SELECT is(pg_temp.req_status('c'), 'payment_pending', 'and the customer opens a new attempt');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000003', 525000, 'NGN', 7000, '9003'),
  'refunded', 'the old attempt''s success: the job is waiting for the new one, so this goes back');
SELECT is((SELECT amount_minor::text || ':' || status::text || ':' || reason_code
           FROM public.refunds WHERE payment_id = pg_temp.pay('suskii-a4000003')),
  '525000:pending:paid_after_close', 'all of it, through the refund path');
SELECT is((SELECT count(*)::int FROM private.outbox
           WHERE event_type = 'refund.requested'
             AND payload ->> 'payment_id' = pg_temp.pay('suskii-a4000003')::text), 1,
  'which asks the worker to send it back');
SELECT is((SELECT string_agg(a.account_type::text || '=' || e.amount_minor, ','
                             ORDER BY a.account_type::text)
           FROM ledger.transactions t
           JOIN ledger.entries e ON e.transaction_id = t.id
           JOIN ledger.accounts a ON a.id = e.account_id
           WHERE t.kind = 'refund'
             AND t.idempotency_key = 'paid_after_close:' || pg_temp.pay('suskii-a4000003')::text),
  'gateway_fees=7000,gateway_pending=518000,refunds_payable=-525000',
  'the books owe the customer every naira, and the gateway''s fee is spent');
SELECT is((SELECT status::text || ':' || gateway_charge_id || ':' || fee_minor
           FROM public.payments WHERE gateway_reference = 'suskii-a4000003'),
  'failed:9003:7000', 'the old attempt stays failed and names the charge the refund reverses');
SELECT is((SELECT status::text FROM public.payments WHERE id = pg_temp.req('c2')), 'pending',
  'the new attempt is untouched');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'a4c00001-0000-4000-8000-000000000001'
             AND title_key = 'notification.payment.refunded.title'
             AND params ->> 'request_id' = pg_temp.req('c')::text), 1,
  'and the customer is told the money is on its way back');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000003', 525000, 'NGN', 7000, '9003'),
  'already_refunded', 'the success''s retry is answered, not refunded twice');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000003', 525000, 'NGN', 7000, '9033'),
  'exception:late_capture',
  'a second success on that checkout goes to finance rather than to a second automatic refund');
SELECT is((SELECT count(*)::int FROM public.refunds
           WHERE payment_id = pg_temp.pay('suskii-a4000003')), 1, 'so there is still one refund');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000013', 525000, 'NGN', 7000, '9013'),
  'held', 'and the new attempt funds the job as usual');
SELECT ok(private.execute_refund((SELECT id FROM public.refunds
                                  WHERE payment_id = pg_temp.pay('suskii-a4000003')),
                                 'flw-refund-a4-1') IS NOT NULL,
  'the gateway returns the old attempt''s money');
SELECT is((SELECT sum(e.amount_minor)::bigint FROM ledger.entries e
           JOIN ledger.transactions t ON t.id = e.transaction_id
           JOIN ledger.accounts a ON a.id = e.account_id
           WHERE t.request_id = pg_temp.req('c') AND a.account_type = 'refunds_payable'),
  0::bigint, 'and nothing is owed on it any more');

-- ---------------------------------------------------------------------------
-- Two attempts declined; the first one's success arrives first.
-- ---------------------------------------------------------------------------
INSERT INTO a4 VALUES ('d', pg_temp.agreed_job('a4000004'));
SELECT ok(private.fail_gateway_payment('flutterwave', 'suskii-a4000004', 'gateway_declined'),
  'declined once');
INSERT INTO a4 VALUES ('d2', pg_temp.attempt(pg_temp.req('d'), 'a4000014'));
SELECT ok(private.fail_gateway_payment('flutterwave', 'suskii-a4000014', 'gateway_declined'),
  'and again on a second attempt');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000004', 525000, 'NGN', 7000, '9004'),
  'held', 'the first attempt''s success funds the job, since nothing else has');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000014', 525000, 'NGN', 7000, '9014'),
  'refunded', 'and the second''s, arriving after it, goes back');
SELECT is((SELECT count(*)::int FROM public.payments
           WHERE request_id = pg_temp.req('d') AND kind = 'job' AND status = 'held'), 1,
  'the job is paid for once');

-- ---------------------------------------------------------------------------
-- The customer cancelled in between.
-- ---------------------------------------------------------------------------
INSERT INTO a4 VALUES ('e', pg_temp.agreed_job('a4000005'));
SELECT ok(private.fail_gateway_payment('flutterwave', 'suskii-a4000005', 'gateway_declined'),
  'declined');
SELECT pg_temp.as_user('a4c00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(public.cancel_request((SELECT id FROM a4 WHERE name = 'e'), 'key-a4-cancel-a4000005',
            'changed_mind'), 'cancelled'::public.job_status,
  'and the customer gives up and cancels');
RESET ROLE;
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000005', 500000, 'NGN', 7000, NULL),
  'exception:amount_mismatch', 'a short payment for it is still finance''s to look at');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000005', 525000, 'NGN', 7000, '9005'),
  'refunded', 'the full amount, paid after the cancellation, goes back');
SELECT is(pg_temp.req_status('e'), 'cancelled', 'and the request stays cancelled');

-- ---------------------------------------------------------------------------
-- A discounted attempt: its promo went back when it was declined.
-- ---------------------------------------------------------------------------
INSERT INTO a4 VALUES ('f', pg_temp.agreed_job('a4000006', 'A4RETRY'));
SELECT is((SELECT amount_minor FROM public.payments WHERE gateway_reference = 'suskii-a4000006'),
  475000::bigint, 'an attempt with 10% off: 4,500.00 and the 250.00 service charge');
SELECT ok(private.fail_gateway_payment('flutterwave', 'suskii-a4000006', 'gateway_declined'),
  'is declined');
SELECT is((SELECT count(*)::int FROM public.promo_redemptions WHERE request_id = pg_temp.req('f')),
  0, 'which gives its promo back');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000006', 475000, 'NGN', 7000, '9006'),
  'refunded', 'so its success is refunded rather than revived on a discount nobody holds');
SELECT is((SELECT spent_minor FROM public.promo_codes WHERE code = 'A4RETRY'), 0::bigint,
  'and the promo''s budget stays unspent');

-- ---------------------------------------------------------------------------
-- The provider was suspended in between.
-- ---------------------------------------------------------------------------
INSERT INTO a4 VALUES ('g', pg_temp.agreed_job('a4000007'));
SELECT ok(private.fail_gateway_payment('flutterwave', 'suskii-a4000007', 'gateway_declined'),
  'declined');
UPDATE public.provider_profiles SET suspended_until = now() + interval '7 days'
WHERE user_id = 'a4c00002-0000-4000-8000-000000000002';
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000007', 525000, 'NGN', 7000, '9007'),
  'refunded', 'a job that can no longer be assigned does not keep the money');
SELECT is(pg_temp.req_status('g') || ':' ||
          (SELECT status::text FROM public.payments WHERE gateway_reference = 'suskii-a4000007'),
  'agreed:failed', 'and the revival it attempted is undone');
SELECT is((SELECT count(*)::int FROM ledger.transactions
           WHERE kind = 'payment_captured'
             AND idempotency_key = 'payment:' || pg_temp.pay('suskii-a4000007')::text), 0,
  'with nothing held for it in the books');

-- ---------------------------------------------------------------------------
-- A tip paid after its attempt failed.
-- ---------------------------------------------------------------------------
INSERT INTO public.payments (request_id, payer_id, amount_minor, currency, kind, status, gateway,
                             gateway_reference, failed_reason_key)
VALUES (pg_temp.req('a'), 'a4c00001-0000-4000-8000-000000000001', 20000, 'NGN', 'tip', 'failed',
        'flutterwave', 'suskii-a4tip0001', 'gateway_declined');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4tip0001', 20000, 'NGN', 280, '9008'),
  'refunded', 'a tip paid after its attempt failed is given back');
SELECT is((SELECT count(*)::int FROM ledger.transactions
           WHERE kind = 'tip_captured'
             AND idempotency_key = 'tip:' || pg_temp.pay('suskii-a4tip0001')::text), 0,
  'and the provider is not credited with it');

-- ---------------------------------------------------------------------------
-- The success's webhook never arrives: reconcile asks again about a failed attempt
-- (20261215120410). Without this, a decline followed by a lost success webhook is money nobody
-- ever looks at, because reconcile only asked about pending payments.
-- ---------------------------------------------------------------------------
INSERT INTO public.payments (request_id, payer_id, amount_minor, currency, kind, status, gateway,
                             gateway_reference, failed_reason_key, created_at)
VALUES (pg_temp.req('a'), 'a4c00001-0000-4000-8000-000000000001', 20000, 'NGN', 'tip', 'failed',
        'flutterwave', 'suskii-a4rec0001', 'gateway_declined', now() - interval '20 minutes'),
       (pg_temp.req('a'), 'a4c00001-0000-4000-8000-000000000001', 20000, 'NGN', 'tip', 'failed',
        'flutterwave', 'suskii-a4rec0002', 'gateway_declined', now() - interval '2 days');
CREATE FUNCTION pg_temp.candidate(p_reference text) RETURNS boolean LANGUAGE sql AS $fn$
  SELECT EXISTS (SELECT 1 FROM public.gateway_reconcile_candidates(200) c
                 WHERE c.kind = 'payment' AND c.reference = p_reference);
$fn$;
SELECT ok(pg_temp.candidate('suskii-a4rec0001'),
  'a declined attempt with no success seen yet is asked about again');
SELECT ok(NOT pg_temp.candidate('suskii-a4rec0002'),
  'but not for ever: after a day it is finance''s');
SELECT ok(NOT pg_temp.candidate('suskii-a4000003'),
  'nor once a success has been seen and given back');
SELECT ok(NOT pg_temp.candidate('suskii-a4000001'),
  'nor once it is held');
SELECT public.gateway_mark_reconciled('payment', pg_temp.pay('suskii-a4rec0001'));
SELECT ok(NOT pg_temp.candidate('suskii-a4rec0001'),
  'and it is asked at a slower pace than a pending one');
SELECT is(private.fail_gateway_payment('flutterwave', 'suskii-a4rec0001', 'gateway_declined'),
  false, 'a "failed" answer for it changes nothing');
INSERT INTO public.payments (request_id, payer_id, amount_minor, currency, kind, status, gateway,
                             gateway_reference, failed_reason_key, created_at, last_reconciled_at)
VALUES (pg_temp.req('a'), 'a4c00001-0000-4000-8000-000000000001', 20000, 'NGN', 'tip', 'failed',
        'flutterwave', 'suskii-a4rec0003', 'payment_ttl_expired', now() - interval '5 hours',
        now() - interval '30 minutes');
SELECT ok(NOT pg_temp.candidate('suskii-a4rec0003'),
  'after two hours a failed attempt is asked only hourly, since most were never paid at all');
UPDATE public.payments SET last_reconciled_at = now() - interval '70 minutes'
WHERE gateway_reference = 'suskii-a4rec0003';
SELECT ok(pg_temp.candidate('suskii-a4rec0003'), 'but it is still asked');

-- ---------------------------------------------------------------------------
-- A second, different successful charge on a payment that is already held.
-- ---------------------------------------------------------------------------
SELECT is(private.capture_payment('flutterwave', 'suskii-a4000001', 525000, 'NGN', 7000, '9002'),
  'exception:late_capture', 'a second paid charge on a held payment goes to finance');
SELECT is((SELECT detail ->> 'recorded_charge_id' FROM public.payment_exceptions
           WHERE reference = 'suskii-a4000001' AND kind = 'late_capture'), '9001',
  'naming the charge that funded the job');

-- ---------------------------------------------------------------------------
-- A success with no charge id cannot be refunded: a gateway refund names the charge.
-- ---------------------------------------------------------------------------
INSERT INTO public.payments (request_id, payer_id, amount_minor, currency, kind, status, gateway,
                             gateway_reference, failed_reason_key)
VALUES (pg_temp.req('a'), 'a4c00001-0000-4000-8000-000000000001', 20000, 'NGN', 'tip', 'failed',
        'flutterwave', 'suskii-a4nochg01', 'gateway_declined');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4nochg01', 20000, 'NGN', 280, NULL),
  'exception:late_capture', 'a success with no charge id goes to finance');
SELECT is((SELECT count(*)::int FROM public.refunds
           WHERE payment_id = pg_temp.pay('suskii-a4nochg01')), 0,
  'rather than to a refund that could only fail');
SELECT is(private.capture_payment('flutterwave', 'suskii-a4nochg01', 20000, 'NGN', 280, '9101'),
  'refunded', 'and a later report that names the charge refunds it as usual');
SELECT ok((SELECT resolved_at IS NOT NULL FROM public.payment_exceptions
           WHERE reference = 'suskii-a4nochg01' AND kind = 'late_capture'),
  'which closes the exception, so nobody returns the money a second time by hand');

-- ---------------------------------------------------------------------------
-- The finance summary counts what was collected and given back.
-- ---------------------------------------------------------------------------
INSERT INTO auth.users (id, phone) VALUES
  ('a4c00003-0000-4000-8000-000000000003', '2348000114003');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('a4c00003-0000-4000-8000-000000000003', ARRAY['finance_officer']::public.admin_role[]);
CREATE TEMP TABLE a4_expected AS
  SELECT sum(p.amount_minor)::bigint AS amt, sum(p.fee_minor)::bigint AS fee
  FROM public.payments p JOIN public.requests r ON r.id = p.request_id
  WHERE r.country_code = 'NG' AND p.currency = 'NGN'
    AND ((p.status IN ('held', 'refunded', 'partially_refunded') AND p.confirmed_at >= current_date)
         OR (p.status = 'failed' AND EXISTS (SELECT 1 FROM public.refunds f
                                             WHERE f.payment_id = p.id
                                               AND f.reason_code = 'paid_after_close')));
GRANT SELECT ON a4_expected TO authenticated;
SELECT set_config('request.jwt.claims',
  jsonb_build_object('sub', 'a4c00003-0000-4000-8000-000000000003', 'role', 'authenticated',
                     'aal', 'aal2')::text, true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT collected_minor::text || '/' || gateway_fees_minor::text
           FROM public.admin_finance_summary(current_date, current_date, 'NG')
           WHERE currency = 'NGN'),
          (SELECT amt::text || '/' || fee::text FROM a4_expected),
  'a paid-after-close payment is a collection, with its fee, as well as a refund');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Only the webhook's service role reaches any of this.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('a4c00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.gateway_capture_payment('flutterwave', 'suskii-a4000005', 525000,
    'NGN', 0, '1')$$, '42501', NULL, 'a customer cannot report their own payment as made');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT public.gateway_capture_payment('flutterwave', 'suskii-a4000005', 525000,
    'NGN', 0, '1')$$, '42501', NULL, 'nor can anybody signed out');
RESET ROLE;
SELECT ok(NOT has_function_privilege('authenticated',
            'private.capture_payment(text, text, bigint, char, bigint, text)', 'EXECUTE'),
  'and the function behind the door is closed to clients');

-- ---------------------------------------------------------------------------
-- The books.
-- ---------------------------------------------------------------------------
SELECT lives_ok($$SET CONSTRAINTS ALL IMMEDIATE$$,
  'every deferred money invariant holds, refunds within their payments included');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0,
  'and every posting balances');

SELECT * FROM finish();
ROLLBACK;
