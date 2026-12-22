-- The rules a decision about an errand or meet-up report keeps (20261222130100). Test 150 has who
-- may report, who sees what, and a report and its case as one piece of work.
--
-- What has to hold: an answer nobody gave decides nothing; and taking a report asks for no fresh code,
-- closing one and deciding a case do, and a report about a child is not dismissed without a word; no
-- report about a child is taken or closed along with another before somebody took it, whichever button
-- they pressed; every report a decision settles is on the record under its own id; a report keeps what
-- it was about, and can stay open for that without paging, until a super admin closes it; staff see who
-- has a report, and since when; what a reporter wrote about a meet-up is read in support's queue and case
-- alone, never in the table; and an errand report takes the same reasons as a meet-up's, so that one
-- about a child cannot be filed as something the alarm does not know.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(95);

INSERT INTO auth.users (id, phone) VALUES
  ('e2111111-1111-4111-8111-156156156156', '2348000015601'),   -- h: host, with a Meet profile
  ('e2122222-2222-4222-8222-156156156156', '2348000015602'),   -- n: host, not in Meet
  ('e2133333-3333-4333-8333-156156156156', '2348000015603'),   -- a: goes, and reports
  ('e2144444-4444-4444-8444-156156156156', '2348000015604'),   -- b: reports
  ('e2155555-5555-4555-8555-156156156156', '2348000015605'),   -- c: reports
  ('e2161111-1111-4111-8111-156156156156', '2348000015611'),   -- s: support
  ('e2162222-2222-4222-8222-156156156156', '2348000015612'),   -- u: super admin
  ('e2163333-3333-4333-8333-156156156156', '2348000015613'),   -- m: Meet moderator
  ('e2164444-4444-4444-8444-156156156156', '2348000015614');   -- q: dispute officer
UPDATE public.profiles p SET country_code = 'NG', display_name = x.name
FROM (VALUES ('e2111111-1111-4111-8111-156156156156', 'Ada Okafor'),
             ('e2122222-2222-4222-8222-156156156156', 'Nneka Obi'),
             ('e2133333-3333-4333-8333-156156156156', 'Bola Ade'),
             ('e2144444-4444-4444-8444-156156156156', 'Chidi Eze'),
             ('e2155555-5555-4555-8555-156156156156', 'Dayo Cole'),
             ('e2161111-1111-4111-8111-156156156156', 'Sade Ojo'),
             ('e2162222-2222-4222-8222-156156156156', 'Uche Bello'),
             ('e2163333-3333-4333-8333-156156156156', 'Musa Idris'),
             ('e2164444-4444-4444-8444-156156156156', 'Quincy Ani')) x (id, name)
WHERE p.user_id = x.id::uuid;
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e2161111-1111-4111-8111-156156156156', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('e2162222-2222-4222-8222-156156156156', ARRAY['super_admin']::public.admin_role[], NULL),
  ('e2163333-3333-4333-8333-156156156156', ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('e2164444-4444-4444-8444-156156156156', ARRAY['dispute_officer']::public.admin_role[], ARRAY['NG']::char(2)[]);

CREATE FUNCTION pg_temp.uid(p_who text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT (CASE p_who WHEN 'h' THEN 'e2111111-1111-4111-8111-156156156156'
                     WHEN 'n' THEN 'e2122222-2222-4222-8222-156156156156'
                     WHEN 'a' THEN 'e2133333-3333-4333-8333-156156156156'
                     WHEN 'b' THEN 'e2144444-4444-4444-8444-156156156156'
                     WHEN 'c' THEN 'e2155555-5555-4555-8555-156156156156'
                     WHEN 's' THEN 'e2161111-1111-4111-8111-156156156156'
                     WHEN 'u' THEN 'e2162222-2222-4222-8222-156156156156'
                     WHEN 'm' THEN 'e2163333-3333-4333-8333-156156156156'
                     WHEN 'q' THEN 'e2164444-4444-4444-8444-156156156156' END)::uuid;
$fn$;
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
VALUES (pg_temp.uid('h'), 'eligible', '1995-02-02', 1);
INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash, area_point,
                                  area_set_at, area_city_code, discoverable)
SELECT pg_temp.uid('h'), 'NG', 'Adanna', 'woman', c.cell,
       extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(c.cell), 4326)::extensions.geography,
       now() - interval '1 day', 'lagos', true
