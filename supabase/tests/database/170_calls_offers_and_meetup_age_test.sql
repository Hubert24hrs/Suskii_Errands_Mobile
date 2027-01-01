-- The fixes of 20261222150000: a notification switch can be saved, a call rings the moment it
-- starts, a provider's own offers name the errand they are for, and once Meet is open whoever hosts
-- or joins a meet-up has given a date of birth.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(68);

INSERT INTO auth.users (id, phone) VALUES
  ('e7011111-1111-4111-8111-170170170170', '2348000017001'),   -- customer
  ('e7022222-2222-4222-8222-170170170170', '2348000017002'),   -- provider whose offer is taken
  ('e7033333-3333-4333-8333-170170170170', '2348000017003'),   -- provider whose offer is not
  ('e7044444-4444-4444-8444-170170170170', '2348000017004'),   -- nobody's provider, hosts a meet-up
  ('e7055555-5555-4555-8555-170170170170', '2348000017005');   -- joins one
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified',
                           provider_verification = 'verified'
WHERE user_id::text LIKE 'e70%-170170170170';
INSERT INTO public.provider_profiles (user_id) VALUES
  ('e7022222-2222-4222-8222-170170170170'), ('e7033333-3333-4333-8333-170170170170');

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

-- ---------------------------------------------------------------------------
-- The switches, sent exactly as the apps send them.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.save_switch(p_user text, p_channel text, p_category text, p_enabled boolean,
                                    p_start time DEFAULT NULL, p_end time DEFAULT NULL)
RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.notification_preferences AS np
    (user_id, channel, category, enabled, quiet_start, quiet_end)
  VALUES (p_user::uuid, p_channel, p_category, p_enabled, p_start, p_end)
  ON CONFLICT (user_id, channel, category) DO UPDATE
  SET user_id = excluded.user_id, channel = excluded.channel, category = excluded.category,
      enabled = excluded.enabled, quiet_start = excluded.quiet_start, quiet_end = excluded.quiet_end;
$fn$;
CREATE FUNCTION pg_temp.switch(p_user text) RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg(channel || '/' || category || '=' || enabled
                    || coalesce(' ' || quiet_start || '-' || quiet_end, ''), ', '
                    ORDER BY channel, category)
  FROM public.notification_preferences WHERE user_id = p_user::uuid;
$fn$;

SELECT pg_temp.act('e7011111-1111-4111-8111-170170170170');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT pg_temp.save_switch('e7011111-1111-4111-8111-170170170170', 'push', 'marketing', false)$$,
  'a switch is saved the first time');
SELECT lives_ok($$SELECT pg_temp.save_switch('e7011111-1111-4111-8111-170170170170', 'push', 'marketing', true)$$,
  'and saved again when it is changed back');
SELECT lives_ok($$SELECT pg_temp.save_switch('e7011111-1111-4111-8111-170170170170', 'push', 'transactional', true, '22:00', '07:00')$$,
  'quiet hours are saved as a pair');
SELECT is(pg_temp.switch('e7011111-1111-4111-8111-170170170170'),
  'push/marketing=true, push/transactional=true 22:00:00-07:00:00', 'what was saved is what is there');
SELECT throws_ok($$SELECT pg_temp.save_switch('e7022222-2222-4222-8222-170170170170', 'push', 'marketing', false)$$,
  '42501', NULL, 'nobody saves a switch for somebody else');
SELECT throws_ok($$UPDATE public.notification_preferences SET user_id = 'e7022222-2222-4222-8222-170170170170'$$,
  '42501', NULL, 'nor hands their own over');
RESET ROLE;
SELECT is(pg_temp.switch('e7022222-2222-4222-8222-170170170170'), NULL, 'the other person has none');

-- ---------------------------------------------------------------------------
-- A provider's offers name the errand.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e7011111-1111-4111-8111-170170170170');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('suit', public.create_request(
  'key-170-create-req-000001', 'personal_assistance', 'Collect my suit from the tailor',
  'Tailor, 12 Adeniran Street, Surulere', 'standard', false, NULL, NULL, 6.496912, 3.348134));
