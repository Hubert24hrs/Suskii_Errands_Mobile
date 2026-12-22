-- 20261222150700: a Meet chat that has ended can still be reported. Leaving a chat was a way out of a
-- report: the messages were kept for 30 days, and nothing led to them.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(28);

INSERT INTO auth.users (id, phone) VALUES
  ('e7811111-1111-4111-8111-178178178178', '2348000017801'),   -- A: Ada, who reports
  ('e7822222-2222-4222-8222-178178178178', '2348000017802'),   -- B: writes and unmatches
  ('e7833333-3333-4333-8333-178178178178', '2348000017803'),   -- C: writes and blocks
  ('e7844444-4444-4444-8444-178178178178', '2348000017804'),   -- D: writes and deletes the profile
  ('e7855555-5555-4555-8555-178178178178', '2348000017805'),   -- E: never wrote, unmatches
  ('e7866666-6666-4666-8666-178178178178', '2348000017806'),   -- F: still chatting with Ada
  ('e7877777-7777-4777-8777-178178178178', '2348000017807'),   -- G: suspended, the chat is still open
  ('e7888888-8888-4888-8888-178178178178', '2348000017808');   -- S: super admin
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e78%-178178178178';
UPDATE public.feature_flags SET enabled = true WHERE key IN ('meet.v5', 'meet.chat') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'e78%-178178178178';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e7888888-8888-4888-8888-178178178178', ARRAY['super_admin']::public.admin_role[], NULL);

CREATE TEMP TABLE who (name text PRIMARY KEY, u uuid, id uuid);
CREATE TEMP TABLE chats (name text PRIMARY KEY, id uuid);
GRANT ALL ON who, chats TO authenticated;

CREATE FUNCTION pg_temp.act(p_name text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', (SELECT u FROM who WHERE name = p_name), 'role', 'authenticated',
                       'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

CREATE FUNCTION pg_temp.member(p_name text, p_user uuid, p_first text) RETURNS void
LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', '1994-05-01', 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash, area_point,
                                    area_set_at, area_city_code, last_active_on)
  VALUES (p_user, 'NG', p_first, 's14mh',
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash('s14mh'), 4326)::extensions.geography,
          now() - interval '1 day', 'lagos', private.meet_local_today(p_user))
  RETURNING id INTO v_profile;
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                  height, mime, status)
  VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg',
          v_profile || '/pt/' || v_photo || '.jpg', sha256(convert_to(p_first, 'UTF8')), 1080, 1350,
          'image/jpeg', 'approved');
  PERFORM private.meet_refresh_profile(v_profile);
  UPDATE public.meet_profiles SET discoverable = true WHERE id = v_profile;
  INSERT INTO who VALUES (p_name, p_user, v_profile);
END $fn$;
SELECT pg_temp.member('a', 'e7811111-1111-4111-8111-178178178178', 'Ada');
SELECT pg_temp.member('b', 'e7822222-2222-4222-8222-178178178178', 'Bayo');
SELECT pg_temp.member('c', 'e7833333-3333-4333-8333-178178178178', 'Chidi');
SELECT pg_temp.member('d', 'e7844444-4444-4444-8444-178178178178', 'Dupe');
SELECT pg_temp.member('e', 'e7855555-5555-4555-8555-178178178178', 'Emeka');
SELECT pg_temp.member('f', 'e7866666-6666-4666-8666-178178178178', 'Femi');
SELECT pg_temp.member('g', 'e7877777-7777-4777-8777-178178178178', 'Gozie');
INSERT INTO who VALUES ('s', 'e7888888-8888-4888-8888-178178178178', NULL);

CREATE FUNCTION pg_temp.pair(p_with text) RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_me    uuid := (SELECT id FROM who WHERE name = 'a');
  v_them  uuid := (SELECT id FROM who WHERE name = p_with);
  v_match uuid;
BEGIN
  INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
  VALUES (least(v_me, v_them), greatest(v_me, v_them), 'mutual_like', now() + interval '24 hours')
  RETURNING id INTO v_match;
  INSERT INTO chats VALUES (p_with, private.meet_open_conversation(v_match));
END $fn$;
SELECT pg_temp.pair(n) FROM unnest(ARRAY['b', 'c', 'd', 'e', 'f', 'g']) n;

-- What everybody writes, through the real function.
CREATE FUNCTION pg_temp.says(p_who text, p_chat text, p_body text) RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_who);
  PERFORM public.meet_send_message('key-178-' || p_who || '-' || p_chat || '-' || md5(p_body),
                                   (SELECT id FROM chats WHERE name = p_chat), p_body, 'text');
END $fn$;
SELECT pg_temp.says('a', 'b', 'Hi Bayo');
SELECT pg_temp.says('b', 'b', 'You are worthless');
SELECT pg_temp.says('b', 'b', 'Nobody wants you here');
SELECT pg_temp.says('c', 'c', 'Send me your address now');
SELECT pg_temp.says('d', 'd', 'I know where you live');
SELECT pg_temp.says('a', 'e', 'Hello Emeka');
SELECT pg_temp.says('f', 'f', 'Good morning');
SELECT pg_temp.says('g', 'g', 'Buy my course');

