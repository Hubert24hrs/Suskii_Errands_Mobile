-- Notification delivery and scheduled errands (PRD SH-16, SH-17, CU-08, CU-32).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(66);

INSERT INTO auth.users (id, phone) VALUES
  ('af111111-1111-4111-8111-aaaaaaaaaaaa', '2348000000191'),   -- customer
  ('af222222-2222-4222-8222-aaaaaaaaaaaa', '2348000000192');   -- a stranger
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa';
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id = 'af222222-2222-4222-8222-aaaaaaaaaaaa';

CREATE TEMP TABLE cm (name text PRIMARY KEY, id uuid);
GRANT ALL ON cm TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- The time zone quiet hours are measured in.
-- ---------------------------------------------------------------------------
SELECT is(private.user_timezone('af111111-1111-4111-8111-aaaaaaaaaaaa'), 'Africa/Lagos',
  'with no time zone set, the country''s own is used rather than the server''s');
UPDATE public.profiles SET timezone = 'Not/A/Zone'
WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa';
SELECT is(private.user_timezone('af111111-1111-4111-8111-aaaaaaaaaaaa'), 'Africa/Lagos',
  'a name PostgreSQL does not know falls back instead of raising inside a trigger');
UPDATE public.profiles SET timezone = 'Europe/London'
WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa';
SELECT is(private.user_timezone('af111111-1111-4111-8111-aaaaaaaaaaaa'), 'Europe/London',
  'and a Nigerian in London is not woken at 3 a.m. Lagos time');

-- ---------------------------------------------------------------------------
-- Which channels a notification is sent on.
-- ---------------------------------------------------------------------------
SELECT is(private.notification_channels('af111111-1111-4111-8111-aaaaaaaaaaaa', 'rating_received'),
  ARRAY['push'],
  'with no preferences at all, push only: a default that sent SMS would spend real money');
INSERT INTO public.notification_preferences (user_id, channel, category, enabled) VALUES
  ('af111111-1111-4111-8111-aaaaaaaaaaaa', 'sms', 'transactional', true);
SELECT is(private.notification_channels('af111111-1111-4111-8111-aaaaaaaaaaaa', 'rating_received'),
  ARRAY['push', 'sms'], 'a channel the user turned on is used');
INSERT INTO public.notification_preferences (user_id, channel, category, enabled) VALUES
  ('af111111-1111-4111-8111-aaaaaaaaaaaa', 'push', 'transactional', false);
SELECT is(private.notification_channels('af111111-1111-4111-8111-aaaaaaaaaaaa', 'rating_received'),
  ARRAY['sms'], 'and one they turned off is not');

-- Quiet hours, anchored on the user's own clock so the test does not depend on the server's.
UPDATE public.notification_preferences
SET quiet_start = ((now() AT TIME ZONE 'Europe/London')::time - interval '1 hour')::time,
    quiet_end   = ((now() AT TIME ZONE 'Europe/London')::time + interval '1 hour')::time
WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa' AND channel = 'sms';
SELECT is(private.notification_channels('af111111-1111-4111-8111-aaaaaaaaaaaa', 'rating_received'),
  ARRAY[]::text[], 'inside quiet hours an ordinary notification waits');
SELECT is(private.notification_channels('af111111-1111-4111-8111-aaaaaaaaaaaa', 'call_incoming'),
  ARRAY['sms'],
  'but a ringing phone is never held back — that is SH-16''s job-critical rule');
SELECT ok(private.notification_is_urgent('offer_accepted')
          AND private.notification_is_urgent('job_status')
          AND NOT private.notification_is_urgent('chat_message'),
  'the urgent set is a list, not a judgement made per call site');

UPDATE public.notification_preferences
SET quiet_start = ((now() AT TIME ZONE 'Europe/London')::time + interval '1 hour')::time,
    quiet_end   = ((now() AT TIME ZONE 'Europe/London')::time + interval '2 hours')::time
WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa' AND channel = 'sms';
SELECT is(private.notification_channels('af111111-1111-4111-8111-aaaaaaaaaaaa', 'rating_received'),
  ARRAY['sms'], 'outside them it goes, including when the window crosses midnight');

