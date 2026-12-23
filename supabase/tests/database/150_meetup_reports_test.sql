-- M2 (20261222130100): a meet-up can be reported and its host blocked, and staff see and decide
-- every report about an errand or a meet-up.
--
-- What has to hold: anybody who can see a meet-up may report it, going or not, Meet member or not,
-- and nobody else learns it exists; the host never learns of a report, by a case, a report row or a
-- dismissal; a report and its case are one piece of work, settled together from either side and
-- counted once; a report about a child fails the safety alarm at once, until somebody takes it, and
-- again when they leave it; and staff act only in their countries and never on themselves.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(100);

INSERT INTO auth.users (id, phone) VALUES
  ('e1511111-1111-4111-8111-150150150150', '2348000015001'),   -- host, with a Meet name
  ('e1522222-2222-4222-8222-150150150150', '2348000015002'),   -- host, not in Meet
  ('e1533333-3333-4333-8333-150150150150', '2348000015003'),   -- goes, then reports and blocks
  ('e1544444-4444-4444-8444-150150150150', '2348000015004'),   -- reports without blocking
  ('e1555555-5555-4555-8555-150150150150', '254700015005'),    -- another country
  ('e1561111-1111-4111-8111-150150150150', '2348000015011'),   -- support, NG
  ('e1562222-2222-4222-8222-150150150150', '2348000015012'),   -- support, KE
  ('e1563333-3333-4333-8333-150150150150', '2348000015013'),   -- super admin
  ('e1564444-4444-4444-8444-150150150150', '2348000015014'),   -- country admin NG, hosts one too
  ('e1565555-5555-4555-8555-150150150150', '2348000015015');   -- meet moderator, NG
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e15%-150150150150';
UPDATE public.profiles SET country_code = 'KE' WHERE user_id = 'e1555555-5555-4555-8555-150150150150';
UPDATE public.profiles SET display_name = 'Ada Okafor' WHERE user_id = 'e1511111-1111-4111-8111-150150150150';
UPDATE public.profiles SET display_name = 'Bola Ade' WHERE user_id = 'e1522222-2222-4222-8222-150150150150';
UPDATE public.profiles SET display_name = 'Chidi Eze' WHERE user_id = 'e1533333-3333-4333-8333-150150150150';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e1561111-1111-4111-8111-150150150150', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('e1562222-2222-4222-8222-150150150150', ARRAY['support_agent']::public.admin_role[], ARRAY['KE']::char(2)[]),
  ('e1563333-3333-4333-8333-150150150150', ARRAY['super_admin']::public.admin_role[], NULL),
  ('e1564444-4444-4444-8444-150150150150', ARRAY['country_admin']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('e1565555-5555-4555-8555-150150150150', ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG']::char(2)[]);
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
VALUES ('e1511111-1111-4111-8111-150150150150', 'eligible', '1995-02-02', 1);
INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash,
                                  area_point, area_set_at, area_city_code, last_active_on)
SELECT 'e1511111-1111-4111-8111-150150150150', 'NG', 'Adanna', 'woman', c.cell,
       extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(c.cell), 4326)::extensions.geography,
       now() - interval '1 day', 'lagos',
       private.meet_local_today('e1511111-1111-4111-8111-150150150150')
FROM (SELECT extensions.ST_GeoHash(
        extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5) AS cell) AS c;

