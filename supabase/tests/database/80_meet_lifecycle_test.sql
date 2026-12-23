-- Meet v5 M1-PR8 (20261126120700): export, erasure and retention (design §3 conventions, §3.3
-- `meet.retention`, §8.7; §9 M1-PR8).
--
-- What has to hold: an export carries the person's own Meet data from every table and nothing of
-- anybody else's (the other member's words, who liked or reported them) and never anybody's "show
-- me"; an erasure closes each open conversation for both members and the daily job then purges it
-- for both; a report survives an erasure, pseudonymised, with its evidence until its retention
-- runs out, and then the evidence and its copied files go; an under-18 refusal survives the
-- profile's deletion and the account's erasure; an erased tester leaves no tester row.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(84);

INSERT INTO auth.users (id, phone) VALUES
  ('b8011111-1111-4111-8111-808080808080', '2348000008001'),   -- A: exports
  ('b8022222-2222-4222-8222-808080808080', '2348000008002'),   -- B: A's match, then erased
  ('b8033333-3333-4333-8333-808080808080', '2348000008003'),   -- C: likes A, reports B
  ('b8044444-4444-4444-8444-808080808080', '2348000008004'),   -- D: blocked by A
  ('b8055555-5555-4555-8555-808080808080', '2348000008005'),   -- E: reports B, then erased
  ('b8066666-6666-4666-8666-808080808080', '2348000008006'),   -- M: refused as under 18
  ('b8077777-7777-4777-8777-808080808080', '2348000008007'),   -- N: shares M's phone
  ('b8088888-8888-4888-8888-808080808080', '2348000008008');   -- X: no Meet at all
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b80%-808080808080';
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b80%-808080808080';

CREATE FUNCTION pg_temp.member(p_user uuid, p_name text, p_birth date)
RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', p_birth, 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash,
                                    area_point, area_set_at, area_city_code, last_active_on)
  VALUES (p_user, 'NG', p_name, v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day', 'lagos', private.meet_local_today(p_user))
  RETURNING id INTO v_profile;
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                  height, mime, status)
  VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg',
          v_profile || '/pt/' || v_photo || '.jpg', sha256(convert_to(p_name, 'UTF8')), 1080, 1350,
          'image/jpeg', 'approved');
  PERFORM private.meet_refresh_profile(v_profile);
  UPDATE public.meet_profiles SET discoverable = true WHERE id = v_profile;
  RETURN v_profile;
END $fn$;

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.export(p_user text) RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT private.collect_personal_data(p_user::uuid);
$fn$;

INSERT INTO ids VALUES
  ('a', pg_temp.member('b8011111-1111-4111-8111-808080808080', 'Ada', '1995-02-02')),
  ('b', pg_temp.member('b8022222-2222-4222-8222-808080808080', 'Bayo', '1994-01-15')),
  ('c', pg_temp.member('b8033333-3333-4333-8333-808080808080', 'Chidi', '1993-07-07')),
  ('d', pg_temp.member('b8044444-4444-4444-8444-808080808080', 'Dele', '1992-03-03')),
  ('e', pg_temp.member('b8055555-5555-4555-8555-808080808080', 'Ese', '1996-06-06'));

-- A and B are matched and talking; each has said something, and each has answered a truth.
INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
VALUES (least(pg_temp.id('a'), pg_temp.id('b')), greatest(pg_temp.id('a'), pg_temp.id('b')),
        'mutual_like', now() + interval '24 hours');
INSERT INTO ids SELECT 'conv_ab', private.meet_open_conversation(x.id)
FROM public.meet_matches x WHERE pg_temp.id('a') IN (x.profile_low, x.profile_high);
INSERT INTO public.meet_messages (conversation_id, sender_profile_id, kind, body) VALUES
  (pg_temp.id('conv_ab'), pg_temp.id('a'), 'text', 'ada says the jollof was great'),
  (pg_temp.id('conv_ab'), pg_temp.id('b'), 'text', 'bayo says his own secret thing');
INSERT INTO public.meet_message_reactions (conversation_id, message_id, message_created_at,
                                           profile_id, emoji)
SELECT m.conversation_id, m.id, m.created_at, pg_temp.id('a'), U&'\+01F602'
FROM public.meet_messages m WHERE m.sender_profile_id = pg_temp.id('b');
INSERT INTO public.meet_game_rounds (id, conversation_id, game_key, prompt_key, started_by_profile,
                                     state, expires_at, revealed_at)
