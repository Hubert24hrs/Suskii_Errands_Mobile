-- The owner's decisions of 2026-12-18 (ADR-0054).
--
-- 1. The 5% service charge: kept when the customer cancels, returned in full when the provider
--    cancels or a dispute finds the provider or Suskii at fault, kept when it finds the customer
--    or nobody at fault. A decision without a finding follows the outcome: any of the price back
--    returns all of the charge.
-- 2. Once the provider has marked a job done, the customer cannot cancel: a dispute is the way.
-- 3. No cash referral rewards at launch: every country's rate is 0, and a referred customer's
--    job settles with nothing accrued and nothing posted.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(49);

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
-- The error a statement raises, with its detail, or 'no error'.
CREATE FUNCTION pg_temp.error_of(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_detail text;
BEGIN
  EXECUTE p_sql;
  RETURN 'no error';
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
  RETURN SQLERRM || coalesce(' (' || nullif(v_detail, '') || ')', '');
END $fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('d1260001-0000-4000-8000-000000000001', '2348000126001'),   -- customer
  ('d1260002-0000-4000-8000-000000000002', '2348000126002'),   -- provider
  ('d1260004-0000-4000-8000-000000000004', '2348000126004'),   -- dispute officer
  ('d1260005-0000-4000-8000-000000000005', '2348000126005');   -- the customer's referrer
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'd1260001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'd1260002-0000-4000-8000-000000000002';
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('d1260004-0000-4000-8000-000000000004', 'd1260005-0000-4000-8000-000000000005');
INSERT INTO public.provider_profiles (user_id) VALUES ('d1260002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('d1260004-0000-4000-8000-000000000004', ARRAY['dispute_officer']::public.admin_role[]);

CREATE TEMP TABLE od (name text PRIMARY KEY, id uuid);
GRANT ALL ON od TO authenticated, anon, service_role;
CREATE TEMP TABLE od_code (code text);
GRANT ALL ON od_code TO authenticated;

-- Request, offer, acceptance: a job agreed at p_price.
CREATE FUNCTION pg_temp.agreed_job(p_tag text, p_price bigint) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.as_user('d1260001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-od-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Deliver a parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-od-pub-' || p_tag);
  PERFORM pg_temp.as_user('d1260002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-od-off-' || p_tag, v_request, p_price);
  PERFORM pg_temp.as_user('d1260001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-od-acc-' || p_tag, v_offer);
  RETURN v_request;
END $fn$;

-- The customer pays what `start_payment` asks and the gateway verifies it, keeping 1.4%.
CREATE FUNCTION pg_temp.pay(p_tag text, p_request uuid) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_payment  uuid;
  v_amount   bigint;
  v_currency char(3);
  v_result   text;
BEGIN
  PERFORM pg_temp.as_user('d1260001-0000-4000-8000-000000000001');
  SELECT s.payment_id, s.amount_minor, s.currency INTO v_payment, v_amount, v_currency
  FROM public.start_payment('key-od-pay-' || p_tag, p_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-od-' || p_tag,
    'https://checkout.flutterwave.com/v3/hosted/pay/od-' || p_tag);
  v_result := private.capture_payment('flutterwave', 'suskii-od-' || p_tag, v_amount, v_currency,
    private.apply_bps(v_amount, 140), 'ch-od-' || p_tag);
  IF v_result <> 'held' THEN
    RAISE EXCEPTION 'capture returned %', v_result;
  END IF;
  RETURN v_payment;
END $fn$;

-- The provider sets off, arrives, starts with the customer's PIN and marks the job done.
CREATE FUNCTION pg_temp.done(p_tag text, p_request uuid) RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_pin text;
BEGIN
  PERFORM pg_temp.as_user('d1260002-0000-4000-8000-000000000002');
  PERFORM public.set_job_status('key-od-enr-' || p_tag, p_request, 'en_route');
  PERFORM public.set_job_status('key-od-arr-' || p_tag, p_request, 'arrived', 'gps_unavailable');
  PERFORM pg_temp.as_user('d1260001-0000-4000-8000-000000000001');
  v_pin := public.reveal_job_pin(p_request);
  PERFORM pg_temp.as_user('d1260002-0000-4000-8000-000000000002');
  PERFORM public.verify_pin('key-od-pin-' || p_tag, p_request, v_pin);
  RETURN public.set_job_status('key-od-done-' || p_tag, p_request, 'completed_by_provider')::text;
END $fn$;

-- ---------------------------------------------------------------------------
-- 3, first, so every job below is a referred customer's: no cash referral rewards at launch.
-- ---------------------------------------------------------------------------
SELECT is((SELECT count(*)::int FROM public.countries WHERE referral_rate_bps <> 0), 0,
  'no country pays a referral reward at launch');
SELECT is((SELECT column_default FROM information_schema.columns
           WHERE table_schema = 'public' AND table_name = 'countries'
             AND column_name = 'referral_rate_bps'), '0',
  'and a country added later starts at 0 too');
SELECT is((SELECT rate_bps FROM private.referral_rate('NG', 'NGN')), 0,
  'with no campaign, the rate a job would accrue at is 0');

SELECT pg_temp.as_user('d1260005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
INSERT INTO od_code VALUES (public.my_referral_code());
RESET ROLE;
SELECT pg_temp.as_user('d1260001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT ok(public.claim_referral_code('key-od-claim-0000001', (SELECT code FROM od_code)) IS NOT NULL,
  'a code can still be claimed: who introduced whom is recorded, nothing is paid for it');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 1. A provider who cancels returns the whole service charge.
-- ---------------------------------------------------------------------------
INSERT INTO od VALUES ('pc', pg_temp.agreed_job('pc000001', 2000000));
SELECT pg_temp.pay('pc000001', (SELECT id FROM od WHERE name = 'pc'));
SELECT is((SELECT count(*)::int FROM public.referral_commissions
           WHERE request_id = (SELECT id FROM od WHERE name = 'pc')), 0,
  'a referred customer''s payment anticipates no reward at a rate of 0');
SELECT pg_temp.as_user('d1260002-0000-4000-8000-000000000002');
SELECT public.set_job_status('key-od-enr-pc000001', (SELECT id FROM od WHERE name = 'pc'),
  'en_route');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT refund_minor, fee_minor FROM public.cancel_job('key-od-cancel-pc000001', %L,
             'cannot_make_it')$$, (SELECT id FROM od WHERE name = 'pc')),
  $$VALUES (2000000::bigint, 0::bigint)$$,
  'the provider cancels after setting off, and is told 20,000.00 back: the job''s terms, never the charge');
RESET ROLE;
SELECT is((SELECT sum(amount_minor)::bigint FROM public.refunds
           WHERE request_id = (SELECT id FROM od WHERE name = 'pc')), 2100000::bigint,
  'the customer is refunded all 21,000.00: the price and the whole charge');
SELECT is(pg_temp.posted((SELECT id FROM od WHERE name = 'pc'), 'service_charge_revenue'),
  0::bigint, 'the platform keeps none of the charge when the provider cancels');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'it balances');

