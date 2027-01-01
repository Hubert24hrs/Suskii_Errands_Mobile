-- Item 10 of the fix round (20261222130400): what the console's Meet safety page stands on.
--
-- What has to hold: a reviewer sees whose content it is, why a photo waits, whether another account
-- has the same picture and, for a child-safety matter, the whole profile; the person's summary has
-- what an appeal needs and still nothing they wrote; a photo status of somebody who appears under 18
-- starts the same review as a profile photo; and taking a report asks for no fresh code, stops the
-- alarm, says who has it, and is nobody's to do with a report they filed or one about themselves.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(56);

INSERT INTO auth.users (id, phone) VALUES
  ('e1811111-1111-4111-8111-153153153153', '2348000015301'),   -- A: reports
  ('e1822222-2222-4222-8222-153153153153', '2348000015302'),   -- B: reported
  ('e1833333-3333-4333-8333-153153153153', '2348000015303'),   -- C: has B's picture, posts a status
  ('e1861111-1111-4111-8111-153153153153', '2348000015311'),   -- M: meet moderator, NG, in Meet too
  ('e1862222-2222-4222-8222-153153153153', '2348000015312'),   -- K: meet moderator, KE
  ('e1863333-3333-4333-8333-153153153153', '2348000015313'),   -- S: super admin
  ('e1864444-4444-4444-8444-153153153153', '2348000015314');   -- T: support agent, NG
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e18%-153153153153';
UPDATE public.profiles SET display_name = 'Musa Idris' WHERE user_id = 'e1861111-1111-4111-8111-153153153153';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e1861111-1111-4111-8111-153153153153', ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('e1862222-2222-4222-8222-153153153153', ARRAY['meet_moderator']::public.admin_role[], ARRAY['KE']::char(2)[]),
  ('e1863333-3333-4333-8333-153153153153', ARRAY['super_admin']::public.admin_role[], NULL),
  ('e1864444-4444-4444-8444-153153153153', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]);
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id) SELECT id FROM auth.users WHERE id::text LIKE 'e18%-153153153153';

-- Acts as `p_who`, a letter above. `p_fresh` false: the code was entered an hour ago.
CREATE FUNCTION pg_temp.uid(p_who text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT (CASE p_who WHEN 'a' THEN 'e1811111-1111-4111-8111-153153153153'
                     WHEN 'b' THEN 'e1822222-2222-4222-8222-153153153153'
                     WHEN 'c' THEN 'e1833333-3333-4333-8333-153153153153'
                     WHEN 'm' THEN 'e1861111-1111-4111-8111-153153153153'
                     WHEN 'k' THEN 'e1862222-2222-4222-8222-153153153153'
                     WHEN 's' THEN 'e1863333-3333-4333-8333-153153153153'
                     WHEN 't' THEN 'e1864444-4444-4444-8444-153153153153' END)::uuid;
$fn$;
CREATE FUNCTION pg_temp.act(p_who text, p_aal text DEFAULT 'aal2', p_fresh boolean DEFAULT true)
RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    (jsonb_build_object('sub', pg_temp.uid(p_who), 'role', 'authenticated', 'aal', p_aal)
     || CASE WHEN p_aal = 'aal2' THEN jsonb_build_object('amr', jsonb_build_array(jsonb_build_object(
          'method', 'totp', 'timestamp', extract(epoch FROM now()
            - CASE WHEN p_fresh THEN interval '0' ELSE interval '1 hour' END)::bigint)))
        ELSE '{}'::jsonb END)::text, true);
  SELECT NULL::void;
$fn$;
CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
CREATE TEMP TABLE got (name text PRIMARY KEY, val jsonb);
GRANT ALL ON ids, got TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.got(p_name text) RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT val FROM got WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.photo(p_name text, p_profile uuid, p_position integer, p_picture text, p_status text)
RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO ids VALUES (p_name, gen_random_uuid());
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width, height, mime, status)
  SELECT i.id, p_profile, p_position, p_profile || '/p/' || i.id || '.jpg', p_profile || '/pt/' || i.id || '.jpg',
         sha256(convert_to(p_picture, 'UTF8')), 1080, 1350, 'image/jpeg', p_status
  FROM ids i WHERE i.name = p_name;