INSERT INTO ids VALUES ('cake', public.create_request(
  'key-170-create-req-000002', 'personal_assistance', 'Pick up a birthday cake',
  'Bakery, Yaba', 'urgent', false, NULL, NULL, 6.509512, 3.371134));
SELECT public.publish_request(pg_temp.id('suit'), 'key-170-publish-000000001');
SELECT public.publish_request(pg_temp.id('cake'), 'key-170-publish-000000002');
SELECT is((SELECT count(*)::int FROM public.my_offer_requests()), 0,
  'somebody who made no offer has no rows, also for their own errands');
RESET ROLE;

SELECT pg_temp.act('e7022222-2222-4222-8222-170170170170');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('taken', public.create_offer('key-170-offer-p-00000001', pg_temp.id('suit'), 500000, NULL));
RESET ROLE;
SELECT pg_temp.act('e7033333-3333-4333-8333-170170170170');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('open-1', public.create_offer('key-170-offer-q-00000001', pg_temp.id('suit'), 520000, NULL));
RESET ROLE;
UPDATE public.offer_threads SET created_at = now() - interval '1 hour';
SELECT pg_temp.act('e7033333-3333-4333-8333-170170170170');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('open-2', public.create_offer('key-170-offer-q-00000002', pg_temp.id('cake'), 300000, NULL));

SELECT is((SELECT string_agg(description, ' | ') FROM public.my_offer_requests()),
  'Pick up a birthday cake | Collect my suit from the tailor', 'each offer names its errand, newest first');
SELECT is((SELECT string_agg(request_id::text, ',') FROM public.my_offer_requests()),
  pg_temp.id('cake')::text || ',' || pg_temp.id('suit')::text, 'one row for each, and no other');
SELECT ok((SELECT bool_and(EXISTS (SELECT 1 FROM public.offer_threads t
                                   WHERE t.id = m.thread_id AND t.request_id = m.request_id))
           FROM public.my_offer_requests() m), 'the thread is the one the app already lists');
SELECT is((SELECT category_key || ' ' || urgency || ' ' || request_status || ' ' || currency
           FROM public.my_offer_requests() WHERE request_id = pg_temp.id('cake')),
  'personal_assistance urgent offers_received NGN', 'with what the card in the feed said, and where it stands');
SELECT is((SELECT pickup_approx_lat || ',' || pickup_approx_lng
           FROM public.my_offer_requests() WHERE request_id = pg_temp.id('suit')), '6.5,3.35',
  'the place is the feed''s rounded one, never the door');
SELECT ok((SELECT NOT has_destination AND item_float_minor IS NULL AND scheduled_at IS NULL
           FROM public.my_offer_requests() WHERE request_id = pg_temp.id('suit')),
  'and nothing is made up where the errand has none');
SELECT is((SELECT count(*)::int FROM public.requests), 0,
  'the errand itself stays closed: an offer opens no address');
SELECT ok(NOT EXISTS (SELECT 1 FROM public.my_offer_requests() m WHERE m::text ~ 'Adeniran|Bakery'),
  'and no address is in the answer');
RESET ROLE;

-- Chosen for the other one: what the errand said, and where it stands now, are for the provider who
-- was chosen. To the other it is the service they offered on, and closed.
SELECT pg_temp.act('e7011111-1111-4111-8111-170170170170');
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-170-accept-c-0000001', pg_temp.id('taken'));
RESET ROLE;
SELECT is(private.mark_paid_held(pg_temp.id('suit')), 'assigned'::public.job_status, 'the errand is paid for');
SELECT pg_temp.act('e7033333-3333-4333-8333-170170170170');
SET LOCAL ROLE authenticated;
SELECT is((SELECT category_key || ', ' || request_status || ', ' || coalesce(description, 'no words') || ', '
                  || coalesce(pickup_approx_lat::text, 'no place')
           FROM public.my_offer_requests() WHERE request_id = pg_temp.id('suit')),
  'personal_assistance, closed, no words, no place', 'an offer that was not chosen says the service, and closed');
