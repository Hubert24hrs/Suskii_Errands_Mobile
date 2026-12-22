-- What becomes of a host's meet-ups, and of anybody's places, when the host is reported, when Meet
-- turns somebody away and when one person blocks another (20261222130100 and 20261222130200).
--
-- What has to hold: a report about a child on a meet-up holds its host at once, as one on their Meet
-- profile does. Their meet-ups leave the lists of everybody who is not going, they start and join
-- nothing, and they are not told. The hold stays while anything keeps it, reaches a host who has no Meet
-- profile and whoever registers on the same handset, and after an upheld report it stays until somebody
-- who can suspend on Meet has decided. And whoever Meet turns away, refused as under 18 or suspended,
-- hosts nothing and goes to nothing from then on: what they still hosted is called off and the people
-- going are told, their places at other people's go, and they read nobody's name. A block, whichever
-- screen made it, ends both people's places at each other's meet-ups, and tells neither.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(93);

INSERT INTO auth.users (id, phone) VALUES
  ('e3111111-1111-4111-8111-157157157157', '2348000015701'),   -- h: host, with a Meet profile
  ('e3122222-2222-4222-8222-157157157157', '2348000015702'),   -- n: host, not in Meet
  ('e3133333-3333-4333-8333-157157157157', '2348000015703'),   -- o: host of the meet-up h goes to
  ('e3144444-4444-4444-8444-157157157157', '2348000015704'),   -- a: goes to h's and n's
  ('e3155555-5555-4555-8555-157157157157', '2348000015705'),   -- b: reports
  ('e3166666-6666-4666-8666-157157157157', '2348000015706'),   -- c: reports
  ('e3177777-7777-4777-8777-157157157157', '2348000015707'),   -- k: a new account on n's phone
  ('e3188888-8888-4888-8888-157157157157', '2348000015708'),   -- g: host, 16
  ('e3199999-9999-4999-8999-157157157157', '2348000015709'),   -- d: host, said they were an adult
  ('e3181111-1111-4111-8111-157157157157', '2348000015711'),   -- s: support
  ('e3182222-2222-4222-8222-157157157157', '2348000015712'),   -- u: super admin
  ('e3183333-3333-4333-8333-157157157157', '2348000015713');   -- t: Meet moderator
CREATE TEMP TABLE people (who text PRIMARY KEY, id uuid, name text);
INSERT INTO people VALUES
  ('h', 'e3111111-1111-4111-8111-157157157157', 'Ada Okafor'),
  ('n', 'e3122222-2222-4222-8222-157157157157', 'Nneka Obi'),
  ('o', 'e3133333-3333-4333-8333-157157157157', 'Ola Bassey'),
  ('a', 'e3144444-4444-4444-8444-157157157157', 'Bola Ade'),
  ('b', 'e3155555-5555-4555-8555-157157157157', 'Chidi Eze'),
  ('c', 'e3166666-6666-4666-8666-157157157157', 'Dayo Cole'),
  ('k', 'e3177777-7777-4777-8777-157157157157', 'Kemi Alabi'),
  ('g', 'e3188888-8888-4888-8888-157157157157', 'Gozi Udo'),
  ('d', 'e3199999-9999-4999-8999-157157157157', 'Dami Sule'),
  ('s', 'e3181111-1111-4111-8111-157157157157', 'Sade Ojo'),
  ('u', 'e3182222-2222-4222-8222-157157157157', 'Uche Bello'),
  ('t', 'e3183333-3333-4333-8333-157157157157', 'Musa Idris');
UPDATE public.profiles p SET country_code = 'NG', display_name = x.name FROM people x WHERE p.user_id = x.id;
INSERT INTO public.admin_users (user_id, roles, country_scope)
SELECT x.id, ARRAY[r.role]::public.admin_role[], r.scope::char(2)[]
FROM (VALUES ('s', 'support_agent', '{NG}'), ('u', 'super_admin', NULL), ('t', 'meet_moderator', '{NG}')) r (who, role, scope)
JOIN people x ON x.who = r.who;
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
SELECT x.id, 'eligible', '1995-02-02', 1 FROM people x WHERE x.who IN ('h', 'n', 'o', 'a', 'b', 'c', 'k', 'd');