VALUES ('b8000000-0000-4000-8000-0000000000a1', pg_temp.id('conv_ab'), 'light_truth_or_dare',
        'tod_best_day', pg_temp.id('a'), 'revealed', now() + interval '1 day', now());
INSERT INTO public.meet_game_answers (round_id, profile_id, answer, answer_text) VALUES
  ('b8000000-0000-4000-8000-0000000000a1', pg_temp.id('a'), '{}', 'ada truth answer'),
  ('b8000000-0000-4000-8000-0000000000a1', pg_temp.id('b'), '{}', 'bayo truth answer');

-- What A did, and what was done about A.
INSERT INTO public.meet_prompts (profile_id, prompt_key, answer, position)
SELECT pg_temp.id('a'), k.key, 'Suya at midnight', 0
FROM public.meet_prompt_keys k ORDER BY k.sort, k.key LIMIT 1;
INSERT INTO public.meet_discovery_prefs (user_id, seeking, age_min, age_max)
VALUES ('b8011111-1111-4111-8111-808080808080', 'women', 25, 40),
       ('b8022222-2222-4222-8222-808080808080', 'men', 21, 35);
INSERT INTO public.meet_swipes (from_profile_id, to_profile_id, action, like_kind, source) VALUES
  (pg_temp.id('a'), pg_temp.id('c'), 'like', 'like', 'set'),
  (pg_temp.id('c'), pg_temp.id('a'), 'like', 'super_interest', 'set');
INSERT INTO public.meet_signals (from_profile_id, to_profile_id, kind, created_on) VALUES
  (pg_temp.id('a'), pg_temp.id('c'), 'wink', current_date),
  (pg_temp.id('c'), pg_temp.id('a'), 'poke', current_date);
INSERT INTO public.meet_statuses (id, profile_id, kind, body, background_key, state, expires_at)
VALUES ('b8000000-0000-4000-8000-0000000000b1', pg_temp.id('a'), 'text', 'at the beach today',
        'g1', 'live', now() + interval '1 day');
INSERT INTO public.meet_status_views (status_id, viewer_profile_id)
VALUES ('b8000000-0000-4000-8000-0000000000b1', pg_temp.id('b'));
INSERT INTO public.meet_daily_question_answers (user_id, day, prompt_key, answer)
VALUES ('b8011111-1111-4111-8111-808080808080', current_date, 'dq_weekend', '{"choice": 1}');
INSERT INTO public.meet_daily_counters (user_id, day, likes)
VALUES ('b8011111-1111-4111-8111-808080808080', current_date, 1),
       ('b8022222-2222-4222-8222-808080808080', current_date, 4),
       ('b8022222-2222-4222-8222-808080808080', current_date - 1, 9);
INSERT INTO public.meet_profile_view_counts (profile_id, day, views)
VALUES (pg_temp.id('a'), current_date, 3);
INSERT INTO public.blocks (blocker_id, blocked_id, source)
VALUES ('b8011111-1111-4111-8111-808080808080', 'b8044444-4444-4444-8444-808080808080', 'meet');
INSERT INTO public.meet_safety_events (user_id, kind, surface, rule_keys) VALUES
  ('b8011111-1111-4111-8111-808080808080', 'contact_blocked', 'message', ARRAY['digits_run']),
  ('b8011111-1111-4111-8111-808080808080', 'platform_mention', 'message', ARRAY['platform_ig']),
  ('b8022222-2222-4222-8222-808080808080', 'contact_blocked', 'message', ARRAY['digits_run']);
INSERT INTO public.meet_restrictions (user_id, scope, source, ends_at) VALUES
  ('b8011111-1111-4111-8111-808080808080', 'messages', 'auto_contact', now() + interval '1 day'),
  ('b8022222-2222-4222-8222-808080808080', 'messages', 'auto_contact', now() + interval '1 day');
-- A hold somebody else's report put on A: the export must not tell A about it.
UPDATE public.meet_profiles SET hold_reason = 'child_safety_report', hold_at = now()
WHERE id = pg_temp.id('a');