-- ---------------------------------------------------------------------------
-- 2. Marked done: the customer cannot cancel, and a dispute is open to them.
-- ---------------------------------------------------------------------------
INSERT INTO od VALUES ('dn', pg_temp.agreed_job('dn000001', 2000000));
INSERT INTO od VALUES ('dn_pay', pg_temp.pay('dn000001', (SELECT id FROM od WHERE name = 'dn')));
SELECT is(pg_temp.done('dn000001', (SELECT id FROM od WHERE name = 'dn')), 'completed_by_provider',
  'the provider marks the job done');
SELECT pg_temp.as_user('d1260001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.error_of(format(
    $$SELECT * FROM public.cancel_job('key-od-cancel-dn000001', %L, 'changed_my_mind')$$,
    (SELECT id FROM od WHERE name = 'dn'))),
  'ERR_JOB_NOT_CANCELLABLE (the job is marked done: open a dispute instead)',
  'the customer cannot cancel a job the provider has marked done');
RESET ROLE;
SELECT is((SELECT status::text FROM public.requests WHERE id = (SELECT id FROM od WHERE name = 'dn'))
          || ' ' || (SELECT status::text FROM public.payments
                     WHERE id = (SELECT id FROM od WHERE name = 'dn_pay')),
  'completed_by_provider held', 'the job and its money are untouched');
SELECT is((SELECT count(*)::int FROM public.refunds
           WHERE request_id = (SELECT id FROM od WHERE name = 'dn')), 0, 'and nothing is refunded');
SELECT pg_temp.as_user('d1260001-0000-4000-8000-000000000001');
INSERT INTO od VALUES ('dn_dsp', public.open_dispute('key-od-dsp-dn000001',
  (SELECT id FROM od WHERE name = 'dn'), 'wrong_item', 'Half of the order was missing.'));
SELECT ok((SELECT id FROM od WHERE name = 'dn_dsp') IS NOT NULL,
  'the customer opens a dispute instead');