CREATE TEMP TABLE mv (name text PRIMARY KEY, val text);
GRANT SELECT ON mv TO authenticated;
CREATE FUNCTION pg_temp.uid(p_who text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM people WHERE who = p_who;
$fn$;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT val FROM mv WHERE name = p_name;
$fn$;
-- What `p_who` gets from one query: its answer as text, or the error with its detail. Staff entered
-- their code just now.
CREATE FUNCTION pg_temp.ask(p_who text, p_sql text) RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_answer text;
  v_detail text;
BEGIN
  PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', pg_temp.uid(p_who), 'role', 'authenticated',
    'aal', CASE WHEN p_who IN ('s', 'u', 't') THEN 'aal2' ELSE 'aal1' END, 'amr', jsonb_build_array(
      jsonb_build_object('method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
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
CREATE SEQUENCE pg_temp.keys;
CREATE FUNCTION pg_temp.key() RETURNS text LANGUAGE sql AS $fn$
  SELECT 'key-157-' || lpad(nextval('pg_temp.keys')::text, 12, '0');
$fn$;
CREATE FUNCTION pg_temp.profile(p_who text, p_name text) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash, area_point,
                                    area_set_at, area_city_code, discoverable)
  SELECT pg_temp.uid(p_who), 'NG', p_name, 'woman', c.cell,
         extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(c.cell), 4326)::extensions.geography,
         now() - interval '1 day', 'lagos', true
  FROM (SELECT extensions.ST_GeoHash(
          extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5) AS cell) AS c;
$fn$;
CREATE FUNCTION pg_temp.meetup(p_name text, p_host text, p_days integer) RETURNS void LANGUAGE sql AS $fn$
  WITH m AS (
    INSERT INTO public.meetups (host_id, country_code, title, description, topic, venue_name, venue_point,
                                starts_at, ends_at, capacity)
    VALUES (pg_temp.uid(p_host), 'NG', initcap(p_name) || ' afternoon', 'Bring a friend.', 'social',
            'Freedom Park, Lagos',
            extensions.ST_SetSRID(extensions.ST_MakePoint(3.39, 6.44), 4326)::extensions.geography,
            now() + make_interval(days => p_days), now() + make_interval(days => p_days, hours => 2), 10)
    RETURNING id)
  INSERT INTO mv SELECT p_name, id::text FROM m;
$fn$;
CREATE FUNCTION pg_temp.report(p_name text, p_who text, p_on text, p_reason text, p_details text DEFAULT NULL)
RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO mv SELECT p_name, pg_temp.ask(p_who, format(
    'SELECT public.report_meetup(%L, %L, %L, %L, false) ->> ''report_id''', pg_temp.key(), pg_temp.v(p_on),
    p_reason, p_details));
$fn$;
CREATE FUNCTION pg_temp.resolve(p_who text, p_name text, p_outcome text, p_note text DEFAULT NULL)
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.ask(p_who, format('SELECT public.resolve_user_report(%L, %L, %L, %L) ->> ''status''',
    pg_temp.key(), pg_temp.v(p_name), p_outcome, p_note));
$fn$;
CREATE FUNCTION pg_temp.join(p_who text, p_on text) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.ask(p_who, format('SELECT public.join_meetup(%L, %L)', pg_temp.key(), pg_temp.v(p_on)));
$fn$;
CREATE FUNCTION pg_temp.host_one(p_who text) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.ask(p_who, format('SELECT public.create_meetup(%L, ''One more'', '''', ''social'', ''Freedom Park'', 6.44, 3.39,
    now() + interval ''2 days'', now() + interval ''2 days 1 hour'', 10) IS NOT NULL', pg_temp.key()));
$fn$;
-- The meet-ups `p_who` finds in the list, by name.
CREATE FUNCTION pg_temp.seen(p_who text) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.ask(p_who, 'SELECT string_agg(mv.name, '' '' ORDER BY mv.name) FROM public.list_meetups() l JOIN mv ON mv.val = l.id::text');
$fn$;
CREATE FUNCTION pg_temp.hold(p_who text) RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce((SELECT mp.hold_reason FROM public.meet_profiles mp WHERE mp.user_id = pg_temp.uid(p_who)), 'none');
$fn$;
-- The alarm, with what is open in the two queues: errand and meet-up reports, and Meet's own.
CREATE FUNCTION pg_temp.alarm() RETURNS text LANGUAGE sql AS $fn$
  SELECT concat_ws(':', a ->> 'status', a ->> 'child_safety_reports_open', a ->> 'meet_child_safety_open')
  FROM public.get_safety_alarm() a;
$fn$;

CREATE FUNCTION pg_temp.goes(p_who text, p_on text) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.meetup_attendees (meetup_id, user_id) VALUES (pg_temp.v(p_on)::uuid, pg_temp.uid(p_who));
$fn$;
-- The meet-ups `p_who` was told are off, by name, each with a link that opens it.
CREATE FUNCTION pg_temp.told(p_who text) RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg(mv.name, ' ' ORDER BY mv.name)
  FROM public.notifications n JOIN mv ON n.deep_link = '/meet/' || mv.val
  WHERE n.user_id = pg_temp.uid(p_who) AND n.title_key = 'notification.meetup.cancelled.title';
$fn$;
-- Where `p_who` still has a place.
CREATE FUNCTION pg_temp.places(p_who text) RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg(mv.name, ' ' ORDER BY mv.name)
  FROM public.meetup_attendees x JOIN mv ON mv.val = x.meetup_id::text WHERE x.user_id = pg_temp.uid(p_who);
$fn$;
CREATE FUNCTION pg_temp.status(p_on text) RETURNS text LANGUAGE sql AS $fn$
  SELECT m.status || ':' || m.moderation_status FROM public.meetups m WHERE m.id::text = pg_temp.v(p_on);
$fn$;

SELECT pg_temp.profile('h', 'Adanna');
SELECT pg_temp.meetup('football', 'h', 2);
SELECT pg_temp.meetup('swap', 'h', 3);
SELECT pg_temp.meetup('quiz', 'n', 2);
SELECT pg_temp.meetup('beach', 'o', 2);
SELECT pg_temp.goes('a', 'football'), pg_temp.goes('a', 'quiz'), pg_temp.goes('h', 'beach');

-- ---------------------------------------------------------------------------
-- One report about a child is enough, and one about anything else is not.
-- ---------------------------------------------------------------------------
SELECT pg_temp.report('r0', 'b', 'football', 'harassment');
SELECT is(pg_temp.hold('h') || '|' || pg_temp.seen('c'), 'none|beach football quiz swap',
  'an ordinary report holds nobody and hides nothing');
SELECT pg_temp.report('r1', 'b', 'football', 'child_safety', 'He is inviting pupils.');
SELECT is(pg_temp.hold('h'), 'child_safety_report', 'a report about a child holds the host at once');
SELECT is(pg_temp.seen('c'), 'beach quiz', 'both meet-ups of that host leave everybody''s list');
SELECT is(pg_temp.ask('c', format('SELECT title FROM public.get_meetup(%L)', pg_temp.v('football'))), 'ERR_MEETUP_NOT_FOUND',
  'a link opens neither');
SELECT is(pg_temp.join('c', 'football') || '|' || pg_temp.join('c', 'swap'), 'ERR_MEETUP_NOT_FOUND|ERR_MEETUP_NOT_FOUND',
  'and nobody new joins one');
SELECT is(pg_temp.seen('a'), 'beach football quiz', 'somebody going still finds the one they go to');
SELECT is(pg_temp.ask('a', format('SELECT host_first_name || '':'' || status FROM public.get_meetup(%L)', pg_temp.v('football'))),
  'Adanna:published', 'as it was');
SELECT is(pg_temp.seen('h'), 'beach football quiz swap', 'the host finds their own as before');
SELECT is((SELECT count(*)::int FROM public.notifications n WHERE n.user_id = pg_temp.uid('h')), 0, 'and is told nothing');
SELECT is(pg_temp.host_one('h') || '|' || pg_temp.join('h', 'quiz'), 'ERR_MEET_UNAVAILABLE|ERR_MEET_UNAVAILABLE',
  'but starts no other, and joins none');
SELECT pg_temp.report('r2', 'c', 'football', 'underage');
SELECT is((SELECT r.status::text FROM public.reports r WHERE r.id::text = pg_temp.v('r2')), 'open',
  'somebody who still had the page open can report it as well');

-- ---------------------------------------------------------------------------
-- Dismissed: the hold comes off when nothing else keeps it.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.resolve('s', 'r1', 'reviewing') || '|' || pg_temp.resolve('s', 'r2', 'reviewing'), 'reviewing|reviewing',
  'support takes both');
SELECT is(pg_temp.hold('h'), 'child_safety_report', 'which decides nothing yet');
SELECT is(pg_temp.resolve('s', 'r1', 'dismissed', 'A school coach, on a school day.'), 'dismissed', 'they are dismissed');
SELECT is(pg_temp.hold('h') || '|' || pg_temp.seen('c'), 'none|beach football quiz swap', 'and everything is as it was');
SELECT is((SELECT mp.hold_at FROM public.meet_profiles mp WHERE mp.user_id = pg_temp.uid('h')), NULL, 'with no trace on the profile');

-- A report on the same person's Meet profile keeps it, whichever of the two is closed first.
SELECT pg_temp.report('r3', 'b', 'football', 'child_safety');
INSERT INTO public.meet_reports (id, origin, subject_user_id, subject_profile_id, subject_kind, subject_id, reason_code,
                                 priority, held_subject, sla_due_at)
SELECT ('e3000000-0000-4000-8000-15715715715' || g)::uuid, 'system', mp.user_id, mp.id, 'meet_profile', mp.id::text, 'underage', 1,
       true, now() + interval '2 hours'
FROM public.meet_profiles mp, generate_series(1, 2) g WHERE mp.user_id = pg_temp.uid('h');
SELECT is(pg_temp.resolve('s', 'r3', 'reviewing') || '|' || pg_temp.resolve('s', 'r3', 'dismissed', 'No.') || '|' || pg_temp.hold('h'),
  'reviewing|dismissed|child_safety_report', 'dismissing the report on the meet-up leaves the hold a Meet report keeps');
SELECT pg_temp.report('r4', 'c', 'swap', 'underage');
SELECT is(pg_temp.ask('t', format('SELECT public.admin_meet_resolve_report(%L, %L, ''dismissed'', ''No.'') ->> ''status''',
            pg_temp.key(), 'e3000000-0000-4000-8000-15715715715' || g)), 'dismissed', 'Meet report ' || g || ' is dismissed')
