-- M3 (20261222130200): people going are told when a meet-up is called off, whoever calls it off.
--
-- What has to hold: staff taking a meet-up down tells everyone going, with a link that opens it, and
-- does not tell the host twice; the people going still see it, marked cancelled, without the
-- description or the host's name, and nobody else sees it at all; no later report, whatever becomes of
-- it, puts back what staff took down; and asking for an account to be deleted calls off the meet-ups
-- that person was still to host, once.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(41);

INSERT INTO auth.users (id, phone) VALUES
  ('e1611111-1111-4111-8111-151151151151', '2348000015101'),   -- host, taken down by staff
  ('e1622222-2222-4222-8222-151151151151', '2348000015102'),   -- host, deletes their account
  ('e1633333-3333-4333-8333-151151151151', '2348000015103'),   -- goes
  ('e1644444-4444-4444-8444-151151151151', '2348000015104'),   -- goes
  ('e1655555-5555-4555-8555-151151151151', '2348000015105'),   -- does not go
  ('e1666666-6666-4666-8666-151151151151', '2348000015106');   -- support
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e16%-151151151151';
UPDATE public.profiles SET display_name = 'Ada Okafor' WHERE user_id = 'e1611111-1111-4111-8111-151151151151';
UPDATE public.profiles SET display_name = 'Bola Ade' WHERE user_id = 'e1622222-2222-4222-8222-151151151151';
UPDATE public.profiles SET display_name = 'Chidi Eze' WHERE user_id = 'e1633333-3333-4333-8333-151151151151';
UPDATE public.profiles SET display_name = 'Dayo Cole' WHERE user_id = 'e1644444-4444-4444-8444-151151151151';
INSERT INTO public.admin_users (user_id, roles, country_scope)
VALUES ('e1666666-6666-4666-8666-151151151151', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]);

