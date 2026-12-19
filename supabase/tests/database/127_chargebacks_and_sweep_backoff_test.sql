-- Chargebacks and the hourly money sweeps (migration 20261218200000, ADR-0055). A chargeback while
-- the money is held ends a job without goods money at any working stage, closes an open dispute
-- and tells the provider; every chargeback the books take becomes a contest task for finance; one
-- the books refuse is recorded for a person instead of failing the webhook; and a job a sweep
-- cannot settle is held for a person instead of failing every hour.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(45);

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

INSERT INTO auth.users (id, phone) VALUES
  ('c7a00001-0000-4000-8000-000000000001', '2348000072001'),   -- customer
  ('c7a00002-0000-4000-8000-000000000002', '2348000072002'),   -- provider
  ('c7a00003-0000-4000-8000-000000000003', '2348000072003');   -- finance officer
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'c7a00001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'c7a00002-0000-4000-8000-000000000002';
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id = 'c7a00003-0000-4000-8000-000000000003';
INSERT INTO public.provider_profiles (user_id) VALUES ('c7a00002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('c7a00003-0000-4000-8000-000000000003', ARRAY['finance_officer']::public.admin_role[]);
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code = 'NG';
-- Fifteen errands from one customer, more than an hour normally allows.
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.requests_per_hour', '50', false), ('limits.requests_per_day', '50', false);
-- Marking a job done needs its category's proofs, which this test is not about.
UPDATE public.service_categories SET proof_requirements = '{}'::jsonb
WHERE key = 'personal_assistance';

CREATE TEMP TABLE cs (name text PRIMARY KEY, id uuid);
GRANT ALL ON cs TO authenticated, anon, service_role;

-- Request, offer, acceptance: a job agreed at p_price.
CREATE FUNCTION pg_temp.agreed_job(p_tag text, p_price bigint, p_float bigint DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.as_user('c7a00001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-cs-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Take the parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711,
    p_item_float_minor => p_float);
  PERFORM public.publish_request(v_request, 'key-cs-pub-' || p_tag);
  PERFORM pg_temp.as_user('c7a00002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-cs-off-' || p_tag, v_request, p_price);
  PERFORM pg_temp.as_user('c7a00001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-cs-acc-' || p_tag, v_offer);
  RETURN v_request;
END $fn$;

-- The customer pays what `start_payment` asks and the gateway verifies it, keeping 1.4%. The
-- gateway's reference is `suskii-cs-<tag>`.
CREATE FUNCTION pg_temp.pay(p_tag text, p_request uuid) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.as_user('c7a00001-0000-4000-8000-000000000001');
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-cs-pay-' || p_tag, p_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-cs-' || p_tag, NULL);
  IF private.capture_payment('flutterwave', 'suskii-cs-' || p_tag, v_amount, 'NGN',
       private.apply_bps(v_amount, 140), 'ch-cs-' || p_tag) <> 'held' THEN
    RAISE EXCEPTION 'payment % was not captured', p_tag;
  END IF;
  RETURN v_payment;
END $fn$;

-- A paid job moved to p_status and then charged back through the webhook's door.
CREATE FUNCTION pg_temp.charged_back_at(p_tag text, p_status public.job_status) RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_payment uuid;
BEGIN
  v_request := pg_temp.agreed_job(p_tag, 1000000);
  v_payment := pg_temp.pay(p_tag, v_request);
  INSERT INTO cs VALUES (p_tag, v_request), (p_tag || '_pay', v_payment);
  UPDATE public.requests SET status = p_status WHERE id = v_request AND status <> p_status;
  PERFORM public.gateway_record_chargeback(v_payment, 2500, 'gateway_chargeback');
  RETURN p_status::text || '>'
         || (SELECT r.status::text FROM public.requests r WHERE r.id = v_request);
END $fn$;

-- ---------------------------------------------------------------------------------------------
-- 1. A chargeback while the money is held ends the job, at any working stage.
-- ---------------------------------------------------------------------------------------------
SELECT is(
  (SELECT string_agg(pg_temp.charged_back_at('st00000' || n, s), ', ' ORDER BY n)
   FROM unnest(ARRAY['paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                     'completed_by_provider', 'confirmed']::public.job_status[])
        WITH ORDINALITY AS u(s, n)),
  'paid_held>refunded, assigned>refunded, en_route>refunded, arrived>refunded, '
  'in_progress>refunded, completed_by_provider>refunded, confirmed>refunded',
  'a chargeback while the money is held ends the job at every working stage');
SELECT is((SELECT count(*)::int FROM public.job_events e
           WHERE e.to_status = 'refunded' AND e.actor_kind = 'system'
             AND e.reason_code = 'charged_back'
             AND e.request_id IN (SELECT id FROM cs WHERE name ~ '^st0+[0-9]$')), 7,
  'each as a system transition that says why');
SELECT is((SELECT count(*)::int FROM public.notifications n
           WHERE n.user_id = 'c7a00002-0000-4000-8000-000000000002'
             AND n.title_key = 'notification.job.cancelled.title'
             AND n.params ->> 'reason' = 'payment_reversed'
             AND NOT n.params ?| ARRAY['amount_minor', 'compensation_minor', 'refund_minor']), 7,
  'the provider is told each job has stopped, with no amount in the notice');
SELECT is((SELECT count(*)::int FROM public.payment_exceptions e
           WHERE e.kind = 'chargeback_contest' AND e.gateway = 'flutterwave'
             AND e.reference ~ '^suskii-cs-st0+[0-9]$' AND e.resolved_at IS NULL
             AND (e.detail ->> 'settled')::boolean = false), 7,
  'and finance has a task to contest each one, under the gateway''s own reference');
SELECT is((SELECT sum(pg_temp.posted(id, 'held_funds'))::bigint
           FROM cs WHERE name ~ '^st0+[0-9]$'), 0::bigint,
  'every hold went back to the gateway, so nothing is owed on any of them');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0,
  'and every posting balances');

-- ---------------------------------------------------------------------------------------------
-- 2. A job under dispute: the bank has decided the money, so the dispute is closed.
-- ---------------------------------------------------------------------------------------------
INSERT INTO cs VALUES ('dp', pg_temp.agreed_job('dp000001', 1000000));
INSERT INTO cs VALUES ('dp_pay', pg_temp.pay('dp000001', (SELECT id FROM cs WHERE name = 'dp')));
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM cs WHERE name = 'dp');
UPDATE public.jobs SET confirmed_at = now() - interval '1 hour'
WHERE request_id = (SELECT id FROM cs WHERE name = 'dp');
SELECT pg_temp.as_user('c7a00001-0000-4000-8000-000000000001');
INSERT INTO cs VALUES ('dp_dsp', public.open_dispute('key-cs-dsp-dp000001',
  (SELECT id FROM cs WHERE name = 'dp'), 'never_arrived', 'Nothing came.'));
SELECT ok(public.gateway_record_chargeback((SELECT id FROM cs WHERE name = 'dp_pay'), 2500,
            'gateway_chargeback') IS NOT NULL,
  'a job under dispute is charged back by the customer''s bank');
SELECT is((SELECT r.status::text || ' ' || d.status::text || ' ' || d.resolution_key || ' '
                  || coalesce(d.refund_minor::text, 'no refund')
           FROM public.disputes d JOIN public.requests r ON r.id = d.request_id
           WHERE d.id = (SELECT id FROM cs WHERE name = 'dp_dsp')),
  'refunded resolved charged_back no refund',
  'the job ends and the dispute is closed as charged back, with no refund of its own');
SELECT is((SELECT count(*)::int FROM audit.log l
           WHERE l.action = 'dispute.closed_by_chargeback'
             AND l.target_id = (SELECT id::text FROM cs WHERE name = 'dp_dsp')), 1,
  'and the closing is in the audit log');

-- ---------------------------------------------------------------------------------------------
-- 3. The same chargeback reported twice.
-- ---------------------------------------------------------------------------------------------
SELECT is(public.gateway_record_chargeback((SELECT id FROM cs WHERE name = 'st000001_pay'), 2500,
            'gateway_chargeback'),
  (SELECT t.id FROM ledger.transactions t
   WHERE t.kind = 'chargeback'
     AND t.idempotency_key = 'chargeback:' || (SELECT id FROM cs WHERE name = 'st000001_pay')),
  'a chargeback reported again returns the posting it already made');
SELECT is((SELECT (SELECT count(*) FROM public.notifications n
                   WHERE n.params ->> 'request_id' = c.id::text
                     AND n.title_key = 'notification.job.cancelled.title')
                  || ' ' || (SELECT count(*) FROM public.payment_exceptions e
                             WHERE e.reference = 'suskii-cs-st000001')
                  || ' ' || (SELECT count(*) FROM private.outbox o
                             WHERE o.event_type = 'payment.charged_back'
                               AND o.aggregate_id = (SELECT id::text FROM cs
                                                     WHERE name = 'st000001_pay'))
           FROM cs c WHERE c.name = 'st000001'),
  '1 1 1', 'and tells nobody twice, files no second task and emits no second event');

-- ---------------------------------------------------------------------------------------------
-- 4. After the earnings were recognised: posting 7, the job left alone, a task all the same.
-- ---------------------------------------------------------------------------------------------
INSERT INTO cs VALUES ('sd', pg_temp.agreed_job('sd000001', 1000000));
INSERT INTO cs VALUES ('sd_pay', pg_temp.pay('sd000001', (SELECT id FROM cs WHERE name = 'sd')));
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM cs WHERE name = 'sd');
UPDATE public.jobs SET confirmed_at = now() - interval '30 days'
WHERE request_id = (SELECT id FROM cs WHERE name = 'sd');
SELECT is(private.recognise_due_earnings(), 1, 'a job settles');
SELECT ok(public.gateway_record_chargeback((SELECT id FROM cs WHERE name = 'sd_pay'), 2500,
            'gateway_chargeback') IS NOT NULL,
  'and is charged back afterwards');