FROM generate_series(1, 2) g;
SELECT is(pg_temp.hold('h'), 'child_safety_report', 'and the one on the meet-up keeps it in turn');
SELECT is(pg_temp.resolve('s', 'r4', 'reviewing') || '|' || pg_temp.resolve('s', 'r4', 'dismissed', 'She is 31.') || '|' || pg_temp.hold('h'),
  'reviewing|dismissed|none', 'until it is dismissed too');

-- ---------------------------------------------------------------------------
-- A host without a Meet profile, and the phone they use.
-- ---------------------------------------------------------------------------
INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash)
SELECT x.id, 'android', sha256(convert_to('157-shared-phone', 'UTF8')) FROM people x WHERE x.who IN ('n', 'k');
SELECT pg_temp.report('r5', 'b', 'quiz', 'child_safety', 'She asked for my son''s number.');
SELECT is(pg_temp.seen('c') || '|' || pg_temp.seen('a'), 'beach football swap|beach football quiz swap',
  'the meet-up of a host who is not in Meet is hidden the same way');
SELECT is(pg_temp.host_one('n') || '|' || pg_temp.join('n', 'beach'), 'ERR_MEET_UNAVAILABLE|ERR_MEET_UNAVAILABLE',
  'and that host starts and joins none');
SELECT is(pg_temp.host_one('k'), 'ERR_MEET_UNAVAILABLE', 'nor does a new account on their phone');
SELECT pg_temp.profile('n', 'Nneka');
SELECT is(pg_temp.hold('n') || '|' || (SELECT count(*) FROM public.fraud_flags f WHERE f.subject_id = pg_temp.uid('n')::text),
  'child_safety_report|0', 'joining Meet now starts on hold, and is no evasion: the report is about them');
