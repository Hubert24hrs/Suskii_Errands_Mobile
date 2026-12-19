-- Disputes past their deadline fail the money alarm, and dispute evidence is erased a set time
-- after the dispute ends (migrations 20261219150300 and 20261219150400, ADR-0058).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(27);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
CREATE FUNCTION pg_temp.as_admin(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('d1320001-0000-4000-8000-000000000001', '2348000132001'),   -- customer
  ('d1320002-0000-4000-8000-000000000002', '2348000132002'),   -- provider
  ('d1320003-0000-4000-8000-000000000003', '2348000132003');   -- dispute officer
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'd13200%';
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'd1320001-0000-4000-8000-000000000001';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = 'd1320002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('d1320002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('d1320003-0000-4000-8000-000000000003', ARRAY['dispute_officer']::public.admin_role[],
   ARRAY['NG']::char(2)[]);

CREATE TEMP TABLE da (name text PRIMARY KEY, id uuid);
GRANT ALL ON da TO authenticated, service_role;

CREATE FUNCTION pg_temp.disputed_job(p_tag text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.as_user('d1320001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-da-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Deliver a parcel',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-da-pub-' || p_tag);
  PERFORM pg_temp.as_user('d1320002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-da-off-' || p_tag, v_request, 500000);
  PERFORM pg_temp.as_user('d1320001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-da-acc-' || p_tag, v_offer);
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-da-pay-' || p_tag, v_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-da-' || p_tag, NULL);
  PERFORM private.capture_payment('flutterwave', 'suskii-da-' || p_tag, v_amount, 'NGN',
    private.apply_bps(v_amount, 140), 'ch-' || p_tag);
  UPDATE public.requests SET status = 'in_progress' WHERE id = v_request;
  INSERT INTO da VALUES ('d_' || p_tag, public.open_dispute('key-da-open-' || p_tag, v_request,
    'never_arrived', 'Nothing came.'));
  RETURN v_request;
END $fn$;

INSERT INTO da VALUES ('a', pg_temp.disputed_job('a0000001'));

-- ---------------------------------------------------------------------------
-- The alarm.
-- ---------------------------------------------------------------------------
SELECT is(public.get_money_alarm() #>> '{checks,overdue_disputes,status}', 'ok',
  'a dispute inside its SLA is not overdue');

UPDATE public.disputes SET sla_due_at = now() - interval '3 hours',
                           customer_evidence_due_at = now() - interval '27 hours',
                           provider_evidence_due_at = now() - interval '27 hours'
WHERE id = (SELECT id FROM da WHERE name = 'd_a0000001');
SELECT is(public.get_money_alarm() ->> 'status', 'fail',
  'three hours past its SLA, it fails the money alarm');
SELECT is((public.get_money_alarm() #> '{checks,overdue_disputes}') - 'oldest_hours',
  '{"status": "fail", "overdue": 1, "by_status": {"open": 1}, "after_hours": 1}'::jsonb,
  'counted by status, in the same shape as the other two checks');
SELECT is((public.get_money_alarm() #>> '{checks,overdue_disputes,oldest_hours}')::int, 3,
  'and says how late, counted from the deadline');
SELECT is(public.get_money_alarm() #>> '{checks,stalled_paid_jobs,status}', 'ok',
  'the stalled jobs check still leaves a disputed job to this one');
SELECT ok(position((SELECT id::text FROM da WHERE name = 'd_a0000001')
                   IN public.get_money_alarm()::text) = 0, 'counts only: no dispute is named');
SELECT is(has_function_privilege('authenticated', 'public.get_money_alarm()', 'EXECUTE'), false,
  'and nobody signed in can read it');

-- An officer who asked for more is waiting for an answer, not late.
UPDATE public.disputes SET provider_evidence_due_at = now() + interval '20 hours'
WHERE id = (SELECT id FROM da WHERE name = 'd_a0000001');
SELECT is(public.get_money_alarm() #>> '{checks,overdue_disputes,status}', 'ok',
  'a side''s evidence window still open moves the deadline with it');
UPDATE public.disputes SET provider_evidence_due_at = now() - interval '27 hours'
WHERE id = (SELECT id FROM da WHERE name = 'd_a0000001');

UPDATE public.disputes SET status = 'under_review'
WHERE id = (SELECT id FROM da WHERE name = 'd_a0000001');
SELECT is(public.get_money_alarm() #> '{checks,overdue_disputes,by_status}',
  '{"under_review": 1}'::jsonb, 'a dispute under review is overdue just the same');

UPDATE public.remote_config SET value = '0'
WHERE key = 'ops.overdue_dispute_hours' AND country_code IS NULL;
SELECT is(public.get_money_alarm() #>> '{checks,overdue_disputes,status}', 'skipped',
  '0 turns the check off');
SELECT is(public.get_money_alarm() ->> 'status', 'ok', 'and the alarm with it');
UPDATE public.remote_config SET value = '1'
WHERE key = 'ops.overdue_dispute_hours' AND country_code IS NULL;

SELECT pg_temp.as_admin('d1320003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT public.resolve_dispute('key-da-res-a-0000001', (SELECT id FROM da WHERE name = 'd_a0000001'),
  'released_to_provider', 0, 'Delivered; the trail and the photo agree.', 'customer');
RESET ROLE;
SELECT is(public.get_money_alarm() ->> 'status', 'ok', 'a decision clears it');

-- ---------------------------------------------------------------------------
-- Retention.
-- ---------------------------------------------------------------------------
INSERT INTO da VALUES ('b', pg_temp.disputed_job('b0000001'));
INSERT INTO storage.objects (bucket_id, name, owner)
SELECT 'dispute-evidence', id::text || '/d1320001-0000-4000-8000-000000000001/a.jpg',
       'd1320001-0000-4000-8000-000000000001'
FROM da WHERE name = 'd_b0000001';
SELECT pg_temp.as_user('d1320001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT public.submit_dispute_evidence('dispute.evidence:da-b-0000001',
  (SELECT id FROM da WHERE name = 'd_b0000001'), 'photo',
  (SELECT id::text || '/d1320001-0000-4000-8000-000000000001/a.jpg' FROM da
   WHERE name = 'd_b0000001'));
RESET ROLE;
SELECT pg_temp.as_admin('d1320003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT public.request_dispute_info('key-da-info-b-00001', (SELECT id FROM da WHERE name = 'd_b0000001'),
  'provider', 'Please send the delivery photo.');
SELECT public.resolve_dispute('key-da-res-b-0000001', (SELECT id FROM da WHERE name = 'd_b0000001'),
  'full_refund', 500000, 'No delivery photo, and the trail never came near.', 'provider',
  'There is nothing to show the parcel was delivered.');
RESET ROLE;

SELECT is(private.purge_dispute_evidence(), 0, 'nothing is erased the day a dispute ends');
UPDATE public.disputes SET resolved_at = now() - interval '20 days'
WHERE id = (SELECT id FROM da WHERE name = 'd_b0000001');
UPDATE public.remote_config SET value = '5'
WHERE key = 'dispute.evidence_retention_days' AND country_code IS NULL;
SELECT is(private.purge_dispute_evidence(), 0,
  'nor at twenty days, even with five configured: never under thirty');
UPDATE public.remote_config SET value = '180'
WHERE key = 'dispute.evidence_retention_days' AND country_code IS NULL;

UPDATE public.disputes SET resolved_at = now() - interval '181 days'
WHERE id = (SELECT id FROM da WHERE name = 'd_b0000001');
-- An open dispute is never purged, however old.
INSERT INTO da VALUES ('c', pg_temp.disputed_job('c0000001'));
UPDATE public.disputes SET created_at = now() - interval '400 days',
                           resolved_at = now() - interval '400 days'
WHERE id = (SELECT id FROM da WHERE name = 'd_c0000001');

SELECT is(private.purge_dispute_evidence(), 1, 'after 180 days the evidence goes');
SELECT is((SELECT count(*)::int FROM public.dispute_evidence
           WHERE dispute_id = (SELECT id FROM da WHERE name = 'd_b0000001')), 0,
  'what each side filed');
SELECT is((SELECT count(*)::int FROM public.dispute_info_requests
           WHERE dispute_id = (SELECT id FROM da WHERE name = 'd_b0000001')), 0,
  'and what they were asked for');
SELECT is((SELECT payload FROM private.outbox WHERE event_type = 'storage.erase_prefix'
             AND aggregate_id = (SELECT id::text FROM da WHERE name = 'd_b0000001')),
  jsonb_build_object('bucket', 'dispute-evidence',
                     'prefix', (SELECT id::text FROM da WHERE name = 'd_b0000001') || '/'),
  'the storage worker is told to erase the dispute''s folder');
SELECT ok((SELECT evidence_purged_at IS NOT NULL FROM public.disputes
           WHERE id = (SELECT id FROM da WHERE name = 'd_b0000001')), 'the dispute says when');
SELECT pg_temp.as_user('d1320001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT ok((public.get_my_dispute((SELECT id FROM da WHERE name = 'd_b0000001'))
             ->> 'evidence_purged_at') IS NOT NULL,
  'and tells the customer, on the dispute''s page');
SELECT ok((SELECT x ->> 'evidence_purged_at' FROM jsonb_array_elements(public.my_disputes()) x
           WHERE x ->> 'id' = (SELECT id::text FROM da WHERE name = 'd_b0000001')) IS NOT NULL,
  'and in their list');
RESET ROLE;
SELECT is((SELECT resolution_key || ' / ' || resolution_note FROM public.disputes
           WHERE id = (SELECT id FROM da WHERE name = 'd_b0000001')),
  'full_refund / There is nothing to show the parcel was delivered.',
  'and keeps the decision and the reason the parties were given');
SELECT is((SELECT count(*)::int FROM public.dispute_notes
           WHERE dispute_id = (SELECT id FROM da WHERE name = 'd_b0000001')), 1,
  'and the officer''s note: the record of a money decision is kept with the money');
SELECT is((SELECT count(*)::int FROM audit.log WHERE action = 'dispute.evidence_purged'
             AND target_id = (SELECT id::text FROM da WHERE name = 'd_b0000001')), 1,
  'the erasure is audited');
SELECT is((SELECT status::text FROM public.disputes
           WHERE id = (SELECT id FROM da WHERE name = 'd_c0000001')), 'open',
  'the old open dispute is untouched');
SELECT is((SELECT evidence_purged_at FROM public.disputes
           WHERE id = (SELECT id FROM da WHERE name = 'd_c0000001')), NULL,
  'its evidence too');
SELECT is(private.purge_dispute_evidence(), 0, 'and a second run finds nothing more');

SELECT * FROM finish();
ROLLBACK;