$fn$;
CREATE FUNCTION pg_temp.path(p_photo text) RETURNS text LANGUAGE sql AS $fn$
  SELECT ph.media_path FROM public.meet_photos ph WHERE ph.id = pg_temp.id(p_photo);
$fn$;

INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
SELECT pg_temp.uid(w), 'eligible', '1996-06-06', 1 FROM unnest(ARRAY['a', 'b', 'c', 'm']) w;
INSERT INTO public.meet_profiles (user_id, country_code, first_name, bio, gender, area_geohash, area_point,
                                  area_set_at, area_city_code)
SELECT pg_temp.uid(x.w), 'NG', x.n, x.bio, 'woman', c.cell,
       extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(c.cell), 4326)::extensions.geography,
       now() - interval '1 day', 'lagos'
FROM (VALUES ('a', 'Ada', NULL), ('b', 'Bisi', 'Third year at Queens College'), ('c', 'Chika', NULL),
             ('m', 'Mina', NULL)) x (w, n, bio),
     (SELECT extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5) AS cell) c;
INSERT INTO ids SELECT x.w, mp.id FROM unnest(ARRAY['a', 'b', 'c', 'm']) x (w)
JOIN public.meet_profiles mp ON mp.user_id = pg_temp.uid(x.w);
SELECT pg_temp.photo('a_photo', pg_temp.id('a'), 0, 'a', 'approved');
SELECT pg_temp.photo('m_photo', pg_temp.id('m'), 0, 'm', 'approved');
SELECT pg_temp.photo('c_photo', pg_temp.id('c'), 0, 'the same picture', 'approved');
SELECT pg_temp.photo('b_photo', pg_temp.id('b'), 0, 'b', 'approved');
SELECT pg_temp.photo('b_refused', pg_temp.id('b'), 1, 'b dark', 'rejected');
SELECT pg_temp.photo('b_waiting', pg_temp.id('b'), 2, 'the same picture', 'pending_review');
SELECT pg_temp.photo('b_down', pg_temp.id('b'), 3, 'b taken down', 'removed');
SELECT pg_temp.photo('b_own', pg_temp.id('b'), 3, 'b removed it herself', 'removed');
UPDATE public.meet_photos ph SET reason_code = x.r, reviewed_by = pg_temp.uid('s'), reviewed_at = now() - x.ago
FROM (VALUES ('b_refused', 'low_quality', interval '1 hour'), ('b_down', 'explicit', interval '2 hours')) x (n, r, ago)
WHERE ph.id = pg_temp.id(x.n);
SELECT private.meet_refresh_profile(id) FROM ids WHERE name IN ('a', 'b', 'c', 'm');
UPDATE public.meet_profiles SET discoverable = true WHERE user_id::text LIKE 'e18%-153153153153';
INSERT INTO ids VALUES ('b_held', gen_random_uuid()), ('b_prompt', gen_random_uuid());
INSERT INTO public.meet_prompts (id, profile_id, prompt_key, answer, position, moderation)
SELECT pg_temp.id(x.n), pg_temp.id('b'), x.k, x.a, x.p, x.m
FROM (VALUES ('b_held', 'green_flag', 'Back to ss2 on Monday', 0, 'held'),
             ('b_prompt', 'perfect_weekend', 'Homework, then choir', 1, 'clean')) x (n, k, a, p, m);

-- ---------------------------------------------------------------------------
-- The queue.
-- ---------------------------------------------------------------------------
INSERT INTO ids SELECT 'case_photo', private.open_moderation_case('meet_photo', pg_temp.id('b_waiting')::text, pg_temp.uid('b'),
  '{"action": "hold", "labels": [{"review": "photo", "first_photo": false, "scan": "flagged", "found": ["adult"]}]}');