SELECT pg_temp.profile('k', 'Kemi');
SELECT is(pg_temp.hold('k') || '|' || (SELECT f.rule_key FROM public.fraud_flags f WHERE f.subject_id = pg_temp.uid('k')::text),
  'child_safety_report|meet_hold_evasion', 'so does the new account, which is');
SELECT is(pg_temp.resolve('s', 'r5', 'reviewing') || '|' || pg_temp.resolve('s', 'r5', 'dismissed', 'Her son plays with his.')
          || '|' || pg_temp.hold('n') || '|' || pg_temp.hold('k'), 'reviewing|dismissed|none|none', 'dismissed, it comes off both');
SELECT is(pg_temp.host_one('n'), 'true', 'and she can host again');

-- ---------------------------------------------------------------------------
-- Upheld: support takes the meet-up down, and somebody who can suspend on Meet decides about the host.
-- ---------------------------------------------------------------------------
SELECT pg_temp.report('r6', 'b', 'swap', 'underage', 'She looks fourteen.');
UPDATE public.reports SET created_at = now() - interval '1 minute' WHERE id::text = pg_temp.v('r6');
SELECT pg_temp.report('r7', 'c', 'swap', 'child_safety', 'He is inviting pupils.');
SELECT is(pg_temp.resolve('s', 'r6', 'reviewing') || '|' || pg_temp.resolve('s', 'r7', 'reviewing') || '|' || pg_temp.alarm(),
  'reviewing|reviewing|ok:0:0', 'support takes two more');
SELECT is(pg_temp.resolve('s', 'r6', 'actioned', 'Pupils of his own school.'), 'actioned', 'and upholds them');
SELECT is(pg_temp.status('swap'), 'cancelled:rejected', 'the meet-up comes down');
SELECT is(pg_temp.hold('h') || '|' || pg_temp.seen('c'), 'underage_report|beach quiz',
  'the host stays on hold, and their other meet-up out of sight');
SELECT is((SELECT array_agg(concat_ws('|', r.origin, r.subject_kind, r.subject_id = pg_temp.v('swap'), r.reason_code, r.priority,
                                      r.status, r.held_subject, coalesce(r.case_id::text, 'no case'), r.details) )
           FROM public.meet_reports r WHERE r.subject_user_id = pg_temp.uid('h') AND r.subject_kind = 'meetup'),
  ARRAY[E'system|meetup|t|child_safety|1|open|t|no case|She looks fourteen.\n\nHe is inviting pupils.'],
  'one report about them opens in Meet''s own queue, with everybody''s words');
SELECT is((SELECT ev.snapshot - 'starts_at' - 'ends_at' FROM public.meet_reports r JOIN public.meet_report_evidence ev ON ev.report_id = r.id
           WHERE r.subject_user_id = pg_temp.uid('h') AND r.subject_kind = 'meetup'),
  jsonb_build_object('kind', 'meetup', 'meetup_id', pg_temp.v('swap'), 'title', 'Swap afternoon', 'description', 'Bring a friend.',
    'topic', 'social', 'venue_name', 'Freedom Park, Lagos', 'status', 'published', 'going', 0, 'first_name', 'Adanna',
    'decision', 'upheld', 'decided_by', pg_temp.uid('s'), 'report_id', pg_temp.v('r6')),
  'and what the meet-up said, with the name erasing the account takes out');
SELECT is(pg_temp.alarm(), 'fail:0:1', 'which pages, because support cannot suspend anybody on Meet');
SELECT is(pg_temp.ask('t', 'SELECT q ->> ''subject_kind'' FROM public.admin_meet_report_queue(''open'') q'), 'meetup',
  'a Meet moderator finds it');
INSERT INTO mv SELECT 'handed', r.id::text FROM public.meet_reports r WHERE r.subject_kind = 'meetup';
SELECT is(pg_temp.ask('t', format('SELECT d #>> ''{evidence,snapshot,title}'' || ''|'' || (d #>> ''{subject_now,hold_reason}'') FROM public.admin_meet_report_detail(%L) d',
            pg_temp.v('handed'))), 'Swap afternoon|underage_report', 'opens it');
SELECT is(pg_temp.ask('t', format('SELECT public.admin_meet_suspend(%L, %L, now() + interval ''30 days'', ''child_safety'', NULL) ? ''suspension_id''',
            pg_temp.key(), pg_temp.uid('h'))), 'true', 'suspends the host');
SELECT is(pg_temp.status('football') || '|' || pg_temp.told('a'), 'cancelled:approved|football',
  'the other meet-up of a suspended host is called off, and who was going is told');
SELECT is(pg_temp.places('h'), NULL, 'and the host has no place at anybody else''s');
SELECT is(pg_temp.ask('h', format('SELECT status || '':'' || is_host FROM public.get_meetup(%L)', pg_temp.v('football'))),
  'cancelled:true', 'they still see their own, called off');
SELECT is(pg_temp.ask('h', format('SELECT count(*) FROM public.meetup_attendees(%L)', pg_temp.v('football'))), '0',
  'but no longer who was going');
SELECT is(pg_temp.ask('t', format('SELECT public.admin_meet_resolve_report(%L, %L, ''suspended'', NULL) ->> ''status''', pg_temp.key(), pg_temp.v('handed'))),
  'actioned', 'and closes it');