RESET ROLE;
SELECT pg_temp.act('e7022222-2222-4222-8222-170170170170');
SET LOCAL ROLE authenticated;
SELECT is((SELECT description || ' ' || request_status FROM public.my_offer_requests()
           WHERE request_id = pg_temp.id('suit')), 'Collect my suit from the tailor assigned',
  'the provider who was chosen goes on reading it');
RESET ROLE;

-- What staff took down, and somebody who was blocked.
UPDATE public.requests SET moderation_status = 'rejected' WHERE id = pg_temp.id('cake');
SELECT pg_temp.act('e7033333-3333-4333-8333-170170170170');
SET LOCAL ROLE authenticated;
SELECT is((SELECT coalesce(description, 'nothing') FROM public.my_offer_requests()
           WHERE request_id = pg_temp.id('cake')), 'nothing', 'words staff took down are not shown here either');
RESET ROLE;
SELECT pg_temp.act('e7011111-1111-4111-8111-170170170170');
SET LOCAL ROLE authenticated;
SELECT public.block_user('e7033333-3333-4333-8333-170170170170', 'key-170-block-c-00000001');
RESET ROLE;
SELECT pg_temp.act('e7033333-3333-4333-8333-170170170170');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_offer_requests()), 0, 'a customer who blocked them is gone from the list');
RESET ROLE;
INSERT INTO public.blocks (blocker_id, blocked_id)
VALUES ('e7011111-1111-4111-8111-170170170170', 'e7022222-2222-4222-8222-170170170170');
SELECT pg_temp.act('e7022222-2222-4222-8222-170170170170');
SET LOCAL ROLE authenticated;
SELECT is((SELECT string_agg(request_status::text, ',') FROM public.my_offer_requests()), 'assigned',
  'the provider who was chosen first still sees the errand they have to do');
RESET ROLE;
DELETE FROM public.blocks WHERE blocked_id = 'e7022222-2222-4222-8222-170170170170';
SELECT ok(NOT has_function_privilege('anon', 'public.my_offer_requests()', 'EXECUTE'), 'a visitor cannot ask');

-- ---------------------------------------------------------------------------
-- A call rings the moment it starts.
-- ---------------------------------------------------------------------------
SELECT is((SELECT value FROM public.remote_config
           WHERE key = 'call_ring_timeout_seconds' AND country_code IS NULL), '60'::jsonb,
  'the server waits as long as the caller''s app does');
CREATE TEMP TABLE started (worker text);
CREATE OR REPLACE FUNCTION private.invoke_edge_worker(p_function text) RETURNS bigint
LANGUAGE sql SECURITY DEFINER AS $fn$
  INSERT INTO pg_temp.started VALUES (p_function);
  SELECT 1::bigint;
$fn$;

SELECT pg_temp.act('e7011111-1111-4111-8111-170170170170');
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'call', call_id FROM public.start_call('key-170-call-c-000000001', pg_temp.id('suit'));
SELECT is((SELECT is_caller FROM public.start_call('key-170-call-c-000000001', pg_temp.id('suit'))), true,
  'the same key answers the same call');
RESET ROLE;
SELECT is((SELECT string_agg(worker, ',') FROM started), 'notifications-worker',
  'the alert is sent at once, once, and does not wait for the minute');
SELECT is((SELECT o.payload ->> 'alert' FROM private.outbox o
           WHERE o.event_type = 'notification.created' AND o.payload ->> 'kind' = 'call_incoming'
             AND o.aggregate_id = 'e7022222-2222-4222-8222-170170170170'), 'job',
  'and it rings on the phone of the person being called');