-- Reports. A reported B (open); C reported A (open: never A's to see).
INSERT INTO public.meet_reports (id, reporter_user_id, reporter_profile_id, subject_user_id,
                                 subject_profile_id, subject_kind, subject_id, reason_code, details,
                                 priority, sla_due_at)
VALUES
  ('b8000000-0000-4000-8000-0000000000c1', 'b8011111-1111-4111-8111-808080808080', pg_temp.id('a'),
   'b8022222-2222-4222-8222-808080808080', pg_temp.id('b'), 'meet_profile', pg_temp.id('b')::text,
   'spam', 'ada reports bayo profile', 4, now() + interval '1 day'),
  ('b8000000-0000-4000-8000-0000000000c2', 'b8033333-3333-4333-8333-808080808080', pg_temp.id('c'),
   'b8011111-1111-4111-8111-808080808080', pg_temp.id('a'), 'meet_profile', pg_temp.id('a')::text,
   'child_safety', 'chidi reports ada privately', 1, now() + interval '2 hours'),
-- About B: C's open report with a photo copy, E's open report, and E's closed one.
  ('b8000000-0000-4000-8000-0000000000c3', 'b8033333-3333-4333-8333-808080808080', pg_temp.id('c'),
   'b8022222-2222-4222-8222-808080808080', pg_temp.id('b'), 'meet_profile', pg_temp.id('b')::text,
   'underage', 'chidi thinks bayo is young', 1, now() + interval '2 hours'),
  ('b8000000-0000-4000-8000-0000000000c4', 'b8055555-5555-4555-8555-808080808080', pg_temp.id('e'),
   'b8022222-2222-4222-8222-808080808080', pg_temp.id('b'), 'meet_profile', pg_temp.id('b')::text,
   'harassment', 'ese open words', 3, now() + interval '1 day');
INSERT INTO public.meet_reports (id, reporter_user_id, reporter_profile_id, subject_user_id,
                                 subject_profile_id, subject_kind, subject_id, reason_code, details,
                                 priority, sla_due_at, status, outcome, resolved_at)
VALUES
  ('b8000000-0000-4000-8000-0000000000c5', 'b8055555-5555-4555-8555-808080808080', pg_temp.id('e'),
   'b8022222-2222-4222-8222-808080808080', pg_temp.id('b'), 'meet_profile', pg_temp.id('b')::text,
   'spam', 'ese closed words', 4, now() + interval '1 day', 'dismissed', 'dismissed', now()),
-- A child-safety concern with no subject, still open, from E.
  ('b8000000-0000-4000-8000-0000000000c6', 'b8055555-5555-4555-8555-808080808080', pg_temp.id('e'),
   NULL, NULL, 'none', NULL, 'child_safety', 'ese worries about someone', 1,
   now() + interval '2 hours', 'open', NULL, NULL);
INSERT INTO public.meet_report_evidence (report_id, snapshot, media_sources, media_copies) VALUES
  ('b8000000-0000-4000-8000-0000000000c3',
   jsonb_build_object('kind', 'profile', 'first_name', 'Bayo', 'bio', 'hi'),
   ARRAY[pg_temp.id('b') || '/p/b8000000-0000-4000-8000-0000000000d1.jpg'],
   ARRAY[pg_temp.id('b') || '/e/b8000000-0000-4000-8000-0000000000c3/b8000000-0000-4000-8000-0000000000d1.jpg']),
  ('b8000000-0000-4000-8000-0000000000c5',
   jsonb_build_object('kind', 'profile', 'first_name', 'Bayo', 'bio', 'hi'),
   ARRAY[pg_temp.id('b') || '/p/b8000000-0000-4000-8000-0000000000d2.jpg'],
   ARRAY[pg_temp.id('b') || '/e/b8000000-0000-4000-8000-0000000000c5/b8000000-0000-4000-8000-0000000000d2.jpg']);

-- ---------------------------------------------------------------------------
-- Structure.
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT coalesce(array_agg(f ORDER BY f), '{}') FROM unnest(ARRAY[
     'private.meet_collect_personal_data(uuid)', 'private.meet_erase_account(uuid)',
     'private.meet_purge_evidence()', 'private.collect_personal_data(uuid)',
     'private.erase_account(uuid)', 'private.meet_daily_maintenance()']) f,
     unnest(ARRAY['anon', 'authenticated']) r
   WHERE has_function_privilege(r, f, 'EXECUTE')),
  '{}'::text[], 'no app can export, erase or purge anybody');

-- ---------------------------------------------------------------------------
-- Export: own data only.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE ex AS SELECT pg_temp.export('b8011111-1111-4111-8111-808080808080') AS doc;
CREATE FUNCTION pg_temp.m() RETURNS jsonb LANGUAGE sql AS $fn$ SELECT doc -> 'meet' FROM ex $fn$;

SELECT is(pg_temp.m() -> 'profile' ->> 'first_name', 'Ada', 'the export carries the Meet profile');
SELECT is(pg_temp.m() -> 'eligibility' ->> 'birth_date', '1995-02-02',
  'and the person''s own birth date, which nobody else is ever shown');