CREATE TEMP TABLE mv (name text PRIMARY KEY, val text);
GRANT ALL ON mv TO authenticated;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT val FROM mv WHERE name = p_name;
$fn$;
-- Acts as `p_who`, the last letters of the ids above: h, i, g, r, k (people), s, t, u, c, m (staff).
CREATE FUNCTION pg_temp.act(p_who text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims', jsonb_build_object(
    'sub', CASE p_who
             WHEN 'h' THEN 'e1511111-1111-4111-8111-150150150150'
             WHEN 'i' THEN 'e1522222-2222-4222-8222-150150150150'
             WHEN 'g' THEN 'e1533333-3333-4333-8333-150150150150'
             WHEN 'r' THEN 'e1544444-4444-4444-8444-150150150150'
             WHEN 'k' THEN 'e1555555-5555-4555-8555-150150150150'
             WHEN 's' THEN 'e1561111-1111-4111-8111-150150150150'
             WHEN 't' THEN 'e1562222-2222-4222-8222-150150150150'
             WHEN 'u' THEN 'e1563333-3333-4333-8333-150150150150'
             WHEN 'c' THEN 'e1564444-4444-4444-8444-150150150150'
             WHEN 'm' THEN 'e1565555-5555-4555-8555-150150150150' END,
    'role', 'authenticated', 'aal', CASE WHEN p_who IN ('s', 't', 'u', 'c', 'm') THEN 'aal2' ELSE 'aal1' END,
    'amr', jsonb_build_array(jsonb_build_object('method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.meetup(p_n integer, p_title text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT public.create_meetup('key-150-create-' || lpad(p_n::text, 8, '0'), p_title, 'Bring a friend.',
    'social', 'Freedom Park, Lagos', 6.44, 3.39, now() + interval '2 days',
    now() + interval '2 days 2 hours', 10);
$fn$;

SELECT pg_temp.act('h');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('m1', pg_temp.meetup(1, 'Rooftop party')), ('m2', pg_temp.meetup(2, 'Beach day')),
                      ('m3', pg_temp.meetup(3, 'Quiz night'));
RESET ROLE;
SELECT pg_temp.act('i');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('m4', pg_temp.meetup(4, 'Chess in the park')), ('m5', pg_temp.meetup(5, 'Book swap')),
                      ('m6', pg_temp.meetup(6, 'Morning run'));
RESET ROLE;
SELECT pg_temp.act('c');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('m7', pg_temp.meetup(7, 'Staff picnic'));
RESET ROLE;
INSERT INTO public.meetup_attendees (meetup_id, user_id)
SELECT val::uuid, 'e1533333-3333-4333-8333-150150150150' FROM mv WHERE name IN ('m1', 'm2', 'm4');

-- ---------------------------------------------------------------------------
-- Who may report, and what is refused.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('g');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.report_meetup('key-150-bad-reason-01', %L, 'rude')$$, pg_temp.v('m1')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a reason is one of the known ones');
SELECT throws_ok(format($$SELECT public.report_meetup('key-150-bad-block-001', %L, 'spam', NULL, NULL)$$, pg_temp.v('m1')),
  '22023', 'ERR_INVALID_ARGUMENT', 'blocking is a yes or a no');
SELECT throws_ok(format($$SELECT public.report_meetup('key-150-bad-long-0001', %L, 'spam', repeat('x', 2001))$$, pg_temp.v('m1')),
  '22023', 'ERR_INVALID_ARGUMENT', 'and the details are at most 2,000 characters');
SELECT throws_ok($$SELECT public.report_meetup('key-150-unknown-00001', gen_random_uuid(), 'spam')$$,
  'P0001', 'ERR_MEETUP_NOT_FOUND', 'a meet-up nobody made is not found');
RESET ROLE;
SELECT pg_temp.act('k');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.report_meetup('key-150-kenya-0000001', %L, 'spam')$$, pg_temp.v('m1')),
  'P0001', 'ERR_MEETUP_NOT_FOUND', 'nor one in another country');
RESET ROLE;
SELECT pg_temp.act('h');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.report_meetup('key-150-own-000000001', %L, 'spam')$$, pg_temp.v('m1')),
  '22023', 'ERR_INVALID_ARGUMENT', 'nobody reports their own');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.reports), 0, 'none of that filed anything');

-- ---------------------------------------------------------------------------
-- A report with a block, from somebody who is going and is not in Meet.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('g');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_meetups()), 3, 'Chidi is going to three meet-ups');
INSERT INTO mv VALUES ('r1', public.report_meetup('key-150-report-m1-001', pg_temp.v('m1')::uuid,
  'scam_or_money_request', '  Asked for a deposit.  ')::text);
SELECT is((SELECT val::jsonb - 'report_id' FROM mv WHERE name = 'r1'), '{"blocked": true}'::jsonb,
  'the answer is a report id, and that the host is blocked');
SELECT is(public.report_meetup('key-150-report-m1-001', pg_temp.v('m1')::uuid, 'scam_or_money_request',
    'Asked for a deposit.')::text, pg_temp.v('r1'),
  'a retry gets the same answer, although the block has hidden the meet-up');
SELECT throws_ok(format($$SELECT public.report_meetup('key-150-report-m1-002', %L, 'spam')$$, pg_temp.v('m1')),
  'P0001', 'ERR_MEETUP_NOT_FOUND', 'and a new report finds nothing');
SELECT is((SELECT array_agg(id::text) FROM public.my_meetups()), ARRAY[pg_temp.v('m4')],
  'both of that host''s meet-ups left their list, the other host''s stayed');
SELECT is((SELECT count(*)::int FROM public.list_meetups() l WHERE l.id::text IN (pg_temp.v('m1'), pg_temp.v('m2'))), 0,
  'and the public one');
