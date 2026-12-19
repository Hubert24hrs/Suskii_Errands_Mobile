-- Audit 2026-12-19 (migration 20261219170000). While a chargeback waits for finance as
-- `chargeback_needs_review`, the settled-job payout sweep, a cancellation and a dispute decision
-- all wait, as the earnings and goods-money sweeps already did (ADR-0055). A chargeback on an
-- attempt that never funded the job goes to finance instead of releasing the hold, and so does a
-- success reported later for a payment the bank has taken back. The refund of a late duplicate
-- charge no longer reads as a hold already released.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(32);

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
-- One account's postings on one job, as stored: debits positive, credits negative.
CREATE FUNCTION pg_temp.posted(p_request uuid, p_type ledger.account_type) RETURNS bigint
LANGUAGE sql STABLE AS $fn$
  SELECT coalesce(sum(e.amount_minor), 0)::bigint
  FROM ledger.entries e
  JOIN ledger.transactions t ON t.id = e.transaction_id
  JOIN ledger.accounts a ON a.id = e.account_id
  WHERE t.request_id = p_request AND a.account_type = p_type;
$fn$;
-- What a call was refused with, message and detail, so a test can tell one refusal from another.
CREATE FUNCTION pg_temp.refusal(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_message text;
  v_detail  text;
BEGIN
  EXECUTE p_sql;
  RETURN 'no error';
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
  RETURN v_message || ': ' || coalesce(v_detail, '');
END $fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('c8a00001-0000-4000-8000-000000000001', '2348000136001'),   -- customer
  ('c8a00002-0000-4000-8000-000000000002', '2348000136002'),   -- provider
  ('c8a00003-0000-4000-8000-000000000003', '2348000136003'),   -- dispute officer, Nigeria
  ('c8a00004-0000-4000-8000-000000000004', '2348000136004');   -- finance officer
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'c8a0000%';
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'c8a00001-0000-4000-8000-000000000001';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = 'c8a00002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('c8a00002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('c8a00003-0000-4000-8000-000000000003', ARRAY['dispute_officer']::public.admin_role[],
   ARRAY['NG']::char(2)[]);
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('c8a00004-0000-4000-8000-000000000004', ARRAY['finance_officer']::public.admin_role[]);
-- Seven errands from one customer, more than an hour normally allows.
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.requests_per_hour', '50', false), ('limits.requests_per_day', '50', false);

CREATE TEMP TABLE ch (name text PRIMARY KEY, id uuid);
GRANT ALL ON ch TO authenticated, anon, service_role;

CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT id FROM ch WHERE name = p_name;
$fn$;

-- Request, offer, acceptance: a job agreed at 10,000.00, with p_float of goods money.
CREATE FUNCTION pg_temp.agreed_job(p_tag text, p_float bigint DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.as_user('c8a00001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-ch136-request-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Take the parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711,
    p_item_float_minor => p_float);
  PERFORM public.publish_request(v_request, 'key-ch136-publish-' || p_tag);
  PERFORM pg_temp.as_user('c8a00002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-ch136-offer-' || p_tag, v_request, 1000000);
  PERFORM pg_temp.as_user('c8a00001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-ch136-accept-' || p_tag, v_offer);
  INSERT INTO ch VALUES (p_tag, v_request);
  RETURN v_request;
END $fn$;

-- One checkout for the job, under the gateway reference `suskii-ch-<tag>`.
CREATE FUNCTION pg_temp.attempt(p_request uuid, p_tag text) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_payment uuid;
BEGIN
  PERFORM pg_temp.as_user('c8a00001-0000-4000-8000-000000000001');
  SELECT s.payment_id INTO v_payment
  FROM public.start_payment('key-ch136-payment-' || p_tag, p_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-ch-' || p_tag, NULL);
  INSERT INTO ch VALUES (p_tag || '_pay', v_payment);
  RETURN v_payment;
END $fn$;

-- The gateway reports that checkout paid in full, keeping 1.4%, under the charge it names.
CREATE FUNCTION pg_temp.paid(p_tag text, p_charge text) RETURNS text
LANGUAGE sql AS $fn$
  SELECT private.capture_payment('flutterwave', 'suskii-ch-' || p_tag, p.amount_minor, 'NGN',
           private.apply_bps(p.amount_minor, 140), p_charge)
  FROM public.payments p WHERE p.id = (SELECT c.id FROM ch c WHERE c.name = p_tag || '_pay');
$fn$;

-- ---------------------------------------------------------------------------------------------
-- 1. The payout sweep. Two jobs settle; then the bank takes back the one with goods money. The
--    sweep pays the other and leaves that one alone until finance has decided.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.agreed_job('gp', 50000);
SELECT pg_temp.attempt(pg_temp.id('gp'), 'gp');
SELECT pg_temp.agreed_job('cp');
SELECT pg_temp.attempt(pg_temp.id('cp'), 'cp');
SELECT is(pg_temp.paid('gp', 'ch-gp') || ' ' || pg_temp.paid('cp', 'ch-cp'), 'held held',
  'both jobs are paid for');
UPDATE public.requests SET status = 'confirmed' WHERE id IN (pg_temp.id('gp'), pg_temp.id('cp'));
UPDATE public.jobs SET item_float_spent_minor = 30000 WHERE request_id = pg_temp.id('gp');
-- Recording the spend stamps the receipt's time, so the clocks are set back after it.
UPDATE public.jobs
SET completed_at = now() - interval '3 days', confirmed_at = now() - interval '30 days',
    item_float_submitted_at = CASE WHEN request_id = pg_temp.id('gp')
                                   THEN now() - interval '3 days' END
WHERE request_id IN (pg_temp.id('gp'), pg_temp.id('cp'));
SELECT is(private.auto_approve_float_receipts(), 1, 'the goods money is released on the receipt');
SELECT is(private.recognise_due_earnings(), 2, 'and both jobs'' earnings are recognised');

SELECT is(public.gateway_record_chargeback(pg_temp.id('gp_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'a chargeback on the job with goods money is recorded for finance');
SELECT is(private.pay_out_settled_jobs(), 0, 'the payout sweep pays nothing out');
-- The provider has no payout account, so a job the sweep tries is deferred with an event.
SELECT is((SELECT count(*) FROM private.outbox o
           WHERE o.event_type = 'payout.deferred' AND o.aggregate_id = pg_temp.id('cp')::text)::text
          || ' ' || (SELECT count(*) FROM private.outbox o
                     WHERE o.event_type = 'payout.deferred'
                       AND o.aggregate_id = pg_temp.id('gp')::text)::text
          || ' ' || (SELECT count(*) FROM public.payouts p
                     WHERE p.request_id = pg_temp.id('gp'))::text,
  '1 0 0', 'it tried the other job and did not touch the one under review');

SELECT pg_temp.as_admin('c8a00004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT public.resolve_payment_exception(
  (SELECT e.id FROM public.payment_exceptions e
   WHERE e.payment_id = (SELECT id FROM ch WHERE name = 'gp_pay')
     AND e.kind = 'chargeback_needs_review' AND e.resolved_at IS NULL),
  'Won at the gateway; pay the provider as usual');
RESET ROLE;
SELECT private.pay_out_settled_jobs();
SELECT is((SELECT count(*)::int FROM private.outbox o
           WHERE o.event_type = 'payout.deferred' AND o.aggregate_id = pg_temp.id('gp')::text), 1,
  'once finance has decided, the next run tries it');

-- ---------------------------------------------------------------------------------------------
-- 2. A cancellation. Mid-job, the bank takes back a job with goods money: neither side can cancel
--    it until finance has decided, because a refund on top would pay the customer twice.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.agreed_job('gc', 50000);
SELECT pg_temp.attempt(pg_temp.id('gc'), 'gc');
SELECT pg_temp.paid('gc', 'ch-gc');
UPDATE public.requests SET status = 'in_progress' WHERE id = pg_temp.id('gc');
SELECT is(public.gateway_record_chargeback(pg_temp.id('gc_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'a chargeback mid-job on a job with goods money is recorded for finance');

SELECT pg_temp.as_user('c8a00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.refusal(format(
    $$SELECT * FROM public.cancel_job('key-ch-cancel-gc-c1', %L, 'changed_my_mind')$$,
    (SELECT id FROM ch WHERE name = 'gc'))),
  'ERR_JOB_NOT_CANCELLABLE: the payment is under review', 'the customer cannot cancel it meanwhile');
RESET ROLE;
SELECT pg_temp.as_user('c8a00002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.refusal(format(
    $$SELECT * FROM public.cancel_job('key-ch-cancel-gc-p1', %L, 'cannot_continue')$$,
    (SELECT id FROM ch WHERE name = 'gc'))),
  'ERR_JOB_NOT_CANCELLABLE: the payment is under review', 'nor can the provider');
RESET ROLE;
SELECT is((SELECT p.status::text FROM public.payments p WHERE p.id = pg_temp.id('gc_pay'))
          || ' ' || (SELECT count(*) FROM public.refunds f
                     WHERE f.request_id = pg_temp.id('gc'))::text
          || ' ' || (SELECT count(*) FROM ledger.transactions t
                     WHERE t.request_id = pg_temp.id('gc') AND t.kind = 'cancellation')::text
          || ' ' || (SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('gc')),
  'held 0 0 in_progress', 'nothing was refunded and the hold is untouched');

SELECT pg_temp.as_admin('c8a00004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT public.resolve_payment_exception(
  (SELECT e.id FROM public.payment_exceptions e
   WHERE e.payment_id = (SELECT id FROM ch WHERE name = 'gc_pay')
     AND e.kind = 'chargeback_needs_review' AND e.resolved_at IS NULL),
  'Won at the gateway; the job carries on');
RESET ROLE;
SELECT pg_temp.as_user('c8a00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT c.refund_minor FROM public.cancel_job('key-ch-cancel-gc-c2',
             (SELECT id FROM ch WHERE name = 'gc'), 'changed_my_mind') c) > 0,
  'once finance has decided, the customer can cancel');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- 3. A dispute decision. The customer disputes a job with goods money and the bank takes the
--    money back as well: the officer cannot decide until finance has.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.agreed_job('gd', 50000);
SELECT pg_temp.attempt(pg_temp.id('gd'), 'gd');
SELECT pg_temp.paid('gd', 'ch-gd');
UPDATE public.requests SET status = 'confirmed' WHERE id = pg_temp.id('gd');
UPDATE public.jobs SET completed_at = now(), confirmed_at = now() - interval '1 hour'
WHERE request_id = pg_temp.id('gd');
SELECT pg_temp.as_user('c8a00001-0000-4000-8000-000000000001');
INSERT INTO ch VALUES ('gd_dispute', public.open_dispute('key-ch136-open-gd', pg_temp.id('gd'),
  'not_completed', 'Half of the shopping never arrived.'));
SELECT is(public.gateway_record_chargeback(pg_temp.id('gd_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'a chargeback during the dispute is recorded for finance');

SELECT pg_temp.as_admin('c8a00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.refusal(format(
    $$SELECT public.resolve_dispute('key-ch136-resolve-gd-1', %L, 'partial_refund', 500000,
        'Half of the shopping arrived.', 'none', 'Half the price comes back.')$$,
    (SELECT id FROM ch WHERE name = 'gd_dispute'))),
  'ERR_CHARGEBACK_NEEDS_REVIEW: the bank has taken this payment back: finance settles the '
  'chargeback first',
  'the dispute officer cannot decide it meanwhile');
RESET ROLE;
SELECT is((SELECT d.status::text FROM public.disputes d WHERE d.id = pg_temp.id('gd_dispute'))
          || ' ' || (SELECT p.status::text FROM public.payments p WHERE p.id = pg_temp.id('gd_pay'))
          || ' ' || (SELECT (j.item_float_approved_at IS NULL)::text FROM public.jobs j
                     WHERE j.request_id = pg_temp.id('gd'))
          || ' ' || (SELECT count(*) FROM ledger.transactions t
                     WHERE t.request_id = pg_temp.id('gd')
                       AND t.idempotency_key LIKE 'dispute:%')::text,
  'open held true 0', 'the dispute is still open, the goods money unreleased and nothing posted');

SELECT pg_temp.as_admin('c8a00004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT public.resolve_payment_exception(
  (SELECT e.id FROM public.payment_exceptions e
   WHERE e.payment_id = (SELECT id FROM ch WHERE name = 'gd_pay')
     AND e.kind = 'chargeback_needs_review' AND e.resolved_at IS NULL),
  'Won at the gateway; the dispute goes on');
RESET ROLE;
SELECT pg_temp.as_admin('c8a00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_dispute('key-ch136-resolve-gd-2', (SELECT id FROM ch WHERE name = 'gd_dispute'),
            'provider_paid', 0, 'The receipt and the photos show the goods delivered.', 'none',
            'The goods were delivered.'),
  'resolved'::public.dispute_status, 'once finance has decided, the officer can decide');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- 4. An attempt that never funded the job. The first card is declined, a second attempt pays,
--    and then the first one's late success arrives naming no charge, so it cannot be refunded
--    automatically. The bank takes that one back: only the second attempt is in the hold.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.agreed_job('du');
SELECT pg_temp.attempt(pg_temp.id('du'), 'du1');
SELECT ok(private.fail_gateway_payment('flutterwave', 'suskii-ch-du1', 'gateway_declined'),
  'the first card is declined');
SELECT pg_temp.attempt(pg_temp.id('du'), 'du2');
SELECT is(pg_temp.paid('du2', 'ch-du2'), 'held', 'the second attempt pays for the job');
UPDATE public.requests SET status = 'in_progress' WHERE id = pg_temp.id('du');
SELECT is(pg_temp.paid('du1', NULL), 'exception:late_capture',
  'the first attempt''s late success, naming no charge, goes to finance');
SELECT is(public.gateway_record_chargeback(pg_temp.id('du1_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'a chargeback on the attempt that never funded the job is recorded for finance');
SELECT is((SELECT e.detail ->> 'why' FROM public.payment_exceptions e
           WHERE e.payment_id = pg_temp.id('du1_pay') AND e.kind = 'chargeback_needs_review'
             AND e.resolved_at IS NULL)
          || ' / ' || (SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('du'))
          || ' ' || (SELECT p.status::text FROM public.payments p
                     WHERE p.id = pg_temp.id('du2_pay'))
          || ' ' || (-pg_temp.posted(pg_temp.id('du'), 'held_funds')
                     = (SELECT p.job_amount_minor + p.service_charge_minor FROM public.payments p
                        WHERE p.id = pg_temp.id('du2_pay')))::text,
  'this payment did not fund the job / in_progress held true',
  'the job carries on, and the payment that did fund it is still held in full');
-- The gateway reports the first attempt's success again, naming the charge this time. The bank
-- has already returned that money, so it is not returned a second time: finance decides.
SELECT is(pg_temp.paid('du1', 'ch-du1'), 'exception:late_capture',
  'a later report of the charged-back attempt goes to finance');
SELECT is((SELECT count(*) FROM public.refunds f WHERE f.payment_id = pg_temp.id('du1_pay'))::text
          || ' ' || (SELECT count(*) FROM ledger.transactions t
                     WHERE t.idempotency_key = 'paid_after_close:' || pg_temp.id('du1_pay')::text)::text,
  '0 0', 'and it is not refunded');

-- 4b. A chargeback on an attempt whose capture has not reached us yet. When the capture arrives,
--     it must not fund the job with money the bank has already taken back.
SELECT pg_temp.agreed_job('pe');
SELECT pg_temp.attempt(pg_temp.id('pe'), 'pe');
SELECT is(public.gateway_record_chargeback(pg_temp.id('pe_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'a chargeback on an attempt not yet captured is recorded for finance');
SELECT is(pg_temp.paid('pe', 'ch-pe'), 'exception:late_capture',
  'its capture, arriving after, goes to finance');
SELECT is((SELECT p.status::text FROM public.payments p WHERE p.id = pg_temp.id('pe_pay'))
          || ' ' || (SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('pe'))
          || ' ' || pg_temp.posted(pg_temp.id('pe'), 'held_funds')::text,
  'pending payment_pending 0', 'and the job is not funded');

-- ---------------------------------------------------------------------------------------------
-- 5. A late duplicate refunded automatically. Its refund is booked under the job as `refund`,
--    without touching the hold, so the bank taking back the payment that did fund the job is an
--    ordinary chargeback while the money is held: the job ends and the hold is released once.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.agreed_job('pc');
SELECT pg_temp.attempt(pg_temp.id('pc'), 'pc1');
SELECT private.fail_gateway_payment('flutterwave', 'suskii-ch-pc1', 'gateway_declined');
SELECT pg_temp.attempt(pg_temp.id('pc'), 'pc2');
SELECT pg_temp.paid('pc2', 'ch-pc2');
UPDATE public.requests SET status = 'in_progress' WHERE id = pg_temp.id('pc');
SELECT is(pg_temp.paid('pc1', 'ch-pc1'), 'refunded',
  'the first attempt''s late success goes straight back to the customer');
SELECT isnt(public.gateway_record_chargeback(pg_temp.id('pc2_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'a chargeback on the payment that funded the job is booked, not sent to finance');
SELECT is((SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id('pc'))
          || ' ' || (SELECT p.status::text FROM public.payments p
                     WHERE p.id = pg_temp.id('pc2_pay'))
          || ' ' || pg_temp.posted(pg_temp.id('pc'), 'held_funds')::text
          || ' ' || (SELECT count(*) FROM public.payment_exceptions e
                     JOIN public.payments p ON p.id = e.payment_id
                     WHERE p.request_id = pg_temp.id('pc')
                       AND e.kind = 'chargeback_needs_review')::text,
  'refunded refunded 0 0', 'the job ends and the hold is released exactly once');

-- ---------------------------------------------------------------------------------------------
-- 6. Locks and grants. A single session cannot race, so the order is read from the definitions:
--    the job before the payment, as the earnings sweep takes them, and the webhook's door holding
--    the job's lock until its review row is committed.
-- ---------------------------------------------------------------------------------------------
SELECT ok(position('FROM public.jobs j WHERE j.request_id = v_request FOR UPDATE'
                   IN pg_get_functiondef('private.record_chargeback(uuid,bigint,text)'::regprocedure))
          BETWEEN 1 AND
          position('FROM public.payments p WHERE p.id = p_payment_id FOR UPDATE'
                   IN pg_get_functiondef('private.record_chargeback(uuid,bigint,text)'::regprocedure)),
  'a chargeback locks the job before the payment');
SELECT ok(position('FOR UPDATE'
                   IN pg_get_functiondef(
                        'public.gateway_record_chargeback(uuid,bigint,text)'::regprocedure))
          BETWEEN 1 AND
          position('RETURN private.record_chargeback'
                   IN pg_get_functiondef(
                        'public.gateway_record_chargeback(uuid,bigint,text)'::regprocedure)),
  'and the webhook''s door takes the job''s lock outside the block that can refuse');
SELECT ok(NOT has_function_privilege('authenticated', 'private.chargeback_review_open(uuid)',
                                     'EXECUTE')
          AND NOT has_function_privilege('anon', 'private.chargeback_review_open(uuid)', 'EXECUTE'),
  'the review test is not callable by a client');

SELECT * FROM finish();
ROLLBACK;
