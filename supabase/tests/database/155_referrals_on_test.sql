-- The Referrals page is on in every country, and no reward comes with it (20261222130600).
--
-- 1. The switch is on for everybody, signed in or not. Every rate is 0 and no campaign runs.
-- 2. What a person can do: read their own code, enter a friend's, see who joined with theirs.
-- 3. What money does: a referred customer hires a referred provider, pays, the job settles, and
--    the bank then takes the payment back. Nothing is accrued, posted, announced or withdrawable.
-- 4. The same two people at a rate of 2.5% do leave a trace, so the zeros above are the rate's
--    doing and not a count that looks in the wrong place.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(33);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
-- Every referral line on the books, for the whole ledger: both sides of it, so a pair of equal and
-- opposite entries still counts.
CREATE FUNCTION pg_temp.referral_lines() RETURNS integer LANGUAGE sql AS $fn$
  SELECT count(*)::integer FROM ledger.entries e
  JOIN ledger.accounts a ON a.id = e.account_id
  WHERE a.account_type IN ('referral_earnings', 'platform_referral_expense');
$fn$;

UPDATE public.countries SET status = 'live' WHERE code IN ('NG', 'RW');
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('d1550001-0000-4000-8000-000000000001', 'referrer155@test.invalid', '{"country_code": "NG"}'),
  ('d1550002-0000-4000-8000-000000000002', 'customer155@test.invalid', '{"country_code": "NG"}'),
  ('d1550003-0000-4000-8000-000000000003', 'provider155@test.invalid', '{"country_code": "NG"}'),
  ('d1550004-0000-4000-8000-000000000004', 'second155@test.invalid', '{"country_code": "NG"}'),
  ('d1550005-0000-4000-8000-000000000005', 'handset155@test.invalid', '{"country_code": "NG"}'),
  ('d1550006-0000-4000-8000-000000000006', 'late155@test.invalid', '{"country_code": "NG"}');
UPDATE public.profiles SET customer_verification = 'verified', display_name = 'Friend One'
WHERE user_id = 'd1550002-0000-4000-8000-000000000002';
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'd1550006-0000-4000-8000-000000000006';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = 'd1550003-0000-4000-8000-000000000003';
INSERT INTO public.provider_profiles (user_id) VALUES ('d1550003-0000-4000-8000-000000000003');
INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash) VALUES
  ('d1550001-0000-4000-8000-000000000001', 'android', sha256('handset-155'::bytea)),
  ('d1550005-0000-4000-8000-000000000005', 'android', sha256('handset-155'::bytea));

CREATE TEMP TABLE ro (name text PRIMARY KEY, val text);
GRANT ALL ON ro TO authenticated;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT val FROM ro WHERE name = p_name;
$fn$;

-- ---------------------------------------------------------------------------
-- 1. On, for everybody, and worth nothing.
-- ---------------------------------------------------------------------------
SELECT is((SELECT string_agg(coalesce(country_code, 'every country') || ' ' || enabled || ' '
                             || rollout_pct || ' ' || client_visible, ', ')
           FROM public.feature_flags WHERE key = 'referrals'),
  'every country true 100 true', 'the referrals switch is on, for everybody, and the apps are sent it');
SELECT is(public.get_bootstrap('NG') #>> '{feature_flags,referrals}', 'true',
  'somebody signing up in Nigeria is told so before they have an account');