-- The decision travels with the event, so no sender has to make it again.
SELECT ok(private.notify('af111111-1111-4111-8111-aaaaaaaaaaaa', 'rating_received',
            'notification.test.title', 'notification.test.body') IS NOT NULL,
  'notify writes the inbox row');
SELECT is((SELECT payload -> 'channels' FROM private.outbox
           WHERE event_type = 'notification.created' ORDER BY id DESC LIMIT 1),
  '["sms"]'::jsonb, 'and hands the sender the channels it decided on');
SELECT is((SELECT payload ->> 'urgent' FROM private.outbox
           WHERE event_type = 'notification.created' ORDER BY id DESC LIMIT 1),
  'false', 'with whether it may be held back');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa'), 1,
  'the inbox row is written whatever the channels say: it is the record, not a channel');

-- ---------------------------------------------------------------------------
-- CU-08 and CU-32: a scheduled errand publishes itself.
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub": "af111111-1111-4111-8111-aaaaaaaaaaaa", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
INSERT INTO cm VALUES ('soon', public.create_request(
  'key-cm-create-soon-00001', 'personal_assistance', 'Collect the dry cleaning on Saturday',
  'Dry cleaner, Yaba', 'standard', false, NULL, NULL, 6.5095, 3.3711, NULL, NULL, NULL, NULL,
  now() + interval '30 minutes'));
INSERT INTO cm VALUES ('later', public.create_request(
  'key-cm-create-later-0001', 'personal_assistance', 'Collect a parcel next week',
  'Depot, Apapa', 'standard', false, NULL, NULL, 6.4459, 3.3600, NULL, NULL, NULL, NULL,
  now() + interval '3 days'));
SELECT is((SELECT status FROM public.requests WHERE id = (SELECT id FROM cm WHERE name = 'soon')),
  'draft'::public.job_status,
  'a scheduled errand stays a draft, so it can still be edited and cancelled (CU-32)');
RESET ROLE;

SELECT is(private.publish_scheduled_requests(), 1, 'the sweep publishes the one that is due');
SELECT is((SELECT status FROM public.requests WHERE id = (SELECT id FROM cm WHERE name = 'soon')),
  'published'::public.job_status, 'it is on the board an hour before the customer needs it');
SELECT is((SELECT status FROM public.requests WHERE id = (SELECT id FROM cm WHERE name = 'later')),
  'draft'::public.job_status, 'and next week''s errand is not');
SELECT is(private.publish_scheduled_requests(), 0, 'a second sweep finds nothing to do');
SELECT is((SELECT count(*)::int FROM private.outbox
           WHERE event_type = 'request.published'), 1,
  'publishing announces itself exactly as a customer pressing the button would');

-- One that cannot publish must not take the batch with it, and the customer has to be told.
-- Customer verification is off by default (2026-10-24); a country can switch it back on.
UPDATE public.remote_config SET value = 'true'
WHERE key = 'customer_verification_required' AND country_code IS NULL;
UPDATE public.profiles SET customer_verification = 'unverified'
WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa';
UPDATE public.requests SET scheduled_at = now() + interval '20 minutes'
WHERE id = (SELECT id FROM cm WHERE name = 'later');
SELECT is(private.publish_scheduled_requests(), 0, 'an unverified customer publishes nothing');
SELECT is((SELECT status FROM public.requests WHERE id = (SELECT id FROM cm WHERE name = 'later')),
  'draft'::public.job_status, 'the draft is still theirs to fix');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa' AND kind = 'system'), 1,
  'and they are told, rather than watching a draft that never went anywhere');
SELECT is((SELECT params ->> 'reason_key' FROM public.notifications
           WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa' AND kind = 'system'
           ORDER BY id DESC LIMIT 1), 'ERR_VERIFICATION_REQUIRED',
  'with a reason key the screen can act on, and never a raw database message');

-- The sweep runs every minute, and used to say so every minute (C6).
CREATE FUNCTION pg_temp.told(p_name text) RETURNS integer LANGUAGE sql AS $fn$
  SELECT count(*)::int FROM public.notifications n
  WHERE n.title_key = 'notification.request.scheduled_failed.title'
    AND n.params ->> 'request_id' = (SELECT c.id::text FROM cm c WHERE c.name = p_name);