-- ---------------------------------------------------------------------------
-- 1. Without a finding, a decision that gives any of the price back returns the whole charge.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_admin('d1260004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT refund_minor, service_charge_refund_minor, customer_refund_minor,
                  service_charge_kept_minor
           FROM public.dispute_resolution_quote(%L, 0)$$, (SELECT id FROM od WHERE name = 'dn_dsp')),
  $$VALUES (0::bigint, 0::bigint, 0::bigint, 100000::bigint)$$,
  'quoted for the provider: nothing back, and the charge is kept');
SELECT results_eq(
  format($$SELECT refund_minor, service_charge_refund_minor, customer_refund_minor,
                  service_charge_kept_minor
           FROM public.dispute_resolution_quote(%L, 1000)$$, (SELECT id FROM od WHERE name = 'dn_dsp')),
  $$VALUES (200000::bigint, 100000::bigint, 300000::bigint, 0::bigint)$$,
  'quoted at 10% back: 2,000.00 of the price and all 1,000.00 of the charge');
SELECT results_eq(
  format($$SELECT refund_minor, service_charge_refund_minor, customer_refund_minor,
                  service_charge_kept_minor
           FROM public.dispute_resolution_quote(%L, 10000)$$, (SELECT id FROM od WHERE name = 'dn_dsp')),
  $$VALUES (2000000::bigint, 100000::bigint, 2100000::bigint, 0::bigint)$$,
  'quoted at all of it back: the whole 21,000.00');
SELECT is(public.resolve_dispute('key-od-res-dn000001', (SELECT id FROM od WHERE name = 'dn_dsp'),
            'partial_refund', 200000, 'Part of the order was missing.'),
  'resolved'::public.dispute_status, 'the officer decides 10% back, as quoted');
RESET ROLE;
SELECT is((SELECT amount_minor FROM public.refunds
           WHERE request_id = (SELECT id FROM od WHERE name = 'dn')), 300000::bigint,
  'the refund is the 2,000.00 decided plus the whole 1,000.00 charge');
SELECT is(pg_temp.posted((SELECT id FROM od WHERE name = 'dn'), 'service_charge_revenue'),
  0::bigint, 'the platform keeps none of the charge');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'it balances');
SELECT is((SELECT p.status::text FROM public.payments p
           WHERE p.id = (SELECT id FROM od WHERE name = 'dn_pay'))
          || ' ' || coalesce((SELECT fault FROM public.disputes
                              WHERE id = (SELECT id FROM od WHERE name = 'dn_dsp')), 'no finding'),
  'partially_refunded no finding', 'the payment is partly refunded, and no finding is invented');

-- A decision for the provider keeps the charge.
INSERT INTO od VALUES ('fp', pg_temp.agreed_job('fp000001', 2000000));
SELECT pg_temp.pay('fp000001', (SELECT id FROM od WHERE name = 'fp'));
SELECT is(pg_temp.done('fp000001', (SELECT id FROM od WHERE name = 'fp')), 'completed_by_provider',
  'a second job is marked done');
SELECT pg_temp.as_user('d1260001-0000-4000-8000-000000000001');
INSERT INTO od VALUES ('fp_dsp', public.open_dispute('key-od-dsp-fp000001',
  (SELECT id FROM od WHERE name = 'fp'), 'never_arrived', 'Nothing came.'));
SELECT pg_temp.as_admin('d1260004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_dispute('key-od-res-fp000001', (SELECT id FROM od WHERE name = 'fp_dsp'),
            'in_favour_of_provider', 0, 'Signed for at the door.'),
  'resolved'::public.dispute_status, 'the officer decides for the provider, refunding nothing');
RESET ROLE;
SELECT is(-pg_temp.posted((SELECT id FROM od WHERE name = 'fp'), 'service_charge_revenue'),
  100000::bigint, 'and the platform keeps the whole 1,000.00 charge');

-- ---------------------------------------------------------------------------
-- 1. With a finding of fault, the finding decides the charge, not the outcome.
-- ---------------------------------------------------------------------------
-- The customer's own doing: a dispute opened only to cancel, before the provider set off. The whole
-- price comes back, as that cancellation would give, and the charge is kept.
INSERT INTO od VALUES ('cm', pg_temp.agreed_job('cm000001', 2000000));
INSERT INTO od VALUES ('cm_pay', pg_temp.pay('cm000001', (SELECT id FROM od WHERE name = 'cm')));
SELECT pg_temp.as_user('d1260001-0000-4000-8000-000000000001');
INSERT INTO od VALUES ('cm_dsp', public.open_dispute('key-od-dsp-cm000001',
  (SELECT id FROM od WHERE name = 'cm'), 'other', 'I no longer need this, please cancel it.'));