SELECT is((SELECT r.status::text || ' ' || (SELECT count(*) FROM public.notifications n
                                            WHERE n.params ->> 'request_id' = r.id::text
                                              AND n.title_key = 'notification.job.cancelled.title')
                  || ' ' || (SELECT (e.detail ->> 'settled') FROM public.payment_exceptions e
                             WHERE e.kind = 'chargeback_contest'
                               AND e.reference = 'suskii-cs-sd000001')
           FROM public.requests r WHERE r.id = (SELECT id FROM cs WHERE name = 'sd')),
  'settlement_pending 0 true',
  'the work was done, so the job stays where it is and nobody is told to stop, but finance '
  'still has the contest task');

-- ---------------------------------------------------------------------------------------------
-- 5. A chargeback the books refuse is recorded for a person, and the webhook is answered.
-- ---------------------------------------------------------------------------------------------
INSERT INTO cs VALUES ('nr', pg_temp.agreed_job('nr000001', 1000000));
INSERT INTO cs VALUES ('nr_pay', pg_temp.pay('nr000001', (SELECT id FROM cs WHERE name = 'nr')));
SELECT pg_temp.as_user('c7a00001-0000-4000-8000-000000000001');
SELECT ok((SELECT refund_minor FROM public.cancel_job('key-cs-cancel-nr000001',
             (SELECT id FROM cs WHERE name = 'nr'), 'changed_my_mind')) > 0,
  'a paid job is cancelled and refunded');