SELECT is(pg_temp.hold('h') || '|' || pg_temp.alarm(), 'none|ok:0:0', 'the hold has done its work, and nothing pages');

-- Somebody who can suspend and upholds it themselves is the one working on it: it is theirs, taken.
SELECT pg_temp.report('r8', 'c', 'quiz', 'child_safety');
SELECT is(pg_temp.resolve('u', 'r8', 'reviewing') || '|' || pg_temp.resolve('u', 'r8', 'actioned') || '|' || pg_temp.alarm(),
  'reviewing|actioned|ok:0:0', 'a super admin upholds another, and it does not page them back');
SELECT is((SELECT array_agg(r.status || ':' || r.held_subject || ':' || (r.taken_by = pg_temp.uid('u') AND r.taken_at IS NOT NULL))
           FROM public.meet_reports r WHERE r.subject_user_id = pg_temp.uid('n')), ARRAY['reviewing:true:true'],
  'the report on the host is taken, by them');
-- Somebody going reports the same one again: there is still one report about the host to decide.
SELECT pg_temp.report('r9', 'a', 'quiz', 'child_safety', 'She messaged my daughter.');
SELECT is(pg_temp.resolve('u', 'r9', 'reviewing') || '|' || pg_temp.resolve('u', 'r9', 'actioned'), 'reviewing|actioned', 'a late one is upheld too');
SELECT is((SELECT count(*)::int FROM public.meet_reports r WHERE r.subject_user_id = pg_temp.uid('n')), 1, 'and adds no second report on the host');
SELECT is(pg_temp.ask('t', format('SELECT public.admin_meet_resolve_report(%L, %L, ''dismissed'', ''Spoke to both families.'') ->> ''status''', pg_temp.key(),
            (SELECT r.id FROM public.meet_reports r WHERE r.subject_user_id = pg_temp.uid('n')))) || '|' || pg_temp.hold('n'),
  'dismissed|none', 'dismissed there, the hold comes off');
-- Later ones about a meet-up that is down already: what is handed on is what was upheld, and only that.
UPDATE public.reports SET created_at = now() - interval '1 minute' WHERE id::text = pg_temp.v('r9');
SELECT pg_temp.report('r10', 'a', 'quiz', 'child_safety', 'Nothing really.');
SELECT is(pg_temp.resolve('u', 'r10', 'reviewing') || '|' || pg_temp.resolve('u', 'r10', 'dismissed', 'They say so themselves.')
          || '|' || (SELECT count(*) FROM public.meet_reports r WHERE r.subject_user_id = pg_temp.uid('n')), 'reviewing|dismissed|1',
  'one more is put aside, and hands nothing on');
CREATE FUNCTION pg_temp.handed(p_who text) RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg(r.reason_code || ': ' || coalesce(r.details, 'no words'), ' + ') FROM public.meet_reports r
  WHERE r.subject_user_id = pg_temp.uid(p_who) AND r.subject_kind = 'meetup' AND r.status IN ('open', 'reviewing');
$fn$;
SELECT pg_temp.report('r11', 'a', 'quiz', 'underage', 'She looks fourteen.');
SELECT is(pg_temp.resolve('u', 'r11', 'reviewing') || '|' || pg_temp.resolve('u', 'r11', 'actioned') || '|' || pg_temp.handed('n'),
  E'reviewing|actioned|child_safety: She messaged my daughter.\n\nShe looks fourteen.', 'the next is upheld, and goes with the other upheld one');
SELECT pg_temp.ask('u', format('SELECT public.admin_meet_resolve_report(%L, %L, ''dismissed'', ''Spoke to them again.'')', pg_temp.key(),
  (SELECT r.id FROM public.meet_reports r WHERE r.subject_user_id = pg_temp.uid('n') AND r.status = 'reviewing')));
-- And one whose case is gone still says what it said.
DELETE FROM public.moderation_cases WHERE subject_kind = 'meetup' AND subject_id = pg_temp.v('quiz');
SELECT pg_temp.report('r12', 'a', 'quiz', 'child_safety', 'She came to the school.');
SELECT is((SELECT coalesce(r.case_id::text, 'no case') FROM public.reports r WHERE r.id::text = pg_temp.v('r12')) || '|'
          || pg_temp.resolve('u', 'r12', 'reviewing') || '|' || pg_temp.resolve('u', 'r12', 'actioned') || '|' || pg_temp.handed('n'),
  'no case|reviewing|actioned|child_safety: She came to the school.', 'a report without a case is handed on with its own words');
SELECT pg_temp.ask('u', format('SELECT public.admin_meet_resolve_report(%L, %L, ''dismissed'', ''And again.'')', pg_temp.key(),
  (SELECT r.id FROM public.meet_reports r WHERE r.subject_user_id = pg_temp.uid('n') AND r.status = 'reviewing')));

-- ---------------------------------------------------------------------------
-- Refused as under 18, by their own date.
-- ---------------------------------------------------------------------------
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id) VALUES (pg_temp.uid('g'));
SELECT pg_temp.meetup('match', 'g', 2);
SELECT pg_temp.meetup('lastweek', 'g', -7);
SELECT pg_temp.meetup('lastyear', 'o', -300);
SELECT pg_temp.goes('a', 'match'), pg_temp.goes('g', 'beach'), pg_temp.goes('g', 'lastyear');
SELECT is(pg_temp.seen('c'), 'beach match', 'a meet-up of somebody Meet knows nothing about is listed');
SELECT is(pg_temp.ask('g', format('SELECT public.meet_check_in(%L, (now() - interval ''16 years'')::date, 1) ->> ''status''', pg_temp.key())),
  'refused', 'they check in at 16');