SELECT pg_temp.act('e7022222-2222-4222-8222-170170170170');
SET LOCAL ROLE authenticated;
SELECT is((SELECT is_caller FROM public.start_call('key-170-call-p-000000001', pg_temp.id('suit'))), false,
  'opening the alert hands them that call');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM started), 1, 'which rings nobody else');
UPDATE public.calls SET started_at = now() - interval '50 seconds' WHERE id = pg_temp.id('call');
SELECT is(private.expire_calls(), 0, 'after fifty seconds it still rings');
UPDATE public.calls SET started_at = now() - interval '61 seconds' WHERE id = pg_temp.id('call');
SELECT is(private.expire_calls(), 1, 'after a minute it is a missed call');

-- A second paid errand, with the other provider.
UPDATE public.requests SET moderation_status = 'approved' WHERE id = pg_temp.id('cake');
SELECT pg_temp.act('e7011111-1111-4111-8111-170170170170');
SET LOCAL ROLE authenticated;
SELECT public.unblock_user('e7033333-3333-4333-8333-170170170170');
SELECT public.accept_offer('key-170-accept-c-0000002', pg_temp.id('open-2'));
RESET ROLE;
SELECT is(private.mark_paid_held(pg_temp.id('cake')), 'assigned'::public.job_status, 'a second errand is paid for');

-- The customer rings both, and blocks one of them while it rings.
CREATE FUNCTION pg_temp.missed(p_job text) RETURNS text LANGUAGE sql AS $fn$
  SELECT (SELECT string_agg(c.status::text, ',' ORDER BY c.started_at, c.id) FROM public.calls c
          WHERE c.request_id = pg_temp.id(p_job))
         || '; in the chat ' || (SELECT count(*) FROM public.messages m
              JOIN public.conversations v ON v.id = m.conversation_id
              WHERE v.request_id = pg_temp.id(p_job) AND m.type = 'system')
         || '; told ' || (SELECT count(*) FROM public.notifications n
              WHERE n.kind = 'call_missed' AND n.params ->> 'request_id' = pg_temp.id(p_job)::text);
$fn$;
SELECT is(pg_temp.missed('suit'), 'missed; in the chat 1; told 1', 'the first missed call is in the chat');
SELECT pg_temp.act('e7011111-1111-4111-8111-170170170170');
SET LOCAL ROLE authenticated;
SELECT public.start_call('key-170-call-c-000000002', pg_temp.id('suit'));
SELECT public.start_call('key-170-call-c-000000003', pg_temp.id('cake'));
SELECT public.block_user('e7022222-2222-4222-8222-170170170170', 'harassment');
SELECT throws_ok(format('SELECT public.start_call(%L, %L)', 'key-170-call-c-000000004', pg_temp.id('suit')),
  'P0001', 'ERR_BLOCKED', 'whoever blocked cannot ring either');
RESET ROLE;
SELECT pg_temp.act('e7022222-2222-4222-8222-170170170170');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.start_call(%L, %L)', 'key-170-call-p-000000002', pg_temp.id('suit')),
  'P0001', 'ERR_BLOCKED', 'somebody who was blocked cannot ring');
RESET ROLE;
UPDATE public.calls SET started_at = now() - interval '61 seconds' WHERE status = 'ringing';
SELECT is(private.expire_calls(), 2, 'both calls end');
SELECT is(pg_temp.missed('suit'), 'missed,missed; in the chat 1; told 1', 'the blocked one in silence');
SELECT is(pg_temp.missed('cake'), 'missed; in the chat 1; told 1', 'the other as ever');

-- One missed call that cannot be written down keeps nobody else's phone ringing.
CREATE FUNCTION pg_temp.no_room() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN
  RAISE EXCEPTION 'ERR_RATE_LIMITED' USING ERRCODE = 'P0001';