SELECT is(jsonb_array_length(pg_temp.m() -> 'photos'), 1, 'their photos');
SELECT is(pg_temp.m() -> 'prompts' -> 0 ->> 'answer', 'Suya at midnight', 'their prompt answers');
SELECT is((pg_temp.m() -> 'discovery_prefs' ->> 'age_min')::int, 25, 'their discovery preferences');
SELECT ok(NOT (pg_temp.m() -> 'discovery_prefs') ? 'seeking'
          AND (SELECT doc::text FROM ex) !~ 'seeking|"women"|"men"',
  'but never "show me": not theirs, and not the other member''s (§8.7)');
SELECT ok((SELECT doc::text FROM ex) !~ 'child_safety|hold_reason|hold_at',
  'a discovery hold somebody else''s report put on them is not in it (D25)');
SELECT ok((SELECT doc::text FROM ex) !~ 'chidi reports ada',
  'nor a report about them');
SELECT is(jsonb_array_length(pg_temp.m() -> 'reports_filed'), 1, 'the report they filed is');
SELECT is(pg_temp.m() -> 'reports_filed' -> 0 ->> 'details', 'ada reports bayo profile',
  'in their own words');
SELECT ok(NOT (pg_temp.m() -> 'reports_filed' -> 0) ?| ARRAY['status', 'outcome', 'subject_user_id'],
  'with neither its outcome nor the subject''s account id');
SELECT is(jsonb_array_length(pg_temp.m() -> 'swipes_made'), 1,
  'the likes they made, not the super interest they received (D14)');
SELECT is(jsonb_array_length(pg_temp.m() -> 'signals_sent'), 1, 'and the winks they sent, only');
SELECT is(pg_temp.m() -> 'matches' -> 0 ->> 'partner_profile_id', pg_temp.id('b')::text,
  'their match, named by the partner''s opaque profile id');
SELECT is(jsonb_array_length(pg_temp.m() -> 'conversations' -> 0 -> 'my_messages'), 1,
  'their own messages');
SELECT is(pg_temp.m() -> 'conversations' -> 0 -> 'my_messages' -> 0 ->> 'body',
  'ada says the jollof was great', 'word for word');
SELECT ok((SELECT doc::text FROM ex) !~ 'bayo says',
  'and never the other member''s text');
SELECT ok(NOT (pg_temp.m() -> 'conversations' -> 0) ? 'closed_reason'
          AND NOT (pg_temp.m() -> 'conversations' -> 0 -> 'my_messages' -> 0) ? 'hold',
  'nor why a conversation closed, nor whether a message was held');
SELECT is(jsonb_array_length(pg_temp.m() -> 'reactions'), 1, 'their reactions');
SELECT is(pg_temp.m() -> 'game_answers' -> 0 ->> 'text', 'ada truth answer',
  'their game answers');
SELECT ok((SELECT doc::text FROM ex) !~ 'bayo truth',
  'never the other member''s answer');
SELECT is(jsonb_array_length(pg_temp.m() -> 'game_rounds_started'), 1, 'the rounds they started');
SELECT is((pg_temp.m() -> 'statuses' -> 0 ->> 'view_count')::int, 1,
  'their statuses, with a count of viewers and no viewer');
SELECT is(jsonb_array_length(pg_temp.m() -> 'daily_question_answers'), 1,
  'their daily-question answer');
SELECT is((pg_temp.m() -> 'profile_views' -> 0 ->> 'views')::int, 3, 'their profile view counts');
SELECT is(pg_temp.m() -> 'blocks' -> 0 ->> 'profile_id', pg_temp.id('d')::text,
  'a Meet block, by the blocked person''s profile id');
SELECT ok((SELECT doc::text FROM ex) !~ 'b8044444-4444-4444-8444-808080808080',
  'never the auth uid behind it (D15)');
SELECT is((SELECT array_agg(x ->> 'kind') FROM jsonb_array_elements(pg_temp.m() -> 'safety_events') x),
  ARRAY['contact_blocked'], 'their strikes, without the silent platform signal');
SELECT ok((SELECT doc::text FROM ex) !~ 'digits_run|platform_ig', 'and without the filter''s rule keys');
SELECT is(jsonb_array_length(pg_temp.m() -> 'restrictions'), 1, 'their restrictions');
SELECT ok(NOT (pg_temp.m() -> 'restrictions' -> 0) ? 'source',
  'without saying whether a report was behind one (D25)');
