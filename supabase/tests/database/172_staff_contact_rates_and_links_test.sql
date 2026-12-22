-- Migration 20261222150200: staff can call both people of a stuck paid job and of no other, an
-- approved commission is the one charged, and whoever wrote an accepted offer is told.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(31);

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
  ('5b172001-0000-4000-8000-000000000001', '2348000172001'),   -- customer
  ('5b172002-0000-4000-8000-000000000002', '2348000172002'),   -- provider, also a support agent
  ('5b172003-0000-4000-8000-000000000003', '2348000172003'),   -- support agent, Nigeria
  ('5b172004-0000-4000-8000-000000000004', '2348000172004'),   -- support agent, Rwanda
  ('5b172005-0000-4000-8000-000000000005', '2348000172005');   -- dispute officer
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = '5b172001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = '5b172002-0000-4000-8000-000000000002';
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('5b172003-0000-4000-8000-000000000003', '5b172004-0000-4000-8000-000000000004',
                  '5b172005-0000-4000-8000-000000000005');
INSERT INTO public.provider_profiles (user_id) VALUES ('5b172002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('5b172002-0000-4000-8000-000000000002', ARRAY['support_agent']::public.admin_role[], NULL),
  ('5b172003-0000-4000-8000-000000000003', ARRAY['support_agent']::public.admin_role[],
   ARRAY['NG']::char(2)[]),
  ('5b172004-0000-4000-8000-000000000004', ARRAY['support_agent']::public.admin_role[],
   ARRAY['RW']::char(2)[]),
  ('5b172005-0000-4000-8000-000000000005', ARRAY['dispute_officer']::public.admin_role[], NULL);
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code = 'NG';
UPDATE public.service_categories SET proof_requirements = '{}'::jsonb
WHERE key = 'personal_assistance';

-- The history cannot be rewritten (`job_events_no_update_delete`), and this test backdates it.
-- A few days back can be last month, which has no partition until something needs one.
CREATE TABLE public.job_events_backdated PARTITION OF public.job_events DEFAULT;
ALTER TABLE public.job_events DISABLE TRIGGER job_events_no_update_delete;

CREATE TEMP TABLE sj (name text PRIMARY KEY, id uuid);
GRANT ALL ON sj TO authenticated, anon, service_role;

-- A job agreed at 10,000.00 and paid (unless p_pay is false); then moved to p_status, its last
-- status change p_hours ago.
CREATE FUNCTION pg_temp.paid_job(p_tag text, p_status public.job_status, p_hours integer,
                                 p_pay boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.as_user('5b172001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-172-paid-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Collect the documents',
    p_pickup_label => 'Ikeja', p_pickup_lat => 6.6018, p_pickup_lng => 3.3515);
  PERFORM public.publish_request(v_request, 'key-172-paid-pub-' || p_tag);
  PERFORM pg_temp.as_user('5b172002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-172-paid-off-' || p_tag, v_request, 1000000);
  PERFORM pg_temp.as_user('5b172001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-172-paid-acc-' || p_tag, v_offer);
  IF p_pay THEN
    SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
    FROM public.start_payment('key-172-paid-pay-' || p_tag, v_request, 'card') s;
    PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-s172-' || p_tag, NULL);
    IF private.capture_payment('flutterwave', 'suskii-s172-' || p_tag, v_amount, 'NGN',
         private.apply_bps(v_amount, 140), 'ch-s172-' || p_tag) <> 'held' THEN
      RAISE EXCEPTION 'payment % was not captured', p_tag;
    END IF;
  END IF;
  UPDATE public.requests SET status = p_status WHERE id = v_request AND status <> p_status;
  UPDATE public.job_events SET created_at = now() - make_interval(hours => p_hours)
  WHERE request_id = v_request;
  INSERT INTO sj VALUES (p_tag, v_request), (p_tag || '_pay', v_payment);
  RETURN v_request;
END $fn$;

-- st: nothing has moved for two days. cb: the same, but its payment is under a chargeback review.
-- fr: on its way an hour ago.
SELECT pg_temp.paid_job('st', 'assigned', 50);
SELECT pg_temp.paid_job('fr', 'en_route', 1);
SELECT pg_temp.paid_job('cb', 'in_progress', 50);
SELECT private.open_payment_exception((SELECT id FROM sj WHERE name = 'cb_pay'), 'flutterwave',
  'suskii-s172-cb', 'chargeback_needs_review', 1050000, 'NGN', '{}'::jsonb);
RESET ROLE;
ALTER TABLE public.job_events ENABLE TRIGGER job_events_no_update_delete;

-- The customer gave a number after signing up; the provider has only the one they signed up with.
SELECT pg_temp.as_user('5b172001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT public.set_contact_phone('08035550172', 'key-172-phone-000001');
RESET ROLE;

CREATE FUNCTION pg_temp.job(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM sj WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.contact(p_name text, p_party text) RETURNS text LANGUAGE sql AS $fn$
  SELECT format('SELECT public.staff_job_contact(%L, %L)', (SELECT id FROM sj WHERE name = p_name), p_party);
$fn$;

-- ---------------------------------------------------------------------------------------------
-- 1. The numbers, for a job that needs a call.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.as_admin('5b172003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is(public.staff_job_contact(pg_temp.job('st'), 'customer'), '+2348035550172',
  'support reads the number the customer gave');
SELECT is(public.staff_job_contact(pg_temp.job('st'), 'provider'), '+2348000172002',
  'and the provider''s, the one they signed up with');
SELECT is(public.staff_job_contact(pg_temp.job('cb'), 'provider'), '+2348000172002',
  'a job under a chargeback review needs a call too');
RESET ROLE;
SELECT results_eq(
  $$SELECT j.name, a.after ->> 'party', a.after ->> 'subject_id', a.reason_code, a.actor_id::text
    FROM audit.log a JOIN sj j ON j.id::text = a.target_id
    WHERE a.action = 'job.contact_phone_read' ORDER BY a.id$$,
  $$VALUES ('st', 'customer', '5b172001-0000-4000-8000-000000000001', 'stalled', '5b172003-0000-4000-8000-000000000003'),
           ('st', 'provider', '5b172002-0000-4000-8000-000000000002', 'stalled', '5b172003-0000-4000-8000-000000000003'),
           ('cb', 'provider', '5b172002-0000-4000-8000-000000000002', 'chargeback_review', '5b172003-0000-4000-8000-000000000003')$$,
  'each read is in the audit log: whose number, who read it and why');
SELECT is((SELECT count(*)::int FROM audit.log a WHERE a.action = 'job.contact_phone_read'
             AND (a.after::text LIKE '%8035550172%' OR a.after::text LIKE '%8000172002%')), 0,
  'and never the number itself');

-- ---------------------------------------------------------------------------------------------
-- 2. For nobody else and nothing else.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.as_admin('5b172003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok(pg_temp.contact('fr', 'customer'), 'P0001', 'ERR_ILLEGAL_TRANSITION',
  'a job that is moving gives no number');
SELECT throws_ok(pg_temp.contact('st', 'worker'), '22023', 'ERR_INVALID_ARGUMENT',
  'the party is the customer or the provider');
SELECT throws_ok(pg_temp.contact('st', NULL), '22023', 'ERR_INVALID_ARGUMENT', 'and has to be said');
SELECT throws_ok($$SELECT public.staff_job_contact('5b17ffff-ffff-4fff-8fff-172172172172', 'customer')$$,
  'P0001', 'ERR_JOB_NOT_FOUND', 'a job that does not exist is said so');
RESET ROLE;
SELECT pg_temp.as_admin('5b172004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT throws_ok(pg_temp.contact('st', 'customer'), 'P0001', 'ERR_JOB_NOT_FOUND',
  'support in Rwanda cannot tell a Nigerian job from none');
RESET ROLE;
SELECT pg_temp.as_admin('5b172002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok(pg_temp.contact('st', 'customer'), '42501', 'ERR_PERMISSION_DENIED',
  'the provider of the job, who is also on the desk, cannot');
RESET ROLE;
SELECT pg_temp.as_admin('5b172005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT throws_ok(pg_temp.contact('st', 'customer'), '42501', 'ERR_PERMISSION_DENIED',
  'a dispute officer cannot');
RESET ROLE;
SELECT pg_temp.as_user('5b172003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok(pg_temp.contact('st', 'customer'), '42501', 'ERR_PERMISSION_DENIED',
  'nor support without the second step of signing in');
RESET ROLE;
SELECT pg_temp.as_user('5b172001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok(pg_temp.contact('st', 'provider'), '42501', 'ERR_PERMISSION_DENIED',
  'nor the customer of the job');
RESET ROLE;
SELECT ok(NOT has_function_privilege('anon', 'public.staff_job_contact(uuid, text)', 'EXECUTE'),
  'and nobody who is signed out');
SELECT is((SELECT count(*)::int FROM audit.log a WHERE a.action = 'job.contact_phone_read'), 3,
  'a refusal writes nothing');

SELECT pg_temp.as_admin('5b172003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT ok(public.staff_check_stalled_job('key-172-check-000001', pg_temp.job('st'),
            'Both say it is done on Monday') IS NOT NULL, 'once support has recorded the call');
SELECT throws_ok(pg_temp.contact('st', 'customer'), 'P0001', 'ERR_ILLEGAL_TRANSITION',
  'the numbers close again');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- 3. The commission an approval sets is the one charged.
-- ---------------------------------------------------------------------------------------------
SELECT is((SELECT j.commission_minor FROM public.jobs j WHERE j.request_id = pg_temp.job('st')), 100000::bigint,
  'a job of 10,000 paid before the change gives 1,000');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('5b172001-0000-4000-8000-000000000001', ARRAY['super_admin']::public.admin_role[]);
UPDATE public.admin_users SET roles = ARRAY['super_admin']::public.admin_role[], country_scope = NULL
WHERE user_id IN ('5b172004-0000-4000-8000-000000000004', '5b172005-0000-4000-8000-000000000005');
CREATE TEMP TABLE ch (id uuid);
GRANT ALL ON ch TO authenticated;
SELECT pg_temp.as_admin('5b172001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
INSERT INTO ch SELECT public.propose_config_change('key-172-propose-0001', 'country', 'NG',
                                                   '{"commission_rate_bps": 1200}'::jsonb);
RESET ROLE;
SELECT pg_temp.as_admin('5b172004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is(public.review_config_change('key-172-review-00001', (SELECT id FROM ch), true), 'pending',
  'one signature is not enough');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.remote_config WHERE key = 'commission_rate_bps_ng'), 0,
  'and changes nothing');
SELECT pg_temp.as_admin('5b172005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is(public.review_config_change('key-172-review-00002', (SELECT id FROM ch), true), 'applied',
  'two are');
RESET ROLE;
SELECT results_eq(
  $$SELECT c.commission_rate_bps, private.remote_config_int('commission_rate_bps_ng')::integer, rc.client_visible
    FROM public.countries c, public.remote_config rc
    WHERE c.code = 'NG' AND rc.key = 'commission_rate_bps_ng' AND rc.country_code IS NULL$$,
  $$VALUES (1200, 1200, false)$$, 'the figure shown and the one charged are the same');
DELETE FROM public.admin_users WHERE user_id = '5b172001-0000-4000-8000-000000000001';
ALTER TABLE public.job_events DISABLE TRIGGER job_events_no_update_delete;
SELECT pg_temp.paid_job('after', 'paid_held', 1);
ALTER TABLE public.job_events ENABLE TRIGGER job_events_no_update_delete;
SELECT is((SELECT j.commission_minor FROM public.jobs j WHERE j.request_id = pg_temp.job('after')), 120000::bigint,
  'the next job of 10,000 gives 1,200');
SELECT is((SELECT j.commission_minor FROM public.jobs j WHERE j.request_id = pg_temp.job('st')), 100000::bigint,
  'and the one paid before keeps its own rate');
SELECT is(private.remote_config_int('commission_rate_bps')::integer,
  (SELECT value::text::integer FROM public.remote_config WHERE key = 'commission_rate_bps' AND country_code IS NULL),
  'the rate of the other countries is left alone');

-- ---------------------------------------------------------------------------------------------
-- 4. Where the provider's two alerts lead.
-- ---------------------------------------------------------------------------------------------
SELECT is((SELECT array_agg(DISTINCT n.deep_link) FROM public.notifications n
           WHERE n.user_id = '5b172002-0000-4000-8000-000000000002' AND n.kind = 'offer_accepted'),
  ARRAY['/offers'], 'an accepted offer opens their offers, which they can read');
SELECT is((SELECT count(*)::int FROM public.notifications n
           WHERE n.user_id = '5b172002-0000-4000-8000-000000000002'
             AND n.deep_link = '/provider/jobs/' || pg_temp.job('st')::text), 1,
  'the alert that the customer has paid opens the job');

-- A counter-offer the provider accepts: the customer wrote it, waits for the answer and has to pay.
CREATE FUNCTION pg_temp.accepted(p_user text) RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce(string_agg(replace(coalesce(n.deep_link, 'nothing'), pg_temp.job('bargain')::text, '<errand>')
                             || ' ' || (n.params ->> 'amount_minor'), ', '), 'not told')
  FROM public.notifications n
  WHERE n.user_id = p_user::uuid AND n.kind = 'offer_accepted'
    AND n.params ->> 'request_id' = pg_temp.job('bargain')::text;
$fn$;
SELECT pg_temp.as_user('5b172001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
INSERT INTO sj VALUES ('bargain', public.create_request(p_idempotency_key => 'key-172-req-0000000001',
  p_category_key => 'personal_assistance', p_description => 'Queue at the bank',
  p_pickup_label => 'Ikeja', p_pickup_lat => 6.6018, p_pickup_lng => 3.3515));
SELECT public.publish_request(pg_temp.job('bargain'), 'key-172-bargain-pub-01');
RESET ROLE;
SELECT pg_temp.as_user('5b172002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
INSERT INTO sj VALUES ('asked', public.create_offer('key-172-bargain-off-01', pg_temp.job('bargain'), 1000000));
RESET ROLE;
SELECT pg_temp.as_user('5b172001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
INSERT INTO sj VALUES ('answered', public.counter_offer('key-172-bargain-ctr-01', pg_temp.job('asked'), 900000));
RESET ROLE;
SELECT pg_temp.as_user('5b172002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-172-bargain-acc-01', pg_temp.job('answered'));
RESET ROLE;
SELECT is(pg_temp.accepted('5b172001-0000-4000-8000-000000000001'), '/requests/<errand> 900000',
  'a customer whose counter-offer is accepted is told, and the notice opens the errand to pay for');
SELECT is(pg_temp.accepted('5b172002-0000-4000-8000-000000000002'), 'not told',
  'the provider is not told about their own tap');

-- ---------------------------------------------------------------------------------------------
-- 5. Pre-registered SIM cards.
-- ---------------------------------------------------------------------------------------------
SELECT results_eq(
  $$SELECT p.action::text, p.active FROM public.prohibited_items p
    WHERE p.country_code = 'NG' AND p.key = 'sim_cards_preregistered'$$,
  $$VALUES ('block', true)$$, 'the Nigerian rule is there once');

SELECT * FROM finish();
ROLLBACK;