SELECT is(public.gateway_record_chargeback((SELECT id FROM cs WHERE name = 'nr_pay'), 2500,
            'gateway_chargeback'), NULL::bigint,
  'the bank then charges the same payment back: the webhook is answered, with nothing booked');
SELECT is((SELECT e.kind || ' ' || (e.detail ->> 'reason_key') || ' ' || e.gateway || ' '
                  || e.reference
           FROM public.payment_exceptions e
           WHERE e.payment_id = (SELECT id FROM cs WHERE name = 'nr_pay') AND e.resolved_at IS NULL),
  'chargeback_needs_review ERR_CHARGEBACK_NEEDS_REVIEW flutterwave suskii-cs-nr000001',
  'and a person is asked to decide it, under the gateway''s reference');
SELECT is((SELECT (SELECT count(*) FROM ledger.transactions t
                   WHERE t.kind = 'chargeback'
                     AND t.idempotency_key = 'chargeback:' || p.id::text)
                  || ' ' || p.status::text || ' ' || r.status::text
           FROM public.payments p JOIN public.requests r ON r.id = p.request_id
           WHERE p.id = (SELECT id FROM cs WHERE name = 'nr_pay')),
  '0 refunded cancelled', 'everything the refused attempt began is undone');
SELECT throws_ok(
  format($$SELECT private.record_chargeback(%L, 2500, 'fraud')$$,
    (SELECT id FROM cs WHERE name = 'nr_pay')),
  'P0001', 'ERR_CHARGEBACK_NEEDS_REVIEW',
  'the bookkeeping function itself still refuses it, as it always has');