SELECT pg_temp.act('a');
SET LOCAL ROLE authenticated;
SELECT is_empty($$SELECT * FROM public.meet_ended_chats()$$, 'while the chats are open there is nothing to list');
RESET ROLE;

-- Bayo unmatches, Chidi blocks, Dupe deletes the profile, Emeka unmatches; Gozie is suspended.
SELECT pg_temp.act('b');
SELECT public.meet_unmatch('key-178-unmatch-b-00001', m.id) FROM public.meet_matches m
JOIN public.meet_conversations c ON c.match_id = m.id WHERE c.id = (SELECT id FROM chats WHERE name = 'b');
SELECT pg_temp.act('c');
SELECT public.meet_block('key-178-block-c-0000001', (SELECT id FROM who WHERE name = 'a'));
SELECT pg_temp.act('d');
SELECT public.meet_delete_profile('key-178-delete-d-000001');
SELECT pg_temp.act('e');
SELECT public.meet_unmatch('key-178-unmatch-e-00001', m.id) FROM public.meet_matches m
JOIN public.meet_conversations c ON c.match_id = m.id WHERE c.id = (SELECT id FROM chats WHERE name = 'e');
INSERT INTO public.meet_suspensions (user_id, reason_code, ends_at, decided_by, note)
VALUES ((SELECT u FROM who WHERE name = 'g'), 'scam', now() + interval '30 days',
        (SELECT u FROM who WHERE name = 's'), 'Sold courses in chats');

SELECT pg_temp.act('a');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT * FROM public.meet_messages(%L)$$, (SELECT id FROM chats WHERE name = 'b')),
  'P0001', 'ERR_MEET_CONVERSATION_NOT_FOUND', 'a chat somebody left cannot be opened any more');
SELECT results_eq(
  $$SELECT w.name, t.first_name, t.preview FROM public.meet_ended_chats() t
    JOIN who w ON w.id = t.profile_id ORDER BY w.name$$,
  $$VALUES ('b', 'Bayo', 'Nobody wants you here'), ('c', 'Chidi', 'Send me your address now'),
           ('d', NULL, 'I know where you live'), ('g', 'Gozie', 'Buy my course')$$,
  'it is on the list instead, with their last words: unmatched, blocked, deleted, or somebody suspended');
SELECT is((SELECT count(*)::int FROM public.meet_ended_chats() t
           JOIN who w ON w.id = t.profile_id WHERE w.name IN ('e', 'f')), 0,
  'not one they never wrote in, and not one that goes on');
SELECT ok((SELECT bool_and(t.ended_at IS NOT NULL AND t.ended_at <= now()) FROM public.meet_ended_chats() t),
  'each says when it ended');
SELECT is((SELECT string_agg(k, ',' ORDER BY k) FROM (SELECT DISTINCT jsonb_object_keys(to_jsonb(t)) AS k
                                                      FROM public.meet_ended_chats() t) x),
  'conversation_id,ended_at,first_name,message_id,preview,profile_id',
  'and not how, or by whom');

-- The reports.
CREATE TEMP TABLE sent AS
SELECT w.name, (public.meet_report('key-178-report-' || w.name || '-000001', 'meet_message', t.message_id::text,
                  'harassment', NULL, true) ->> 'report_id')::uuid AS id
FROM public.meet_ended_chats() t JOIN who w ON w.id = t.profile_id WHERE w.name IN ('b', 'c', 'd');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM sent WHERE id IS NOT NULL), 3,
  'whoever unmatched, blocked or deleted their profile can be reported');
SELECT results_eq(
  $$SELECT s.name, r.subject_user_id = w.u, r.subject_kind, r.status FROM sent s
    JOIN public.meet_reports r ON r.id = s.id JOIN who w ON w.name = s.name ORDER BY s.name$$,
  $$VALUES ('b', true, 'meet_message', 'open'), ('c', true, 'meet_message', 'open'),
           ('d', true, 'meet_message', 'open')$$,
  'each report is about the right account, the one without a profile too');
SELECT is((SELECT ev.snapshot ->> 'body' FROM public.meet_report_evidence ev JOIN sent s ON s.id = ev.report_id
           WHERE s.name = 'b'), 'Nobody wants you here', 'with the message');
SELECT is((SELECT jsonb_agg(x -> 'body' ORDER BY x ->> 'at', x ->> 'from') FROM public.meet_report_evidence ev
           JOIN sent s ON s.id = ev.report_id, jsonb_array_elements(ev.snapshot -> 'context') x
           WHERE s.name = 'b' AND x ->> 'kind' = 'text' AND x ->> 'from' = 'subject'),
  '["You are worthless"]'::jsonb, 'and what they wrote before it');
SELECT is((SELECT count(*)::int FROM public.blocks b WHERE b.blocker_id = (SELECT u FROM who WHERE name = 'a')),
  3, 'and "Also block" blocks the account, without a profile too');