SELECT is((SELECT doc -> 'meet_tester' ->> 'tester' FROM ex), 'true',
  'M1-PR2''s tester entry is still there');
SELECT is(pg_temp.export('b8088888-8888-4888-8888-808080808080') -> 'meet' -> 'profile', 'null'::jsonb,
  'somebody who never used Meet exports no profile');
SELECT is(pg_temp.export('b8088888-8888-4888-8888-808080808080') -> 'meet' -> 'conversations',
  '[]'::jsonb, 'and empty lists');

-- ---------------------------------------------------------------------------
-- A match the other member closed never says how (§8.8: a block is never shown to the blocked).
-- A unmatched C once; then C and A matched again and C blocked A. E unmatched A; A and D's match
-- was closed by moderation. All later than A and B's, so that one stays first.
-- ---------------------------------------------------------------------------
INSERT INTO public.meet_matches (profile_low, profile_high, origin, matched_at, expires_at,
                                 engaged_at, status, closed_at, closed_by_profile)
SELECT least(pg_temp.id('a'), pg_temp.id(v.p)), greatest(pg_temp.id('a'), pg_temp.id(v.p)),
       'mutual_like', now() + v.lag, now() + interval '2 days', now() + v.lag, v.status,
       CASE WHEN v.status <> 'active' THEN now() + v.lag END, pg_temp.id(v.closer)
FROM (VALUES ('c', 'unmatched', 'a', interval '1 minute'),
             ('c', 'active', NULL, interval '2 minutes'),
             ('e', 'unmatched', 'e', interval '3 minutes'),
             ('d', 'closed_moderation', NULL, interval '4 minutes')) v (p, status, closer, lag);
INSERT INTO public.blocks (blocker_id, blocked_id, source)
VALUES ('b8033333-3333-4333-8333-808080808080', 'b8011111-1111-4111-8111-808080808080', 'meet');
SELECT is((SELECT status FROM public.meet_matches
           WHERE pg_temp.id('c') IN (profile_low, profile_high)
             AND matched_at = now() + interval '2 minutes'), 'closed_block',
  'C''s block closed the live match as closed_block');
CREATE TEMP TABLE ex_matches AS
SELECT x ->> 'partner_profile_id' AS partner, x ->> 'status' AS status,
       (x ->> 'closed_by_me')::boolean AS by_me
FROM jsonb_array_elements(pg_temp.export('b8011111-1111-4111-8111-808080808080') -> 'meet'
                          -> 'matches') WITH ORDINALITY e (x, o)
ORDER BY o;
SELECT is((SELECT array_agg(status ORDER BY status) FROM ex_matches
           WHERE partner = pg_temp.id('c')::text), ARRAY['closed', 'unmatched'],
  'A''s export says A unmatched C, and that C''s later match merely closed');
SELECT ok((SELECT bool_and(NOT by_me) FROM ex_matches
           WHERE partner = pg_temp.id('c')::text AND status = 'closed'),
  'closed by somebody else, without saying it was a block');
SELECT is((SELECT status FROM ex_matches WHERE partner = pg_temp.id('e')::text), 'closed',
  'E unmatching A reads as closed');
SELECT is((SELECT status FROM ex_matches WHERE partner = pg_temp.id('d')::text), 'closed',
  'and so does a match moderation closed, which is the other member''s moderation state');
SELECT ok((SELECT string_agg(status, ',') FROM ex_matches) !~ 'closed_block|closed_moderation',
  'no export ever names a block or a moderation closure it did not make');

-- ---------------------------------------------------------------------------
-- Erasure closes the conversation for both, then the daily job purges it for both.
-- ---------------------------------------------------------------------------
SELECT lives_ok($$SELECT private.erase_account('b8022222-2222-4222-8222-808080808080')$$,
  'B''s account is erased');
SELECT is((SELECT c.status || ':' || c.closed_reason FROM public.meet_conversations c
           WHERE c.id = pg_temp.id('conv_ab')), 'closed:erased',
  'their conversation is closed as erased, for A too');
SELECT is((SELECT count(*)::int FROM public.meet_messages m
           WHERE m.conversation_id = pg_temp.id('conv_ab')), 2,
  'and A can still read it, and report it, until the retention runs out');
SELECT is((SELECT count(*)::int FROM public.meet_profiles WHERE user_id = 'b8022222-2222-4222-8222-808080808080'),
  0, 'B''s profile is gone');