INSERT INTO ids SELECT 'case_child', private.open_moderation_case('meet_prompt', pg_temp.id('b_held')::text, pg_temp.uid('b'),
  '{"action": "hold", "labels": [{"review": "text", "surface": "prompt", "category": "underage"}]}');
INSERT INTO ids SELECT 'case_text', private.open_moderation_case('meet_profile', pg_temp.id('c')::text, pg_temp.uid('c'),
  '{"action": "hold", "labels": [{"review": "text", "surface": "bio", "category": "solicitation"}]}');
SELECT pg_temp.act('m');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT i.name, q.context FROM public.admin_meet_moderation_queue() q JOIN ids i ON i.id = q.case_id;
RESET ROLE;
SELECT is((SELECT jsonb_agg(DISTINCT val -> 'author_user_id') FROM got WHERE name IN ('case_photo', 'case_child')),
  to_jsonb(ARRAY[pg_temp.uid('b')]), 'a case says whose account it is: the summary and a suspension are asked by it');
SELECT is(pg_temp.got('case_photo') -> 'photo_label',
  '{"review": "photo", "first_photo": false, "scan": "flagged", "found": ["adult"]}'::jsonb,
  'a photo says why it waits');
SELECT is(pg_temp.got('case_photo') -> 'same_picture_accounts', '1'::jsonb, 'and that another account has the same picture');
SELECT is(pg_temp.got('case_photo') -> 'profile_now', 'null'::jsonb, 'an ordinary photo shows no more of the person');
SELECT is(ARRAY[pg_temp.got('case_child') #>> '{profile_now,snapshot,first_name}',
                pg_temp.got('case_child') #>> '{profile_now,snapshot,bio}'],
  ARRAY['Bisi', 'Third year at Queens College'], 'a held text that sounds under 18 comes with the whole profile');
SELECT set_eq($$SELECT jsonb_array_elements_text(val #> '{profile_now,media}') FROM got WHERE name = 'case_child'$$,
  ARRAY[pg_temp.path('b_photo'), pg_temp.path('b_waiting')], 'and the photos on it, never a refused one');
SELECT is((SELECT jsonb_agg(val -> k) FROM got, unnest(ARRAY['photo_label', 'same_picture_accounts', 'profile_now']) k
           WHERE name = 'case_text'), '[null, null, null]'::jsonb, 'any other held text has none of the three');

-- ---------------------------------------------------------------------------
-- One report.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('a', 'aal1');
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'r_child', (public.meet_report('key-153-report-00001', 'meet_prompt', pg_temp.id('b_prompt')::text,
  'underage', 'She says she is in school', false) ->> 'report_id')::uuid;
INSERT INTO ids SELECT 'r_rude', (public.meet_report('key-153-report-00002', 'meet_profile', pg_temp.id('b')::text,
  'harassment', NULL, false) ->> 'report_id')::uuid;
RESET ROLE;
SELECT pg_temp.act('m');
SET LOCAL ROLE authenticated;
INSERT INTO got VALUES ('r_child', public.admin_meet_report_detail(pg_temp.id('r_child'))),
                       ('r_rude', public.admin_meet_report_detail(pg_temp.id('r_rude')));
RESET ROLE;
SELECT ok(pg_temp.got('r_child') #> '{evidence,snapshot}' ? 'answer' AND NOT pg_temp.got('r_child') #> '{evidence,snapshot}' ? 'bio',
  'a report about one answer keeps only the answer as evidence');
SELECT is(pg_temp.got('r_child') #>> '{subject_now,profile_now,snapshot,bio}', 'Third year at Queens College',
  'so a child-safety one also brings the profile as it is now');
SELECT set_eq($$SELECT jsonb_array_elements_text(val #> '{subject_now,profile_now,media}') FROM got WHERE name = 'r_child'$$,
  ARRAY[pg_temp.path('b_photo'), pg_temp.path('b_waiting')], 'with its photos');
SELECT pg_temp.act('m');
SELECT ok(private.meet_media_visible_to(pg_temp.path('b_photo'), pg_temp.uid('m')), 'which the reviewer may open');
SELECT is(pg_temp.got('r_rude') #> '{subject_now,profile_now}', 'null'::jsonb, 'any other report does not');

-- ---------------------------------------------------------------------------
-- The person.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('m');
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.admin_meet_suspend('key-153-suspend-0001', %L, now() + interval '7 days', 'harassment',
  'Two members, the same words')$$, pg_temp.uid('b')), 'a moderator suspends B');
SELECT is(public.admin_meet_resolve_report('key-153-resolve-0001', pg_temp.id('r_rude'), 'suspended', NULL) ->> 'status',
  'actioned', 'and closes that report');
INSERT INTO got VALUES ('r_closed', public.admin_meet_report_detail(pg_temp.id('r_rude'))),
                       ('b', public.admin_meet_user_summary(pg_temp.uid('b')));
RESET ROLE;
SELECT is(pg_temp.got('r_closed') ->> 'resolved_by', pg_temp.uid('m')::text, 'the report says who closed it');
SELECT is((SELECT jsonb_agg(p - 'decided_at') FROM jsonb_array_elements(pg_temp.got('b') -> 'refused_photos') p),
  jsonb_build_array(
    jsonb_build_object('photo_id', pg_temp.id('b_refused'), 'status', 'rejected', 'media_path', pg_temp.path('b_refused'),
                       'thumb_path', pg_temp.id('b') || '/pt/' || pg_temp.id('b_refused') || '.jpg',
                       'reason_code', 'low_quality', 'review_source', 'person', 'decided_by', pg_temp.uid('s')),
    jsonb_build_object('photo_id', pg_temp.id('b_down'), 'status', 'removed', 'media_path', NULL, 'thumb_path', NULL,
                       'reason_code', 'explicit', 'review_source', 'person', 'decided_by', pg_temp.uid('s'))),
  'the summary lists the photos staff refused or took down, why and who, and not one she removed');
SELECT set_eq($$SELECT x.report_id, x.reason_code, x.status, x.outcome
                FROM got, jsonb_to_recordset(got.val -> 'recent_reports')
                       AS x (report_id uuid, reason_code text, status text, outcome text)
                WHERE got.name = 'b'$$,
  format($$VALUES (%L::uuid, 'underage', 'open', NULL), (%L, 'harassment', 'actioned', 'suspended')$$,
         pg_temp.id('r_child'), pg_temp.id('r_rude')), 'the reports about them, by id');
SELECT is(ARRAY[pg_temp.got('b') #>> '{suspensions,0,decided_by}', pg_temp.got('b') #>> '{suspensions,0,note}'],
  ARRAY[pg_temp.uid('m')::text, 'Two members, the same words'], 'and who suspended them and why');
SELECT ok(pg_temp.got('b')::text !~ '(birth|seeking|prefs|first_name|bio|Queens|choir)', 'and still nothing they wrote');
SELECT pg_temp.act('t');
SET LOCAL ROLE authenticated;
SELECT set_eq(format('SELECT jsonb_object_keys(public.admin_meet_user_summary(%L))', pg_temp.uid('b')),
  ARRAY['has_profile', 'status', 'suspended_until'], 'support still gets three fields');
RESET ROLE;

-- Whose police to call. An emergency number reaches the country the phone is in.
UPDATE public.profiles SET country_code = 'RW' WHERE user_id = pg_temp.uid('b');
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is((SELECT (d ->> 'subject_country_code') || '|' || (d ->> 'reporter_country_code')
           FROM public.admin_meet_report_detail(pg_temp.id('r_child')) d), 'RW|NG',
  'a report says which country each of the two is in');
SELECT is(public.admin_meet_user_summary(pg_temp.uid('b')) ->> 'country_code', 'RW', 'so does the summary');
SELECT is((SELECT q.context ->> 'author_country_code' FROM public.admin_meet_moderation_queue() q
           WHERE q.case_id = pg_temp.id('case_child')), 'RW', 'and a case, which may have no report');
RESET ROLE;
UPDATE public.profiles SET country_code = 'NG' WHERE user_id = pg_temp.uid('b');

-- ---------------------------------------------------------------------------
-- A photo status of somebody who appears under 18.
-- ---------------------------------------------------------------------------
INSERT INTO ids SELECT n, gen_random_uuid() FROM unnest(ARRAY['st_child', 'st_rude']) n;
INSERT INTO ids SELECT 'st_child_small', md5(id::text || ':thumb')::uuid FROM ids WHERE name = 'st_child';
INSERT INTO public.meet_statuses (id, profile_id, kind, body, media_path, thumb_path, audience, state, expires_at)
SELECT i.id, pg_temp.id(x.w), 'photo', x.body, pg_temp.id(x.w) || '/s/' || i.id || '.jpg',
       pg_temp.id(x.w) || '/s/' || md5(i.id::text || ':thumb')::uuid || '.jpg', 'matches', 'pending_review',
       now() + interval '20 hours'
FROM (VALUES ('st_child', 'c', 'First day back'), ('st_rude', 'a', NULL)) x (n, w, body) JOIN ids i ON i.name = x.n;
INSERT INTO ids SELECT 'case_' || x.n, private.open_moderation_case('meet_status', pg_temp.id(x.n)::text, pg_temp.uid(x.w),
  '{"action": "hold", "labels": [{"review": "photo", "scan": "unavailable", "reason": "refused"}]}')
FROM (VALUES ('st_child', 'c'), ('st_rude', 'a')) x (n, w);
SELECT pg_temp.act('m');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'content_st_child', q.content FROM public.admin_meet_moderation_queue('meet_status') q
WHERE q.case_id = pg_temp.id('case_st_child');
SELECT is(ARRAY[pg_temp.got('content_st_child') ->> 'media_path', pg_temp.got('content_st_child') ->> 'thumb_path'],
  ARRAY[pg_temp.id('c') || '/s/' || pg_temp.id('st_child') || '.jpg',
        pg_temp.id('c') || '/s/' || pg_temp.id('st_child_small') || '.jpg'],
  'a photo status comes with its small copy too: the two are separate files, and either can be the reason it waits');
SELECT ok(private.meet_media_visible_to(pg_temp.got('content_st_child') ->> 'thumb_path', pg_temp.uid('m')),
  'which the reviewer may open');
SELECT is(ARRAY[public.admin_meet_decide_case('key-153-decide-00001', pg_temp.id('case_st_child'), true, 'underage_appearance') ->> 'status',
                public.admin_meet_decide_case('key-153-decide-00002', pg_temp.id('case_st_rude'), true, 'explicit') ->> 'status'],
  ARRAY['upheld', 'upheld'], 'a moderator refuses two photo statuses, one because the person appears under 18');
RESET ROLE;
SELECT is((SELECT array_agg(s.state ORDER BY i.name) FROM public.meet_statuses s JOIN ids i ON i.id = s.id
           WHERE i.name IN ('st_child', 'st_rude')), ARRAY['removed', 'removed'], 'both come down');
SELECT is((SELECT hold_reason FROM public.meet_profiles WHERE id = pg_temp.id('c')), 'underage_report',
  'the one who appears under 18 is out of discovery');
INSERT INTO ids SELECT 'r_status', r.id FROM public.meet_reports r WHERE r.subject_user_id = pg_temp.uid('c');
SELECT results_eq(
  format($$SELECT r.origin, r.subject_kind, r.subject_id, r.reason_code, r.priority::int, r.status, r.held_subject
           FROM public.meet_reports r WHERE r.id = %L$$, pg_temp.id('r_status')),
  format($$VALUES ('system'::text, 'meet_status'::text, %L::text, 'underage'::text, 1, 'open'::text, true)$$, pg_temp.id('st_child')),
  'and a child-safety report waits for a decision about them');
SELECT is((SELECT ev.media_copies FROM public.meet_report_evidence ev WHERE ev.report_id = pg_temp.id('r_status')),
  (SELECT array_agg(pg_temp.id('c') || '/e/' || pg_temp.id('r_status') || '/' || pg_temp.id(f) || '.jpg' ORDER BY f)
   FROM unnest(ARRAY['st_child', 'st_child_small']) f),
  'with a copy of the picture and of its small copy');
SELECT set_eq($$SELECT o.payload -> 'preserve' FROM private.outbox o
                WHERE o.event_type = 'storage.erase_object' AND o.payload ->> 'path' LIKE pg_temp.id('c') || '/s/%'$$,
  $$SELECT jsonb_build_array(jsonb_build_object('from', pg_temp.id('c') || '/s/' || pg_temp.id(f) || '.jpg',
      'to', pg_temp.id('c') || '/e/' || pg_temp.id('r_status') || '/' || pg_temp.id(f) || '.jpg'))
    FROM unnest(ARRAY['st_child', 'st_child_small']) f$$,
  'both made before the files are erased');
SELECT is((SELECT hold_reason IS NULL FROM public.meet_profiles WHERE id = pg_temp.id('a'))
          AND NOT EXISTS (SELECT 1 FROM public.meet_reports WHERE subject_user_id = pg_temp.uid('a')), true,
  'any other reason takes the status down and no more');
SELECT pg_temp.act('m');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_report_detail(pg_temp.id('r_status')) #>> '{evidence,snapshot,body}', 'First day back',
  'the reviewer reads the words that were on it');
SELECT ok(private.meet_media_visible_to(pg_temp.id('c') || '/e/' || pg_temp.id('r_status') || '/' || pg_temp.id('st_child') || '.jpg',
                                        pg_temp.uid('m')), 'and may open the copy');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Taking a report.
-- ---------------------------------------------------------------------------
INSERT INTO got VALUES ('alarm', public.get_safety_alarm());
SELECT pg_temp.act('t');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_take_report(%L, %L)', 'key-153-take-t000001', pg_temp.id('r_child')),
  '42501', 'ERR_PERMISSION_DENIED', 'support cannot take a Meet report');
RESET ROLE;
SELECT pg_temp.act('m', 'aal1');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_take_report(%L, %L)', 'key-153-take-m000001', pg_temp.id('r_child')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor can a moderator signed in without a code');
RESET ROLE;
SELECT pg_temp.act('k');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_take_report(%L, %L)', 'key-153-take-k000001', pg_temp.id('r_child')),
  'P0001', 'ERR_MEET_REPORT_NOT_FOUND', 'nor one from another country');