CREATE TEMP TABLE mv (name text PRIMARY KEY, val text);
GRANT ALL ON mv TO authenticated;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT val::uuid FROM mv WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.act(p_user text, p_aal text DEFAULT 'aal1') RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal, 'amr', jsonb_build_array(
      jsonb_build_object('method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
  SELECT NULL::void;
$fn$;
-- What each person was told about meet-ups being called off: "name of the meet-up=link opens it".
CREATE FUNCTION pg_temp.told(p_user text) RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg(mv.name || '=' || (n.deep_link IS NOT DISTINCT FROM '/meet/' || mv.val)::text, ',' ORDER BY mv.name, n.id)
  FROM public.notifications n JOIN mv ON mv.val = n.params ->> 'meetup_id'
  WHERE n.user_id = p_user::uuid AND n.title_key = 'notification.meetup.cancelled.title'
    AND n.body_key = 'notification.meetup.cancelled.body';
$fn$;

INSERT INTO mv SELECT n, gen_random_uuid()::text
FROM unnest(ARRAY['takedown', 'stopped', 'over', 'ahead', 'today', 'done', 'off']) n;
INSERT INTO public.meetups (id, host_id, country_code, title, description, topic, venue_name, venue_point,
                            starts_at, ends_at, capacity, status, cancelled_at)
SELECT pg_temp.v(x.name), x.host::uuid, 'NG', x.title, 'Meet me by the gate.', 'social', 'Freedom Park, Lagos',
       extensions.ST_SetSRID(extensions.ST_MakePoint(3.39, 6.44), 4326)::extensions.geography,
       now() + x.starts, now() + x.starts + interval '2 hours', 10, x.status::public.meetup_status,
       CASE WHEN x.status = 'cancelled' THEN now() END
FROM (VALUES
  ('takedown', 'e1611111-1111-4111-8111-151151151151', 'Rooftop party', interval '1 day',   'published'),
  ('stopped',  'e1611111-1111-4111-8111-151151151151', 'Boat trip',     interval '1 day',   'cancelled'),
  ('over',     'e1611111-1111-4111-8111-151151151151', 'Last week',     interval '-7 days', 'published'),
  ('ahead',    'e1622222-2222-4222-8222-151151151151', 'Quiz night',    interval '3 days',  'published'),
  ('today',    'e1622222-2222-4222-8222-151151151151', 'Beach day',     interval '-1 hour', 'published'),
  ('done',     'e1622222-2222-4222-8222-151151151151', 'Old meet-up',   interval '-9 days', 'published'),
  ('off',      'e1622222-2222-4222-8222-151151151151', 'Called off',    interval '2 days',  'cancelled')
) x (name, host, title, starts, status);
INSERT INTO public.meetup_attendees (meetup_id, user_id)
SELECT mv.val::uuid, u::uuid FROM mv, unnest(ARRAY['e1633333-3333-4333-8333-151151151151',
                                                   'e1644444-4444-4444-8444-151151151151']) u;
INSERT INTO public.moderation_cases (id, subject_kind, subject_id, author_id, action)
SELECT ('e160000' || g || '-0000-4000-8000-151151151151')::uuid, 'meetup', pg_temp.v(n)::text,
       'e1611111-1111-4111-8111-151151151151', 'hold'
FROM (VALUES (1, 'takedown'), (2, 'stopped'), (3, 'over')) x (g, n);

-- ---------------------------------------------------------------------------
-- Staff take a meet-up down.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e1666666-6666-4666-8666-151151151151', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(public.decide_moderation_case('key-151-takedown-00001', 'e1600001-0000-4000-8000-151151151151', true)::text,
  'upheld', 'support upholds the case on the rooftop party');
RESET ROLE;
SELECT is((SELECT status || ':' || moderation_status || ':' || (cancelled_at IS NOT NULL)::text FROM public.meetups
           WHERE id = pg_temp.v('takedown')), 'cancelled:rejected:true', 'it comes down');
SELECT is(pg_temp.told('e1633333-3333-4333-8333-151151151151'), 'takedown=true',
  'one person going is told, with a link to it');
SELECT is(pg_temp.told('e1644444-4444-4444-8444-151151151151'), 'takedown=true', 'and so is the other');
SELECT is((SELECT count(*)::int FROM public.notifications WHERE user_id = 'e1633333-3333-4333-8333-151151151151'
             AND params::text LIKE '%Rooftop%'), 0, 'the notice does not say which on a lock screen');
SELECT is((SELECT array_agg(body_key) FROM public.notifications WHERE user_id = 'e1611111-1111-4111-8111-151151151151'),
  ARRAY['notification.moderation.upheld'], 'the host hears once, as the author of what came down');

SELECT pg_temp.act('e1633333-3333-4333-8333-151151151151');
SET LOCAL ROLE authenticated;
SELECT is((SELECT row(m.title, m.status, m.is_attending, m.venue_name)::text
           FROM public.get_meetup(pg_temp.v('takedown')) m),
  '("Rooftop party",cancelled,t,"Freedom Park, Lagos")', 'the link opens it for somebody going, marked cancelled');
SELECT is((SELECT row(m.description, m.host_first_name)::text FROM public.get_meetup(pg_temp.v('takedown')) m),
  '(,)', 'without what staff took down, or who wrote it');
SELECT is((SELECT m.status::text FROM public.my_meetups() m WHERE m.id = pg_temp.v('takedown')), 'cancelled',
  'it stays in their own list');
SELECT is((SELECT array_agg(a.first_name ORDER BY a.first_name) FROM public.meetup_attendees(pg_temp.v('takedown')) a),
  ARRAY['Chidi', 'Dayo'], 'and the people going no longer include the host');
SELECT is((SELECT count(*)::int FROM public.list_meetups() m WHERE m.id = pg_temp.v('takedown')), 0,
  'it is off the public list');
SELECT throws_ok(format($$SELECT public.join_meetup('key-151-rejoin-0000001', %L)$$, pg_temp.v('takedown')),
  'P0001', 'ERR_MEETUP_CLOSED', 'and nobody joins it');
RESET ROLE;
SELECT pg_temp.act('e1655555-5555-4555-8555-151151151151');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT * FROM public.get_meetup(%L)$$, pg_temp.v('takedown')),
  'P0001', 'ERR_MEETUP_NOT_FOUND', 'somebody not going cannot open it');