SELECT is(public.get_bootstrap('RW') #>> '{feature_flags,referrals}', 'true', 'and in Rwanda');
SELECT is(public.get_bootstrap() #>> '{feature_flags,referrals}', 'true',
  'and before a country is chosen');
SELECT is((SELECT string_agg(code, ', ') FROM public.countries WHERE referral_rate_bps <> 0), NULL,
  'no country pays a referral reward');
SELECT is((SELECT count(*)::int FROM public.referral_campaigns), 0, 'and no campaign pays one either');

-- ---------------------------------------------------------------------------
-- 2. A code of one's own, and a friend's.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('d1550004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
INSERT INTO ro VALUES ('code2', public.my_referral_code());
RESET ROLE;
SELECT pg_temp.as_user('d1550001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
INSERT INTO ro VALUES ('code1', public.my_referral_code());
SELECT matches(pg_temp.v('code1'), '^[A-HJ-NP-Z2-9]{8}$', 'a person has a code of their own to share');
SELECT is(public.my_referral_code(), pg_temp.v('code1'), 'and it is the same one every time');
SELECT throws_ok(format($$SELECT public.claim_referral_code('key-ro-own-000000001', %L)$$, pg_temp.v('code1')),
  'P0001', 'ERR_REFERRAL_SELF', 'their own code is refused');
SELECT is((SELECT count(*)::int FROM public.my_referrals()), 0, 'nobody has joined with it yet');
RESET ROLE;

SELECT pg_temp.as_user('d1550002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.claim_referral_code('key-ro-unk-000000001', 'ZZZZZZZZ')$$,
  'P0001', 'ERR_REFERRAL_CODE_NOT_FOUND', 'a code nobody has is refused');
SELECT throws_ok($$SELECT public.claim_referral_code('key-ro-bad-000000001', 'my friend')$$,
  'P0001', 'ERR_REFERRAL_CODE_NOT_FOUND', 'and so is something that is not a code');
SELECT lives_ok(format($$INSERT INTO ro
    SELECT 'ref1', public.claim_referral_code('key-ro-good-00000001', %L)$$,
    '  ' || lower(pg_temp.v('code1')) || ' '),
  'a friend''s code is taken, in small letters and with spaces around it');
SELECT is(public.claim_referral_code('key-ro-good-00000001', pg_temp.v('code1'))::text, pg_temp.v('ref1'),
  'the same press sent twice is one invitation');
SELECT throws_ok(format($$SELECT public.claim_referral_code('key-ro-second-000001', %L)$$, pg_temp.v('code2')),
  'P0001', 'ERR_REFERRAL_ALREADY_ATTRIBUTED', 'a second code is refused');
SELECT is((SELECT count(*)::int FROM public.my_referrals()), 0,
  'entering a code does not put anybody on this person''s own list');
RESET ROLE;

SELECT pg_temp.as_user('d1550003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT ok(public.claim_referral_code('key-ro-prov-00000001', pg_temp.v('code2')) IS NOT NULL,
  'a provider can enter one too');
RESET ROLE;
SELECT pg_temp.as_user('d1550005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT ok(public.claim_referral_code('key-ro-hand-00000001', pg_temp.v('code1')) IS NOT NULL,
  'somebody on the friend''s own phone is not told anything is wrong');
RESET ROLE;

-- The door closes when an errand is posted, not while it is being written.
SELECT pg_temp.as_user('d1550006-0000-4000-8000-000000000006');
SET LOCAL ROLE authenticated;
INSERT INTO ro SELECT 'late', public.create_request(p_idempotency_key => 'key-ro-late-req-0001',
  p_category_key => 'personal_assistance', p_description => 'Deliver a parcel across town',
  p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
SELECT throws_ok($$SELECT public.claim_referral_code('key-ro-late-00000001', 'ZZZZZZZZ')$$,
  'P0001', 'ERR_REFERRAL_CODE_NOT_FOUND', 'a draft errand does not close the door: the code is still looked up');
SELECT public.publish_request(pg_temp.v('late')::uuid, 'key-ro-late-pub-0001');
SELECT throws_ok(format($$SELECT public.claim_referral_code('key-ro-late-00000002', %L)$$, pg_temp.v('code1')),
  'P0001', 'ERR_REFERRAL_TOO_LATE', 'once a first errand is posted it is closed');
RESET ROLE;

SELECT pg_temp.as_user('d1550001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT results_eq('SELECT display_name, jobs, earned_minor FROM public.my_referrals()',
  $$VALUES ('Friend One'::text, 0, 0::bigint)$$,
  'the person who shared it sees one friend, by name, and not the one on their own phone');
SELECT results_eq($$SELECT title_key, params - 'referral_id', deep_link FROM public.notifications$$,
  $$VALUES ('notification.referral.joined.title'::text, '{}'::jsonb, '/referrals'::text)$$,
  'and is told once that a friend joined, with no amount in it');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 3. A whole job between two people who both came with a code.
-- ---------------------------------------------------------------------------
-- Agreed at 20,000.00, paid by card, done, confirmed by the customer, and past the dispute window.
CREATE FUNCTION pg_temp.settled_job(p_tag text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  c_customer constant text := 'd1550002-0000-4000-8000-000000000002';
  c_provider constant text := 'd1550003-0000-4000-8000-000000000003';
  v_request  uuid;
  v_offer    uuid;
  v_payment  uuid;
  v_amount   bigint;
  v_result   text;
BEGIN
  PERFORM pg_temp.as_user(c_customer);
  v_request := public.create_request(p_idempotency_key => 'key-ro-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Deliver a parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-ro-pub-' || p_tag);
  PERFORM pg_temp.as_user(c_provider);
  v_offer := public.create_offer('key-ro-off-' || p_tag, v_request, 2000000);
  PERFORM pg_temp.as_user(c_customer);
  PERFORM public.accept_offer('key-ro-acc-' || p_tag, v_offer);
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-ro-pay-' || p_tag, v_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-ro-' || p_tag,
    'https://checkout.flutterwave.com/v3/hosted/pay/ro-' || p_tag);
  v_result := private.capture_payment('flutterwave', 'suskii-ro-' || p_tag, v_amount, 'NGN',
    private.apply_bps(v_amount, 140), 'ch-ro-' || p_tag);
  IF v_result <> 'held' THEN
    RAISE EXCEPTION 'capture returned %', v_result;
  END IF;

  PERFORM pg_temp.as_user(c_provider);
  PERFORM public.set_job_status('key-ro-enr-' || p_tag, v_request, 'en_route');
  PERFORM public.set_job_status('key-ro-arr-' || p_tag, v_request, 'arrived', 'gps_unavailable');
  PERFORM pg_temp.as_user(c_customer);
  v_result := public.reveal_job_pin(v_request);
  PERFORM pg_temp.as_user(c_provider);
  PERFORM public.verify_pin('key-ro-pin-' || p_tag, v_request, v_result);
  PERFORM public.set_job_status('key-ro-done-' || p_tag, v_request, 'completed_by_provider');
  PERFORM pg_temp.as_user(c_customer);
  PERFORM public.confirm_completion('key-ro-conf-' || p_tag, v_request);
  UPDATE public.jobs SET confirmed_at = now() - interval '30 days' WHERE request_id = v_request;
  PERFORM private.recognise_due_earnings();
  RETURN v_request;
END $fn$;

INSERT INTO ro VALUES ('job', pg_temp.settled_job('zero0001')::text);
SELECT is((SELECT r.status::text || ' ' || private.available_minor(
                    'd1550003-0000-4000-8000-000000000003', 'provider_earnings', 'NGN')
           FROM public.requests r WHERE r.id = pg_temp.v('job')::uuid),
  'settlement_pending 1800000',
  'a referred customer''s job with a referred provider settles, and the provider is owed 18,000.00');
SELECT is((SELECT count(*)::int FROM public.referral_commissions), 0,
  'no reward was anticipated, earned or held for anybody');
SELECT is(pg_temp.referral_lines(), 0, 'no referral line is on the books');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE title_key LIKE 'notification.referral.%'
             AND title_key <> 'notification.referral.joined.title'), 0,
  'and nobody is told that they earned something');
SELECT ok(private.record_chargeback((SELECT p.id FROM public.payments p
                                     WHERE p.request_id = pg_temp.v('job')::uuid), 2500, 'fraud')
          IS NOT NULL, 'the customer''s bank takes the payment back');
SELECT is((SELECT count(*)::int FROM public.referral_commissions) + pg_temp.referral_lines(), 0,
  'which finds no reward to take back');

SELECT pg_temp.as_user('d1550001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_referral_summary())
          || ' ' || public.available_balance('referral_earnings', 'NGN'), '0 0',
  'the friend''s page has no earnings to show and nothing to withdraw');
SELECT results_eq('SELECT display_name, jobs, earned_minor FROM public.my_referrals()',
  $$VALUES ('Friend One'::text, 0, 0::bigint)$$, 'and still lists the friend, at nothing');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 4. The control: with a rate, the same two people do leave a trace.
-- ---------------------------------------------------------------------------
UPDATE public.countries SET referral_rate_bps = 250 WHERE code = 'NG';
INSERT INTO ro VALUES ('paid', pg_temp.settled_job('rate0001')::text);
SELECT is((SELECT string_agg(rc.referee_role || ' ' || rc.amount_minor, ', ' ORDER BY rc.referee_role)
           FROM public.referral_commissions rc WHERE rc.request_id = pg_temp.v('paid')::uuid),
  'customer 45000, provider 45000', 'at 2.5% the same job owes 450.00 to each person who shared a code');
SELECT is(pg_temp.referral_lines(), 4, 'on the books, both sides of each');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'every posting balances');

SELECT * FROM finish();
ROLLBACK;