SELECT is(pg_temp.status('match') || '|' || pg_temp.told('a'), 'cancelled:approved|football match quiz',
  'their meet-up is called off and who was going is told');
SELECT is(pg_temp.seen('c') || '|' || pg_temp.join('c', 'match'), 'beach|ERR_MEETUP_NOT_FOUND', 'nobody finds or joins it');
SELECT is(pg_temp.places('g'), 'lastyear', 'they are not expected at anybody''s, and what is over stays as it was');
SELECT is(pg_temp.status('lastweek'), 'published:approved', 'theirs as well');
SELECT is(pg_temp.ask('g', format('SELECT count(*) FROM public.meetup_attendees(%L)', pg_temp.v('match'))), '0',
  'they read nobody''s name');
SELECT is(pg_temp.ask('a', format('SELECT count(*) FROM public.meetup_attendees(%L)', pg_temp.v('match'))), '2',
  'which the people who were going still do');

-- And by staff, who correct a date.
SELECT pg_temp.meetup('chess', 'd', 2);
SELECT pg_temp.goes('a', 'chess'), pg_temp.goes('d', 'beach');
SELECT is(pg_temp.ask('u', format('SELECT public.admin_meet_correct_birth_date(%L, %L, (now() - interval ''30 years'')::date, ''Passport seen.'') ->> ''status''',
            pg_temp.key(), pg_temp.uid('d'))), 'eligible', 'a super admin corrects a date to another adult one');
SELECT is(pg_temp.status('chess') || '|' || pg_temp.places('d'), 'published:approved|beach', 'which changes nothing');
SELECT is(pg_temp.ask('u', format('SELECT public.admin_meet_correct_birth_date(%L, %L, (now() - interval ''15 years'')::date, ''Passport seen.'') ->> ''status''',
            pg_temp.key(), pg_temp.uid('d'))), 'refused_minor', 'and then to under 18');
SELECT is(pg_temp.status('chess') || '|' || pg_temp.told('a') || '|' || coalesce(pg_temp.places('d'), 'no place'),
  'cancelled:approved|chess football match quiz|no place', 'which calls theirs off and gives up their places');

-- A suspension that is over does nothing, and neither does one that has not started.
SELECT pg_temp.goes('o', 'chess');
INSERT INTO public.meet_suspensions (user_id, reason_code, starts_at, ends_at, decided_by) VALUES
  (pg_temp.uid('o'), 'other', now() - interval '9 days', now() - interval '2 days', pg_temp.uid('u')),
  (pg_temp.uid('o'), 'other', now() + interval '9 days', now() + interval '12 days', pg_temp.uid('u'));
SELECT is(pg_temp.status('beach'), 'published:approved', 'a suspension that is not in force calls nothing off');

-- ---------------------------------------------------------------------------
-- A report that holds somebody can be misused, so the rule that watches for it counts these too.
-- ---------------------------------------------------------------------------
SELECT pg_temp.profile('b', 'Chidi');
SELECT is((SELECT count(*)::int FROM public.reports r WHERE r.reporter_id = pg_temp.uid('b') AND r.status = 'dismissed'
             AND r.reason_code IN ('underage', 'child_safety')), 3, 'one member''s three reports about a child were dismissed');
SELECT is(private.meet_risk_rules(), 1, 'which opens one case');
SELECT is((SELECT c.labels #>> '{0,rule_key}' FROM public.moderation_cases c
           WHERE c.author_id = pg_temp.uid('b') AND c.subject_kind = 'meet_profile'), 'report_abuse', 'about that member');

-- ---------------------------------------------------------------------------
-- A block: neither goes to the other's meet-ups any more. What is over stays as it was.
-- ---------------------------------------------------------------------------
INSERT INTO private.meet_testers (user_id) VALUES (pg_temp.uid('c'));
SELECT pg_temp.profile('c', 'Dayo');
SELECT pg_temp.meetup('karaoke', 'c', 2), pg_temp.meetup('oldies', 'c', -2), pg_temp.meetup('hike', 'a', 3),
       pg_temp.meetup('jazz', 'b', 3), pg_temp.meetup('kites', 'k', 3);
SELECT pg_temp.goes(x, 'karaoke') FROM unnest(ARRAY['a', 'b', 'k', 'o']) x;
SELECT pg_temp.goes('a', 'oldies'), pg_temp.goes('c', 'hike'), pg_temp.goes('c', 'jazz'), pg_temp.goes('c', 'kites');
-- Who is still going to a meet-up of c's, and what c reads there: the names, the host's with them, and the count.
CREATE FUNCTION pg_temp.going(p_on text) RETURNS text LANGUAGE sql AS $fn$
  SELECT (SELECT string_agg(p.who, '' ORDER BY p.who) FROM public.meetup_attendees x JOIN people p ON p.id = x.user_id
          WHERE x.meetup_id::text = pg_temp.v(p_on)) || '|'
         || pg_temp.ask('c', format('SELECT (SELECT count(*) FROM public.meetup_attendees(%L)) || '' names, '' || attendee_count || '' going'' FROM public.get_meetup(%L)',
              pg_temp.v(p_on), pg_temp.v(p_on)));
$fn$;
SELECT is(pg_temp.going('karaoke') || '|' || pg_temp.places('c'), 'abko|5 names, 4 going|hike jazz kites',
  'four people go to theirs, and they go to three of those people''s');