SELECT pg_temp.as_admin('c7a00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT ok(public.resolve_payment_exception(
  (SELECT e.id FROM public.payment_exceptions e
   WHERE e.payment_id = (SELECT id FROM cs WHERE name = 'nr_pay')),
  'Checked at the gateway: the refund reached the customer first'),
  'finance settles it by hand and closes the task');
RESET ROLE;
SELECT is(public.gateway_record_chargeback((SELECT id FROM cs WHERE name = 'nr_pay'), 2500,
            'gateway_chargeback'), NULL::bigint, 'the gateway reports it again');
SELECT is((SELECT count(*)::int || ' ' || bool_and(e.resolved_at IS NULL)::text || ' '
                  || bool_and(e.detail ? 'reopened_at')::text
           FROM public.payment_exceptions e
           WHERE e.payment_id = (SELECT id FROM cs WHERE name = 'nr_pay')),
  '1 true true', 'and the same task opens again, rather than a second one or none');

-- ---------------------------------------------------------------------------------------------
-- 6. The earnings sweep: a job that always fails no longer blocks the queue.
-- ---------------------------------------------------------------------------------------------
-- ea is a job charged back before this migration: the books took the money back, and the job
-- was left `confirmed`, which the earnings sweep then failed on every hour.
INSERT INTO cs VALUES ('ea', pg_temp.agreed_job('ea000001', 1000000));
INSERT INTO cs VALUES ('ea_pay', pg_temp.pay('ea000001', (SELECT id FROM cs WHERE name = 'ea')));
SELECT private.record_chargeback((SELECT id FROM cs WHERE name = 'ea_pay'), 0, 'gateway_chargeback');
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM cs WHERE name = 'ea');
UPDATE public.jobs SET confirmed_at = now() - interval '40 days'
WHERE request_id = (SELECT id FROM cs WHERE name = 'ea');
-- eb is a good job, confirmed later.
INSERT INTO cs VALUES ('eb', pg_temp.agreed_job('eb000001', 1000000));
INSERT INTO cs VALUES ('eb_pay', pg_temp.pay('eb000001', (SELECT id FROM cs WHERE name = 'eb')));
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM cs WHERE name = 'eb');
UPDATE public.jobs SET confirmed_at = now() - interval '35 days'
WHERE request_id = (SELECT id FROM cs WHERE name = 'eb');

SELECT is(private.recognise_due_earnings(1), 0,
  'the sweep cannot settle the first job');
SELECT is((SELECT e.kind || ' ' || (e.detail ->> 'reason_key') || ' '
                  || (e.payment_id = (SELECT id FROM cs WHERE name = 'ea_pay'))::text
           FROM public.payment_exceptions e
           WHERE e.reference = (SELECT id::text FROM cs WHERE name = 'ea')
             AND e.resolved_at IS NULL),
  'earnings_recognise_failed ERR_PAYMENT_NOT_FOUND true',
  'so it is held for a person, under the job, with the reason');
SELECT is(private.recognise_due_earnings(1), 1,
  'and the next sweep settles the other job');
-- A sweep's own writes are read in the next statement: one statement reads the state as it began.
SELECT is(private.recognise_due_earnings(), 0, 'the held job is not tried again');
SELECT is((SELECT count(*)::int FROM private.outbox o
           WHERE o.event_type = 'earnings.recognise_failed'
             AND o.aggregate_id = (SELECT id::text FROM cs WHERE name = 'ea')), 1,
  'so it has failed once, rather than once an hour');

SELECT pg_temp.as_admin('c7a00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT public.resolve_payment_exception(
  (SELECT e.id FROM public.payment_exceptions e
   WHERE e.reference = (SELECT id::text FROM cs WHERE name = 'ea')),
  'Looked at it; trying again');
RESET ROLE;
SELECT is(private.recognise_due_earnings(), 0, 'closing the task lets the sweep try it once more');
SELECT is((SELECT count(*) FROM private.outbox o
           WHERE o.event_type = 'earnings.recognise_failed'
             AND o.aggregate_id = (SELECT id::text FROM cs WHERE name = 'ea'))::text
          || ' ' || (SELECT count(*)::text || ' ' || bool_and(e.resolved_at IS NULL)::text
                     FROM public.payment_exceptions e
                     WHERE e.reference = (SELECT id::text FROM cs WHERE name = 'ea')),
  '2 1 true', 'and a second failure opens the same task again');

SELECT is(private.repair_charged_back_jobs(), 1,
  'the repair moves the job the old code left behind');