$fn$;
CREATE FUNCTION pg_temp.draft(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT r.status::text || coalesce(' ' || r.schedule_failed_reason, '')
  FROM public.requests r WHERE r.id = (SELECT c.id FROM cm c WHERE c.name = p_name);
$fn$;
SELECT is(pg_temp.draft('later'), 'draft ERR_VERIFICATION_REQUIRED',
  'the draft carries the reason too, for a screen opened later');
SELECT is(private.publish_scheduled_requests(), 0, 'a minute later the sweep runs again');
SELECT is(pg_temp.told('later'), 1, 'and does not tell them a second time');
SELECT is((SELECT count(*)::int FROM private.outbox
           WHERE event_type = 'request.scheduled_publish_failed'), 1, 'nor record a second failure');
SELECT is((SELECT scheduled_at FROM public.requests WHERE id = (SELECT id FROM cm WHERE name = 'later')),
  now() + interval '20 minutes', 'and the time they chose is kept');
UPDATE public.remote_config SET value = 'false'
WHERE key = 'customer_verification_required' AND country_code IS NULL;

-- ---------------------------------------------------------------------------
-- The hand-published path is the same code, with the caller's name on it.
-- ---------------------------------------------------------------------------
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa';
SELECT set_config('request.jwt.claims',
  '{"sub": "af222222-2222-4222-8222-aaaaaaaaaaaa", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.publish_request(%L, 'key-cm-publish-x-000001')$$,
    (SELECT id FROM cm WHERE name = 'later')),
  'P0001', 'ERR_REQUEST_NOT_FOUND',
  'somebody else''s draft is not publishable, and is not admitted to exist');