END $fn$;
CREATE TRIGGER no_room BEFORE INSERT ON public.messages FOR EACH ROW EXECUTE FUNCTION pg_temp.no_room();
SELECT pg_temp.act('e7033333-3333-4333-8333-170170170170');
SET LOCAL ROLE authenticated;
SELECT public.start_call('key-170-call-q-000000001', pg_temp.id('cake'));
RESET ROLE;
UPDATE public.calls SET started_at = now() - interval '61 seconds' WHERE status = 'ringing';
SELECT is(private.expire_calls(), 1, 'a call whose message is refused ends all the same');
DROP TRIGGER no_room ON public.messages;

-- An alert is sent, or tried again, only while the phone rings.
CREATE FUNCTION pg_temp.alert(p_call uuid) RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce(o.last_error, 'waits') FROM private.outbox o
  WHERE o.event_type = 'notification.created' AND o.payload ->> 'kind' = 'call_incoming'
    AND o.payload -> 'params' ->> 'call_id' = p_call::text;
$fn$;
SELECT pg_temp.act('e7033333-3333-4333-8333-170170170170');
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'call-back', call_id FROM public.start_call('key-170-call-q-000000002', pg_temp.id('cake'));
RESET ROLE;
SELECT private.expire_stale_notification_events();
SELECT is(pg_temp.alert(pg_temp.id('call-back')), 'waits', 'while it rings its alert still goes');
SELECT pg_temp.act('e7033333-3333-4333-8333-170170170170');
SET LOCAL ROLE authenticated;
SELECT public.end_call('key-170-end-q-0000000001', pg_temp.id('call-back'));
RESET ROLE;
SELECT private.expire_stale_notification_events();
SELECT is(pg_temp.alert(pg_temp.id('call-back')), 'ERR_NOTIFICATION_STALE', 'once the caller has hung up it does not');

-- An alert that was not sent while the phone rang is not sent after.
UPDATE private.outbox o SET created_at = now() - interval '61 seconds', dispatched_at = NULL, last_error = NULL
WHERE o.event_type = 'notification.created';
SELECT private.expire_stale_notification_events();
SELECT is((SELECT string_agg(DISTINCT (o.payload ->> 'kind' = 'call_incoming')::text || ' ' || coalesce(o.last_error, 'waits'), ', ')
           FROM private.outbox o WHERE o.event_type = 'notification.created'),
  'false waits, true ERR_NOTIFICATION_STALE', 'the alert of a call given up is dropped, and no other');
SELECT pg_temp.act('e7011111-1111-4111-8111-170170170170');
SET LOCAL ROLE authenticated;
SELECT public.unblock_user('e7022222-2222-4222-8222-170170170170');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The customer's map starts with where the provider was last seen.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.seen(p_user uuid, p_job uuid) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE v text;
BEGIN
  PERFORM pg_temp.act(p_user::text);
  SET LOCAL ROLE authenticated;
  SELECT string_agg(round(lat::numeric, 4) || ',' || round(lng::numeric, 4) || ' ' || seconds_ago, ' | ')
  INTO v FROM public.job_live_position(p_job);
  RESET ROLE;
  RETURN v;
END $fn$;
-- The last one is of somebody else at the same business. In the first minutes of a month the older
-- ones are last month's, which has no partition in a new database.
CREATE TABLE public.location_samples_backdated PARTITION OF public.location_samples DEFAULT;
INSERT INTO public.location_samples (request_id, provider_id, pos, recorded_at)
SELECT pg_temp.id('suit'), s.sender::uuid,
       extensions.ST_SetSRID(extensions.ST_MakePoint(s.lng, s.lat), 4326)::extensions.geography,
       now() - make_interval(secs => s.ago)
FROM (VALUES ('e7022222-2222-4222-8222-170170170170', 6.5001, 3.3501, 300),
             ('e7022222-2222-4222-8222-170170170170', 6.4985, 3.3490, 90),
             ('e7033333-3333-4333-8333-170170170170', 6.7000, 3.4000, 30)) AS s (sender, lat, lng, ago);