SELECT is(private.repair_charged_back_jobs()::text || ' '
          || (SELECT r.status::text FROM public.requests r
              WHERE r.id = (SELECT id FROM cs WHERE name = 'ea')),
  '0 refunded', 'to refunded, once');

-- ---------------------------------------------------------------------------------------------
-- 7. The goods-money sweep, the same way, and a top-up left to its own clock.
-- ---------------------------------------------------------------------------------------------
-- A receipt for 100 against a job that carried no goods money: the release can never balance.
INSERT INTO cs VALUES ('fl', pg_temp.agreed_job('fl000001', 1000000));
INSERT INTO cs VALUES ('fl_pay', pg_temp.pay('fl000001', (SELECT id FROM cs WHERE name = 'fl')));
-- tu has a top-up waiting for the customer.
INSERT INTO cs VALUES ('tu', pg_temp.agreed_job('tu000001', 1000000));
INSERT INTO cs VALUES ('tu_pay', pg_temp.pay('tu000001', (SELECT id FROM cs WHERE name = 'tu')));
-- gf carried 500.00 of goods money and its receipt is above it with no top-up, so its release
-- cannot balance either, and its earnings wait for that release.
INSERT INTO cs VALUES ('gf', pg_temp.agreed_job('gf000001', 1000000, 50000));
INSERT INTO cs VALUES ('gf_pay', pg_temp.pay('gf000001', (SELECT id FROM cs WHERE name = 'gf')));
UPDATE public.requests SET status = 'confirmed'
WHERE id IN (SELECT id FROM cs WHERE name IN ('fl', 'tu', 'gf'));
UPDATE public.jobs SET item_float_spent_minor = 100
WHERE request_id IN (SELECT id FROM cs WHERE name IN ('fl', 'tu'));
UPDATE public.jobs SET item_float_spent_minor = 60000
WHERE request_id = (SELECT id FROM cs WHERE name = 'gf');
UPDATE public.jobs
SET completed_at = now() - interval '3 days', item_float_submitted_at = now() - interval '3 days'
WHERE request_id IN (SELECT id FROM cs WHERE name IN ('fl', 'tu', 'gf'));
INSERT INTO public.float_top_ups (request_id, requested_by, float_minor, spent_minor, currency,
                                  receipt_path, respond_by)
VALUES ((SELECT id FROM cs WHERE name = 'tu'), 'c7a00002-0000-4000-8000-000000000002', 50, 100,
        'NGN', (SELECT id FROM cs WHERE name = 'tu')::text || '/till.jpg', now() + interval '1 hour');

SELECT is(private.auto_approve_float_receipts(), 0, 'the goods-money sweep cannot release it');
SELECT is((SELECT e.kind || ' ' || (e.detail ->> 'reason_key')
           FROM public.payment_exceptions e
           WHERE e.reference = (SELECT id::text FROM cs WHERE name = 'fl')
             AND e.resolved_at IS NULL),
  'float_release_failed ERR_INVALID_AMOUNT', 'so it is held for a person');
SELECT is(private.auto_approve_float_receipts(), 0, 'and is not tried again');
SELECT is((SELECT count(*)::int FROM private.outbox o
           WHERE o.event_type = 'float.auto_release_failed'
             AND o.aggregate_id = (SELECT id::text FROM cs WHERE name = 'fl')), 1,
  'so it has failed once');
SELECT is((SELECT count(*) FROM private.outbox o
           WHERE o.event_type = 'float.auto_release_failed'
             AND o.aggregate_id = (SELECT id::text FROM cs WHERE name = 'tu'))
          + (SELECT count(*) FROM public.payment_exceptions e
             WHERE e.reference = (SELECT id::text FROM cs WHERE name = 'tu')),
  0::bigint,
  'a job whose top-up the customer has not answered is not attempted, and nobody is asked about it');

-- The earnings sweep leaves a job alone while its goods money is held for a person: its earnings
-- cannot be recognised before that money is released, so trying would fail every hour.
UPDATE public.jobs SET confirmed_at = now() - interval '30 days'
WHERE request_id = (SELECT id FROM cs WHERE name = 'gf');
SELECT is(private.recognise_due_earnings(), 0, 'the earnings sweep finds nothing it can settle');
SELECT is((SELECT (SELECT count(*) FROM private.outbox o
                   WHERE o.event_type = 'earnings.recognise_failed'
                     AND o.aggregate_id = (SELECT id::text FROM cs WHERE name = 'gf'))::text
                  || ' ' || (SELECT e.kind FROM public.payment_exceptions e
                             WHERE e.reference = (SELECT id::text FROM cs WHERE name = 'gf')
                               AND e.resolved_at IS NULL)
                  || ' ' || (SELECT r.status::text FROM public.requests r
                             WHERE r.id = (SELECT id FROM cs WHERE name = 'gf'))),
  '0 float_release_failed confirmed',
  'and does not try the job whose goods money is held, which stays confirmed with one task');