SELECT is((SELECT count(*)::int FROM public.meet_discovery_prefs
           WHERE user_id = 'b8022222-2222-4222-8222-808080808080'), 0, 'with their "show me"');
SELECT is((SELECT count(*)::int FROM public.meet_eligibility
           WHERE user_id = 'b8022222-2222-4222-8222-808080808080'), 0, 'and their birth date');
SELECT is((SELECT count(*)::int FROM public.meet_daily_counters
           WHERE user_id = 'b8022222-2222-4222-8222-808080808080'), 0,
  'every counter, today''s included: an erased account never comes back');
SELECT is((SELECT count(*)::int FROM public.meet_restrictions
           WHERE user_id = 'b8022222-2222-4222-8222-808080808080')
        + (SELECT count(*)::int FROM public.meet_safety_events
           WHERE user_id = 'b8022222-2222-4222-8222-808080808080'), 0,
  'their restrictions and strikes');
SELECT is((SELECT count(*)::int FROM private.meet_testers
           WHERE user_id = 'b8022222-2222-4222-8222-808080808080'), 0,
  'and their tester row (pgTAP 72''s assertion, kept)');

UPDATE public.meet_conversations SET purge_after = now() - interval '1 second'
WHERE id = pg_temp.id('conv_ab');
SELECT lives_ok($$SELECT private.meet_daily_maintenance()$$, 'the daily job runs');
SELECT is((SELECT count(*)::int FROM public.meet_messages m
           WHERE m.conversation_id = pg_temp.id('conv_ab')), 0, 'the messages are purged for both');
SELECT is((SELECT count(*)::int FROM public.meet_conversations WHERE id = pg_temp.id('conv_ab'))
        + (SELECT count(*)::int FROM public.meet_conversation_members
           WHERE conversation_id = pg_temp.id('conv_ab'))
        + (SELECT count(*)::int FROM public.meet_game_rounds
           WHERE conversation_id = pg_temp.id('conv_ab')), 0,
  'and so are the conversation, both members'' rows and the rounds');

-- ---------------------------------------------------------------------------
-- Evidence: kept and pseudonymised.
-- ---------------------------------------------------------------------------
SELECT is((SELECT count(*)::int FROM public.meet_reports
           WHERE id::text LIKE 'b8000000-0000-4000-8000-0000000000c%'), 6,
  'no report is deleted by an erasure');
SELECT is((SELECT subject_user_id FROM public.meet_reports
           WHERE id = 'b8000000-0000-4000-8000-0000000000c3'),
  'b8022222-2222-4222-8222-808080808080'::uuid,
  'an open report about the erased person keeps their uid: a moderator can still bar their phones');
SELECT ok((SELECT NOT ev.snapshot ? 'first_name' AND (ev.snapshot ->> 'pseudonymised')::boolean
                  AND ev.snapshot ->> 'bio' = 'hi' AND cardinality(ev.media_copies) = 1
           FROM public.meet_report_evidence ev
           WHERE ev.report_id = 'b8000000-0000-4000-8000-0000000000c3'),
  'its evidence is kept whole but for the first name');
SELECT ok((SELECT subject_user_id IS NULL FROM public.meet_reports
           WHERE id = 'b8000000-0000-4000-8000-0000000000c5'),
  'a closed report about them loses the uid');
SELECT ok((SELECT reporter_user_id IS NOT NULL FROM public.meet_reports
           WHERE id = 'b8000000-0000-4000-8000-0000000000c1'),
  'a report A filed about B still names A, who was not erased');

SELECT lives_ok($$SELECT private.erase_account('b8055555-5555-4555-8555-808080808080')$$,
  'E, a reporter, is erased');
SELECT ok((SELECT reporter_user_id IS NULL AND reporter_profile_id IS NULL
                  AND details = 'ese open words'
           FROM public.meet_reports WHERE id = 'b8000000-0000-4000-8000-0000000000c4'),
  'an open report E filed loses E''s ids and keeps the words a moderator still has to read');
SELECT ok((SELECT reporter_user_id IS NULL AND details IS NULL
           FROM public.meet_reports WHERE id = 'b8000000-0000-4000-8000-0000000000c5'),
  'a closed one loses the words too');
SELECT ok((SELECT reporter_user_id = 'b8055555-5555-4555-8555-808080808080'::uuid
                  AND reporter_profile_id IS NULL
           FROM public.meet_reports WHERE id = 'b8000000-0000-4000-8000-0000000000c6'),
  'an open child-safety concern with no subject keeps the uid that puts it in a moderator''s scope');