SELECT is((SELECT count(*)::int FROM public.reports), 0,
  'the report is not theirs to read back: the row holds the host''s account id');
SELECT is((SELECT count(*)::int FROM public.moderation_cases), 0, 'nor the case');
SELECT is((SELECT count(*)::int FROM public.blocks), 0,
  'nor the block, which is made as a Meet block because the host is a Meet member');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.meetup_attendees WHERE user_id = 'e1533333-3333-4333-8333-150150150150'), 1,
  'their places at the blocked host''s meet-ups are given up');
SELECT is((SELECT source || ':' || reason_code FROM public.blocks
           WHERE blocker_id = 'e1533333-3333-4333-8333-150150150150'), 'meet:meetup_report', 'the block row');
SELECT is((SELECT kind || ':' || status || ':' || reason_code || ':' || details FROM public.reports),
  'meetup:open:scam_or_money_request:Asked for a deposit.', 'the report is open, with their words');
SELECT is((SELECT (r.subject_user_id = m.host_id)::text || ':' || c.subject_kind || ':' || c.source || ':' || c.status
           FROM public.reports r JOIN public.meetups m ON m.id = r.meetup_id
           JOIN public.moderation_cases c ON c.id = r.case_id AND c.subject_id = m.id::text AND c.author_id = m.host_id),
  'true:meetup:report:open', 'about the host, on a new case for the meet-up');
SELECT is((SELECT count(*)::int FROM public.notifications WHERE user_id = 'e1511111-1111-4111-8111-150150150150'), 0,
  'the host is told nothing');
SELECT is((SELECT status::text FROM public.meetups WHERE id = pg_temp.v('m1')::uuid), 'published',
  'and the meet-up stands until a person decides');

-- A host with no Meet profile is blocked as an errand block is, which its blocker can see and undo.
SELECT pg_temp.act('g');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('r2', public.report_meetup('key-150-report-m5-001', pg_temp.v('m5')::uuid, 'spam')::text);
SELECT is((SELECT array_agg(blocked_id::text) FROM public.blocks), ARRAY['e1522222-2222-4222-8222-150150150150'],
  'an errand block, theirs to undo');
SELECT ok(public.unblock_user('e1522222-2222-4222-8222-150150150150'), 'with the usual function');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- A second person reports the same meet-up, without blocking: one case, two reports.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('r');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('r3', public.report_meetup('key-150-report-m1-r01', pg_temp.v('m1')::uuid, 'offline_safety',
  NULL, false)::text);
SELECT is((SELECT val::jsonb -> 'blocked' FROM mv WHERE name = 'r3'), 'false'::jsonb, 'not blocked');
SELECT is((SELECT count(*)::int FROM public.get_meetup(pg_temp.v('m1')::uuid)), 1, 'so they still see it');
RESET ROLE;
SELECT is((SELECT count(DISTINCT case_id)::int || ':' || count(*)::int FROM public.reports
           WHERE meetup_id = pg_temp.v('m1')::uuid), '1:2', 'both reports are on one case');
SELECT is((SELECT jsonb_agg(l ->> 'reason_code') FROM public.moderation_cases c, jsonb_array_elements(c.labels) l
           WHERE c.subject_id = pg_temp.v('m1')), '["scam_or_money_request", "offline_safety"]'::jsonb,
  'which carries both reasons');

-- Somebody who went may report it after it ended.
INSERT INTO public.meetup_attendees (meetup_id, user_id)
VALUES (pg_temp.v('m6')::uuid, 'e1544444-4444-4444-8444-150150150150');
UPDATE public.meetups SET starts_at = now() - interval '3 hours', ends_at = now() - interval '1 hour'
WHERE id = pg_temp.v('m6')::uuid;
SELECT pg_temp.act('r');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('r4', public.report_meetup('key-150-report-m6-001', pg_temp.v('m6')::uuid, 'harassment',
  'He followed me home.', false)::text);
SELECT ok(pg_temp.v('r4') IS NOT NULL, 'a meet-up that is over can still be reported');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- An errand report, from the function the apps already have.
-- ---------------------------------------------------------------------------
INSERT INTO public.requests (id, customer_id, country_code, category_id, description, pickup_label, currency)
VALUES ('e150aaaa-0000-4000-8000-150150150150', 'e1544444-4444-4444-8444-150150150150', 'NG',
        (SELECT id FROM public.service_categories WHERE active ORDER BY sort_order LIMIT 1),
        'Collect my shoes from the cobbler', 'Yaba', 'NGN');