SELECT pg_temp.act('a');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.meet_ended_chats()), 4, 'the chats stay on the list until the purge');
SELECT is(public.meet_report('key-178-report-b-000001', 'meet_message',
            (SELECT t.message_id::text FROM public.meet_ended_chats() t JOIN who w ON w.id = t.profile_id
             WHERE w.name = 'b'), 'harassment', NULL, true) ->> 'report_id',
  (SELECT id::text FROM sent WHERE name = 'b'), 'a lost answer tried again makes no second report');
SELECT throws_ok($$SELECT * FROM public.meet_conversations WHERE false$$, '42501', NULL,
  'the tables themselves stay closed');
RESET ROLE;

-- The other side: whoever left sees the one they left, with the words of the one who stayed.
SELECT pg_temp.act('b');
SET LOCAL ROLE authenticated;
SELECT results_eq($$SELECT t.first_name, t.preview FROM public.meet_ended_chats() t$$,
  $$VALUES ('Ada', 'Hi Bayo')$$, 'whoever left can report the other one as well');
RESET ROLE;
SELECT pg_temp.act('d');
SET LOCAL ROLE authenticated;
SELECT is_empty($$SELECT * FROM public.meet_ended_chats()$$,
  'a member who deleted their profile has left their chats');
RESET ROLE;
SELECT pg_temp.act('g');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.meet_messages((SELECT id FROM chats WHERE name = 'g'))$$,
  'P0001', 'ERR_MEET_SUSPENDED', 'somebody suspended cannot open a chat');
SELECT lives_ok($$SELECT * FROM public.meet_ended_chats()$$, 'and can still report from one');
RESET ROLE;

-- A message a moderator took down is not offered again, and the one before it is.
UPDATE public.meet_messages m SET removed_at = now()
WHERE m.conversation_id = (SELECT id FROM chats WHERE name = 'b') AND m.body = 'Nobody wants you here';
SELECT pg_temp.act('a');
SET LOCAL ROLE authenticated;
SELECT is((SELECT t.preview FROM public.meet_ended_chats() t JOIN who w ON w.id = t.profile_id
           WHERE w.name = 'b'), 'You are worthless', 'a message taken down is not offered, the one before is');
RESET ROLE;

-- The purge ends it.
UPDATE public.meet_conversations c SET purge_after = now() - interval '1 minute'
WHERE c.id = (SELECT id FROM chats WHERE name = 'c');
SELECT private.meet_daily_maintenance();
SELECT pg_temp.act('a');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.meet_ended_chats() t JOIN who w ON w.id = t.profile_id
           WHERE w.name = 'c'), 0, 'after the purge there is nothing left to list');
RESET ROLE;

-- Somebody on hold over a report is not told: their own chats do not turn up as ended.
SELECT pg_temp.act('a');
SET LOCAL ROLE authenticated;
CREATE TEMP TABLE before_hold AS SELECT t.conversation_id FROM public.meet_ended_chats() t;
SELECT pg_temp.act('f');
SELECT ok(public.meet_report('key-178-hold-a-0000001', 'meet_profile', (SELECT id::text FROM who WHERE name = 'a'),
                             'underage', NULL, false) ->> 'report_id' IS NOT NULL, 'Femi reports Ada as under 18');
RESET ROLE;
SELECT is((SELECT p.hold_reason FROM public.meet_profiles p WHERE p.id = (SELECT id FROM who WHERE name = 'a')),
  'underage_report', 'which puts her on hold');
SELECT pg_temp.act('a');
SET LOCAL ROLE authenticated;
SELECT set_eq($$SELECT t.conversation_id FROM public.meet_ended_chats() t$$,
  $$SELECT conversation_id FROM before_hold$$, 'and her own list does not give it away');
RESET ROLE;

-- Whom it refuses.
SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT * FROM public.meet_ended_chats()$$, '42501', NULL, 'nobody without an account');
RESET ROLE;
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.meet_ended_chats()$$, 'P0001', 'ERR_MEET_ELIGIBILITY_REQUIRED',
  'nor staff, or anybody else who is not in Meet');
RESET ROLE;
UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.v5' AND country_code IS NULL;
DELETE FROM private.meet_testers WHERE user_id = (SELECT u FROM who WHERE name = 'a');
SELECT pg_temp.act('a');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.meet_ended_chats()$$, 'P0001', 'ERR_FEATURE_UNAVAILABLE',
  'nor anybody while Meet is off for them');
RESET ROLE;

SELECT ok(has_function_privilege('authenticated', 'public.meet_ended_chats()', 'EXECUTE')
      AND NOT has_function_privilege('anon', 'public.meet_ended_chats()', 'EXECUTE')
      AND NOT has_function_privilege('service_role', 'public.meet_ended_chats()', 'EXECUTE'),
  'only a signed-in person can ask');
SELECT is((SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""'] FROM pg_proc p
           WHERE p.oid = 'public.meet_ended_chats()'::regprocedure), true, 'with an empty search path');

SELECT * FROM finish();
ROLLBACK;