RESET ROLE;
SELECT pg_temp.act('m', 'aal2', false);
SET LOCAL ROLE authenticated;
SELECT is((SELECT jsonb_build_array(r -> 'taken_by', r -> 'taken_by_first_name', r -> 'taken_at')
           FROM public.admin_meet_report_queue('open') r WHERE r ->> 'report_id' = pg_temp.id('r_child')::text),
  '[null, null, null]'::jsonb, 'while it waits nobody has it');
SELECT is(public.admin_meet_take_report('key-153-take-m000002', pg_temp.id('r_child')),
  jsonb_build_object('report_id', pg_temp.id('r_child'), 'status', 'reviewing'),
  'a moderator takes it with the code they signed in with an hour ago');
SELECT is(public.admin_meet_take_report('key-153-take-m000002', pg_temp.id('r_child')) ->> 'status', 'reviewing',
  'a retry gets the same answer');
SELECT throws_ok(format('SELECT public.admin_meet_take_report(%L, %L)', 'key-153-take-m000002', pg_temp.id('r_status')),
  'P0001', 'ERR_IDEMPOTENCY_KEY_REUSED', 'and one key is for one report');
SELECT is((SELECT count(*)::int FROM public.admin_meet_report_queue('reviewing') r
           WHERE r ->> 'report_id' = pg_temp.id('r_child')::text), 1, 'it is in the list of taken ones');