SELECT pg_temp.as_admin('d1260004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT refund_minor, service_charge_refund_minor, customer_refund_minor,
                  service_charge_kept_minor
           FROM public.dispute_resolution_quote(%L, 10000, 'customer')$$,
         (SELECT id FROM od WHERE name = 'cm_dsp')),
  $$VALUES (2000000::bigint, 0::bigint, 2000000::bigint, 100000::bigint)$$,
  'quoted at all of the price back, the customer''s doing: the price comes back, the charge does not');
SELECT is(public.resolve_dispute('key-od-res-cm000001', (SELECT id FROM od WHERE name = 'cm_dsp'),
            'full_refund', 2000000, 'Cancelled at the customer''s request before setting off.',
            'customer'),
  'resolved'::public.dispute_status, 'the officer decides it as quoted');
RESET ROLE;
SELECT is((SELECT sum(amount_minor)::bigint FROM public.refunds
           WHERE request_id = (SELECT id FROM od WHERE name = 'cm')), 2000000::bigint,
  'the refund is the 20,000.00 price alone');
SELECT is((SELECT p.status::text FROM public.payments p
           WHERE p.id = (SELECT id FROM od WHERE name = 'cm_pay'))
          || ' ' || (SELECT r.status::text FROM public.requests r
                     WHERE r.id = (SELECT id FROM od WHERE name = 'cm')),
  'refunded refunded', 'the payment and the job settle as a customer''s cancellation does');
SELECT is(-pg_temp.posted((SELECT id FROM od WHERE name = 'cm'), 'service_charge_revenue'),
  100000::bigint, 'the platform keeps the whole 1,000.00 charge');
SELECT is((SELECT fault FROM public.disputes WHERE id = (SELECT id FROM od WHERE name = 'cm_dsp')),
  'customer', 'and the finding is on the dispute, where both parties read it');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'it balances');

-- Suskii's doing: the provider did the job and is paid in full, and the charge alone comes back.
INSERT INTO od VALUES ('pf', pg_temp.agreed_job('pf000001', 2000000));
INSERT INTO od VALUES ('pf_pay', pg_temp.pay('pf000001', (SELECT id FROM od WHERE name = 'pf')));
SELECT is(pg_temp.done('pf000001', (SELECT id FROM od WHERE name = 'pf')), 'completed_by_provider',
  'a job is done as agreed');
SELECT pg_temp.as_user('d1260001-0000-4000-8000-000000000001');
INSERT INTO od VALUES ('pf_dsp', public.open_dispute('key-od-dsp-pf000001',
  (SELECT id FROM od WHERE name = 'pf'), 'other', 'The app showed the job as failed.'));
SELECT pg_temp.as_admin('d1260004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT refund_minor, service_charge_refund_minor, customer_refund_minor,
                  service_charge_kept_minor
           FROM public.dispute_resolution_quote(%L, 0, 'platform')$$,
         (SELECT id FROM od WHERE name = 'pf_dsp')),
  $$VALUES (0::bigint, 100000::bigint, 100000::bigint, 0::bigint)$$,
  'quoted at none of the price back, Suskii''s doing: the charge alone comes back');
SELECT results_eq(
  format($$SELECT service_charge_refund_minor
           FROM public.dispute_resolution_quote(%L, 0, 'provider')$$,
         (SELECT id FROM od WHERE name = 'pf_dsp')),
  $$VALUES (100000::bigint)$$,
  'and the provider''s doing returns it the same way');
SELECT is(public.resolve_dispute('key-od-res-pf000001', (SELECT id FROM od WHERE name = 'pf_dsp'),
            'released_to_provider', 0, 'The job was done; the app showed it wrongly.', 'platform'),
  'resolved'::public.dispute_status, 'the officer decides it as quoted');
RESET ROLE;
SELECT is((SELECT sum(amount_minor)::bigint FROM public.refunds
           WHERE request_id = (SELECT id FROM od WHERE name = 'pf')), 100000::bigint,
  'a refund row carries the 1,000.00 charge, so something pays it');
SELECT is((SELECT p.status::text FROM public.payments p
           WHERE p.id = (SELECT id FROM od WHERE name = 'pf_pay'))
          || ' ' || (SELECT r.status::text FROM public.requests r
                     WHERE r.id = (SELECT id FROM od WHERE name = 'pf')),
  'partially_refunded settlement_pending', 'the payment is partly refunded and the job settles');