RESET ROLE;
SELECT set_config('request.jwt.claims',
  '{"sub": "af111111-1111-4111-8111-aaaaaaaaaaaa", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
SELECT is(public.publish_request((SELECT id FROM cm WHERE name = 'later'),
            'key-cm-publish-c-000001'),
  'published'::public.job_status, 'the owner publishes it by hand');
SELECT is(public.publish_request((SELECT id FROM cm WHERE name = 'later'),
            'key-cm-publish-c-000001'),
  'published'::public.job_status, 'and a replayed key answers rather than transitioning again');
SELECT throws_ok(
  format($$SELECT public.publish_request(%L, 'key-cm-publish-c-000002')$$,
    (SELECT id FROM cm WHERE name = 'later')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'a published request does not publish twice');
RESET ROLE;
SELECT is(pg_temp.draft('later'), 'published', 'and publishing by hand clears the mark');

-- ---------------------------------------------------------------------------
-- C6: once for each version of the draft, and an edit is a new version.
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub": "af111111-1111-4111-8111-aaaaaaaaaaaa", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
INSERT INTO cm VALUES ('worded', public.create_request(
  'key-cm-create-worded-001', 'personal_assistance', 'Deliver a rifle to my friend in Ikeja',
  'Ikeja City Mall', 'standard', false, NULL, NULL, 6.6018, 3.3515, NULL, NULL, NULL, NULL,
  now() + interval '30 minutes'));
RESET ROLE;
SELECT is(private.publish_scheduled_requests(), 0, 'a refused wording is not published when its time comes');
SELECT is(pg_temp.draft('worded'), 'draft ERR_CONTENT_NOT_ALLOWED', 'the draft says why');
SELECT is(pg_temp.told('worded'), 1, 'and its customer is told');
SET LOCAL ROLE authenticated;
UPDATE public.requests SET description = 'Deliver a rifle to my friend in Ikeja', urgency = 'standard'
WHERE id = (SELECT id FROM cm WHERE name = 'worded');
RESET ROLE;
SELECT is(private.publish_scheduled_requests(), 0, 'saving it again unchanged');
SELECT is(pg_temp.told('worded'), 1, 'is not a new version, so there is nothing new to say');
SET LOCAL ROLE authenticated;
UPDATE public.requests SET description = 'Deliver a rifle to my cousin in Ikeja'
WHERE id = (SELECT id FROM cm WHERE name = 'worded');
RESET ROLE;
SELECT is(pg_temp.draft('worded'), 'draft', 'an edit clears the mark');
SELECT is(private.publish_scheduled_requests(), 0, 'and a new wording that is refused as well');
SELECT is(pg_temp.told('worded'), 2, 'is told once more');
SET LOCAL ROLE authenticated;
UPDATE public.requests SET description = 'Deliver a birthday cake to my cousin in Ikeja'
WHERE id = (SELECT id FROM cm WHERE name = 'worded');
RESET ROLE;
SELECT is(private.publish_scheduled_requests(), 1, 'a wording that is fine goes out at the next run');
SELECT is(pg_temp.draft('worded'), 'published', 'with no mark left on it');
SELECT is_empty(
  $$SELECT cp.column_name FROM information_schema.column_privileges cp
    WHERE cp.table_schema = 'public' AND cp.table_name = 'requests'
      AND cp.grantee = 'authenticated' AND cp.privilege_type = 'UPDATE'
      AND pg_get_functiondef('private.requests_clear_schedule_failure()'::regprocedure)
            !~ ('NEW\.' || cp.column_name || '\M')$$,
  'every field a customer can edit on a draft counts as a new version of it');

-- The cause can go away without an edit. A customer who is asked for their identity and gives it is
-- not asked to publish the errand as well.
UPDATE public.remote_config SET value = 'true'
WHERE key = 'customer_verification_required' AND country_code IS NULL;
UPDATE public.profiles SET customer_verification = 'unverified'
WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa';
SET LOCAL ROLE authenticated;
INSERT INTO cm VALUES ('checked', public.create_request(
  'key-cm-create-checked-01', 'personal_assistance', 'Wait for the gas delivery',
  'Home, Surulere', 'standard', false, NULL, NULL, 6.5010, 3.3580, NULL, NULL, NULL, NULL,
  now() + interval '30 minutes'));
RESET ROLE;
SELECT is(private.publish_scheduled_requests(), 0, 'an errand waits for its customer to be verified');
SELECT is(private.publish_scheduled_requests(), 0, 'and goes on waiting');
SELECT is(pg_temp.draft('checked') || ' ' || pg_temp.told('checked'), 'draft ERR_VERIFICATION_REQUIRED 1',
  'they are told once');
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'af111111-1111-4111-8111-aaaaaaaaaaaa';
SELECT is(pg_temp.draft('checked'), 'draft ERR_VERIFICATION_REQUIRED', 'being verified is not an edit');
SELECT is(private.publish_scheduled_requests(), 1, 'the next run publishes it by itself');
SELECT is(pg_temp.draft('checked') || ' ' || pg_temp.told('checked'), 'published 1',
  'with no mark left and no second alert');
UPDATE public.remote_config SET value = 'false'
WHERE key = 'customer_verification_required' AND country_code IS NULL;

-- A closed country is nobody's draft to fix: the errand goes out by itself if the country opens
-- again before the time they chose, and not after it.
SET LOCAL ROLE authenticated;
INSERT INTO cm VALUES ('paused', public.create_request(
  'key-cm-create-paused-001', 'personal_assistance', 'Pick up my reading glasses',
  'Optician, Surulere', 'standard', false, NULL, NULL, 6.5010, 3.3580, NULL, NULL, NULL, NULL,
  now() + interval '30 minutes'));
INSERT INTO cm VALUES ('missed', public.create_request(
  'key-cm-create-missed-001', 'personal_assistance', 'Buy a loaf of bread before breakfast',
  'Bakery, Surulere', 'standard', false, NULL, NULL, 6.5010, 3.3580, NULL, NULL, NULL, NULL,
  now() + interval '30 minutes'));
INSERT INTO cm VALUES ('both', public.create_request(
  'key-cm-create-both-00001', 'personal_assistance', 'Deliver a rifle to my friend in Yaba',
  'Yaba market', 'standard', false, NULL, NULL, 6.5095, 3.3711, NULL, NULL, NULL, NULL,
  now() + interval '30 minutes'));
RESET ROLE;
UPDATE public.requests SET created_at = now() - interval '1 day', scheduled_at = now() - interval '1 minute'
WHERE id = (SELECT id FROM cm WHERE name = 'missed');
UPDATE public.countries SET status = 'disabled' WHERE code = 'NG';
SELECT is(private.publish_scheduled_requests(), 0, 'nothing is published while the country is closed');
SELECT is(private.publish_scheduled_requests(), 0, 'nor a minute later');
SELECT is(pg_temp.told('paused') || ' ' || pg_temp.told('missed'), '1 1', 'each customer is told once');
UPDATE public.countries SET status = 'beta' WHERE code = 'NG';
SELECT is(private.publish_scheduled_requests(), 1, 'when it opens again, one goes out');
SELECT is(pg_temp.draft('paused'), 'published', 'the one whose time is still ahead');
SELECT is(pg_temp.draft('missed'), 'draft ERR_COUNTRY_NOT_SUPPORTED',
  'the one whose time has passed stays with its customer');
SELECT is(pg_temp.draft('both'), 'draft ERR_CONTENT_NOT_ALLOWED',
  'one that is refused for its wording this time says so on the draft');
SELECT is(pg_temp.told('both'), 1, 'without a second alert for the same version');
SELECT is(pg_temp.told('paused') || ' ' || pg_temp.told('missed'), '1 1', 'and nobody hears twice');

-- A fault on our side, a deadlock for one, is tried again while there is time and told to nobody.
SET LOCAL ROLE authenticated;
INSERT INTO cm VALUES ('fault', public.create_request(
  'key-cm-create-fault-0001', 'personal_assistance', 'Return a library book',
  'Library, Yaba', 'standard', false, NULL, NULL, 6.5095, 3.3711, NULL, NULL, NULL, NULL,
  now() + interval '30 minutes'));
RESET ROLE;
CREATE FUNCTION private.test_26_fault() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN RAISE EXCEPTION 'deadlock detected' USING ERRCODE = '40P01'; END $fn$;
CREATE TRIGGER requests_test_26_fault BEFORE UPDATE OF status ON public.requests
  FOR EACH ROW EXECUTE FUNCTION private.test_26_fault();
SELECT is(private.publish_scheduled_requests(), 0, 'a deadlock publishes nothing');
SELECT is(pg_temp.draft('fault') || ' ' || pg_temp.told('fault'), 'draft 0',
  'and leaves no mark and no alert while there is time to try again');
UPDATE public.requests SET created_at = now() - interval '1 day', scheduled_at = now() - interval '1 minute'
WHERE id = (SELECT id FROM cm WHERE name = 'fault');
SELECT private.publish_scheduled_requests();
SELECT is(pg_temp.draft('fault') || ' ' || pg_temp.told('fault'), 'draft ERR_INTERNAL 1',
  'once the time has come the customer is told, with nothing about the database');
DROP TRIGGER requests_test_26_fault ON public.requests;

-- Refused drafts are tried again until their time, and a run takes 500. A new one goes before them.
UPDATE public.remote_config SET value = 'true'
WHERE key = 'customer_verification_required' AND country_code IS NULL;
UPDATE public.profiles SET customer_verification = 'unverified'
WHERE user_id = 'af222222-2222-4222-8222-aaaaaaaaaaaa';
SET LOCAL ROLE authenticated;
INSERT INTO cm VALUES ('new', public.create_request(
  'key-cm-create-new-000001', 'personal_assistance', 'Water the plants on Saturday',
  'Home, Yaba', 'standard', false, NULL, NULL, 6.5095, 3.3711, NULL, NULL, NULL, NULL,
  now() + interval '30 minutes'));
RESET ROLE;
SELECT set_config('request.jwt.claims', '', true);
INSERT INTO public.requests
SELECT (jsonb_populate_record(r, jsonb_build_object(
          'id', gen_random_uuid(), 'customer_id', 'af222222-2222-4222-8222-aaaaaaaaaaaa',
          'scheduled_at', now() + interval '10 minutes', 'schedule_failed_at', now(),
          'schedule_failed_reason', 'ERR_VERIFICATION_REQUIRED'))).*
FROM public.requests r, generate_series(1, 500)
WHERE r.id = (SELECT id FROM cm WHERE name = 'new');
SELECT is(private.publish_scheduled_requests(), 1, 'a full run of refused drafts');
SELECT is(pg_temp.draft('new'), 'published', 'does not hold back one that is new');

-- One session cannot edit a draft while the sweep is trying it, so the lock is asserted on the text.
SELECT ok(pg_get_functiondef('private.publish_scheduled_requests()'::regprocedure)
            ~ 'FOR UPDATE OF r SKIP LOCKED',
  'the sweep holds each draft while it tries it, so the mark never lands on a newer version');

SELECT * FROM finish();
ROLLBACK;