SELECT is(pg_temp.ask('c', format('SELECT public.report_meetup(%L, %L, ''spam'') ->> ''blocked''', pg_temp.key(), pg_temp.v('hike'))),
  'true', 'they report one and block its host');
SELECT is(pg_temp.going('karaoke') || '|' || pg_temp.places('c'), 'bko|4 names, 3 going|jazz kites', 'neither goes to the other''s any more');
SELECT is(pg_temp.ask('c', format('SELECT public.meet_block(%L, %L)', pg_temp.key(),
            (SELECT mp.id FROM public.meet_profiles mp WHERE mp.user_id = pg_temp.uid('b')))) || '|' || pg_temp.going('karaoke')
          || '|' || pg_temp.places('c'), '|ko|3 names, 2 going|kites', 'a block from Meet does the same');
SELECT is(pg_temp.ask('k', format('SELECT public.block_user(%L)', pg_temp.uid('c'))) || '|' || pg_temp.going('karaoke')
          || '|' || coalesce(pg_temp.places('c'), 'no place'), 'true|o|2 names, 1 going|no place',
  'and one from an errand, made by the other person');
SELECT is(pg_temp.going('oldies'), 'a|1 names, 1 going', 'what is over stays as it was');
SELECT is((SELECT count(*)::int FROM public.notifications n JOIN mv ON n.deep_link = '/meet/' || mv.val
           WHERE mv.name IN ('karaoke', 'hike', 'jazz', 'kites')), 0, 'nobody is told');
SELECT is(pg_temp.ask('k', format('SELECT public.unblock_user(%L)', pg_temp.uid('c'))) || '|' || pg_temp.going('karaoke'),
  'true|o|2 names, 1 going', 'and an unblock brings no place back');

-- ---------------------------------------------------------------------------
-- A host with no Meet profile, from the report to the end of it.
-- ---------------------------------------------------------------------------
SELECT is((SELECT count(*)::int FROM public.meet_profiles mp WHERE mp.user_id = pg_temp.uid('o')), 0, 'this host never joined Meet');
SELECT pg_temp.report('r13', 'c', 'beach', 'child_safety', 'He asks them how old they are.');
SELECT is(pg_temp.host_one('o') || '|' || pg_temp.resolve('s', 'r13', 'reviewing') || '|' || pg_temp.resolve('s', 'r13', 'actioned')
          || '|' || pg_temp.host_one('o'), 'ERR_MEET_UNAVAILABLE|reviewing|actioned|ERR_MEET_UNAVAILABLE',
  'they are held all the same, while support looks and after it is upheld');
INSERT INTO mv SELECT 'about_o', r.id::text FROM public.meet_reports r WHERE r.subject_user_id = pg_temp.uid('o') AND r.status = 'open';
INSERT INTO mv SELECT 'account', pg_temp.ask('t', format('SELECT public.admin_meet_report_detail(%L) ->> ''subject_user_id''', pg_temp.v('about_o')));
SELECT is(pg_temp.ask('t', format('SELECT public.admin_meet_suspend(%L, %L, now() + interval ''30 days'', ''child_safety'', NULL) ? ''suspension_id''',
            pg_temp.key(), pg_temp.v('account'))) || '|'
          || pg_temp.ask('t', format('SELECT public.admin_meet_resolve_report(%L, %L, ''suspended'', NULL) ->> ''status''', pg_temp.key(), pg_temp.v('about_o'))),
  'true|actioned', 'the account number in the report about them is enough to suspend them');
SELECT is(pg_temp.host_one('o') || '|' || pg_temp.join('o', 'kites'), 'ERR_MEET_SUSPENDED|ERR_MEET_SUSPENDED',
  'and with that report closed they still host and join nothing');

-- ---------------------------------------------------------------------------
-- More reports about a child are upheld on the same meet-up while Meet's own one about its host is not
-- decided yet. Whoever decides it reads the words of every one.
-- ---------------------------------------------------------------------------
-- What Meet still has to decide about the host of the dance: how it stands, who has it, why, and the
-- words, a long text by its length and its end.
CREATE FUNCTION pg_temp.about_host() RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg(concat_ws('|', r.status, coalesce(p.who, 'nobody'), r.reason_code,
                      CASE WHEN length(r.details) > 500 THEN length(r.details) || ' to ' || right(r.details, 16)
                           ELSE replace(r.details, E'\n\n', ' / ') END), ' + ' ORDER BY r.status)
  FROM public.meet_reports r LEFT JOIN people p ON p.id = r.taken_by
  WHERE r.subject_kind = 'meetup' AND r.subject_id = pg_temp.v('dance') AND r.status IN ('open', 'reviewing', 'escalated');
$fn$;
-- `p_who` reports the dance, and `p_by` takes the report and upholds it.
CREATE FUNCTION pg_temp.upheld(p_name text, p_who text, p_by text, p_reason text, p_words text) RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_done text;
BEGIN
  PERFORM pg_temp.report(p_name, p_who, 'dance', p_reason, p_words);
  -- One transaction gives them all the same time.
  UPDATE public.reports r SET created_at = now() - interval '1 hour'
    + make_interval(mins => (SELECT count(*)::integer FROM public.reports x WHERE x.meetup_id = r.meetup_id))
  WHERE r.id::text = pg_temp.v(p_name);
  v_done := pg_temp.resolve(p_by, p_name, 'reviewing') || ' ' || pg_temp.resolve(p_by, p_name, 'actioned');
  RETURN CASE WHEN v_done = 'reviewing actioned' THEN pg_temp.about_host() ELSE v_done END;