RESET ROLE;
SELECT pg_temp.act('e1611111-1111-4111-8111-151151151151');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT * FROM public.get_meetup(%L)$$, pg_temp.v('takedown')),
  'P0001', 'ERR_MEETUP_NOT_FOUND', 'nor can its host');
RESET ROLE;
SELECT pg_temp.act('e1644444-4444-4444-8444-151151151151');
SET LOCAL ROLE authenticated;
SELECT ok(public.leave_meetup(pg_temp.v('takedown')), 'somebody going can still take it off their list');
SELECT throws_ok(format($$SELECT * FROM public.get_meetup(%L)$$, pg_temp.v('takedown')),
  'P0001', 'ERR_MEETUP_NOT_FOUND', 'and then it is gone for them too');
RESET ROLE;

-- Nobody is told what they know, or what no longer matters.
SELECT pg_temp.act('e1666666-6666-4666-8666-151151151151', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(public.decide_moderation_case('key-151-stopped-000001', 'e1600002-0000-4000-8000-151151151151', true)::text,
  'upheld', 'support upholds a case on one its host had already called off');
SELECT is(public.decide_moderation_case('key-151-over-000000001', 'e1600003-0000-4000-8000-151151151151', true)::text,
  'upheld', 'and on one that is over');
RESET ROLE;
SELECT is((SELECT array_agg(status || ':' || moderation_status) FROM public.meetups
           WHERE id IN (pg_temp.v('stopped'), pg_temp.v('over'))),
  ARRAY['cancelled:rejected', 'cancelled:rejected'], 'both are down');
SELECT is(pg_temp.told('e1633333-3333-4333-8333-151151151151'), 'takedown=true', 'and nobody going is told again');
SELECT pg_temp.act('e1633333-3333-4333-8333-151151151151');
SET LOCAL ROLE authenticated;
SELECT is((SELECT row(m.status, m.description, m.host_first_name)::text FROM public.get_meetup(pg_temp.v('stopped')) m),
  '(cancelled,,)', 'the text staff took down is gone from the one already called off');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Somebody going still opens one staff took down, so they can still report it.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e1633333-3333-4333-8333-151151151151');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('again', public.report_meetup('key-151-again-00000001', pg_temp.v('takedown'), 'other',
  'He is still asking us to come.', false) ->> 'report_id');
RESET ROLE;
SELECT is((SELECT r.status || ':' || (r.case_id = 'e1600001-0000-4000-8000-151151151151')::text || ':' || (r.evidence ->> 'title')
           FROM public.reports r WHERE r.id = pg_temp.v('again')), 'open:true:Rooftop party',
  'the report is filed on the case that took it down');
SELECT is((SELECT string_agg(c.status::text, ',') FROM public.moderation_cases c WHERE c.subject_id = pg_temp.v('takedown')::text),
  'upheld', 'and opens no new one');
SELECT is((SELECT c.labels FROM public.moderation_cases c WHERE c.id = 'e1600001-0000-4000-8000-151151151151'), '[]'::jsonb,
  'nor adds to what was decided');
