-- Stalled paid jobs (migration 20261219120000, ADR-0056, OD-75). A paid job with no progress for
-- 48 hours fails `health?scope=money` until support has dealt with it: by recording that it is in
-- fact moving, or by opening a review that a dispute officer decides.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(33);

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
  ('5a100001-0000-4000-8000-000000000001', '2348000073001'),   -- customer
  ('5a100002-0000-4000-8000-000000000002', '2348000073002'),   -- provider, also a support agent
  ('5a100003-0000-4000-8000-000000000003', '2348000073003'),   -- support agent, Nigeria
  ('5a100004-0000-4000-8000-000000000004', '2348000073004'),   -- support agent, Rwanda
  ('5a100005-0000-4000-8000-000000000005', '2348000073005');   -- dispute officer
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = '5a100001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = '5a100002-0000-4000-8000-000000000002';
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('5a100003-0000-4000-8000-000000000003', '5a100004-0000-4000-8000-000000000004',
                  '5a100005-0000-4000-8000-000000000005');
INSERT INTO public.provider_profiles (user_id) VALUES ('5a100002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('5a100002-0000-4000-8000-000000000002', ARRAY['support_agent']::public.admin_role[], NULL),
  ('5a100003-0000-4000-8000-000000000003', ARRAY['support_agent']::public.admin_role[],
   ARRAY['NG']::char(2)[]),
  ('5a100004-0000-4000-8000-000000000004', ARRAY['support_agent']::public.admin_role[],
   ARRAY['RW']::char(2)[]),
  ('5a100005-0000-4000-8000-000000000005', ARRAY['dispute_officer']::public.admin_role[], NULL);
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
  PERFORM pg_temp.as_user('5a100001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-stalled-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Collect the documents',
    p_pickup_label => 'Ikeja', p_pickup_lat => 6.6018, p_pickup_lng => 3.3515);
  PERFORM public.publish_request(v_request, 'key-stalled-pub-' || p_tag);
  PERFORM pg_temp.as_user('5a100002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-stalled-off-' || p_tag, v_request, 1000000);
  PERFORM pg_temp.as_user('5a100001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-stalled-acc-' || p_tag, v_offer);
  IF p_pay THEN
    SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
    FROM public.start_payment('key-stalled-pay-' || p_tag, v_request, 'card') s;
    PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-sj-' || p_tag, NULL);
    IF private.capture_payment('flutterwave', 'suskii-sj-' || p_tag, v_amount, 'NGN',
         private.apply_bps(v_amount, 140), 'ch-sj-' || p_tag) <> 'held' THEN
      RAISE EXCEPTION 'payment % was not captured', p_tag;
    END IF;
  END IF;
  UPDATE public.requests SET status = p_status WHERE id = v_request AND status <> p_status;
  UPDATE public.job_events SET created_at = now() - make_interval(hours => p_hours)
  WHERE request_id = v_request;
  INSERT INTO sj VALUES (p_tag, v_request), (p_tag || '_pay', v_payment);
  RETURN v_request;
END $fn$;

-- st: assigned two days and two hours ago, nothing since but the customer looking at their PIN
-- just now. Stalled: looking is not progress.
SELECT pg_temp.paid_job('st', 'assigned', 50);
SELECT pg_temp.as_user('5a100001-0000-4000-8000-000000000001');
SELECT public.reveal_job_pin((SELECT id FROM sj WHERE name = 'st'));
-- sp: paid, booked for 49 hours ago, nothing since. Stalled: its clock started at the booking.
SELECT pg_temp.paid_job('sp', 'paid_held', 60);
UPDATE public.requests
SET created_at = now() - interval '60 hours', scheduled_at = now() - interval '49 hours'
WHERE id = (SELECT id FROM sj WHERE name = 'sp');
-- sc: paid long ago for an errand booked for tomorrow. Not stalled.
SELECT pg_temp.paid_job('sc', 'paid_held', 60);
UPDATE public.requests SET scheduled_at = now() + interval '1 day'
WHERE id = (SELECT id FROM sj WHERE name = 'sc');
-- fr: on its way an hour ago. Not stalled.
SELECT pg_temp.paid_job('fr', 'en_route', 1);
-- dn: marked done two days ago. Not counted: it confirms itself.
SELECT pg_temp.paid_job('dn', 'completed_by_provider', 50);
-- np: assigned two days ago with nothing held, like a job left from the retired cash mode. Not
-- counted: there is no money to refund or release.
SELECT pg_temp.paid_job('np', 'assigned', 50, false);
-- cb: stalled, but the bank took its money back and a person is reviewing that (ADR-0055).
SELECT pg_temp.paid_job('cb', 'in_progress', 50);
SELECT private.open_payment_exception((SELECT id FROM sj WHERE name = 'cb_pay'), 'flutterwave',
  'suskii-sj-cb', 'chargeback_needs_review', 1050000, 'NGN', '{}'::jsonb);
RESET ROLE;
ALTER TABLE public.job_events ENABLE TRIGGER job_events_no_update_delete;

-- ---------------------------------------------------------------------------------------------
-- 1. The alarm.
-- ---------------------------------------------------------------------------------------------
SELECT is(public.get_money_alarm() ->> 'status', 'fail', 'two stalled paid jobs fail the alarm');
SELECT is((public.get_money_alarm() #> '{checks,stalled_paid_jobs}') - 'oldest_hours',
  '{"status": "fail", "stalled": 2, "by_status": {"assigned": 1, "paid_held": 1},
    "after_hours": 48}'::jsonb,
  'counted by status: not the booked, moving, done, unpaid or charged-back ones');
SELECT is((public.get_money_alarm() #>> '{checks,stalled_paid_jobs,oldest_hours}')::int, 50,
  'and how long the oldest has waited');
SELECT ok(EXISTS (SELECT 1 FROM public.job_events e
                  WHERE e.request_id = (SELECT id FROM sj WHERE name = 'st')
                    AND e.reason_code = 'pin_revealed' AND e.created_at = now()),
  'though its customer opened the PIN screen just now: a line of history is not a status change');
SELECT ok(position((SELECT id::text FROM sj WHERE name = 'st') IN public.get_money_alarm()::text)
          = 0, 'counts only: no job is named');
SELECT is(has_function_privilege('authenticated', 'public.get_money_alarm()', 'EXECUTE'), false,
  'only the health function can read it');

UPDATE public.remote_config SET value = '0' WHERE key = 'ops.stalled_job_hours';
SELECT is(public.get_money_alarm() #>> '{checks,stalled_paid_jobs,status}', 'skipped',
  'a threshold of 0 turns the check off');
SELECT is(public.get_money_alarm() ->> 'status', 'ok', 'and the alarm with it');
UPDATE public.remote_config SET value = '48' WHERE key = 'ops.stalled_job_hours';

-- ---------------------------------------------------------------------------------------------
-- 2. The console's list, inside the caller's countries.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.as_admin('5a100003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(s.request_id ORDER BY s.stalled_since)
           FROM public.staff_stalled_jobs() s),
  ARRAY[(SELECT id FROM sj WHERE name = 'st'), (SELECT id FROM sj WHERE name = 'sp')],
  'support in Nigeria sees both, longest-stalled first');
SELECT is((SELECT s.hours_stalled || ' ' || s.status FROM public.staff_stalled_jobs() s
           WHERE s.request_id = (SELECT id FROM sj WHERE name = 'st')),
  '50 assigned', 'with how long and where it stopped');
RESET ROLE;

SELECT pg_temp.as_admin('5a100004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.staff_stalled_jobs()), 0,
  'support in Rwanda sees none of Nigeria''s');
RESET ROLE;

SELECT pg_temp.as_user('5a100001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.staff_stalled_jobs()$$, '42501', 'ERR_PERMISSION_DENIED',
  'a customer cannot list them');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- 3. Checked: the job is moving after all, and its clock restarts.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.as_admin('5a100003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.staff_check_stalled_job('key-stalled-chk-0', %L, '  ')$$,
                        (SELECT id FROM sj WHERE name = 'sp')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a check says what was checked');
SELECT ok(public.staff_check_stalled_job('key-stalled-chk-1', (SELECT id FROM sj WHERE name = 'sp'),
            'Called both: the errand was moved to Monday') <= now(),
  'support records that it checked');
SELECT is((SELECT array_agg(s.request_id) FROM public.staff_stalled_jobs() s),
  ARRAY[(SELECT id FROM sj WHERE name = 'st')], 'and the checked job leaves the list');
SELECT throws_ok(format($$SELECT public.staff_check_stalled_job('key-stalled-chk-2', %L, 'Looked')$$,
                        (SELECT id FROM sj WHERE name = 'dn')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'a job already marked done is not checked here');
RESET ROLE;
SELECT is(public.get_money_alarm() #>> '{checks,stalled_paid_jobs,stalled}', '1',
  'the alarm counts one');
SELECT is((SELECT count(*)::int FROM audit.log a WHERE a.action = 'stalled_job.checked'), 1,
  'the check is in the audit trail');

-- ---------------------------------------------------------------------------------------------
-- 4. Put under review: a dispute support opened, which an officer decides.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.as_admin('5a100004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.staff_open_dispute('key-stalled-od-rw', %L, 'Nothing moved')$$,
                        (SELECT id FROM sj WHERE name = 'st')),
  'P0001', 'ERR_JOB_NOT_FOUND', 'support cannot reach a job outside its countries');
RESET ROLE;
SELECT pg_temp.as_admin('5a100002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.staff_open_dispute('key-stalled-od-pr', %L, 'Nothing moved')$$,
                        (SELECT id FROM sj WHERE name = 'st')),
  '42501', 'ERR_PERMISSION_DENIED', 'nobody puts a job they are on under review');
RESET ROLE;

SELECT pg_temp.as_admin('5a100003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.staff_open_dispute('key-stalled-od-fr', %L, 'Nothing moved')$$,
                        (SELECT id FROM sj WHERE name = 'fr')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'a job that is moving is not put under review by staff');
SELECT throws_ok(format($$SELECT public.staff_open_dispute('key-stalled-od-cb', %L, 'Nothing moved')$$,
                        (SELECT id FROM sj WHERE name = 'cb')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'nor one whose chargeback a person is reviewing');
INSERT INTO sj VALUES ('st_dispute', public.staff_open_dispute('key-stalled-od-st',
  (SELECT id FROM sj WHERE name = 'st'),
  'No progress for two days. The provider has not answered our calls.'));
SELECT is(public.staff_open_dispute('key-stalled-od-st', (SELECT id FROM sj WHERE name = 'st'),
            'No progress for two days. The provider has not answered our calls.'),
  (SELECT id FROM sj WHERE name = 'st_dispute'), 'the same request opens it once');
RESET ROLE;

SELECT is((SELECT d.reason_code || ' ' || d.status || ' ' || d.frozen_from || ' '
                  || (d.opened_by = '5a100003-0000-4000-8000-000000000003')::text || ' '
                  || (d.description LIKE 'No progress%')::text
           FROM public.disputes d WHERE d.id = (SELECT id FROM sj WHERE name = 'st_dispute')),
  'stalled_job open assigned true true', 'a review, opened by support, frozen where it stopped');
SELECT is((SELECT r.status::text || ' ' || e.actor_kind || ' ' || e.reason_code
           FROM public.requests r
           JOIN LATERAL (SELECT je.actor_kind::text, je.reason_code FROM public.job_events je
                         WHERE je.request_id = r.id ORDER BY je.id DESC LIMIT 1) e ON true
           WHERE r.id = (SELECT id FROM sj WHERE name = 'st')),
  'disputed admin stalled_job', 'the job moves to disputed, by staff (transition 35)');
SELECT is((SELECT count(*)::int FROM public.notifications n
           WHERE n.title_key = 'notification.dispute.opened.title'
             AND n.params ->> 'reason_key' = 'stalled_job' AND (n.params ->> 'by_staff')::boolean
             AND n.user_id IN ('5a100001-0000-4000-8000-000000000001',
                               '5a100002-0000-4000-8000-000000000002')), 2,
  'both sides are told');
SELECT is(public.get_money_alarm() ->> 'status', 'ok', 'and the alarm clears');

SELECT pg_temp.as_admin('5a100005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT ok(public.resolve_dispute('key-stalled-res-st', (SELECT id FROM sj WHERE name = 'st_dispute'),
            'refund_full', 1000000, 'The provider never started the errand') IS NOT NULL,
  'a dispute officer decides it like any other');
RESET ROLE;
SELECT is((SELECT d.status || ' ' || r.status
           FROM public.disputes d JOIN public.requests r ON r.id = d.request_id
           WHERE d.id = (SELECT id FROM sj WHERE name = 'st_dispute')),
  'resolved refunded', 'and the customer gets the money back');

-- ---------------------------------------------------------------------------------------------
-- 5. The job was moving after all: support withdraws the review it opened.
-- ---------------------------------------------------------------------------------------------
UPDATE public.requests SET status = 'arrived' WHERE id = (SELECT id FROM sj WHERE name = 'dn');
ALTER TABLE public.job_events DISABLE TRIGGER job_events_no_update_delete;
UPDATE public.job_events SET created_at = now() - interval '72 hours'
WHERE request_id = (SELECT id FROM sj WHERE name = 'dn');
ALTER TABLE public.job_events ENABLE TRIGGER job_events_no_update_delete;
SELECT pg_temp.as_admin('5a100003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
INSERT INTO sj VALUES ('dn_dispute', public.staff_open_dispute('key-stalled-od-dn',
  (SELECT id FROM sj WHERE name = 'dn'), 'The provider arrived three days ago and nothing since.'));
RESET ROLE;
-- The same agent, signed in without the second factor.
SELECT pg_temp.as_user('5a100003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.withdraw_dispute('key-stalled-wd-aal1', %L)$$,
                        (SELECT id FROM sj WHERE name = 'dn_dispute')),
  '42501', 'ERR_PERMISSION_DENIED', 'withdrawing it as staff needs a staff session');
RESET ROLE;
SELECT pg_temp.as_admin('5a100003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is(public.withdraw_dispute('key-stalled-wd-dn', (SELECT id FROM sj WHERE name = 'dn_dispute')),
  'withdrawn'::public.dispute_status, 'support withdraws the review it opened');
RESET ROLE;
SELECT is((SELECT r.status::text || ' ' || e.actor_kind
           FROM public.requests r
           JOIN LATERAL (SELECT je.actor_kind::text FROM public.job_events je
                         WHERE je.request_id = r.id ORDER BY je.id DESC LIMIT 1) e ON true
           WHERE r.id = (SELECT id FROM sj WHERE name = 'dn')),
  'arrived admin', 'the job goes back where it was, recorded as staff and not as the provider');
SELECT is((SELECT count(*)::int FROM audit.log a WHERE a.action = 'dispute.withdrawn_by_staff'), 1,
  'which is audited');

SELECT * FROM finish();
ROLLBACK;