SELECT is((SELECT concat_ws('|', r ->> 'taken_by', r ->> 'taken_by_first_name', (r ->> 'taken_at')::timestamptz = now())
           FROM public.admin_meet_report_queue('reviewing') r WHERE r ->> 'report_id' = pg_temp.id('r_child')::text),
  pg_temp.uid('m') || '|Musa|t', 'with who has it and since when');
SELECT is((SELECT concat_ws('|', d ->> 'taken_by', d ->> 'taken_by_first_name', (d ->> 'taken_at')::timestamptz = now())
           FROM public.admin_meet_report_detail(pg_temp.id('r_child')) d), pg_temp.uid('m') || '|Musa|t', 'as when it is opened');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM audit.log
           WHERE action = 'meet.report.take' AND target_id = pg_temp.id('r_child')::text AND actor_id = pg_temp.uid('m')
             AND before ->> 'status' = 'open' AND after ->> 'status' = 'reviewing'), 1, 'taking it is in the audit log, once');
SELECT is((pg_temp.got('alarm') ->> 'meet_child_safety_open')::int
          - (public.get_safety_alarm() ->> 'meet_child_safety_open')::int, 1, 'and the alarm stops counting it');
SELECT is((SELECT hold_reason FROM public.meet_profiles WHERE id = pg_temp.id('b')), 'underage_report',
  'B stays held: nothing is decided yet');
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_take_report(%L, %L)', 'key-153-take-s000001', pg_temp.id('r_child')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'a second person is told that somebody has it');
SELECT throws_ok(format('SELECT public.admin_meet_take_report(%L, %L)', 'key-153-take-s000002', pg_temp.id('r_rude')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'and a closed one is not reopened');
SELECT is(public.admin_meet_resolve_report('key-153-resolve-0002', pg_temp.id('r_child'), 'escalated', NULL) ->> 'status',
  'escalated', 'whoever has it can decide');
SELECT throws_ok(format('SELECT public.admin_meet_take_report(%L, %L)', 'key-153-take-s000003', pg_temp.id('r_child')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'an escalated one stays escalated');
SELECT throws_ok($$SELECT public.admin_meet_take_report('key-153-take-s000004', gen_random_uuid())$$,
  'P0001', 'ERR_MEET_REPORT_NOT_FOUND', 'an unknown one is not found');
SELECT throws_ok($$SELECT public.admin_meet_take_report('key-153-take-s000005', NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'and none is not a report');
RESET ROLE;

-- The moderator's own.
SELECT pg_temp.act('a', 'aal1');
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'r_about_m', (public.meet_report('key-153-report-00003', 'meet_profile', pg_temp.id('m')::text,
  'harassment', NULL, false) ->> 'report_id')::uuid;
RESET ROLE;
SELECT pg_temp.act('m');
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'r_by_m', (public.meet_report('key-153-report-00004', 'meet_profile', pg_temp.id('a')::text,
  'spam', NULL, false) ->> 'report_id')::uuid;
SELECT throws_ok(format('SELECT public.admin_meet_take_report(%L, %L)', 'key-153-take-m000003', pg_temp.id('r_about_m')),
  'P0001', 'ERR_MEET_REPORT_NOT_FOUND', 'a moderator does not find a report about themselves');
SELECT throws_ok(format('SELECT public.admin_meet_take_report(%L, %L)', 'key-153-take-m000004', pg_temp.id('r_by_m')),
  '42501', 'ERR_PERMISSION_DENIED', 'and cannot take one they filed');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.meet_reports
           WHERE id IN (pg_temp.id('r_about_m'), pg_temp.id('r_by_m')) AND status = 'open'), 2, 'both wait for somebody else');

SELECT * FROM finish();
ROLLBACK;