SELECT pg_temp.act('r');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('r5', public.report_user('key-150-report-er-001', 'harassment',
  'e1522222-2222-4222-8222-150150150150', 'e150aaaa-0000-4000-8000-150150150150', 'Shouted at me.')::text);
SELECT is((SELECT array_agg(id::text) FROM public.reports), ARRAY[pg_temp.v('r5')],
  'the reporter still reads an errand report back, and only that one');
SELECT throws_ok($$SELECT resolution_note FROM public.reports$$, '42501', NULL, 'but not what staff write on it');
SELECT throws_ok($$SELECT case_id, resolved_by FROM public.reports$$, '42501', NULL, 'nor who decided it');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- What staff see.
-- ---------------------------------------------------------------------------
UPDATE public.reports SET created_at = now() - interval '1 minute'
WHERE id::text = pg_temp.v('r1')::jsonb ->> 'report_id';
SELECT pg_temp.act('r');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.user_report_queue()$$, '42501', 'ERR_PERMISSION_DENIED', 'a member of the public has no queue');
SELECT throws_ok(format($$SELECT public.resolve_user_report('key-150-res-public-01', %L, 'dismissed')$$, pg_temp.v('r5')),
  '42501', 'ERR_PERMISSION_DENIED', 'decides nothing');
SELECT throws_ok($$SELECT public.moderation_case_detail(gen_random_uuid())$$, '42501', 'ERR_PERMISSION_DENIED', 'and opens no case');
RESET ROLE;
SELECT pg_temp.act('m');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.user_report_queue()$$, '42501', 'ERR_PERMISSION_DENIED', 'nor does a meet moderator');
RESET ROLE;
SELECT pg_temp.act('t');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.user_report_queue()), 0, 'Kenya''s support sees none of Nigeria''s');
SELECT throws_ok(format($$SELECT public.resolve_user_report('key-150-res-kenya-001', %L, 'dismissed')$$, pg_temp.v('r5')),
  'P0001', 'ERR_REPORT_NOT_FOUND', 'and decides none');
SELECT throws_ok($$SELECT public.moderation_case_detail(gen_random_uuid())$$,
  'P0001', 'ERR_MODERATION_CASE_NOT_FOUND', 'a case that is not there is not found');
RESET ROLE;
INSERT INTO mv SELECT 'case1', c.id::text FROM public.moderation_cases c WHERE c.subject_id = pg_temp.v('m1');
SELECT pg_temp.act('t');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.moderation_case_detail(%L)$$, pg_temp.v('case1')),
  'P0001', 'ERR_MODERATION_CASE_NOT_FOUND', 'and neither is one of another country');
RESET ROLE;

SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.user_report_queue()), 5, 'Nigeria''s support sees all five reports');
SELECT is((SELECT count(*)::int FROM public.moderation_queue()), 0,
  'and the content queue does not show the three meet-ups again');
SELECT is((SELECT q - 'created_at' - 'due_at' - 'report_id' - 'case_id' - 'meetup_starts_at'
           FROM public.user_report_queue() q WHERE q ->> 'report_id' = pg_temp.v('r1')::jsonb ->> 'report_id'),
  jsonb_build_object('kind', 'meetup', 'status', 'open', 'reason_code', 'scam_or_money_request',
    'details', 'Asked for a deposit.', 'child_safety', false, 'overdue', false, 'reports_on_case', 2,
    'taken_by', NULL, 'taken_by_first_name', NULL, 'taken_at', NULL, 'escalated_at', NULL,
    'held_subject', false,
    'reporter_user_id', 'e1533333-3333-4333-8333-150150150150', 'reporter_first_name', 'Chidi',
    'reporter_country_code', 'NG',
    'subject_user_id', 'e1511111-1111-4111-8111-150150150150', 'subject_first_name', 'Adanna',
    'subject_country_code', 'NG',
    'request_id', NULL, 'request_text', NULL, 'request_status', NULL,
    'meetup_id', pg_temp.v('m1'), 'meetup_title', 'Rooftop party', 'meetup_status', 'published'),
  'a meet-up report says what it is about, with the host named as the meet-up names them');
SELECT is((SELECT (q ->> 'kind') || '|' || (q ->> 'subject_first_name') || '|' || (q ->> 'request_text') || '|'
                  || (q ->> 'reports_on_case') || '|' || (q -> 'case_id')::text
           FROM public.user_report_queue() q WHERE q ->> 'report_id' = pg_temp.v('r5')),
  'errand|Bola|Collect my shoes from the cobbler|1|null', 'and an errand report the errand');