SELECT is(-pg_temp.posted((SELECT id FROM od WHERE name = 'pf'), 'provider_earnings')
          || ' ' || pg_temp.posted((SELECT id FROM od WHERE name = 'pf'), 'service_charge_revenue'),
  '1800000 0', 'the provider earns all 18,000.00 and the platform keeps none of the charge');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'it balances');

-- Nobody's doing: part of the price comes back and the charge stays.
INSERT INTO od VALUES ('nf', pg_temp.agreed_job('nf000001', 2000000));
INSERT INTO od VALUES ('nf_pay', pg_temp.pay('nf000001', (SELECT id FROM od WHERE name = 'nf')));
SELECT pg_temp.as_user('d1260001-0000-4000-8000-000000000001');
INSERT INTO od VALUES ('nf_dsp', public.open_dispute('key-od-dsp-nf000001',
  (SELECT id FROM od WHERE name = 'nf'), 'late', 'The road was closed and it came late.'));
SELECT pg_temp.as_admin('d1260004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT refund_minor, service_charge_refund_minor, customer_refund_minor,
                  service_charge_kept_minor
           FROM public.dispute_resolution_quote(%L, 1000, 'none')$$,
         (SELECT id FROM od WHERE name = 'nf_dsp')),
  $$VALUES (200000::bigint, 0::bigint, 200000::bigint, 100000::bigint)$$,
  'quoted at 10% back, nobody''s doing: 2,000.00 of the price and none of the charge');
SELECT is(pg_temp.error_of(format(
    $$SELECT public.resolve_dispute('key-od-res-nf000000', %L, 'partial_refund', 200000,
        'A goodwill share.', 'officer')$$, (SELECT id FROM od WHERE name = 'nf_dsp'))),
  'ERR_INVALID_ARGUMENT (fault is customer, provider, platform or none)',
  'a finding outside the four is refused');
SELECT is(pg_temp.error_of(format(
    $$SELECT * FROM public.dispute_resolution_quote(%L, 1000, 'officer')$$,
    (SELECT id FROM od WHERE name = 'nf_dsp'))),
  'ERR_INVALID_ARGUMENT', 'and is not quoted either');
SELECT is(public.resolve_dispute('key-od-res-nf000001', (SELECT id FROM od WHERE name = 'nf_dsp'),
            'partial_refund', 200000, 'A goodwill share for the delay.', 'none'),
  'resolved'::public.dispute_status, 'the officer decides it as quoted');
RESET ROLE;
SELECT is((SELECT sum(amount_minor)::bigint FROM public.refunds
           WHERE request_id = (SELECT id FROM od WHERE name = 'nf'))
          || ' ' || (SELECT p.status::text FROM public.payments p
                     WHERE p.id = (SELECT id FROM od WHERE name = 'nf_pay'))
          || ' ' || -pg_temp.posted((SELECT id FROM od WHERE name = 'nf'), 'service_charge_revenue'),
  '200000 partially_refunded 100000', 'the refund is the 2,000.00 alone and the charge is kept');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'it balances');

-- ---------------------------------------------------------------------------
-- 3. A referred customer's job settles with nothing accrued and nothing posted.
-- ---------------------------------------------------------------------------
INSERT INTO od VALUES ('st', pg_temp.agreed_job('st000001', 2000000));
SELECT pg_temp.pay('st000001', (SELECT id FROM od WHERE name = 'st'));
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM od WHERE name = 'st');
UPDATE public.jobs SET confirmed_at = now() - interval '2 days'
WHERE request_id = (SELECT id FROM od WHERE name = 'st');
SELECT cmp_ok(private.recognise_due_earnings(), '>=', 1, 'the dispute window passes');
SELECT is((SELECT status::text FROM public.requests WHERE id = (SELECT id FROM od WHERE name = 'st'))
          || ' ' || -pg_temp.posted((SELECT id FROM od WHERE name = 'st'), 'provider_earnings'),
  'settlement_pending 1800000',
  'and the referred customer''s job settles: the provider earns 18,000.00 and a rate of 0 stops nothing');
SELECT is(pg_temp.posted((SELECT id FROM od WHERE name = 'st'), 'referral_earnings')
          || ' ' || pg_temp.posted((SELECT id FROM od WHERE name = 'st'), 'platform_referral_expense')
          || ' ' || (SELECT count(*) FROM public.referral_commissions
                     WHERE request_id = (SELECT id FROM od WHERE name = 'st')),
  '0 0 0', 'with no referral line on the books and no commission row');

SELECT * FROM finish();
ROLLBACK;