-- ---------------------------------------------------------------------------
-- Retention: evidence past `retain_until`, a decided case's text, expired bars, old restrictions.
-- ---------------------------------------------------------------------------
UPDATE public.meet_report_evidence SET retain_until = now() - interval '1 day'
WHERE report_id = 'b8000000-0000-4000-8000-0000000000c5';
INSERT INTO public.moderation_cases (id, subject_kind, subject_id, author_id, action, labels, status,
                                     reviewed_at, created_at)
VALUES
  ('b8000000-0000-4000-8000-0000000000e1', 'meet_message', '901', 'b8033333-3333-4333-8333-808080808080',
   'hold', '[{"review": "hold", "snapshot": {"text": "old held words"}}]', 'upheld',
   now() - interval '100 days', now() - interval '101 days'),
  ('b8000000-0000-4000-8000-0000000000e2', 'meet_message', '902', 'b8033333-3333-4333-8333-808080808080',
   'hold', '[{"review": "hold", "snapshot": {"text": "still open"}}]', 'open', NULL, now() - interval '120 days'),
  ('b8000000-0000-4000-8000-0000000000e3', 'meet_message', '903', 'b8033333-3333-4333-8333-808080808080',
   'hold', '[{"review": "hold", "snapshot": {"text": "recent decision"}}]', 'upheld',
   now() - interval '10 days', now() - interval '11 days');
INSERT INTO public.meet_age_refusal_devices (device_fingerprint_hash, expires_at) VALUES
  (sha256('lc-old'), now() - interval '1 day'), (sha256('lc-live'), now() + interval '1 day');
INSERT INTO public.meet_restrictions (user_id, scope, source, starts_at, ends_at) VALUES
  ('b8033333-3333-4333-8333-808080808080', 'likes', 'moderator', now() - interval '200 days',
   now() - interval '190 days'),
  ('b8033333-3333-4333-8333-808080808080', 'likes', 'moderator', now() - interval '20 days',
   now() - interval '10 days');
DELETE FROM private.outbox WHERE event_type = 'storage.erase_evidence';

SELECT is((private.meet_daily_maintenance() ->> 'evidence')::int, 1,
  'the daily job purges the evidence whose retention has run out');
SELECT is((SELECT count(*)::int FROM public.meet_report_evidence
           WHERE report_id = 'b8000000-0000-4000-8000-0000000000c5'), 0, 'its row goes');
SELECT is((SELECT count(*)::int FROM public.meet_report_evidence
           WHERE report_id = 'b8000000-0000-4000-8000-0000000000c3'), 1,
  'evidence under an open report stays');
SELECT is((SELECT count(*)::int FROM private.outbox o
           WHERE o.aggregate = 'storage' AND o.event_type = 'storage.erase_evidence'
             AND o.aggregate_id = pg_temp.id('b')::text
             AND o.payload = jsonb_build_object('bucket', 'meet-media',
                                                'report_id', 'b8000000-0000-4000-8000-0000000000c5')),
  1, 'its copied photo is queued for storage-worker, folder and report exactly');
SELECT is((SELECT count(*)::int FROM public.meet_reports
           WHERE id = 'b8000000-0000-4000-8000-0000000000c5'), 1,
  'the report row stays, a count with nobody''s words');
SELECT is((SELECT labels FROM public.moderation_cases WHERE id = 'b8000000-0000-4000-8000-0000000000e1'),
  '[{"review": "hold"}]'::jsonb, 'a case decided 90 days ago loses the text it carried');
SELECT is((SELECT count(*)::int FROM public.moderation_cases
           WHERE id IN ('b8000000-0000-4000-8000-0000000000e2', 'b8000000-0000-4000-8000-0000000000e3')
             AND labels -> 0 ? 'snapshot'), 2,
  'an open case keeps it, and so does a recent decision');
SELECT is((SELECT array_agg(device_fingerprint_hash = sha256('lc-live'))
           FROM public.meet_age_refusal_devices
           WHERE device_fingerprint_hash IN (sha256('lc-old'), sha256('lc-live'))),
  ARRAY[true], 'an expired refusal device goes, a live one stays');
SELECT is((SELECT count(*)::int FROM public.meet_restrictions
           WHERE user_id = 'b8033333-3333-4333-8333-808080808080'), 1,
  'a restriction that ended past the strike window goes, a recent one stays');