SELECT is((SELECT count(DISTINCT coalesce(q ->> 'case_id', q ->> 'report_id'))::int FROM public.user_report_queue() q), 4,
  'four pieces of work');
RESET ROLE;
SELECT is(private.user_reports_waiting('NG'), 4, 'which is the number the overview is to show');
SELECT is(private.user_reports_waiting('KE'), 0, 'in the country they belong to');
SELECT is((SELECT count(*)::int FROM audit.log WHERE action = 'report.queue.read'
             AND actor_id = 'e1561111-1111-4111-8111-150150150150'), 4, 'every look at the queue is on the record');

SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('detail', public.moderation_case_detail(pg_temp.v('case1')::uuid)::text);
SELECT is((SELECT d #>> '{content,title}' || '|' || (d #>> '{content,description}') || '|' || (d #>> '{content,host_first_name}')
                  || '|' || jsonb_array_length(d -> 'reports') || '|'
                  || (SELECT string_agg(r ->> 'details', ', ') FROM jsonb_array_elements(d -> 'reports') r)
                  || '|' || (d ->> 'author_country_code')
           FROM (SELECT val::jsonb AS d FROM mv WHERE name = 'detail') x),
  'Rooftop party|Bring a friend.|Adanna|2|Asked for a deposit.|NG',
  'the case opens with the meet-up, both reports and its host''s country');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM audit.log WHERE action = 'moderation.case.read' AND target_id = pg_temp.v('case1')), 1,
  'and opening it is on the record');

-- ---------------------------------------------------------------------------
-- One piece of work, from the report's side: taken, then upheld.
-- ---------------------------------------------------------------------------
INSERT INTO mv SELECT 'r1id', pg_temp.v('r1')::jsonb ->> 'report_id' UNION ALL SELECT 'r3id', pg_temp.v('r3')::jsonb ->> 'report_id'
  UNION ALL SELECT 'r2id', pg_temp.v('r2')::jsonb ->> 'report_id' UNION ALL SELECT 'r4id', pg_temp.v('r4')::jsonb ->> 'report_id';
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.resolve_user_report('key-150-res-bad-00001', %L, 'warned')$$, pg_temp.v('r1id')),
  '22023', 'ERR_INVALID_ARGUMENT', 'the outcomes are four');
SELECT is(public.resolve_user_report('key-150-take-r1-00001', pg_temp.v('r1id')::uuid, 'reviewing', NULL),
  jsonb_build_object('report_id', pg_temp.v('r1id'), 'status', 'reviewing'), 'support takes it');
SELECT is(public.resolve_user_report('key-150-take-r1-00001', pg_temp.v('r1id')::uuid, 'reviewing', NULL) ->> 'status',
  'reviewing', 'a retry is the same');
SELECT throws_ok(format($$SELECT public.resolve_user_report('key-150-take-r3-00001', %L, 'reviewing')$$, pg_temp.v('r3id')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'and the other report on the case is taken with it');
SELECT is(public.resolve_user_report('key-150-act-r1-000001', pg_temp.v('r1id')::uuid, 'actioned', 'Deposit scam.') ->> 'status',
  'actioned', 'then upholds it');
RESET ROLE;
SELECT is((SELECT status || ':' || moderation_status FROM public.meetups WHERE id = pg_temp.v('m1')::uuid),
  'cancelled:rejected', 'the meet-up comes down');
SELECT is((SELECT status || ':' || (reviewer_id = 'e1561111-1111-4111-8111-150150150150')::text
           FROM public.moderation_cases WHERE id = pg_temp.v('case1')::uuid), 'upheld:true', 'the case is upheld');
SELECT is((SELECT string_agg(DISTINCT r.status || ':' || (r.resolved_by IS NOT NULL)::text || ':' || (r.resolved_at IS NOT NULL)::text
                             || ':' || r.resolution_note, ',')
           FROM public.reports r WHERE r.case_id = pg_temp.v('case1')::uuid), 'actioned:true:true:Deposit scam.',
  'and both reports are closed with the note');
SELECT is((SELECT body_key || ':' || (params ->> 'rule_keys') FROM public.notifications
           WHERE user_id = 'e1511111-1111-4111-8111-150150150150' AND body_key LIKE 'notification.moderation.%'),
  'notification.moderation.upheld:[]', 'the host hears that it came down, and nothing about a report');
SELECT is((SELECT count(*)::int FROM audit.log WHERE action IN ('report.resolve', 'moderation.decide')
             AND target_id IN (pg_temp.v('r1id'), pg_temp.v('case1'))), 3, 'taken, resolved and decided are all recorded');
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.resolve_user_report('key-150-act-r1-000002', %L, 'dismissed')$$, pg_temp.v('r1id')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'a closed report stays closed');