SELECT is(pg_temp.seen('e7011111-1111-4111-8111-170170170170', pg_temp.id('suit')), NULL,
  'before the provider sets off there is no position to see');
UPDATE public.requests SET status = 'en_route' WHERE id = pg_temp.id('suit');
UPDATE public.jobs SET en_route_at = now() - interval '60 seconds' WHERE request_id = pg_temp.id('suit');
SELECT is(pg_temp.seen('e7011111-1111-4111-8111-170170170170', pg_temp.id('suit')), NULL,
  'nor afterwards one from before, when they were somewhere else');
UPDATE public.jobs SET en_route_at = now() - interval '120 seconds' WHERE request_id = pg_temp.id('suit');
SELECT is(pg_temp.seen('e7011111-1111-4111-8111-170170170170', pg_temp.id('suit')), '6.4985,3.3490 90',
  'on the way: the last place alone, and how old it is');
SELECT is(pg_temp.seen('e7022222-2222-4222-8222-170170170170', pg_temp.id('suit')), '6.4985,3.3490 90',
  'the provider sees what the customer sees');
SELECT throws_ok(format('SELECT pg_temp.seen(%L, %L)', 'e7033333-3333-4333-8333-170170170170',
  pg_temp.id('suit')), 'P0001', 'ERR_JOB_NOT_FOUND', 'the provider who was not chosen sees nothing');
SELECT is(pg_temp.seen('e7011111-1111-4111-8111-170170170170', pg_temp.id('cake')), NULL,
  'an errand nobody is on has no position');
SELECT pg_temp.act('e7011111-1111-4111-8111-170170170170');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.location_samples), 0, 'and the trail stays closed while the job runs');
RESET ROLE;
UPDATE public.requests SET status = 'in_progress' WHERE id = pg_temp.id('suit');
SELECT is(pg_temp.seen('e7011111-1111-4111-8111-170170170170', pg_temp.id('suit')), '6.4985,3.3490 90',
  'at work it is still there');
UPDATE public.requests SET status = 'completed_by_provider' WHERE id = pg_temp.id('suit');
SELECT is(pg_temp.seen('e7011111-1111-4111-8111-170170170170', pg_temp.id('suit')), NULL,
  'once the work is done nobody watches them any more');
SELECT ok(NOT has_function_privilege('anon', 'public.job_live_position(uuid)', 'EXECUTE'), 'a visitor cannot ask');

-- A business that sent somebody: the map follows the one who was sent, and only theirs is filed.
UPDATE public.requests SET status = 'en_route' WHERE id = pg_temp.id('suit');
UPDATE public.jobs SET worker_id = 'e7033333-3333-4333-8333-170170170170' WHERE request_id = pg_temp.id('suit');
SELECT is(pg_temp.seen('e7011111-1111-4111-8111-170170170170', pg_temp.id('suit')), '6.7000,3.4000 30',
  'the map shows the person who was sent');
CREATE FUNCTION pg_temp.filed() RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce(string_agg(i.name || ' ' || left(s.provider_id::text, 4), ', ' ORDER BY s.id), 'none')
  FROM public.location_samples s JOIN ids i ON i.id = s.request_id WHERE s.recorded_at = now();
$fn$;
SELECT pg_temp.act('e7022222-2222-4222-8222-170170170170');
SET LOCAL ROLE authenticated;
SELECT public.heartbeat(6.6100, 3.3600);
RESET ROLE;
SELECT is(pg_temp.filed(), 'none', 'the business itself leaves no trail on that job');
SELECT pg_temp.act('e7033333-3333-4333-8333-170170170170');
SET LOCAL ROLE authenticated;
SELECT public.heartbeat(6.5300, 3.3700);
RESET ROLE;
SELECT is(pg_temp.filed(), 'suit e703', 'the one who was sent does, on the job they set off for');
UPDATE public.jobs SET worker_id = NULL WHERE request_id = pg_temp.id('suit');
SELECT pg_temp.act('e7033333-3333-4333-8333-170170170170');
SET LOCAL ROLE authenticated;
SELECT public.heartbeat(6.5500, 3.3900);
RESET ROLE;
SELECT is(pg_temp.filed(), 'suit e703', 'a paid job they have not begun says nothing about where they are');

