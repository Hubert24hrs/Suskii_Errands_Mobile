-- Audit 2026-12-19b, A.6 to A.9 (20261219220000). A refund waits while the bank's chargeback on its
-- payment is with finance, and after one is booked (A.8). A later report of a payment exception
-- with a new reason replaces the old one and reopens it; a refund whose outcome is unknown again
-- reopens whatever it says (A.6). Finance reads why a funding payment went to them (A.7). The
-- public confirmation path refuses a payment the bank has taken back (A.9).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(18);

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
  ('f1400001-0000-4000-8000-000000000001', '2348000140001'),   -- customer
  ('f1400002-0000-4000-8000-000000000002', '2348000140002'),   -- provider
  ('f1400004-0000-4000-8000-000000000004', '2348000140004');   -- finance officer
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'f140000%';
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'f1400001-0000-4000-8000-000000000001';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = 'f1400002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('f1400002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('f1400004-0000-4000-8000-000000000004', ARRAY['finance_officer']::public.admin_role[]);
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.requests_per_hour', '50', false), ('limits.requests_per_day', '50', false);

CREATE TEMP TABLE cb (name text PRIMARY KEY, id uuid);
GRANT ALL ON cb TO authenticated, anon, service_role;

CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT id FROM cb WHERE name = p_name;
$fn$;
-- Request, offer, acceptance and one checkout under `suskii-140-<tag>`: a job agreed at 10,000.00
-- whose payment is pending.
CREATE FUNCTION pg_temp.checkout(p_tag text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
BEGIN
  PERFORM pg_temp.as_user('f1400001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-140-request-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Take the parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-140-publish-' || p_tag);
  PERFORM pg_temp.as_user('f1400002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-140-offer-' || p_tag, v_request, 1000000);
  PERFORM pg_temp.as_user('f1400001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-140-accept-' || p_tag, v_offer);
  SELECT s.payment_id INTO v_payment
  FROM public.start_payment('key-140-payment-' || p_tag, v_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-140-' || p_tag, NULL);
  INSERT INTO cb VALUES (p_tag, v_request), (p_tag || '_pay', v_payment);
  RETURN v_payment;
END $fn$;
-- The gateway reports that checkout paid in full, keeping 1.4%.
CREATE FUNCTION pg_temp.paid(p_tag text) RETURNS text LANGUAGE sql AS $fn$
  SELECT private.capture_payment('flutterwave', 'suskii-140-' || p_tag, p.amount_minor, 'NGN',
           private.apply_bps(p.amount_minor, 140), 'ch-140-' || p_tag)
  FROM public.payments p WHERE p.id = (SELECT c.id FROM cb c WHERE c.name = p_tag || '_pay');
$fn$;
-- One exception row, as finance's list shows it.
CREATE FUNCTION pg_temp.exc(p_reference text, p_kind text) RETURNS public.payment_exceptions
LANGUAGE sql STABLE AS $fn$
  SELECT * FROM public.payment_exceptions e WHERE e.gateway = 'flutterwave'
    AND e.reference = p_reference AND e.kind = p_kind;
$fn$;
CREATE FUNCTION pg_temp.report(p_reference text, p_kind text, p_detail jsonb) RETURNS void
LANGUAGE sql AS $fn$
  SELECT private.record_payment_exception(NULL, 'flutterwave', p_reference, p_kind, 100000, 'NGN',
                                          p_detail);
$fn$;
CREATE FUNCTION pg_temp.resolve(p_reference text, p_kind text, p_note text) RETURNS void
LANGUAGE sql AS $fn$
  UPDATE public.payment_exceptions SET resolved_at = now(), resolution = p_note
  WHERE gateway = 'flutterwave' AND reference = p_reference AND kind = p_kind;
$fn$;

-- ---------------------------------------------------------------------------------------------
-- A.6. A late success first reported naming no charge, then as a payment the bank took back.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.report('ref-140-lc', 'late_capture', '{"status": "failed", "reason": "charge_id_unknown"}');
SELECT pg_temp.report('ref-140-lc', 'late_capture', '{"status": "failed", "reason": "charged_back"}');
SELECT is((pg_temp.exc('ref-140-lc', 'late_capture')).detail ->> 'reason'
          || ' after ' || ((pg_temp.exc('ref-140-lc', 'late_capture')).detail ->> 'previous_reason'),
  'charged_back after charge_id_unknown',
  'a later report with a new reason replaces the old one, which is kept');

SELECT pg_temp.resolve('ref-140-lc', 'late_capture', 'Contested with the bank');
SELECT pg_temp.report('ref-140-lc', 'late_capture', '{"status": "failed", "reason": "charged_back"}');
SELECT pg_temp.report('ref-140-lc', 'late_capture', '{"status": "refunded", "reason": "charged_back"}');
SELECT pg_temp.report('ref-140-lc', 'late_capture', '{"status": "refunded"}');
SELECT is((pg_temp.exc('ref-140-lc', 'late_capture')).resolution
          || ' / ' || ((pg_temp.exc('ref-140-lc', 'late_capture')).detail ->> 'reason'),
  'Contested with the bank / charged_back',
  'the same report again, a new status, or no reason at all leave a resolved row as it was');

SELECT pg_temp.report('ref-140-lc', 'late_capture', '{"status": "refunded", "reason": "charge_id_unknown"}');
SELECT is(((pg_temp.exc('ref-140-lc', 'late_capture')).resolved_at IS NULL)::text
          || ' ' || ((pg_temp.exc('ref-140-lc', 'late_capture')).detail ->> 'previous_resolution')
          || ' ' || (((pg_temp.exc('ref-140-lc', 'late_capture')).detail ? 'reopened_at'))::text,
  'true Contested with the bank true',
  'a new reason on a resolved row opens it again, saying what finance had decided');

-- A refund whose outcome is unknown, resolved by sending it again, and unknown again.
SELECT pg_temp.report('refund:140', 'refund_outcome_unknown',
  '{"refund_id": "r-140", "reason": "gateway_timeout"}');
SELECT pg_temp.resolve('refund:140', 'refund_outcome_unknown', 'Not refunded: sent again');
SELECT pg_temp.report('refund:140', 'refund_outcome_unknown',
  '{"refund_id": "r-140", "reason": "gateway_timeout"}');
SELECT is(((pg_temp.exc('refund:140', 'refund_outcome_unknown')).resolved_at IS NULL)::text
          || ' ' || ((pg_temp.exc('refund:140', 'refund_outcome_unknown')).detail ->> 'previous_resolution'),
  'true Not refunded: sent again',
  'a refund unknown again after finance resolved it is a new incident, so the row opens');
SELECT is((private.health_snapshot() #>> '{checks,payment_exceptions,status}'), 'fail',
  'and the money health check fails again');

-- ---------------------------------------------------------------------------------------------
-- A.7. The payment that funded the job, whose status has moved on.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.checkout('fm');
SELECT is(pg_temp.paid('fm'), 'held', 'the payment funds the job');
UPDATE public.payments SET status = 'partially_refunded' WHERE id = pg_temp.id('fm_pay');
SELECT is(public.gateway_record_chargeback(pg_temp.id('fm_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'its chargeback goes to finance');
SELECT is((SELECT e.detail ->> 'why' FROM public.payment_exceptions e
           WHERE e.payment_id = pg_temp.id('fm_pay') AND e.kind = 'chargeback_needs_review'),
  'this payment funded the job and is now partially_refunded',
  'and finance reads that it did fund the job');

-- ---------------------------------------------------------------------------------------------
-- A.8. The customer cancels, and the bank takes the payment back before the refund is sent.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.checkout('rb');
SELECT pg_temp.paid('rb');
SELECT pg_temp.as_user('f1400001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT c.refund_minor FROM public.cancel_job('key-140-cancel-rb',
             (SELECT id FROM cb WHERE name = 'rb'), 'changed_my_mind') c) > 0,
  'the customer cancels and is owed a refund');
RESET ROLE;
INSERT INTO cb SELECT 'rb_refund', f.id FROM public.refunds f
WHERE f.request_id = pg_temp.id('rb') AND f.status = 'pending';
SELECT is(public.gateway_record_chargeback(pg_temp.id('rb_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'the bank''s chargeback on the refunded payment goes to finance');

SET LOCAL ROLE service_role;
SELECT throws_ok(format('SELECT public.gateway_refund_begin(%L)', pg_temp.id('rb_refund')),
  'P0001', 'ERR_CHARGEBACK_NEEDS_REVIEW', 'the refund is not sent while finance decides');
RESET ROLE;
SELECT is((SELECT count(*) FROM private.refund_attempts a WHERE a.refund_id = pg_temp.id('rb_refund')),
  0::bigint, 'and no attempt is written down, so it can still go later');

SELECT pg_temp.as_admin('f1400004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT public.resolve_payment_exception(
  (SELECT e.id FROM public.payment_exceptions e
   WHERE e.payment_id = (SELECT id FROM cb WHERE name = 'rb_pay')
     AND e.kind = 'chargeback_needs_review' AND e.resolved_at IS NULL),
  'The bank reversed its chargeback; the refund is still owed');
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT is(public.gateway_refund_begin(pg_temp.id('rb_refund')), 'send',
  'once finance resolves the review, the refund goes');
RESET ROLE;

-- A refund on a payment whose chargeback is booked: no ordinary path creates one, so it is
-- inserted, as a repair by hand might.
SELECT pg_temp.checkout('bk');
SELECT pg_temp.paid('bk');
SELECT ok(public.gateway_record_chargeback(pg_temp.id('bk_pay'), 2500, 'gateway_chargeback') > 0,
  'a chargeback on the held payment is booked');
WITH f AS (
  INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code)
  VALUES (pg_temp.id('bk_pay'), pg_temp.id('bk'), 1000, 'NGN', 'manual_repair')
  RETURNING id)
INSERT INTO cb SELECT 'bk_refund', f.id FROM f;
SET LOCAL ROLE service_role;
SELECT throws_ok(format('SELECT public.gateway_refund_begin(%L)', pg_temp.id('bk_refund')),
  'P0001', 'ERR_CHARGEBACK_NEEDS_REVIEW', 'nor is a refund on a payment the bank has taken back');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- A.9. A chargeback on a payment whose success never reached us, then the success.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.checkout('pc');
SELECT is(public.gateway_record_chargeback(pg_temp.id('pc_pay'), 2500, 'gateway_chargeback'),
  NULL::bigint, 'a chargeback on a payment still pending goes to finance');
SET LOCAL ROLE service_role;
SELECT throws_ok(format('SELECT public.gateway_confirm_payment(%L, %L, %s, %s)', 'flutterwave',
    'suskii-140-pc', (SELECT p.amount_minor FROM public.payments p WHERE p.id = pg_temp.id('pc_pay')),
    0),
  'P0001', 'ERR_CHARGEBACK_NEEDS_REVIEW', 'the confirmation path will not confirm it');
RESET ROLE;
SELECT is((SELECT p.status::text FROM public.payments p WHERE p.id = pg_temp.id('pc_pay')),
  'pending', 'so it funds nothing');

SELECT * FROM finish();
ROLLBACK;