-- Dismissed: the case is overturned, the meet-up stands, and the host never hears that there was one.
SELECT is(public.resolve_user_report('key-150-dis-r2-000001', pg_temp.v('r2id')::uuid, 'dismissed', NULL) ->> 'status',
  'dismissed', 'support dismisses the report on the book swap');
RESET ROLE;
SELECT is((SELECT m.status || ':' || m.moderation_status || ':' || c.status FROM public.meetups m
           JOIN public.moderation_cases c ON c.subject_id = m.id::text WHERE m.id = pg_temp.v('m5')::uuid),
  'published:approved:overturned', 'the case is overturned and the meet-up stands');
SELECT is((SELECT count(*)::int FROM public.notifications WHERE user_id = 'e1522222-2222-4222-8222-150150150150'), 0,
  'and its host is told nothing');

-- ---------------------------------------------------------------------------
-- The other side: the case is decided, and its report goes with it.
-- ---------------------------------------------------------------------------
INSERT INTO mv SELECT 'case4', r.case_id::text FROM public.reports r WHERE r.id = pg_temp.v('r4id')::uuid;
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is(public.decide_moderation_case('key-150-case4-0000001', pg_temp.v('case4')::uuid, true)::text, 'upheld',
  'support upholds the case about the meet-up that is over');
RESET ROLE;
SELECT is((SELECT status || ':' || (resolved_by = 'e1561111-1111-4111-8111-150150150150')::text
           FROM public.reports WHERE id = pg_temp.v('r4id')::uuid), 'actioned:true', 'its report is closed too');
SELECT is(private.user_reports_waiting('NG'), 1, 'one errand report is left to count');

-- An errand report has no case; closing it closes only itself.
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_user_report('key-150-act-r5-000001', pg_temp.v('r5')::uuid, 'actioned', NULL) ->> 'status', 'actioned',
  'an errand report is closed on its own');
SELECT is((SELECT count(*)::int FROM public.user_report_queue()), 0, 'and the queue is empty');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- A child at risk pages at once, until somebody takes it, and again when they leave it.
-- ---------------------------------------------------------------------------
SELECT is(public.get_safety_alarm() ->> 'status', 'ok', 'nothing about a child so far, nothing on the alarm');
SELECT pg_temp.act('r');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('c1', public.report_meetup('key-150-child-m4-0001', pg_temp.v('m4')::uuid, 'child_safety',
  'He is inviting pupils.', false) ->> 'report_id');
RESET ROLE;
SELECT is((SELECT a ->> 'status' || ':' || (a ->> 'child_safety_reports_open') || ':' || (a ->> 'child_safety_cases_late')
           FROM public.get_safety_alarm() a), 'fail:1:0', 'a child-safety report about a meet-up fails the alarm at once');
SELECT pg_temp.act('g');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('c2', public.report_meetup('key-150-spam-m4-00001', pg_temp.v('m4')::uuid, 'spam', NULL, false)
  ->> 'report_id');
RESET ROLE;
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(DISTINCT (q ->> 'child_safety') || ':' || (q ->> 'reports_on_case')) FROM public.user_report_queue() q),
  ARRAY['true:2'], 'a second report on the same meet-up is as urgent as the first');
SELECT is(public.resolve_user_report('key-150-take-c2-00001', pg_temp.v('c2')::uuid, 'reviewing', NULL) ->> 'status', 'reviewing',
  'the spam report is taken');
RESET ROLE;
SELECT is(public.get_safety_alarm() ->> 'status', 'fail', 'which does not take the one about a child');
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_user_report('key-150-take-c1-00001', pg_temp.v('c1')::uuid, 'reviewing', NULL) ->> 'status', 'reviewing',
  'that is taken by itself');
RESET ROLE;
SELECT is(public.get_safety_alarm() ->> 'status', 'ok', 'and clears the alarm');
UPDATE public.reports SET created_at = now() - interval '3 hours' WHERE case_id IS NOT NULL AND status = 'reviewing';
UPDATE public.moderation_cases SET created_at = now() - interval '3 hours' WHERE status = 'open';
SELECT is((SELECT a ->> 'status' || ':' || (a ->> 'child_safety_reports_open') || ':' || (a ->> 'child_safety_reports_late')
                  || ':' || (a ->> 'child_safety_cases_late') FROM public.get_safety_alarm() a), 'fail:0:1:0',
  'left for more than two hours it fails again, the report and its case counted once');
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT ok(bool_and((q ->> 'overdue')::boolean), 'and the queue calls it overdue') FROM public.user_report_queue() q;
SELECT is(public.resolve_user_report('key-150-act-c1-000001', pg_temp.v('c1')::uuid, 'actioned', NULL) ->> 'status', 'actioned',
  'closing it');