-- ---------------------------------------------------------------------------
-- A date of birth before a meet-up, once Meet is open.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.host(p_key text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT public.create_meetup(p_key, 'Chess in the park', 'Bring a board.', 'social', 'Freedom Park, Lagos',
    6.44, 3.39, now() + interval '2 days', now() + interval '2 days 2 hours', 10);
$fn$;
UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.v5';
SELECT pg_temp.act('e7044444-4444-4444-8444-170170170170');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$INSERT INTO ids VALUES ('chess', pg_temp.host('key-170-host-0000000001'))$$,
  'while Meet is closed nobody can give a date, so none is asked for');
RESET ROLE;

UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id) SELECT id FROM auth.users WHERE id::text LIKE 'e70%-170170170170';
SELECT pg_temp.act('e7044444-4444-4444-8444-170170170170');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_state() ->> 'v5', 'true', 'Meet is open for them');
SELECT throws_ok($$SELECT pg_temp.host('key-170-host-0000000002')$$, 'P0001', 'ERR_MEET_ELIGIBILITY_REQUIRED',
  'the next one asks for a date of birth');
SELECT is((SELECT count(*)::int FROM public.list_meetups()), 1, 'looking at meet-ups asks for nothing');
RESET ROLE;
SELECT pg_temp.act('e7055555-5555-4555-8555-170170170170');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.join_meetup('key-170-join-0000000001', pg_temp.id('chess'))$$,
  'P0001', 'ERR_MEET_ELIGIBILITY_REQUIRED', 'and so does joining one');
SELECT is(public.meet_check_in('key-170-checkin-00000001', '1995-02-02', 1) ->> 'status', 'eligible',
  'they give it');
SELECT is(public.join_meetup('key-170-join-0000000001', pg_temp.id('chess')), 1,
  'and the same tap, tried again, puts them on the list');
RESET ROLE;

-- Under 18: refused as before, and asked again only when it may be tried again.
SELECT pg_temp.act('e7044444-4444-4444-8444-170170170170');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_check_in('key-170-checkin-00000002', (now() - interval '15 years')::date, 1) ->> 'status',
  'refused', 'an under-18 date is refused');
SELECT throws_ok($$SELECT pg_temp.host('key-170-host-0000000003')$$, 'P0001', 'ERR_MEET_UNAVAILABLE',
  'and hosts no meet-up');
RESET ROLE;
UPDATE public.meet_eligibility SET attested_at = now() - interval '31 days'
WHERE user_id = 'e7044444-4444-4444-8444-170170170170';
SELECT pg_temp.act('e7044444-4444-4444-8444-170170170170');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pg_temp.host('key-170-host-0000000004')$$, 'P0001', 'ERR_MEET_ELIGIBILITY_REQUIRED',
  'a month later the date is asked for again');
RESET ROLE;
UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.v5';
SELECT pg_temp.act('e7044444-4444-4444-8444-170170170170');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pg_temp.host('key-170-host-0000000005')$$, 'P0001', 'ERR_MEET_UNAVAILABLE',
  'the wait being over opens nothing by itself while no date can be given');
RESET ROLE;
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;

-- A check-in that staff withdrew is not a missing one.
UPDATE public.meet_eligibility SET status = 'revoked', birth_date = NULL WHERE user_id = 'e7055555-5555-4555-8555-170170170170';
SELECT pg_temp.act('e7055555-5555-4555-8555-170170170170');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pg_temp.host('key-170-host-0000000006')$$, 'P0001', 'ERR_MEET_UNAVAILABLE',
  'a withdrawn check-in keeps somebody out, and a new date does not help');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