END $fn$;
SELECT pg_temp.meetup('dance', 'n', 2);
SELECT pg_temp.goes('a', 'dance'), pg_temp.goes('c', 'dance');
SELECT is(pg_temp.upheld('r14', 'b', 's', 'underage', 'Fifteen at most.'), 'open|nobody|underage|Fifteen at most.',
  'support upholds one, and Meet has a report about the host');
SELECT is(pg_temp.upheld('r15', 'a', 's', 'child_safety', 'She asked for my girl.'),
  'open|nobody|child_safety|Fifteen at most. / She asked for my girl.',
  'the next goes onto it, with its own words and the graver reason');
SELECT is(pg_temp.ask('t', format('SELECT public.admin_meet_take_report(%L, %L) ->> ''status''', pg_temp.key(),
            (SELECT r.id FROM public.meet_reports r WHERE r.subject_id = pg_temp.v('dance') AND r.status = 'open')))
          || '|' || pg_temp.alarm(), 'reviewing|ok:0:0', 'a Meet moderator takes it');
SELECT is(pg_temp.upheld('r16', 'c', 's', 'child_safety', 'And for mine.') || ' ' || pg_temp.alarm(),
  'open|nobody|child_safety|Fifteen at most. / She asked for my girl. / And for mine. fail:0:1',
  'one more, and it has to be taken again: whoever had it has not read that');
SELECT is(pg_temp.upheld('r17', 'a', 'u', 'underage', 'Her school says so.') || ' ' || pg_temp.alarm(),
  'reviewing|u|child_safety|Fifteen at most. / She asked for my girl. / And for mine. / Her school says so. ok:0:0',
  'it is theirs when somebody who can suspend upholds the next');
SELECT is(pg_temp.ask('u', format('SELECT public.admin_meet_resolve_report(%L, %L, ''escalated'', NULL) ->> ''status''', pg_temp.key(),
            (SELECT r.id FROM public.meet_reports r WHERE r.subject_id = pg_temp.v('dance') AND r.status = 'reviewing')))
          || ' ' || pg_temp.upheld('r18', 'c', 's', 'child_safety', repeat('x', 1996) || ' end') || ' ' || pg_temp.alarm(),
  'escalated escalated|u|child_safety|Fifteen at most. / She asked for my girl. / And for mine. / Her school says so.'
  || ' + open|nobody|child_safety|2000 to xxxxxxxxxxxx end fail:0:1',
  'an escalated one pages nobody, so the next opens its own, and a long one is there to the end');
-- One that has lost its case brings its own words only.
SELECT pg_temp.report('r19', 'a', 'dance', 'underage', 'Ask her teacher.');
UPDATE public.reports SET case_id = NULL WHERE id::text = pg_temp.v('r19');
SELECT is(pg_temp.resolve('s', 'r19', 'reviewing') || '|' || pg_temp.resolve('s', 'r19', 'actioned'), 'reviewing|actioned',
  'one more is upheld');
SELECT is((SELECT concat_ws('|', r.reason_code, length(r.details), replace(right(r.details, 22), E'\n\n', ' / '))
           FROM public.meet_reports r WHERE r.subject_id = pg_temp.v('dance') AND r.status = 'open'),
  'child_safety|2000| end / Ask her teacher.', 'and its words are added to what is there');

-- ---------------------------------------------------------------------------
-- A permanent ban waits for a second signature, which can come after the first suspension has run out.
-- ---------------------------------------------------------------------------
INSERT INTO mv SELECT 'ban', pg_temp.ask('t', format('SELECT public.admin_meet_suspend(%L, %L, NULL, ''child_safety'', NULL) ->> ''approval_id''',
  pg_temp.key(), pg_temp.uid('k')));
SELECT is(pg_temp.status('kites'), 'cancelled:approved', 'a ban that is asked for suspends at once');
UPDATE public.meet_suspensions SET starts_at = now() - interval '31 days', ends_at = now() - interval '1 day'
WHERE user_id = pg_temp.uid('k');
SELECT pg_temp.meetup('picnic', 'k', 2);
SELECT pg_temp.goes('a', 'picnic'), pg_temp.goes('k', 'hike');
SELECT is(pg_temp.seen('c'), 'karaoke picnic', 'a month later nobody has signed, and they host again');
SELECT is(pg_temp.ask('u', format('SELECT public.admin_meet_approve_ban(%L, %L) ->> ''permanent''', pg_temp.key(), pg_temp.v('ban')))
          || '|' || pg_temp.status('picnic') || '|' || (pg_temp.told('a') LIKE '%picnic%') || '|' || coalesce(pg_temp.places('k'), 'no place'),
  'true|cancelled:approved|true|no place', 'the signature calls that off as well, tells who was going, and gives up their places');

-- One that was being made while they were turned away arrives after what they hosted was called off.
SELECT pg_temp.meetup('swim', 'h', 2), pg_temp.meetup('race', 'g', 2);
SELECT is(pg_temp.seen('c') || '|' || pg_temp.join('c', 'swim') || '|' || pg_temp.join('c', 'race'),
  'karaoke|ERR_MEETUP_NOT_FOUND|ERR_MEETUP_NOT_FOUND', 'nobody finds or joins one of somebody suspended or refused');
SELECT is(pg_temp.seen('h') LIKE '%swim%', true, 'but its host does, as with a hold');

SELECT * FROM finish();
ROLLBACK;