-- ---------------------------------------------------------------------------
-- A report still open at an erasure is pseudonymised by the daily job once it closes.
-- ---------------------------------------------------------------------------
UPDATE public.meet_reports SET status = 'dismissed', outcome = 'dismissed', resolved_at = now()
WHERE id IN ('b8000000-0000-4000-8000-0000000000c2', 'b8000000-0000-4000-8000-0000000000c3',
             'b8000000-0000-4000-8000-0000000000c4', 'b8000000-0000-4000-8000-0000000000c6');
SELECT is((private.meet_daily_maintenance() ->> 'reports_pseudonymised')::int, 4,
  'the daily job takes B''s uid off the two reports about B and E''s ids off the two E filed');
SELECT ok((SELECT subject_user_id IS NULL FROM public.meet_reports
           WHERE id = 'b8000000-0000-4000-8000-0000000000c3'),
  'a report about B, open when B was erased and resolved since, loses B''s uid');
SELECT ok((SELECT details IS NULL AND reporter_user_id IS NULL AND reporter_profile_id IS NULL
           FROM public.meet_reports WHERE id = 'b8000000-0000-4000-8000-0000000000c4'),
  'one E filed, open when E was erased, loses E''s words once closed');
SELECT ok((SELECT reporter_user_id IS NULL AND details IS NULL
           FROM public.meet_reports WHERE id = 'b8000000-0000-4000-8000-0000000000c6'),
  'E''s subject-less concern loses the uid it kept for the moderator''s scope, and the words');
SELECT ok((SELECT reporter_user_id = 'b8033333-3333-4333-8333-808080808080'::uuid
                  AND subject_user_id = 'b8011111-1111-4111-8111-808080808080'::uuid
                  AND details IS NOT NULL
           FROM public.meet_reports WHERE id = 'b8000000-0000-4000-8000-0000000000c2'),
  'a closed report between two people still here is left alone');
SELECT is((private.meet_daily_maintenance() ->> 'reports_pseudonymised')::int, 0,
  'and the next run finds nothing more to do');

-- ---------------------------------------------------------------------------
-- An under-18 refusal survives the profile's deletion and the account's erasure.
-- ---------------------------------------------------------------------------
INSERT INTO ids VALUES ('m', pg_temp.member('b8066666-6666-4666-8666-808080808080', 'Mo', '1990-01-01'));
-- A support correction found M under 18: the date is dropped, the refusal recorded.
UPDATE public.meet_eligibility SET status = 'refused_minor', birth_date = NULL
WHERE user_id = 'b8066666-6666-4666-8666-808080808080';
INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash) VALUES
  ('b8066666-6666-4666-8666-808080808080', 'android', sha256('lc-phone-m')),
  ('b8077777-7777-4777-8777-808080808080', 'android', sha256('lc-phone-m'));
SELECT lives_ok($$SELECT private.meet_erase_profile('b8066666-6666-4666-8666-808080808080')$$,
  'M''s Meet profile is deleted');
SELECT is((SELECT status FROM public.meet_eligibility
           WHERE user_id = 'b8066666-6666-4666-8666-808080808080'), 'refused_minor',
  'the refusal survives the profile''s deletion');
SELECT lives_ok($$SELECT private.erase_account('b8066666-6666-4666-8666-808080808080')$$,
  'then the account is erased');
SELECT ok((SELECT status = 'refused_minor' AND birth_date IS NULL FROM public.meet_eligibility
           WHERE user_id = 'b8066666-6666-4666-8666-808080808080'),
  'and the refusal survives that too, still with no date');
SELECT ok(NOT private.meet_device_refused('b8077777-7777-4777-8777-808080808080'),
  'and the phone M used is free for the next account on it: only a bar staff put on it counts');

-- ---------------------------------------------------------------------------
-- A suspension exports as the app shows it: a child-safety review is not named (OD-49).
-- ---------------------------------------------------------------------------
INSERT INTO public.meet_suspensions (user_id, reason_code, ends_at, decided_by) VALUES
  ('b8011111-1111-4111-8111-808080808080', 'child_safety', now() + interval '7 days',
   'b8088888-8888-4888-8888-808080808080');
SELECT is(pg_temp.export('b8011111-1111-4111-8111-808080808080') -> 'meet' -> 'suspensions' -> 0
          ->> 'reason_code', 'other', 'a child-safety suspension exports as other');
SELECT ok((pg_temp.export('b8011111-1111-4111-8111-808080808080') -> 'meet')::text
          !~ 'child_safety|underage', 'and nothing in the export names it');

SELECT * FROM finish();
ROLLBACK;