RESET ROLE;
SELECT is((SELECT concat_ws(':', a ->> 'status', a ->> 'child_safety_reports_open', a ->> 'child_safety_reports_late',
                            a ->> 'meet_child_safety_open') FROM public.get_safety_alarm() a), 'fail:0:0:1',
  'clears it here, and hands the host to Meet, where it pages until somebody takes it');
SELECT pg_temp.act('m');
SET LOCAL ROLE authenticated;
SELECT is((SELECT public.admin_meet_take_report('key-150-take-host-0001', (q ->> 'report_id')::uuid) ->> 'status'
           FROM public.admin_meet_report_queue('open') q), 'reviewing', 'a Meet moderator does');
RESET ROLE;
SELECT is(public.get_safety_alarm() ->> 'status', 'ok', 'and it stops');

-- The same for an errand report, and for a case nobody has decided.
SELECT pg_temp.act('r');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('c3', public.report_user('key-150-child-er-0001', 'underage', 'e1522222-2222-4222-8222-150150150150',
  'e150aaaa-0000-4000-8000-150150150150', NULL)::text);
RESET ROLE;
SELECT is(public.get_safety_alarm() ->> 'child_safety_reports_open', '1', 'an errand report about a child pages as well');
SELECT pg_temp.act('u');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_user_report('key-150-dis-c3-000001', pg_temp.v('c3')::uuid, 'dismissed', 'She is 30.') ->> 'status', 'dismissed',
  'a super admin closes it');
RESET ROLE;
SELECT is(public.get_safety_alarm() ->> 'status', 'ok', 'and it stops');
INSERT INTO public.moderation_cases (id, subject_kind, subject_id, author_id, action, labels, source, created_at) VALUES
  ('e150cccc-0000-4000-8000-150150150150', 'meet_profile', gen_random_uuid()::text, 'e1511111-1111-4111-8111-150150150150',
   'hold', '[{"category": "underage", "rule_key": "age_text"}]', 'rules', now() - interval '1 hour');
SELECT is(public.get_safety_alarm() ->> 'status', 'ok', 'a held text about age has its two hours');
UPDATE public.moderation_cases SET created_at = now() - interval '121 minutes' WHERE id = 'e150cccc-0000-4000-8000-150150150150';
SELECT is((SELECT a ->> 'status' || ':' || (a ->> 'child_safety_cases_late') FROM public.get_safety_alarm() a), 'fail:1',
  'and then the alarm fails, report or no report');
DELETE FROM public.moderation_cases WHERE id = 'e150cccc-0000-4000-8000-150150150150';

-- ---------------------------------------------------------------------------
-- Never your own: a country admin who hosts a meet-up, and a super admin who reported one.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('u');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('s1', public.report_meetup('key-150-staff-m7-0001', pg_temp.v('m7')::uuid, 'harassment', NULL, false)
  ->> 'report_id');
RESET ROLE;
INSERT INTO mv SELECT 'case7', r.case_id::text FROM public.reports r WHERE r.id = pg_temp.v('s1')::uuid;
SELECT pg_temp.act('c');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.reports WHERE id = pg_temp.v('s1')::uuid)
          + (SELECT count(*)::int FROM public.moderation_cases WHERE id = pg_temp.v('case7')::uuid)
          + (SELECT count(*)::int FROM public.user_report_queue()) + (SELECT count(*)::int FROM public.moderation_queue()), 0,
  'the host finds nothing about the report on their own meet-up, although they are staff');
SELECT throws_ok(format($$SELECT public.moderation_case_detail(%L)$$, pg_temp.v('case7')),
  'P0001', 'ERR_MODERATION_CASE_NOT_FOUND', 'cannot open the case');
SELECT throws_ok(format($$SELECT public.decide_moderation_case('key-150-own-case-0001', %L, false)$$, pg_temp.v('case7')),
  '42501', 'ERR_PERMISSION_DENIED', 'cannot decide it');
SELECT throws_ok(format($$SELECT public.resolve_user_report('key-150-own-rep-00001', %L, 'dismissed')$$, pg_temp.v('s1')),
  'P0001', 'ERR_REPORT_NOT_FOUND', 'and cannot close the report');