SELECT pg_temp.act('e1666666-6666-4666-8666-151151151151', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is((SELECT (q ->> 'meetup_title') || ':' || (q ->> 'meetup_status') || ':' || (q ->> 'reports_on_case')
           FROM public.user_report_queue() q WHERE q ->> 'report_id' = pg_temp.v('again')::text), 'Rooftop party:cancelled:1',
  'support finds it in the queue');
SELECT is(public.resolve_user_report('key-151-again-00000002', pg_temp.v('again'), 'dismissed', 'Already down.') ->> 'status', 'dismissed',
  'and dismisses it');
RESET ROLE;
SELECT is((SELECT status || ':' || moderation_status FROM public.meetups WHERE id = pg_temp.v('takedown')), 'cancelled:rejected',
  'the meet-up stays down');
SELECT pg_temp.act('e1633333-3333-4333-8333-151151151151');
SET LOCAL ROLE authenticated;
SELECT is((SELECT row(m.description, m.host_first_name)::text FROM public.get_meetup(pg_temp.v('takedown')) m),
  '(,)', 'and what it said stays off the page');
RESET ROLE;
SELECT pg_temp.act('e1611111-1111-4111-8111-151151151151');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_meetups() m WHERE m.id = pg_temp.v('takedown')), 0, 'and out of its host''s own list');
RESET ROLE;
-- A case that was open all along, decided the other way, puts nothing back either.
INSERT INTO public.moderation_cases (id, subject_kind, subject_id, author_id, action)
VALUES ('e1600004-0000-4000-8000-151151151151', 'meetup', pg_temp.v('stopped')::text, 'e1611111-1111-4111-8111-151151151151', 'hold');
SELECT pg_temp.act('e1666666-6666-4666-8666-151151151151', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(public.decide_moderation_case('key-151-stopped-000002', 'e1600004-0000-4000-8000-151151151151', false)::text,
  'overturned', 'a second case on one that is down is overturned');
RESET ROLE;
SELECT is((SELECT status || ':' || moderation_status FROM public.meetups WHERE id = pg_temp.v('stopped')), 'cancelled:rejected',
  'and it stays down');

-- ---------------------------------------------------------------------------
-- A host asks for their account to be deleted.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e1622222-2222-4222-8222-151151151151');
SET LOCAL ROLE authenticated;
SELECT ok(public.request_account_deletion('key-151-delete-0000001') > now(), 'Bola asks for deletion');
RESET ROLE;
SELECT is((SELECT string_agg(mv.name || ':' || m.status, ',' ORDER BY mv.name) FROM public.meetups m JOIN mv ON mv.val = m.id::text
           WHERE m.host_id = 'e1622222-2222-4222-8222-151151151151'),
  'ahead:cancelled,done:published,off:cancelled,today:cancelled',
  'the ones still to come, and the one going on now, are called off');
SELECT is(pg_temp.told('e1633333-3333-4333-8333-151151151151'), 'ahead=true,takedown=true,today=true',
  'and everyone going is told, with a link');
SELECT is((SELECT count(*)::int FROM private.outbox WHERE event_type = 'meetup.cancelled'
             AND aggregate_id IN (pg_temp.v('ahead')::text, pg_temp.v('today')::text)), 2, 'as when a host cancels');
SELECT pg_temp.act('e1633333-3333-4333-8333-151151151151');
SET LOCAL ROLE authenticated;
SELECT is((SELECT row(m.status, m.host_first_name)::text FROM public.get_meetup(pg_temp.v('ahead')) m),
  '(cancelled,Bola)', 'the link opens it, called off by its host');
RESET ROLE;

-- Signed in again inside the grace period: a new meet-up, a second request, and a change of mind.
SELECT pg_temp.act('e1622222-2222-4222-8222-151151151151');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('late', public.create_meetup('key-151-late-000000001', 'One more', '', 'social', 'Freedom Park',
  6.44, 3.39, now() + interval '2 days', now() + interval '2 days 1 hour', 10)::text);
RESET ROLE;
INSERT INTO public.meetup_attendees (meetup_id, user_id) VALUES (pg_temp.v('late'), 'e1633333-3333-4333-8333-151151151151');
SELECT pg_temp.act('e1622222-2222-4222-8222-151151151151');
SET LOCAL ROLE authenticated;
SELECT is(public.request_account_deletion('key-151-delete-0000001'), public.request_account_deletion('key-151-delete-0000002'),
  'asking again gives the same date');
RESET ROLE;
SELECT is((SELECT status::text FROM public.meetups WHERE id = pg_temp.v('late')), 'cancelled',
  'and calls off what was made since');
SELECT is(pg_temp.told('e1633333-3333-4333-8333-151151151151'), 'ahead=true,late=true,takedown=true,today=true',
  'telling people once about each');
SELECT pg_temp.act('e1622222-2222-4222-8222-151151151151');
SET LOCAL ROLE authenticated;
SELECT ok(public.cancel_account_deletion('key-151-keep-000000001'), 'Bola keeps the account');
RESET ROLE;
SELECT is((SELECT status::text FROM public.meetups WHERE id = pg_temp.v('ahead')), 'cancelled',
  'a meet-up people were told is off stays off');

SELECT * FROM finish();
ROLLBACK;