FROM (SELECT extensions.ST_GeoHash(
        extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5) AS cell) AS c;

CREATE TEMP TABLE mv (name text PRIMARY KEY, val text);
CREATE FUNCTION pg_temp.v(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT val FROM mv WHERE name = p_name;
$fn$;
-- What `p_who` gets from one query: its answer as text, or the error with its detail. Staff are
-- signed in with a code, entered just now unless `p_fresh` is false.
CREATE FUNCTION pg_temp.ask(p_who text, p_sql text, p_fresh boolean DEFAULT true) RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_answer text;
  v_detail text;
BEGIN
  PERFORM set_config('request.jwt.claims',
    (jsonb_build_object('sub', pg_temp.uid(p_who), 'role', 'authenticated')
     || CASE WHEN p_who IN ('s', 'u', 'm', 'q') THEN jsonb_build_object('aal', 'aal2',
          'amr', jsonb_build_array(jsonb_build_object('method', 'totp', 'timestamp',
            extract(epoch FROM now() - CASE WHEN p_fresh THEN interval '0' ELSE interval '1 hour' END)::bigint)))
        ELSE '{"aal": "aal1"}' END)::text, true);
  SET LOCAL ROLE authenticated;
  BEGIN
    EXECUTE p_sql INTO v_answer;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
    v_answer := SQLERRM || coalesce(': ' || nullif(v_detail, ''), '');
  END;
  RESET ROLE;
  RETURN v_answer;
END $fn$;
-- A report by `p_who` about meet-up `p_on`, its id kept as `p_name`.
CREATE FUNCTION pg_temp.report(p_name text, p_who text, p_on text, p_reason text, p_details text DEFAULT NULL,
                               p_block boolean DEFAULT false)
RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO mv SELECT p_name, pg_temp.ask(p_who, format(
    'SELECT public.report_meetup(%L, %L, %L, %L, %L) ->> ''report_id''',
    'key-156-report-' || rpad(p_name, 12, '0'), pg_temp.v(p_on), p_reason, p_details, p_block));
$fn$;
-- What becomes of report `p_name` when `p_who` gives `p_outcome`. The keys count up.
CREATE SEQUENCE pg_temp.keys;
CREATE FUNCTION pg_temp.resolve(p_who text, p_name text, p_outcome text, p_note text DEFAULT NULL,
                                p_fresh boolean DEFAULT true)
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.ask(p_who, format('SELECT public.resolve_user_report(%L, %L, %L, %L) ->> ''status''',
    'key-156-resolve-' || lpad(nextval('pg_temp.keys')::text, 8, '0'), pg_temp.v(p_name), p_outcome, p_note),
    p_fresh);
$fn$;
CREATE FUNCTION pg_temp.decide(p_who text, p_case text, p_uphold boolean, p_fresh boolean DEFAULT true)
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.ask(p_who, format('SELECT public.decide_moderation_case(%L, %L, %L)',
    'key-156-decide-' || lpad(nextval('pg_temp.keys')::text, 8, '0'), pg_temp.v(p_case), p_uphold), p_fresh);
$fn$;
CREATE FUNCTION pg_temp.state(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT r.status::text FROM public.reports r WHERE r.id = pg_temp.v(p_name)::uuid;
$fn$;
CREATE FUNCTION pg_temp.meetup(p_name text, p_host text, p_title text) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO mv VALUES (p_name, gen_random_uuid()::text);
  INSERT INTO public.meetups (id, host_id, country_code, title, description, venue_name, venue_point, starts_at,
                              ends_at, capacity)
  VALUES (pg_temp.v(p_name)::uuid, pg_temp.uid(p_host), 'NG', p_title, 'Bring a friend.', 'Freedom Park, Lagos',
          extensions.ST_SetSRID(extensions.ST_MakePoint(3.39, 6.44), 4326)::extensions.geography,
          now() + interval '2 days', now() + interval '2 days 2 hours', 10);
$fn$;
CREATE FUNCTION pg_temp.case_of(p_name text, p_report text) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO mv SELECT p_name, r.case_id::text FROM public.reports r WHERE r.id = pg_temp.v(p_report)::uuid;
$fn$;

-- ---------------------------------------------------------------------------
-- An answer nobody gave is not "it may stay".
-- ---------------------------------------------------------------------------
SELECT pg_temp.meetup('m1', 'n', 'Chess in the park');
SELECT pg_temp.report('r1', 'a', 'm1', 'spam');
SELECT pg_temp.case_of('case1', 'r1');
SELECT is(pg_temp.decide('s', 'case1', NULL), 'ERR_INVALID_ARGUMENT', 'a case is not decided without an answer');
SELECT is(pg_temp.ask('s', $$SELECT public.decide_moderation_case('key-156-no-case-0001', NULL, true)$$),
  'ERR_INVALID_ARGUMENT', 'nor an answer taken without a case');
SELECT is((SELECT c.status || ':' || pg_temp.state('r1') FROM public.moderation_cases c
           WHERE c.id = pg_temp.v('case1')::uuid), 'open:open', 'the case and its report are still open');
SELECT is(pg_temp.decide('s', 'case1', false), 'overturned', 'and the real answer is still theirs to give');
SELECT is(pg_temp.state('r1'), 'dismissed', 'which closes the report');

-- ---------------------------------------------------------------------------
-- A fresh code for every decision, and none for taking a report.
-- ---------------------------------------------------------------------------
SELECT pg_temp.meetup('m2', 'n', 'Book swap');
SELECT pg_temp.report('r2', 'a', 'm2', 'harassment');
SELECT pg_temp.case_of('case2', 'r2');
SELECT is(pg_temp.resolve('s', 'r2', 'reviewing', NULL, false), 'reviewing', 'taking a report asks for no new code');
SELECT is(pg_temp.resolve('s', 'r2', 'actioned', NULL, false), 'ERR_REAUTH_REQUIRED', 'upholding it does');
SELECT is(pg_temp.resolve('s', 'r2', 'dismissed', NULL, false), 'ERR_REAUTH_REQUIRED', 'and dismissing it');
SELECT is(pg_temp.decide('s', 'case2', true, false), 'ERR_REAUTH_REQUIRED', 'and deciding its case');
SELECT is(pg_temp.resolve('a', 'r2', 'actioned', NULL, false), 'ERR_PERMISSION_DENIED',
  'somebody who is not staff is refused before any code is asked for');
SELECT is(pg_temp.state('r2'), 'reviewing', 'none of which decided anything');
SELECT is(pg_temp.resolve('s', 'r2', 'dismissed'), 'dismissed', 'with a fresh code it is');

-- What was read before a child-safety report was put aside is worth a sentence.
SELECT pg_temp.meetup('m3', 'n', 'Quiz night');
SELECT pg_temp.report('r3', 'a', 'm3', 'underage');
SELECT is(pg_temp.resolve('s', 'r3', 'dismissed'), 'ERR_INVALID_ARGUMENT: note',
  'a report about a child is not dismissed without a word');
SELECT is(pg_temp.resolve('s', 'r3', 'dismissed', '   '), 'ERR_INVALID_ARGUMENT: note', 'nor with an empty one');
SELECT is(pg_temp.state('r3'), 'open', 'and stays open');
SELECT is(pg_temp.resolve('s', 'r3', 'dismissed', 'He is 34, his ID was checked.'), 'dismissed', 'with one it is');
SELECT is((SELECT r.resolution_note FROM public.reports r WHERE r.id = pg_temp.v('r3')::uuid),
  'He is 34, his ID was checked.', 'and it is kept');
SELECT pg_temp.meetup('m4', 'n', 'Morning run');
SELECT pg_temp.report('r4', 'a', 'm4', 'spam');
SELECT is(pg_temp.resolve('s', 'r4', 'dismissed'), 'dismissed', 'any other report needs none');

-- ---------------------------------------------------------------------------
-- A report about a child that nobody has taken is not closed along with another.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.recorded(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg((l.before ->> 'status') || '>' || (l.after ->> 'outcome'), ',' ORDER BY l.id)
  FROM audit.log l WHERE l.action = 'report.resolve' AND l.target_id = pg_temp.v(p_name);
$fn$;
CREATE FUNCTION pg_temp.alarm() RETURNS text LANGUAGE sql AS $fn$
  SELECT (a ->> 'status') || ':' || (a ->> 'child_safety_reports_open') FROM public.get_safety_alarm() a;
$fn$;
SELECT is(pg_temp.alarm(), 'ok:0', 'the alarm is quiet so far');
SELECT pg_temp.meetup('m5', 'n', 'Football on Saturday');
SELECT pg_temp.report('r5', 'a', 'm5', 'spam');
SELECT pg_temp.case_of('case5', 'r5');
-- Support has the page open with the spam report on it. This one joins the case.
SELECT pg_temp.report('r6', 'b', 'm5', 'child_safety', 'He is inviting pupils.');
SELECT is(pg_temp.alarm(), 'fail:1', 'a report about a child fails the alarm');
SELECT is(pg_temp.resolve('s', 'r5', 'dismissed'), 'ERR_ILLEGAL_TRANSITION: a report about a child is waiting',
  'the spam report on the same case cannot be dismissed over it');
SELECT is(pg_temp.resolve('s', 'r5', 'actioned'), 'ERR_ILLEGAL_TRANSITION: a report about a child is waiting', 'nor upheld');
SELECT is(pg_temp.decide('s', 'case5', false), 'ERR_ILLEGAL_TRANSITION: a report about a child is waiting',
  'nor the case decided');
SELECT is(pg_temp.resolve('s', 'r5', 'reviewing'), 'reviewing', 'taking the spam report takes that one');
SELECT is(pg_temp.state('r5') || ':' || pg_temp.state('r6') || '|' || pg_temp.alarm(), 'reviewing:open|fail:1',
  'and not the one about a child, which goes on paging');
SELECT is((SELECT c.status || ':' || (SELECT m.status || ':' || m.moderation_status FROM public.meetups m
                                      WHERE m.id = pg_temp.v('m5')::uuid)
           FROM public.moderation_cases c WHERE c.id = pg_temp.v('case5')::uuid), 'open:published:approved',
  'the case is still open and the meet-up as it was');
SELECT is(pg_temp.resolve('s', 'r6', 'reviewing'), 'reviewing', 'somebody reads it and takes it');
SELECT is(pg_temp.alarm(), 'ok:0', 'which is what stops the page');
SELECT is(pg_temp.resolve('s', 'r5', 'dismissed'), 'ERR_ILLEGAL_TRANSITION: a report about a child is waiting',
  'the case is then closed through the report about a child, not around it');
SELECT is(pg_temp.decide('s', 'case5', false), 'ERR_ILLEGAL_TRANSITION: a report about a child is waiting',
  'where a dismissal has to say why');

-- A second one about a child arrives after that: it is taken by itself too.
SELECT pg_temp.report('r7', 'c', 'm5', 'underage');
SELECT pg_temp.report('r8', 'a', 'm5', 'other');
SELECT is(pg_temp.resolve('s', 'r6', 'dismissed', 'The host is a school coach, on a school day.'),
  'ERR_ILLEGAL_TRANSITION: a report about a child is waiting', 'the first is not closed over the second');
SELECT is(pg_temp.resolve('s', 'r7', 'reviewing'), 'reviewing', 'the second is taken');
SELECT is(pg_temp.state('r8'), 'reviewing', 'and an ordinary report that waits on the same case goes with it');
SELECT is(pg_temp.resolve('s', 'r6', 'dismissed', 'The host is a school coach, on a school day.'), 'dismissed',
  'then the case is closed');
SELECT is((SELECT array_agg(r.status || ':' || (r.resolved_by = pg_temp.uid('s'))::text || ':' || r.resolution_note)
           FROM public.reports r WHERE r.case_id = pg_temp.v('case5')::uuid),
  array_fill('dismissed:true:The host is a school coach, on a school day.'::text, ARRAY[4]), 'with every report on it');
SELECT is(concat_ws(' ', pg_temp.recorded('r5'), pg_temp.recorded('r6'), pg_temp.recorded('r7'), pg_temp.recorded('r8')),
  'open>reviewing,reviewing>dismissed open>reviewing,reviewing>dismissed open>reviewing,reviewing>dismissed open>reviewing,reviewing>dismissed',
  'and each of them is on the record under its own id, taken and closed');
SELECT is((SELECT c.status::text FROM public.moderation_cases c WHERE c.id = pg_temp.v('case5')::uuid), 'overturned',
  'the case with them');

-- The case's own side, with ordinary reports only.
SELECT pg_temp.meetup('m6', 'n', 'Beach day');
SELECT pg_temp.report('r9', 'a', 'm6', 'spam');
SELECT pg_temp.report('r10', 'b', 'm6', 'hate');
SELECT pg_temp.case_of('case6', 'r9');
SELECT is(pg_temp.decide('s', 'case6', true), 'upheld', 'a case without one is decided as before');
SELECT is(pg_temp.recorded('r9') || ' ' || pg_temp.recorded('r10'), 'open>actioned open>actioned',
  'and both of its reports are on the record');

-- ---------------------------------------------------------------------------
-- A report that has to stay open: escalated, it stops paging, and only a super admin closes it.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.queued(p_name text, VARIADIC p_keys text[]) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.ask('s', format('SELECT concat_ws(''|'', %s) FROM public.user_report_queue(200) q WHERE q ->> ''report_id'' = %L',
    (SELECT string_agg(format('q ->> %L', k), ', ' ORDER BY n) FROM unnest(p_keys) WITH ORDINALITY x (k, n)), pg_temp.v(p_name)));
$fn$;
SELECT pg_temp.meetup('m7', 'n', 'Sleepover games');
SELECT pg_temp.report('r11', 'a', 'm7', 'child_safety', 'He asked my niece to come alone.');
SELECT pg_temp.report('r12', 'b', 'm7', 'other');
SELECT pg_temp.case_of('case7', 'r11');
SELECT is(pg_temp.resolve('s', 'r11', 'reviewing'), 'reviewing', 'support takes it');
UPDATE public.reports SET created_at = now() - interval '3 hours' WHERE id = pg_temp.v('r11')::uuid;
SELECT is((SELECT (a ->> 'status') || ':' || (a ->> 'child_safety_reports_late') FROM public.get_safety_alarm() a), 'fail:1',
  'left for more than two hours it pages again');
SELECT is(pg_temp.queued('r11', 'status', 'overdue', 'escalated_at'), 'reviewing|true', 'and is overdue in the queue');
SELECT is(pg_temp.resolve('s', 'r11', 'escalated', NULL, false), 'ERR_REAUTH_REQUIRED', 'sending it up asks for a fresh code');
SELECT is(pg_temp.resolve('s', 'r12', 'escalated'), 'ERR_ILLEGAL_TRANSITION: a report about a child is waiting',
  'and is done through the report about a child');
SELECT is(pg_temp.resolve('s', 'r11', 'escalated', 'The police asked us to keep it.'), 'escalated', 'support escalates it');
SELECT is((SELECT (a ->> 'status') || ':' || (a ->> 'child_safety_reports_late') || ':' || (a ->> 'child_safety_cases_late')
           FROM public.get_safety_alarm() a), 'ok:0:0', 'which stops the page for as long as it stays open');
SELECT is(pg_temp.queued('r11', 'status', 'child_safety', 'overdue', 'reports_on_case'), 'reviewing|true|false|2',
  'it is still in the queue, taken, urgent, and not late');
SELECT isnt(pg_temp.queued('r11', 'escalated_at'), '', 'marked with when it was sent up');
SELECT isnt(pg_temp.queued('r12', 'escalated_at'), '', 'and so is the other report on the same case');
SELECT is(pg_temp.recorded('r11') || ' ' || pg_temp.recorded('r12'), 'open>reviewing,reviewing>escalated open>reviewing,reviewing>escalated',
  'both on the record');
SELECT is(private.user_reports_waiting('NG'), 1, 'and it goes on being counted as waiting');
SELECT is(pg_temp.resolve('s', 'r11', 'dismissed', 'Nothing to it.'), 'ERR_PERMISSION_DENIED: escalated',
  'support does not close what went to a super admin');
SELECT is(pg_temp.resolve('s', 'r12', 'actioned'), 'ERR_ILLEGAL_TRANSITION: a report about a child is waiting',
  'nor go around it');
SELECT is(pg_temp.resolve('s', 'r11', 'reviewing') || '|' || pg_temp.resolve('s', 'r11', 'escalated'),
  'ERR_ILLEGAL_TRANSITION|ERR_ILLEGAL_TRANSITION', 'nor bring it back, nor send it up twice');

-- Another report about a child joins it: that one pages, is taken, and goes up too.
SELECT pg_temp.report('r13', 'c', 'm7', 'child_safety', 'He messaged my son.');
SELECT is(pg_temp.alarm(), 'fail:1', 'a new report about a child on the same meet-up pages');
SELECT is((SELECT q ->> 'report_id' FROM public.moderation_cases c, LATERAL (SELECT pg_temp.ask('s',
             'SELECT q FROM public.user_report_queue() q LIMIT 1')::jsonb AS q) x WHERE c.id = pg_temp.v('case7')::uuid),
  pg_temp.v('r13'), 'and is the first thing in the queue');
SELECT is(pg_temp.resolve('u', 'r11', 'dismissed', 'Nothing to it.'), 'ERR_ILLEGAL_TRANSITION: a report about a child is waiting',
  'not even a super admin closes the case over it');
SELECT is(pg_temp.resolve('s', 'r13', 'reviewing'), 'reviewing', 'support takes it');
SELECT is(pg_temp.resolve('s', 'r13', 'dismissed', 'Nothing to it.'), 'ERR_PERMISSION_DENIED: escalated',
  'cannot close the case through it, which would close the escalated one');
SELECT is(pg_temp.resolve('s', 'r13', 'escalated'), 'escalated', 'and sends it up as well');
SELECT is(pg_temp.recorded('r11') || ' ' || pg_temp.recorded('r13'), 'open>reviewing,reviewing>escalated open>reviewing,reviewing>escalated',
  'the first is not sent up again');

-- An ordinary report can be sent up as well, and then its case is a super admin's from both sides.
SELECT pg_temp.meetup('m8', 'h', 'Garden party');
SELECT pg_temp.report('r14', 'a', 'm8', 'threat_or_violence', 'He said he would find me.');
SELECT pg_temp.case_of('case8', 'r14');
SELECT is(pg_temp.resolve('s', 'r14', 'escalated'), 'escalated', 'an ordinary report is sent up without being taken first');
SELECT is(pg_temp.state('r14'), 'reviewing', 'which takes it');
SELECT is(pg_temp.decide('s', 'case8', false), 'ERR_PERMISSION_DENIED: escalated', 'support does not decide its case');
SELECT is(pg_temp.decide('u', 'case8', false), 'overturned', 'a super admin does');

-- ---------------------------------------------------------------------------
-- What was reported is kept with the report, and outlives the host's account.
-- ---------------------------------------------------------------------------
SELECT is((SELECT r.evidence - 'starts_at' - 'ends_at' FROM public.reports r WHERE r.id = pg_temp.v('r14')::uuid),
  jsonb_build_object('meetup_id', pg_temp.v('m8'), 'title', 'Garden party', 'description', 'Bring a friend.', 'topic', 'social',
                     'venue_name', 'Freedom Park, Lagos', 'status', 'published', 'going', 0, 'host_first_name', 'Adanna'),
  'a report keeps the words, the place and the host''s name as they were, and no coordinates');
SELECT ok((SELECT (r.evidence ->> 'starts_at')::timestamptz = m.starts_at AND (r.evidence ->> 'ends_at')::timestamptz = m.ends_at
           FROM public.reports r JOIN public.meetups m ON m.id = r.meetup_id WHERE r.id = pg_temp.v('r14')::uuid), 'and the times');
SELECT is(pg_temp.ask('s', 'SELECT count(evidence) FROM public.reports'), 'permission denied for table reports',
  'which nobody reads from the table');
SELECT is((SELECT r.evidence_until FROM public.reports r WHERE r.id = pg_temp.v('r11')::uuid), NULL, 'an open report keeps it');
SELECT is((SELECT r.evidence_until FROM public.reports r WHERE r.id = pg_temp.v('r14')::uuid), now() + interval '90 days',
  'a closed one for the days Meet''s own evidence has');

SELECT ok(private.meet_verification_held(pg_temp.uid('n')), 'the host''s selfie stays too while a report about a child is open');
SELECT private.erase_account(pg_temp.uid('n'));
INSERT INTO mv SELECT 'gone', pg_temp.ask('u', format('SELECT public.moderation_case_detail(%L) -> ''content''', pg_temp.v('case7')));
SELECT is((SELECT concat_ws('|', c ->> 'title', c ->> 'description', c ->> 'venue_name', c ->> 'status', c ->> 'erased',
                            coalesce(c ->> 'host_first_name', 'no name'))
           FROM (SELECT pg_temp.v('gone')::jsonb AS c) x),
  'Sleepover games|Bring a friend.|Freedom Park, Lagos|cancelled|true|no name',
  'after the host''s account is erased the case still opens with what was reported, without their name');
SELECT is(pg_temp.queued('r11', 'kind', 'meetup_title', 'meetup_status'), 'meetup|Sleepover games|cancelled', 'and the queue still says which');
SELECT is(pg_temp.resolve('u', 'r11', 'dismissed', 'The police closed it.'), 'dismissed', 'the super admin closes it');
SELECT ok(NOT private.meet_verification_held(pg_temp.uid('n')), 'which lets the selfie go');
UPDATE public.reports SET evidence_until = now() - interval '1 minute' WHERE id = pg_temp.v('r11')::uuid;
SELECT ok(private.meet_purge_evidence() >= 1, 'when the days are over the daily job takes the copy');
SELECT is((SELECT (r.evidence IS NULL AND r.details IS NULL AND r.evidence_until IS NULL)::text || ':' || r.status
           FROM public.reports r WHERE r.id = pg_temp.v('r11')::uuid), 'true:dismissed', 'and the words, and leaves the report');
SELECT ok((SELECT r.evidence IS NOT NULL FROM public.reports r WHERE r.id = pg_temp.v('r13')::uuid), 'but only of that one');

-- ---------------------------------------------------------------------------
-- Who has it.
-- ---------------------------------------------------------------------------
SELECT pg_temp.meetup('m9', 'h', 'Open mic');
SELECT pg_temp.report('r15', 'a', 'm9', 'spam');
SELECT pg_temp.report('r16', 'b', 'm9', 'harassment');
SELECT pg_temp.case_of('case9', 'r15');
SELECT is(pg_temp.queued('r15', 'taken_by', 'taken_by_first_name', 'taken_at'), '', 'nobody has a new report');
SELECT is(pg_temp.resolve('u', 'r15', 'reviewing'), 'reviewing', 'a super admin takes it');
SELECT is(pg_temp.queued('r15', 'taken_by', 'taken_by_first_name') || ' ' || pg_temp.queued('r16', 'taken_by', 'taken_by_first_name'),
  concat_ws(' ', pg_temp.uid('u') || '|Uche', pg_temp.uid('u') || '|Uche'), 'the queue says who, on both reports they took with it');
SELECT is((SELECT array_agg(r.taken_at) FROM public.reports r WHERE r.case_id::text = pg_temp.v('case9')), ARRAY[now(), now()],
  'and since when');
SELECT is(pg_temp.ask('s', format('SELECT string_agg(DISTINCT r ->> ''taken_by_first_name'', '','') FROM jsonb_array_elements(public.moderation_case_detail(%L) -> ''reports'') r',
            pg_temp.v('case9'))), 'Uche', 'so does the case');
SELECT is(pg_temp.resolve('s', 'r15', 'dismissed'), 'dismissed', 'a colleague may still close it');
SELECT is((SELECT array_agg(DISTINCT p.display_name || ' took it, ' || q.display_name || ' closed it') FROM public.reports r
           JOIN public.profiles p ON p.user_id = r.taken_by JOIN public.profiles q ON q.user_id = r.resolved_by
           WHERE r.case_id::text = pg_temp.v('case9')), ARRAY['Uche Bello took it, Sade Ojo closed it'], 'and both names stay');
SELECT is((SELECT (r.taken_by = pg_temp.uid('s'))::text || ':' || (r.escalated_at IS NOT NULL)::text FROM public.reports r
           WHERE r.id::text = pg_temp.v('r14')), 'true:true', 'one sent up without being taken shows who did');

-- ---------------------------------------------------------------------------
-- Who reads one. The queue and the case are support's and write down who looked (test 150); the table does
-- neither, so it has errand reports only.
-- ---------------------------------------------------------------------------
INSERT INTO mv SELECT 'errand', pg_temp.ask('a', format('SELECT public.report_user(%L, %L, %L, NULL, %L)', 'key-156-errand-00000001',
  'harassment', pg_temp.uid('b'), 'Shouted at me.'));
-- What `p_who` reads in the table: the errand report's words, and how many others.
CREATE FUNCTION pg_temp.reads(p_who text) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.ask(p_who, format('SELECT concat_ws(''|'', (SELECT r.details FROM public.reports r WHERE r.id = %L),
    (SELECT count(*) FROM public.reports r WHERE r.id <> %L))', pg_temp.v('errand'), pg_temp.v('errand')));
$fn$;
SELECT is(pg_temp.reads('q'), 'Shouted at me.|0', 'a dispute officer reads an errand report in the table, and none about a meet-up');
SELECT is(pg_temp.ask('q', 'SELECT count(*) FROM public.user_report_queue()') || '|'
          || pg_temp.ask('q', format('SELECT public.moderation_case_detail(%L)', pg_temp.v('case9'))),
  'ERR_PERMISSION_DENIED|ERR_PERMISSION_DENIED', 'and has neither the queue nor the case');
SELECT is(pg_temp.reads('s') || ' ' || pg_temp.reads('u'), 'Shouted at me.|0 Shouted at me.|0', 'support and a super admin read the same there');
SELECT is(pg_temp.reads('m'), '0', 'a Meet moderator reads none at all');
SELECT is(pg_temp.reads('a') || ' ' || pg_temp.reads('b'), 'Shouted at me.|0 0', 'and whoever wrote it reads their own, which the other person does not');

-- ---------------------------------------------------------------------------
-- The reasons of an errand report. The app and the website send ten of them.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.report_errand(p_reason text, p_details text DEFAULT NULL) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.ask('q', format('SELECT public.report_user(%L, %L, %L, NULL, %L) IS NOT NULL',
    'key-156-reason-' || lpad(nextval('pg_temp.keys')::text, 8, '0'), p_reason, pg_temp.uid('b'), p_details));
$fn$;
SELECT is((SELECT string_agg(code || ' ' || pg_temp.report_errand(code), ', ') FROM unnest(ARRAY['underage', 'child_safety',
             'fake_or_impersonation', 'scam_or_money_request', 'asking_for_gifts', 'sexual_content', 'harassment', 'hate',
             'threat_or_violence', 'contact_sharing', 'spam', 'offline_safety', 'other']) code WHERE pg_temp.report_errand(code) <> 'true'),
  NULL, 'every reason a meet-up report takes is one');
SELECT is((SELECT string_agg(DISTINCT pg_temp.report_errand(code), ', ')
           FROM unnest(ARRAY['child safety', 'Child_Safety', 'child_safety ', 'minor', 'unsafe', 'rude', '', NULL]) code),
  'ERR_INVALID_ARGUMENT', 'and nothing else is, however close to one about a child');
SELECT is(pg_temp.report_errand('harassment', repeat('x', 2001)) || '|' || pg_temp.report_errand('harassment', repeat('x', 2000)),
  'ERR_INVALID_ARGUMENT|true', 'the words are at most 2,000 characters');
SELECT is((SELECT a ->> 'child_safety_reports_open' FROM public.get_safety_alarm() a), '2', 'and the two about a child page');

SELECT * FROM finish();
ROLLBACK;