RESET ROLE;
SELECT is(private.user_reports_waiting('NG'), 0, 'nor is it in the number they are shown');
SELECT pg_temp.act('u');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.resolve_user_report('key-150-own-rep-00002', %L, 'reviewing')$$, pg_temp.v('s1')),
  '42501', 'ERR_PERMISSION_DENIED', 'the person who reported it does not take their own report');
SELECT throws_ok(format($$SELECT public.decide_moderation_case('key-150-own-case-0002', %L, true)$$, pg_temp.v('case7')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor decide the case it is on');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The host's account is erased: the report stays a meet-up report, and can still be closed.
-- ---------------------------------------------------------------------------
SELECT private.erase_account('e1564444-4444-4444-8444-150150150150');
SELECT is((SELECT kind || ':' || (meetup_id IS NULL)::text || ':' || status FROM public.reports WHERE id = pg_temp.v('s1')::uuid),
  'meetup:true:open', 'the meet-up is gone and the report is not');
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is((SELECT (c ->> 'title') || ':' || (c ->> 'erased') || ':' || (c ? 'host_first_name')::text
           FROM (SELECT public.moderation_case_detail(pg_temp.v('case7')::uuid) -> 'content' AS c) x),
  'Staff picnic:true:false', 'its case opens with what the report kept, without the host''s name');
SELECT is(public.resolve_user_report('key-150-dis-s1-000001', pg_temp.v('s1')::uuid, 'dismissed', NULL) ->> 'status', 'dismissed',
  'and it is closed');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- What the other kinds of case say.
-- ---------------------------------------------------------------------------
INSERT INTO public.conversations (id, request_id)
VALUES ('e150bbbb-0000-4000-8000-150150150150', 'e150aaaa-0000-4000-8000-150150150150')
ON CONFLICT DO NOTHING;
SELECT set_config('request.jwt.claims', '', true);
INSERT INTO public.messages (conversation_id, sender_id, body)
SELECT c.id, 'e1522222-2222-4222-8222-150150150150', 'Call me on 08031234567'
FROM public.conversations c WHERE c.request_id = 'e150aaaa-0000-4000-8000-150150150150';
INSERT INTO public.ratings (id, request_id, rater_id, ratee_id, direction, stars, comment)
VALUES ('e150dddd-0000-4000-8000-150150150150', 'e150aaaa-0000-4000-8000-150150150150',
        'e1544444-4444-4444-8444-150150150150', 'e1522222-2222-4222-8222-150150150150', 'customer_to_provider', 1,
        'Rude. His number is 08031234567');
INSERT INTO public.moderation_cases (subject_kind, subject_id, author_id, action)
VALUES ('request', 'e150aaaa-0000-4000-8000-150150150150', 'e1544444-4444-4444-8444-150150150150', 'hold');
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(c.subject_kind || '=' || coalesce(d.x #>> '{content,description}', d.x #>> '{content,body}',
                              d.x #>> '{content,comment}') || '/' || (d.x #>> '{content,request_id}' = 'e150aaaa-0000-4000-8000-150150150150')::text
                            ORDER BY c.subject_kind)
           FROM public.moderation_queue() c CROSS JOIN LATERAL (SELECT public.moderation_case_detail(c.id) AS x) d),
  ARRAY['message=Call me on 08031234567/true', 'rating=Rude. His number is 08031234567/true',
        'request=Collect my shoes from the cobbler/true'],
  'a held message, rating or request opens with its words and its errand');
RESET ROLE;
INSERT INTO public.moderation_cases (id, subject_kind, subject_id, author_id, action)
VALUES ('e150eeee-0000-4000-8000-150150150150', 'meet_profile', gen_random_uuid()::text, 'e1511111-1111-4111-8111-150150150150', 'hold');
SELECT pg_temp.act('u');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.moderation_case_detail('e150eeee-0000-4000-8000-150150150150')$$,
  'P0001', 'ERR_MODERATION_CASE_NOT_FOUND', 'a Meet case is opened on Meet''s own page, not here');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The daily limit, shared with errand reports.
-- ---------------------------------------------------------------------------
UPDATE public.remote_config SET value = '2' WHERE key = 'limits.reports_per_day';
INSERT INTO public.remote_config (key, country_code, value, client_visible)
SELECT 'limits.reports_per_day', NULL, '2', false
WHERE NOT EXISTS (SELECT 1 FROM public.remote_config WHERE key = 'limits.reports_per_day');
SELECT pg_temp.act('g');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.report_meetup('key-150-limit-0000001', %L, 'spam')$$, pg_temp.v('m5')),
  'P0001', 'ERR_RATE_LIMITED', 'past the day''s limit a report is refused');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
