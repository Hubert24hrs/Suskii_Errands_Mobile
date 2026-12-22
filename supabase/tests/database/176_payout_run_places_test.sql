-- Fix round 2026-12-22: the hourly payout run takes a limited number of jobs, the oldest first. One whose
-- provider has no checked account fails on every run, so enough of them would stop everybody else's money.
-- Jobs that can be paid come first.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(9);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    CASE WHEN p_user = '' THEN ''
         ELSE jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text END, true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('e1760000-0000-4000-8000-000000000001', '2348000176001'),   -- customer
  ('e1760000-0000-4000-8000-000000000002', '2348000176002'),   -- provider, never added an account
  ('e1760000-0000-4000-8000-000000000003', '2348000176003'),   -- provider, account not checked yet
  ('e1760000-0000-4000-8000-000000000004', '2348000176004'),   -- provider who can be paid
  ('e1760000-0000-4000-8000-000000000005', '2348000176005');   -- provider who withdrew the money, account removed
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id::text LIKE 'e1760000%';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id::text LIKE 'e1760000%' AND user_id <> 'e1760000-0000-4000-8000-000000000001';
INSERT INTO public.provider_profiles (user_id)
SELECT p.user_id FROM public.profiles p
WHERE p.user_id::text LIKE 'e1760000%' AND p.provider_verification = 'verified';
INSERT INTO public.payout_accounts (user_id, country_code, rail, account_ciphertext, account_blind_index,
                                    institution_code, holder_name, is_default, verified_at, created_at)
VALUES
  ('e1760000-0000-4000-8000-000000000003', 'NG', 'bank', '\x01', '\x1761', '058', 'Test Provider Two', true,
   NULL, now() - interval '60 days'),
  ('e1760000-0000-4000-8000-000000000004', 'NG', 'bank', '\x02', '\x1762', '058', 'Test Provider Three', true,
   now() - interval '59 days', now() - interval '60 days');
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.requests_per_hour', '50', false), ('limits.requests_per_day', '50', false);

CREATE TEMP TABLE jb (tag text PRIMARY KEY, id uuid);
CREATE FUNCTION pg_temp.id(p_tag text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT j.id FROM jb j WHERE j.tag = p_tag;
$fn$;
CREATE FUNCTION pg_temp.earn(p_user text, p_amount bigint, p_key text) RETURNS bigint LANGUAGE sql AS $fn$
  SELECT ledger.post('adjustment', 'NGN', p_key, jsonb_build_array(
    jsonb_build_object('owner_kind', 'user', 'owner_id', p_user,
                       'account_type', 'provider_earnings', 'amount_minor', -p_amount),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', p_amount)));
$fn$;
-- A finished job of 5,000.00, confirmed p_days ago, whose money has been released to the provider.
CREATE FUNCTION pg_temp.finished_job(p_tag text, p_provider text, p_days integer) RETURNS void
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.as_user('e1760000-0000-4000-8000-000000000001');
  v_request := public.create_request('key-176-create-' || p_tag, 'personal_assistance',
    'Take the parcel across town', 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-176-publish-' || p_tag);
  PERFORM pg_temp.as_user(p_provider);
  v_offer := public.create_offer('key-176-offer-' || p_tag, v_request, 500000);
  PERFORM pg_temp.as_user('e1760000-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-176-accept-' || p_tag, v_offer);
  PERFORM private.mark_paid_held(v_request);
  PERFORM pg_temp.as_user('');
  UPDATE public.requests SET status = 'settlement_pending' WHERE id = v_request;
  UPDATE public.jobs SET commission_minor = 50000, net_minor = 450000,
    confirmed_at = now() - make_interval(days => p_days) WHERE request_id = v_request;
  PERFORM pg_temp.earn(p_provider, 450000, 'key-176-earnings-' || p_tag);
  INSERT INTO jb VALUES (p_tag, v_request);
END $fn$;
CREATE FUNCTION pg_temp.status_of(p_tag text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id(p_tag);
$fn$;
CREATE FUNCTION pg_temp.why(p_tag text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT string_agg(o.payload ->> 'reason_key', ', ') FROM private.outbox o
  WHERE o.event_type = 'payout.deferred' AND o.aggregate_id = pg_temp.id(p_tag)::text;
$fn$;

SELECT pg_temp.finished_job('none-1', 'e1760000-0000-4000-8000-000000000002', 40);
SELECT pg_temp.finished_job('unchecked', 'e1760000-0000-4000-8000-000000000003', 39);
SELECT pg_temp.finished_job('withdrawn', 'e1760000-0000-4000-8000-000000000005', 38);
SELECT pg_temp.earn('e1760000-0000-4000-8000-000000000005', -450000, 'key-176-taken-out');
SELECT pg_temp.finished_job('first', 'e1760000-0000-4000-8000-000000000004', 3);
SELECT pg_temp.finished_job('second', 'e1760000-0000-4000-8000-000000000004', 2);

-- A run of one job. Three older ones cannot be paid.
SELECT is(private.pay_out_settled_jobs(1), 1, 'a run pays somebody who can be paid, however many older jobs cannot');
SELECT is((SELECT string_agg(j.tag, ', ') FROM public.payouts p JOIN jb j ON j.id = p.request_id), 'first',
  'the older of that provider''s jobs first');
SELECT is(private.pay_out_settled_jobs(1), 1, 'and the next run the other one');
SELECT is((SELECT count(*)::int FROM private.outbox o WHERE o.event_type = 'payout.deferred'), 0,
  'the ones that cannot be paid took no place');

-- With room left, they are looked at as before.
SELECT is(private.pay_out_settled_jobs(), 0, 'a run with room left makes no payout to an account nobody has checked');
SELECT is(pg_temp.status_of('none-1') || ' ' || pg_temp.why('none-1'),
  'settlement_pending ERR_PAYOUT_ACCOUNT_NOT_FOUND', 'the job waits, and the record says for what');
SELECT is(pg_temp.status_of('unchecked') || ' ' || pg_temp.why('unchecked'),
  'settlement_pending ERR_PAYOUT_ACCOUNT_NOT_FOUND', 'so does one whose account waits for its check');
SELECT is(pg_temp.status_of('withdrawn'), 'settled', 'and one whose money is already withdrawn ends, account or not');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'the books balance');

SELECT * FROM finish();
ROLLBACK;