-- ---------------------------------------------------------------------------------------------
-- 8. A job with goods money charged back mid-job: the books refuse it for a person, and nothing
--    is paid out on the job until that person has decided.
-- ---------------------------------------------------------------------------------------------
INSERT INTO cs VALUES ('gc', pg_temp.agreed_job('gc000001', 1000000, 50000));
INSERT INTO cs VALUES ('gc_pay', pg_temp.pay('gc000001', (SELECT id FROM cs WHERE name = 'gc')));
UPDATE public.requests SET status = 'in_progress' WHERE id = (SELECT id FROM cs WHERE name = 'gc');
SELECT is(public.gateway_record_chargeback((SELECT id FROM cs WHERE name = 'gc_pay'), 2500,
            'gateway_chargeback'), NULL::bigint,
  'a chargeback on a job with goods money is recorded for a person');
-- The job carries on: 300.00 of the 500.00 is spent, the work is done and the customer confirms.
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM cs WHERE name = 'gc');
UPDATE public.jobs SET item_float_spent_minor = 30000
WHERE request_id = (SELECT id FROM cs WHERE name = 'gc');
-- Separately: recording the spend stamps the receipt's time, so the clock is set back after it.
UPDATE public.jobs
SET completed_at = now() - interval '3 days', item_float_submitted_at = now() - interval '3 days',
    confirmed_at = now() - interval '30 days'
WHERE request_id = (SELECT id FROM cs WHERE name = 'gc');
SELECT is(private.auto_approve_float_receipts(), 0, 'the goods-money sweep leaves it alone');
SELECT is(private.recognise_due_earnings(), 0, 'and so does the earnings sweep');
SELECT is((SELECT (SELECT e.kind || ' ' || (e.detail ->> 'reason_key')
                   FROM public.payment_exceptions e
                   WHERE e.payment_id = (SELECT id FROM cs WHERE name = 'gc_pay')
                     AND e.resolved_at IS NULL)
                  || ' ' || (SELECT count(*) FROM private.outbox o
                             WHERE o.aggregate_id = (SELECT id::text FROM cs WHERE name = 'gc')
                               AND o.event_type IN ('float.auto_release_failed',
                                                    'earnings.recognise_failed'))::text
                  || ' ' || (SELECT count(*) FROM public.payment_exceptions e
                             WHERE e.reference = (SELECT id::text FROM cs WHERE name = 'gc'))::text
                  || ' ' || (SELECT p.status::text FROM public.payments p
                             WHERE p.id = (SELECT id FROM cs WHERE name = 'gc_pay'))
                  || ' ' || (SELECT (j.item_float_approved_at IS NULL)::text FROM public.jobs j
                             WHERE j.request_id = (SELECT id FROM cs WHERE name = 'gc'))),
  'chargeback_needs_review ERR_ILLEGAL_TRANSITION 0 0 held true',
  'nothing was tried and nothing failed: the money is still held and the goods money unreleased');

SELECT pg_temp.as_admin('c7a00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT public.resolve_payment_exception(
  (SELECT e.id FROM public.payment_exceptions e
   WHERE e.payment_id = (SELECT id FROM cs WHERE name = 'gc_pay') AND e.resolved_at IS NULL),
  'Won at the gateway; settle the job as normal');
RESET ROLE;
SELECT is(private.auto_approve_float_receipts(), 1,
  'once finance has decided, the next sweep releases the goods money');
SELECT is(private.recognise_due_earnings(), 1, 'and the earnings follow');

-- ---------------------------------------------------------------------------------------------
-- 9. Any other refusal still fails the webhook, so the gateway retries it.
-- ---------------------------------------------------------------------------------------------
SELECT throws_ok($$SELECT public.gateway_record_chargeback(
                     'c7a0dead-0000-4000-8000-000000000001', 2500, 'gateway_chargeback')$$,
  'P0001', 'ERR_PAYMENT_NOT_FOUND', 'an unknown payment is not recorded as somebody''s task');

SELECT * FROM finish();
ROLLBACK;
