-- Meet v5 M1-PR4 (20261126120300): reports, blocks, strikes, suspensions and the moderation
-- console (design §3.2.3, §4.2 Safety, §4.3, §8.2 "Strikes", §8.3, §8.4, §8.8; D16, D24, D25;
-- OD-41, OD-49, OD-52).
--
-- What has to hold: Meet's trust and safety is its own world (support sees none of it, an author
-- never sees a case about their own content, every console read is scoped and audited before it
-- returns); a refusal that records a strike returns and the strike survives (D24); a child-safety
-- report hides its subject at once and a person releases the hold; a suspension is bounded by
-- role, a permanent ban needs a second person and bars the phones; a Meet block is a block
-- everywhere and never shows its blocker an auth uid; and the errands moderation tools keep their
-- behaviour while refusing Meet cases. From M1-PR4's review: a report's hold is invisible to its
-- subject; a ban's phone bar survives another suspension being lifted; a case about content its
-- owner replaced closes instead of acting on the replacement; an escalation is a super admin's;
-- nobody decides content they reported or reads a ban request naming them; and every safety-event
-- partition, now or later, grants nothing to anybody.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(159);
-- This file tests the human review path (OD-41). ADR-0031 replaced it with automatic approval in
-- Nigeria and Rwanda (`meet.photos.auto_approve`), so it is switched off here; pgTAP 92 tests the
-- automatic path and the switch between the two.
UPDATE public.remote_config SET value = 'false' WHERE key = 'meet.photos.auto_approve';

INSERT INTO auth.users (id, phone) VALUES
  ('b7611111-1111-4111-8111-767676767676', '2348000007601'),   -- A: reporter
  ('b7622222-2222-4222-8222-767676767676', '2348000007602'),   -- B: reported for money, suspended
  ('b7633333-3333-4333-8333-767676767676', '2348000007603'),   -- C: contact strikes
  ('b7644444-4444-4444-8444-767676767676', '2348000007604'),   -- D: solicitation strikes
  ('b7655555-5555-4555-8555-767676767676', '2348000007605'),   -- E: shares B's phone
  ('b7666666-6666-4666-8666-767676767676', '2348000007606'),   -- G: photos and bio
  ('b7677777-7777-4777-8777-767676767676', '2348000007607'),   -- H: reported as under 18
  ('b7681111-1111-4111-8111-767676767676', '2348000007681'),   -- M: meet moderator, NG
  ('b7682222-2222-4222-8222-767676767676', '2348000007682'),   -- K: meet moderator, KE
  ('b7683333-3333-4333-8333-767676767676', '2348000007683'),   -- S1: super admin
  ('b7684444-4444-4444-8444-767676767676', '2348000007684'),   -- S2: super admin
  ('b7685555-5555-4555-8555-767676767676', '2348000007685'),   -- SA: support agent, NG
  ('b7686666-6666-4666-8666-767676767676', '2348000007686'),   -- FO: finance officer, NG
  ('b7691111-1111-4111-8111-767676767676', '2348000007691'),   -- P: banned for good
  ('b7692222-2222-4222-8222-767676767676', '2348000007692'),   -- Q: shares P's phone
  ('b7693333-3333-4333-8333-767676767676', '2348000007693');   -- R: two suspensions on one phone
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b76%-767676767676';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('b7681111-1111-4111-8111-767676767676', ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('b7682222-2222-4222-8222-767676767676', ARRAY['meet_moderator']::public.admin_role[], ARRAY['KE']::char(2)[]),
  ('b7683333-3333-4333-8333-767676767676', ARRAY['super_admin']::public.admin_role[], NULL),
  ('b7684444-4444-4444-8444-767676767676', ARRAY['super_admin']::public.admin_role[], NULL),
  ('b7685555-5555-4555-8555-767676767676', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('b7686666-6666-4666-8666-767676767676', ARRAY['finance_officer']::public.admin_role[], ARRAY['NG']::char(2)[]);
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b76%-767676767676';
INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash) VALUES
  ('b7622222-2222-4222-8222-767676767676', 'android', '\xb76b76b7'),
  ('b7655555-5555-4555-8555-767676767676', 'android', '\xb76b76b7'),
  ('b7691111-1111-4111-8111-767676767676', 'android', '\xb76d1d1d'),
  ('b7692222-2222-4222-8222-767676767676', 'android', '\xb76d1d1d'),
  ('b7693333-3333-4333-8333-767676767676', 'android', '\xb76d2d2d');

CREATE FUNCTION pg_temp.act(p_user text, p_aal text DEFAULT 'aal2', p_fresh boolean DEFAULT true)
RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    (jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal)
     || CASE WHEN p_aal = 'aal2' THEN jsonb_build_object('amr', jsonb_build_array(
          jsonb_build_object('method', 'totp', 'timestamp',
            extract(epoch FROM now() - CASE WHEN p_fresh THEN interval '0 seconds'
                                            ELSE interval '1 hour' END)::bigint)))
        ELSE '{}'::jsonb END)::text, true);
  SELECT NULL::void;
$fn$;

-- An eligible member with an active, discoverable profile and one approved photo.
CREATE FUNCTION pg_temp.member(p_user uuid, p_name text, p_lat double precision,
                               p_lng double precision, p_birth date)
RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', p_birth, 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash, area_point,
                                    area_set_at)
  SELECT p_user, p.country_code, p_name, v_cell,
         extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
         now() - interval '1 day'
  FROM public.profiles p WHERE p.user_id = p_user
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

-- How a call ended, as the current role: 'ok' or the SQLSTATE and message.
CREATE FUNCTION pg_temp.outcome(p_sql text)
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_state text;
  v_msg   text;
BEGIN
  EXECUTE p_sql;
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  RETURN v_state || ' ' || v_msg;
END $fn$;

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
CREATE TEMP TABLE results (name text PRIMARY KEY, r jsonb);
GRANT ALL ON ids, results TO authenticated, service_role;

INSERT INTO ids VALUES
  ('a', pg_temp.member('b7611111-1111-4111-8111-767676767676', 'Adaeze', 6.4300, 3.4200, '1995-02-02')),
  ('b', pg_temp.member('b7622222-2222-4222-8222-767676767676', 'Bisi', 6.4281, 3.4219, '1994-01-15')),
  ('c', pg_temp.member('b7633333-3333-4333-8333-767676767676', 'Chuka', 6.4600, 3.4100, '1993-07-07')),
  ('d', pg_temp.member('b7644444-4444-4444-8444-767676767676', 'Dayo', 6.4700, 3.4300, '1992-03-03')),
  ('e', pg_temp.member('b7655555-5555-4555-8555-767676767676', 'Efe', 6.4400, 3.4300, '1996-06-06')),
  ('g', pg_temp.member('b7666666-6666-4666-8666-767676767676', 'Gbemi', 6.4700, 3.4000, '1991-09-09')),
  ('h', pg_temp.member('b7677777-7777-4777-8777-767676767676', 'Hauwa', 6.4500, 3.4200, '1997-12-12'));

-- ---------------------------------------------------------------------------
-- Structure: functions are the only door, and the event log is partitioned and watched.
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT coalesce(array_agg(t || ':' || r || ':' || p ORDER BY t || ':' || r || ':' || p), '{}')
   FROM unnest(ARRAY['meet_safety_events', 'meet_restrictions', 'meet_suspensions',
                     'meet_banned_devices', 'meet_reports', 'meet_report_evidence']) t,
        unnest(ARRAY['anon', 'authenticated', 'service_role']) r,
        unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p
   WHERE has_table_privilege(r, 'public.' || t, p)),
  '{}'::text[], 'no client role, and not the service role, holds any privilege on a safety table');
SELECT is(
  (SELECT count(*)::int FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relrowsecurity AND c.relforcerowsecurity
     AND c.relname IN ('meet_safety_events', 'meet_restrictions', 'meet_suspensions',
                       'meet_banned_devices', 'meet_reports', 'meet_report_evidence',
                       'meet_text_rules', 'meet_number_words')), 8,
  'all eight force row level security');
SELECT ok((SELECT ph.months_ahead >= 2 FROM private.partition_health() ph
           WHERE ph.parent = 'public.meet_safety_events'),
  'meet_safety_events is monthly-partitioned ahead and partition_health watches it');
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
                      WHERE i.inhparent = 'public.meet_safety_events'::regclass
                        AND (has_table_privilege('authenticated', c.oid, 'SELECT')
                             OR has_table_privilege('anon', c.oid, 'SELECT'))),
  'and no client role reads a partition directly');
SELECT private.meet_ensure_safety_partitions(6);
SELECT ok((SELECT ph.months_ahead >= 6 FROM private.partition_health() ph
           WHERE ph.parent = 'public.meet_safety_events'),
  'the daily job''s own call makes the months it is asked for');
SELECT is(
  (SELECT coalesce(array_agg(c.relname || ':' || r || ':' || p ORDER BY c.relname || ':' || r || ':' || p), '{}')
   FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid,
        unnest(ARRAY['anon', 'authenticated', 'service_role']) r,
        unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES',
                     'TRIGGER']) p
   WHERE i.inhparent = 'public.meet_safety_events'::regclass
     AND has_table_privilege(r, c.oid, p)),
  '{}'::text[],
  'and no partition it makes grants anything to anybody, the service role included: a partition takes the schema''s default privileges, not the parent''s');
SELECT CASE WHEN to_regclass('cron.job') IS NULL THEN skip('pg_cron is not installed here', 1)
  ELSE results_eq(
    $$SELECT count(*)::int FROM cron.job
      WHERE jobname = 'meet-safety-partitions' AND command ~ 'meet_ensure_safety_partitions'
        AND command !~ 'ensure_monthly_partitions'$$,
    $$VALUES (1)$$,
    'meet-safety-partitions makes next month''s partitions through the call that revokes')
  END;
SELECT is((SELECT column_default FROM information_schema.columns
           WHERE table_schema = 'public' AND table_name = 'blocks' AND column_name = 'source'),
  '''errands''::text', 'an errands block is still written as before: source defaults to errands');

-- ---------------------------------------------------------------------------
-- A held bio opens a Meet case. Its author, support and an out-of-scope moderator cannot read it;
-- the errands tools neither list nor decide it.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7666666-6666-4666-8666-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_save_profile('key-76-g-bio-000001', NULL,
    'Looking for a sponsor', NULL, NULL, NULL, NULL, NULL)$$,
  'a bio with a held term is saved');
RESET ROLE;
INSERT INTO ids SELECT 'g_case', c.id FROM public.moderation_cases c
WHERE c.subject_kind = 'meet_profile' AND c.subject_id = (SELECT id FROM ids WHERE name = 'g')::text;
SELECT ok((SELECT text_moderation = 'held' AND status <> 'active' FROM public.meet_profiles
           WHERE id = (SELECT id FROM ids WHERE name = 'g'))
          AND (SELECT labels @> '[{"review": "text", "surface": "bio", "category": "solicitation"}]'
               FROM public.moderation_cases WHERE id = (SELECT id FROM ids WHERE name = 'g_case')),
  'it is held, out of discovery, and a meet_profile case opens with the surface and category');

SELECT pg_temp.act('b7666666-6666-4666-8666-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.moderation_cases WHERE subject_kind LIKE 'meet\_%'), 0,
  'the author cannot read a case about their own Meet content: no report oracle');
RESET ROLE;
SELECT pg_temp.act('b7685555-5555-4555-8555-767676767676');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.moderation_cases WHERE subject_kind LIKE 'meet\_%'), 0,
  'a support agent in the same country reads no Meet case');
SELECT is((SELECT count(*)::int FROM public.moderation_queue(200) q WHERE q.subject_kind LIKE 'meet\_%'),
  0, 'and the errands queue lists none');
SELECT throws_ok(format('SELECT public.decide_moderation_case(%L, %L, true)',
                        'key-76-sa-decide-0001', (SELECT id FROM ids WHERE name = 'g_case')),
  'P0001', 'ERR_MODERATION_CASE_NOT_FOUND', 'nor can decide_moderation_case decide it');
SELECT throws_ok($$SELECT * FROM public.admin_meet_moderation_queue()$$, '42501',
  'ERR_PERMISSION_DENIED', 'and the Meet queue is closed to support');
SELECT throws_ok($$SELECT * FROM public.admin_meet_report_queue()$$, '42501',
  'ERR_PERMISSION_DENIED', 'as is the report queue');
RESET ROLE;
SELECT pg_temp.act('b7683333-3333-4333-8333-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.decide_moderation_case(%L, %L, true)',
                        'key-76-s1-decide-0001', (SELECT id FROM ids WHERE name = 'g_case')),
  'P0001', 'ERR_MODERATION_CASE_NOT_FOUND', 'a super admin cannot decide it through the errands tool either');
RESET ROLE;
SELECT pg_temp.act('b7682222-2222-4222-8222-767676767676');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.moderation_cases WHERE subject_kind LIKE 'meet\_%'), 0,
  'a meet moderator scoped to Kenya reads no Nigerian case');
SELECT is((SELECT count(*)::int FROM public.admin_meet_moderation_queue()), 0,
  'and their queue is empty');
SELECT throws_ok(format('SELECT public.admin_meet_decide_case(%L, %L, true, NULL)',
                        'key-76-k-decide-00001', (SELECT id FROM ids WHERE name = 'g_case')),
  'P0001', 'ERR_MODERATION_CASE_NOT_FOUND', 'and cannot decide it');
RESET ROLE;

SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.moderation_cases
           WHERE id = (SELECT id FROM ids WHERE name = 'g_case')), 1,
  'a meet moderator in Nigeria reads it');
INSERT INTO results SELECT 'queue', to_jsonb(q) FROM public.admin_meet_moderation_queue() q
WHERE q.case_id = (SELECT id FROM ids WHERE name = 'g_case');
RESET ROLE;
SELECT ok((SELECT (r ->> 'priority')::int = 5 AND r -> 'content' ->> 'bio' = 'Looking for a sponsor'
                  AND r -> 'labels' ? 'solicitation'
                  AND (r ->> 'author_profile_id')::uuid = (SELECT id FROM ids WHERE name = 'g')
           FROM results WHERE name = 'queue'),
  'the queue shows it as a text hold (priority 5) with the text, the labels and the opaque author');
SELECT ok((SELECT count(*) >= 1 FROM audit.log
           WHERE action = 'meet.moderation_queue.read'
             AND actor_id = 'b7681111-1111-4111-8111-767676767676'),
  'reading the queue wrote an audit row');

SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676', 'aal2', false);
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_decide_case(%L, %L, true, NULL)',
                        'key-76-m-decide-stale1', (SELECT id FROM ids WHERE name = 'g_case')),
  'P0001', 'ERR_REAUTH_REQUIRED', 'deciding needs a TOTP code from the last five minutes');
RESET ROLE;
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.admin_meet_moderation_queue()$$, '42501',
  'ERR_PERMISSION_DENIED', 'and every console function needs aal2');
RESET ROLE;
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_decide_case('key-76-m-decide-00001',
    (SELECT id FROM ids WHERE name = 'g_case'), true, 'solicitation') ->> 'status', 'upheld',
  'a meet moderator upholds the hold');
RESET ROLE;
SELECT ok((SELECT bio IS NULL AND text_moderation = 'clean' AND status = 'active'
           FROM public.meet_profiles WHERE id = (SELECT id FROM ids WHERE name = 'g')),
  'the bio is cleared, the rest is clean, and the profile is active again');
SELECT ok(EXISTS (SELECT 1 FROM public.notifications n
                  WHERE n.user_id = 'b7666666-6666-4666-8666-767676767676'
                    AND n.kind = 'meet_account' AND n.params = '{}'::jsonb),
  'the author is told by key, with nothing in the params');

-- Held text its owner replaces before anybody decides it: the case closes as superseded, and a
-- decision can no longer act on the clean text that replaced it.
SELECT pg_temp.act('b7666666-6666-4666-8666-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_save_profile('key-76-g-bio-000002', NULL,
    'looking for a sponsor', NULL, NULL, NULL, NULL, NULL)$$,
  'Gbemi saves a held bio again');
RESET ROLE;
INSERT INTO ids SELECT 'g_case2', c.id FROM public.moderation_cases c
WHERE c.subject_kind = 'meet_profile' AND c.subject_id = (SELECT id FROM ids WHERE name = 'g')::text
  AND c.status = 'open' AND c.labels @> '[{"review": "text"}]';
INSERT INTO results SELECT 'g_notices', to_jsonb(count(*)) FROM public.notifications
WHERE user_id = 'b7666666-6666-4666-8666-767676767676';
SELECT pg_temp.act('b7666666-6666-4666-8666-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_save_profile('key-76-g-bio-000003', NULL,
    'I love hiking and jollof', NULL, NULL, NULL, NULL, NULL)$$,
  'and replaces it with a clean one before anybody has decided it');
RESET ROLE;
SELECT ok((SELECT status = 'overturned' AND reviewer_id IS NULL AND labels @> '[{"superseded": true}]'
           FROM public.moderation_cases WHERE id = (SELECT id FROM ids WHERE name = 'g_case2')),
  'the case about the old text closes as superseded, decided by nobody');
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_decide_case(%L, %L, true, NULL)',
                        'key-76-m-decide-00002', (SELECT id FROM ids WHERE name = 'g_case2')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'so a moderator can no longer uphold it');
RESET ROLE;
SELECT ok((SELECT bio = 'I love hiking and jollof' AND text_moderation = 'clean'
           FROM public.meet_profiles WHERE id = (SELECT id FROM ids WHERE name = 'g'))
          AND (SELECT count(*) FROM public.notifications WHERE user_id = 'b7666666-6666-4666-8666-767676767676')
              = (SELECT (r #>> '{}')::bigint FROM results WHERE name = 'g_notices'),
  'the clean bio stands, and Gbemi is told nothing: there was no decision');
SELECT pg_temp.act('b7666666-6666-4666-8666-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('g_prompt', public.meet_save_prompt('key-76-g-prompt-0001', 'sunday',
  'Church, then looking for a sponsor', 0));
SELECT lives_ok($$SELECT public.meet_save_prompt('key-76-g-prompt-0002', 'sunday',
    'Church, then jollof with my sisters', 0)$$,
  'a held prompt answer is replaced with a clean one');
RESET ROLE;
SELECT ok((SELECT moderation = 'clean' FROM public.meet_prompts
           WHERE id = (SELECT id FROM ids WHERE name = 'g_prompt'))
          AND NOT EXISTS (SELECT 1 FROM public.moderation_cases
                          WHERE subject_kind = 'meet_prompt' AND status = 'open'
                            AND subject_id = (SELECT id FROM ids WHERE name = 'g_prompt')::text)
          AND EXISTS (SELECT 1 FROM public.moderation_cases
                      WHERE subject_kind = 'meet_prompt' AND status = 'overturned'
                        AND reviewer_id IS NULL AND labels @> '[{"superseded": true}]'
                        AND subject_id = (SELECT id FROM ids WHERE name = 'g_prompt')::text),
  'its case closes as superseded too, so an upheld decision cannot remove the clean answer');

-- ---------------------------------------------------------------------------
-- Photos (OD-41): every photo waits for a person, and "appears under 18" starts a child-safety
-- review with its evidence copied out of the profile's folder.
-- ---------------------------------------------------------------------------
INSERT INTO ids VALUES ('g_photo1', gen_random_uuid()), ('g_photo2', gen_random_uuid());
INSERT INTO public.meet_photos (id, profile_id, position, inbox_path, thumb_inbox_path)
SELECT p.id, (SELECT id FROM ids WHERE name = 'g'), p.pos,
       'b7666666-6666-4666-8666-767676767676/' || gen_random_uuid() || '.jpg',
       'b7666666-6666-4666-8666-767676767676/' || gen_random_uuid() || '.jpg'
FROM (VALUES ((SELECT id FROM ids WHERE name = 'g_photo1'), 1),
             ((SELECT id FROM ids WHERE name = 'g_photo2'), 2)) p (id, pos);
SELECT is(private.meet_media_ingested('photo', i.id,
            (SELECT id FROM ids WHERE name = 'g') || '/p/' || i.id || '.jpg',
            (SELECT id FROM ids WHERE name = 'g') || '/pt/' || i.id || '.jpg',
            encode(sha256(convert_to(i.name, 'UTF8')), 'hex'), 1080, 1350, 'image/jpeg'),
          '{"accepted": true}'::jsonb, 'the worker reports ' || i.name)
FROM ids i WHERE i.name IN ('g_photo1', 'g_photo2') ORDER BY i.name;
SELECT is((SELECT count(*)::int FROM public.moderation_cases c
           WHERE c.subject_kind = 'meet_photo' AND c.status = 'open'
             AND c.subject_id IN (SELECT id::text FROM ids WHERE name IN ('g_photo1', 'g_photo2'))
             AND c.labels @> '[{"review": "photo", "first_photo": false}]'),
  2, 'each ingested photo opens its review case (not a first photo: Gbemi has one approved)');
SELECT is(private.meet_case_priority('meet_photo', '[{"review": "photo", "first_photo": true}]'), 3::smallint,
  'a first photo outranks other photos, which blocks onboarding otherwise (§8.3)');

SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_decide_photo('key-76-m-photo-000001',
    (SELECT id FROM ids WHERE name = 'g_photo1'), true, NULL) ->> 'status', 'approved',
  'a moderator approves a photo');
SELECT throws_ok(format('SELECT public.admin_meet_decide_photo(%L, %L, false, NULL)',
                        'key-76-m-photo-noreas', (SELECT id FROM ids WHERE name = 'g_photo2')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a rejection needs a reason');
SELECT is(public.admin_meet_decide_photo('key-76-m-photo-000002',
    (SELECT id FROM ids WHERE name = 'g_photo2'), false, 'underage_appearance') ->> 'status',
  'rejected', 'and rejects one as appearing under 18');
RESET ROLE;
SELECT ok((SELECT status = 'overturned' FROM public.moderation_cases
           WHERE subject_kind = 'meet_photo'
             AND subject_id = (SELECT id FROM ids WHERE name = 'g_photo1')::text)
          AND (SELECT status = 'upheld' FROM public.moderation_cases
               WHERE subject_kind = 'meet_photo'
                 AND subject_id = (SELECT id FROM ids WHERE name = 'g_photo2')::text),
  'each decision closes the photo''s case the same way');
SELECT is((SELECT hold_reason FROM public.meet_profiles WHERE id = (SELECT id FROM ids WHERE name = 'g')),
  'underage_report', 'the profile is held from discovery at once');
INSERT INTO ids SELECT 'g_review', r.id FROM public.meet_reports r
WHERE r.origin = 'system' AND r.subject_id = (SELECT id FROM ids WHERE name = 'g_photo2')::text;
SELECT ok((SELECT priority = 1 AND reason_code = 'underage' AND held_subject
                  AND sla_due_at <= created_at + interval '2 hours'
           FROM public.meet_reports WHERE id = (SELECT id FROM ids WHERE name = 'g_review')),
  'and a priority-1 child-safety review opens with the two-hour SLA');
SELECT is((SELECT media_copies[1] FROM public.meet_report_evidence
           WHERE report_id = (SELECT id FROM ids WHERE name = 'g_review')),
  (SELECT id FROM ids WHERE name = 'g') || '/e/' || (SELECT id FROM ids WHERE name = 'g_review')
    || '/' || (SELECT id FROM ids WHERE name = 'g_photo2') || '.jpg',
  'the photo is recorded as evidence under the profile''s e/ folder');
SELECT ok(EXISTS (SELECT 1 FROM private.outbox o
                  WHERE o.aggregate = 'storage' AND o.event_type = 'storage.copy_object'
                    AND o.aggregate_id = (SELECT id FROM ids WHERE name = 'g')::text
                    AND o.payload ->> 'to' LIKE '%/e/%'),
  'and the storage worker is asked to copy it there');
INSERT INTO results SELECT 'g_copy', to_jsonb(media_copies[1]) FROM public.meet_report_evidence
WHERE report_id = (SELECT id FROM ids WHERE name = 'g_review');
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT is(private.meet_media_visible_to((SELECT r #>> '{}' FROM results WHERE name = 'g_copy'),
    'b7681111-1111-4111-8111-767676767676'::uuid), true,
  'a moderator in scope may read the evidence copy');
RESET ROLE;
SELECT pg_temp.act('b7666666-6666-4666-8666-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is(private.meet_media_visible_to((SELECT r #>> '{}' FROM results WHERE name = 'g_copy'),
    'b7666666-6666-4666-8666-767676767676'::uuid), false,
  'its owner may not');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Reports (§4.2, §8.4, OD-49).
-- ---------------------------------------------------------------------------
SELECT ok(private.meet_discoverable_to((SELECT id FROM ids WHERE name = 'e'),
                                       (SELECT id FROM ids WHERE name = 'h')),
  'before any report, Hauwa is discoverable to Efe');
SELECT pg_temp.act('b7677777-7777-4777-8777-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
INSERT INTO results VALUES ('h_state', public.meet_get_state()),
                           ('h_profile', public.meet_get_my_profile());
RESET ROLE;
SELECT pg_temp.act('b7611111-1111-4111-8111-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
INSERT INTO results VALUES ('report_h', public.meet_report('key-76-a-report-h0001', 'meet_profile',
  (SELECT id FROM ids WHERE name = 'h')::text, 'underage', 'Says she is in SS2', true));
INSERT INTO results VALUES ('report_b', public.meet_report('key-76-a-report-b0001', 'meet_profile',
  (SELECT id FROM ids WHERE name = 'b')::text, 'asking_for_gifts', NULL, false));
SELECT is(public.meet_report('key-76-a-report-h0001', 'meet_profile',
    (SELECT id FROM ids WHERE name = 'h')::text, 'underage', 'Says she is in SS2', true),
  (SELECT r FROM results WHERE name = 'report_h'), 'a replay returns the same report');
SELECT throws_ok(format('SELECT public.meet_report(%L, %L, %L, %L, NULL, true)',
    'key-76-a-report-self1', 'meet_profile', (SELECT id FROM ids WHERE name = 'a'), 'spam'),
  '22023', 'ERR_INVALID_ARGUMENT', 'nobody reports themselves');
SELECT throws_ok(format('SELECT public.meet_report(%L, %L, %L, %L, NULL, true)',
    'key-76-a-report-none1', 'meet_profile', gen_random_uuid(), 'spam'),
  'P0001', 'ERR_MEET_PROFILE_NOT_FOUND', 'an unknown subject is not found');
SELECT throws_ok($$SELECT public.meet_report('key-76-a-report-badk1', 'none', NULL, 'spam', NULL, true)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a report with no subject is a child-safety concern and nothing else');
SELECT lives_ok($$SELECT public.meet_report('key-76-a-report-csc01', 'none', NULL, 'child_safety',
    'Somebody here said they are 14', false)$$,
  'a child-safety concern with no subject is taken');
SELECT ok(NOT has_table_privilege('authenticated', 'public.meet_reports', 'SELECT'),
  'and the reporter cannot read reports from the table, theirs included');
RESET ROLE;

SELECT ok((SELECT priority = 1 AND held_subject AND status = 'open'
           FROM public.meet_reports WHERE id = (SELECT (r ->> 'report_id')::uuid FROM results WHERE name = 'report_h')),
  'an underage report is priority 1 and holds its subject');
SELECT is((SELECT hold_reason FROM public.meet_profiles WHERE id = (SELECT id FROM ids WHERE name = 'h')),
  'underage_report', 'the hold is immediate (OD-49)');
SELECT ok(NOT private.meet_discoverable_to((SELECT id FROM ids WHERE name = 'e'),
                                           (SELECT id FROM ids WHERE name = 'h')),
  'so Hauwa is no longer discoverable to anybody, Efe included');
SELECT pg_temp.act('b7677777-7777-4777-8777-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_state()::text, (SELECT r::text FROM results WHERE name = 'h_state'),
  'yet her own meet_get_state is byte for byte what it was: a report''s hold is no report oracle (D25)');
SELECT is(public.meet_get_my_profile()::text, (SELECT r::text FROM results WHERE name = 'h_profile'),
  'and so is her own profile');
RESET ROLE;
SELECT ok(private.is_blocked_pair('b7611111-1111-4111-8111-767676767676',
                                  'b7677777-7777-4777-8777-767676767676')
          AND (SELECT source FROM public.blocks
               WHERE blocker_id = 'b7611111-1111-4111-8111-767676767676'
                 AND blocked_id = 'b7677777-7777-4777-8777-767676767676') = 'meet',
  '"also block" blocked her, as a Meet block');
SELECT ok((SELECT priority = 2 AND NOT held_subject
           FROM public.meet_reports WHERE id = (SELECT (r ->> 'report_id')::uuid FROM results WHERE name = 'report_b'))
          AND (SELECT hold_reason IS NULL FROM public.meet_profiles WHERE id = (SELECT id FROM ids WHERE name = 'b'))
          AND NOT private.is_blocked_pair('b7611111-1111-4111-8111-767676767676',
                                          'b7622222-2222-4222-8222-767676767676'),
  'a money report is priority 2, holds nobody, and with "also block" off blocks nobody');
SELECT ok((SELECT ev.snapshot ->> 'kind' = 'profile' AND ev.snapshot ->> 'first_name' = 'Bisi'
                  AND cardinality(ev.media_copies) = 1
                  AND ev.media_copies[1] LIKE (SELECT id FROM ids WHERE name = 'b') || '/e/%'
           FROM public.meet_report_evidence ev
           WHERE ev.report_id = (SELECT (r ->> 'report_id')::uuid FROM results WHERE name = 'report_b')),
  'the evidence is a snapshot of the profile with its photo copied, taken when it was reported');

-- A held person who deletes their profile and makes a new one keeps the hold.
SELECT pg_temp.act('b7677777-7777-4777-8777-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT public.meet_delete_profile('key-76-h-delete-00001');
SELECT public.meet_save_profile('key-76-h-recreate-001', 'Hauwa', NULL, NULL, NULL, NULL, NULL, NULL);
RESET ROLE;
SELECT is((SELECT hold_reason FROM public.meet_profiles
           WHERE user_id = 'b7677777-7777-4777-8777-767676767676'),
  'underage_report', 'deleting the profile and making a new one is not the way out of the hold');

UPDATE public.remote_config SET value = '3' WHERE key = 'meet.limits.reports_per_day';
SELECT pg_temp.act('b7611111-1111-4111-8111-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.meet_report(%L, %L, %L, %L, NULL, false)',
    'key-76-a-report-rate1', 'meet_profile', (SELECT id FROM ids WHERE name = 'c'), 'spam'),
  'P0001', 'ERR_MEET_RATE_LIMITED', 'reports per day are capped (meet.limits.reports_per_day)');
SELECT is(public.meet_report('key-76-a-report-h0001', 'meet_profile',
    (SELECT id FROM ids WHERE name = 'h')::text, 'underage', 'Says she is in SS2', true),
  (SELECT r FROM results WHERE name = 'report_h'),
  'a replay at the cap, of a subject since deleted, still returns the report it made');
RESET ROLE;
UPDATE public.remote_config SET value = '20' WHERE key = 'meet.limits.reports_per_day';

SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
INSERT INTO results SELECT 'report_queue', jsonb_agg(q) FROM public.admin_meet_report_queue('open') q;
INSERT INTO results VALUES ('report_detail', public.admin_meet_report_detail(
  (SELECT (r ->> 'report_id')::uuid FROM results WHERE name = 'report_h')));
RESET ROLE;
SELECT is((SELECT (r -> 0 ->> 'priority')::int FROM results WHERE name = 'report_queue'), 1,
  'the report queue puts child safety first');
SELECT ok((SELECT r -> 'evidence' -> 'snapshot' ->> 'first_name' = 'Hauwa'
                  AND r ->> 'details' = 'Says she is in SS2'
           FROM results WHERE name = 'report_detail'),
  'the detail carries the details and the evidence snapshot');
SELECT ok((SELECT count(*) >= 1 FROM audit.log
           WHERE action = 'meet.report.read'
             AND target_id = (SELECT r ->> 'report_id' FROM results WHERE name = 'report_h')),
  'and opening it wrote an audit row');
SELECT pg_temp.act('b7682222-2222-4222-8222-767676767676');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.admin_meet_report_queue('open')), 0,
  'a moderator scoped to Kenya sees none of the Nigerian reports');
SELECT throws_ok(format('SELECT public.admin_meet_report_detail(%L)',
                        (SELECT r ->> 'report_id' FROM results WHERE name = 'report_h')),
  'P0001', 'ERR_MEET_REPORT_NOT_FOUND', 'and cannot open one');
RESET ROLE;

SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_resolve_report(%L, %L, %L, NULL)',
    'key-76-m-resolve-warn1', (SELECT r ->> 'report_id' FROM results WHERE name = 'report_b'), 'warned'),
  '22023', 'ERR_INVALID_ARGUMENT', 'asking for money is not something to warn about (§8.8)');
SELECT throws_ok(format('SELECT public.admin_meet_resolve_report(%L, %L, %L, NULL)',
    'key-76-m-resolve-susp1', (SELECT r ->> 'report_id' FROM results WHERE name = 'report_b'), 'suspended'),
  '22023', 'ERR_INVALID_ARGUMENT', 'and "suspended" needs a suspension made first');
SELECT is(public.admin_meet_resolve_report('key-76-m-resolve-h0001',
    (SELECT (r ->> 'report_id')::uuid FROM results WHERE name = 'report_h'), 'dismissed',
    'Adult, ID seen on video call') ->> 'status', 'dismissed',
  'a moderator dismisses the underage report');
RESET ROLE;
SELECT is((SELECT hold_reason FROM public.meet_profiles
           WHERE user_id = 'b7677777-7777-4777-8777-767676767676'), NULL,
  'and the hold comes off: a person released it');
SELECT ok((SELECT retain_until > now() + interval '89 days' FROM public.meet_report_evidence
           WHERE report_id = (SELECT (r ->> 'report_id')::uuid FROM results WHERE name = 'report_h')),
  'its evidence is kept for the retention period after closing');

-- ---------------------------------------------------------------------------
-- Blocks (OD-52, D15).
-- ---------------------------------------------------------------------------
INSERT INTO ids SELECT 'h2', id FROM public.meet_profiles
WHERE user_id = 'b7677777-7777-4777-8777-767676767676';
SELECT pg_temp.act('b7611111-1111-4111-8111-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT lives_ok(format('SELECT public.meet_block(%L, %L)', 'key-76-a-block-c0001',
                       (SELECT id FROM ids WHERE name = 'c')),
  'Adaeze blocks Chuka in Meet');
SELECT is((SELECT count(*)::int FROM public.blocks WHERE source = 'meet'), 0,
  'and cannot read the row: its blocked_id is the auth uid behind an opaque profile');
SELECT set_eq($$SELECT profile_id FROM public.meet_blocked_profiles()$$,
  ARRAY[(SELECT id FROM ids WHERE name = 'c'),
        (SELECT id FROM ids WHERE name = 'h2')],
  'her Meet block list names profiles, by Meet id');
SELECT lives_ok($$SELECT public.block_user('b7655555-5555-4555-8555-767676767676', NULL)$$,
  'an errands block still works');
SELECT is((SELECT count(*)::int FROM public.blocks
           WHERE blocked_id = 'b7655555-5555-4555-8555-767676767676' AND source = 'errands'), 1,
  'and is read back exactly as before');
RESET ROLE;
SELECT ok(private.is_blocked_pair('b7633333-3333-4333-8333-767676767676',
                                  'b7611111-1111-4111-8111-767676767676'),
  'a Meet block is a block both ways and everywhere: is_blocked_pair, unchanged, sees it');
SELECT pg_temp.act('b7685555-5555-4555-8555-767676767676');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.blocks WHERE source = 'meet'), 0,
  'support reads no Meet block');
RESET ROLE;
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT count(*) >= 2 FROM public.blocks WHERE source = 'meet'),
  'a meet moderator in scope does');
RESET ROLE;
SELECT pg_temp.act('b7611111-1111-4111-8111-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT lives_ok(format('SELECT public.meet_unblock(%L, %L)', 'key-76-a-unblock-c001',
                       (SELECT id FROM ids WHERE name = 'c')), 'she unblocks him');
RESET ROLE;
SELECT ok(NOT private.is_blocked_pair('b7633333-3333-4333-8333-767676767676',
                                      'b7611111-1111-4111-8111-767676767676'),
  'and the block is gone');

-- ---------------------------------------------------------------------------
-- Strikes (§8.2, D24): a blocked send records a strike and returns; the strike survives.
-- ---------------------------------------------------------------------------
INSERT INTO results VALUES ('strike1', private.meet_screen_outgoing(
  (SELECT id FROM ids WHERE name = 'c'), 'c7600000-0000-4000-8000-767676767676',
  'my number is 0803 123 4567', 'message'));
SELECT ok((SELECT r ->> 'action' = 'block' AND r ->> 'category' = 'contact'
                  AND r -> 'restricted_until' = 'null'::jsonb FROM results WHERE name = 'strike1'),
  'a phone number in a message is refused and returned, with no restriction yet');
SELECT ok((SELECT count(*) = 1 AND bool_and(e.kind = 'contact_blocked' AND e.surface = 'message'
                                            AND e.rule_keys @> ARRAY['digit_run'])
           FROM public.meet_safety_events e
           WHERE e.user_id = 'b7633333-3333-4333-8333-767676767676'),
  'the strike is recorded, and survives because nothing raised (S.2)');
SELECT is((SELECT count(*)::int FROM public.meet_safety_events e,
                LATERAL unnest(e.rule_keys) k
           WHERE e.user_id = 'b7633333-3333-4333-8333-767676767676' AND k ~ '[0-9]'),
  0, 'it holds rule keys only, never the number');
INSERT INTO results VALUES ('strike2', private.meet_screen_outgoing(
  (SELECT id FROM ids WHERE name = 'c'), NULL, 'ada.obi@gmail.com', 'message'));
INSERT INTO results VALUES ('strike3', private.meet_screen_outgoing(
  (SELECT id FROM ids WHERE name = 'c'), NULL, 'snap me ada_luv', 'message'));
SELECT ok((SELECT (r ->> 'restricted_until')::timestamptz > now() + interval '23 hours'
           FROM results WHERE name = 'strike3'),
  'the third strike in a day restricts sending for a day, and says until when');
SELECT set_eq($$SELECT scope FROM public.meet_restrictions
               WHERE user_id = 'b7633333-3333-4333-8333-767676767676' AND source = 'auto_contact'$$,
  ARRAY['messages', 'new_conversations'], 'as two restrictions: messages and new conversations');
SELECT pg_temp.act('b7633333-3333-4333-8333-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is(jsonb_array_length(public.meet_get_state() -> 'restrictions'), 2,
  'meet_get_state shows both, with their end');
RESET ROLE;
INSERT INTO results VALUES ('mention', private.meet_screen_outgoing(
  (SELECT id FROM ids WHERE name = 'c'), NULL, 'I don''t use WhatsApp', 'message'));
SELECT ok((SELECT r ->> 'action' = 'allow' AND r ->> 'category' = 'platform'
           FROM results WHERE name = 'mention')
          AND (SELECT count(*) = 1 FROM public.meet_safety_events
               WHERE user_id = 'b7633333-3333-4333-8333-767676767676' AND kind = 'platform_mention')
          AND (SELECT count(*) = 3 FROM public.meet_safety_events
               WHERE user_id = 'b7633333-3333-4333-8333-767676767676' AND kind = 'contact_blocked'),
  'a platform word on its own is delivered and recorded as a mention, not a strike');
SELECT private.meet_screen_outgoing((SELECT id FROM ids WHERE name = 'c'), NULL, t, 'message')
FROM unnest(ARRAY['call me on 08031234567', 'www.adaobi.ng']) t;
SELECT is((SELECT count(*)::int FROM public.moderation_cases
           WHERE subject_kind = 'meet_profile' AND status = 'open'
             AND subject_id = (SELECT id FROM ids WHERE name = 'c')::text
             AND labels @> '[{"review": "strikes"}]'),
  1, 'five strikes in a week open a case for a person (who alone may suspend)');

-- ---------------------------------------------------------------------------
-- Suspensions (§4.3): bounded by role, and the access check, discovery and the phones follow.
-- ---------------------------------------------------------------------------
SELECT ok(private.meet_discoverable_to((SELECT id FROM ids WHERE name = 'a'),
                                       (SELECT id FROM ids WHERE name = 'b')),
  'before a suspension, Bisi is discoverable to Adaeze');
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.admin_meet_suspend('key-76-m-suspend-31d01',
    'b7622222-2222-4222-8222-767676767676', now() + interval '31 days', 'solicitation', NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a meet moderator cannot suspend for more than 30 days');
SELECT throws_ok($$SELECT public.admin_meet_suspend('key-76-m-suspend-perm01',
    'b7622222-2222-4222-8222-767676767676', NULL, 'solicitation', NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'and a permanent ban is for child safety, underage and ban evasion only');
INSERT INTO results VALUES ('suspend_b', public.admin_meet_suspend('key-76-m-suspend-b0001',
  'b7622222-2222-4222-8222-767676767676', now() + interval '30 days', 'solicitation',
  'Asked two people for transport money'));
RESET ROLE;
SELECT ok((SELECT r ->> 'suspension_id' IS NOT NULL AND r -> 'approval_id' = 'null'::jsonb
           FROM results WHERE name = 'suspend_b'),
  'thirty days is within a moderator''s bound and needs no second signature');
SELECT is(private.meet_access_refusal('b7622222-2222-4222-8222-767676767676', 'meet.v5', false),
  'ERR_MEET_SUSPENDED', 'the access check refuses the suspended person');
SELECT ok(NOT private.meet_discoverable_to((SELECT id FROM ids WHERE name = 'a'),
                                           (SELECT id FROM ids WHERE name = 'b')),
  'who disappears from discovery');
SELECT is(private.meet_access_refusal('b7655555-5555-4555-8555-767676767676', 'meet.v5', false),
  'ERR_MEET_UNAVAILABLE', 'and another account on the same phone is shut out too');
SELECT pg_temp.act('b7622222-2222-4222-8222-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT ok((public.meet_get_state() -> 'suspension' ->> 'ends_at')::timestamptz > now(),
  'meet_get_state tells the suspended person when it ends');
SELECT throws_ok($$SELECT public.meet_get_my_profile()$$, 'P0001', 'ERR_MEET_SUSPENDED',
  'every other Meet function refuses them');
SELECT lives_ok(format('SELECT public.meet_report(%L, %L, %L, %L, NULL, true)',
                       'key-76-b-report-a0001', 'meet_profile',
                       (SELECT id FROM ids WHERE name = 'd'), 'harassment'),
  'but a suspended person can still report and block');
SELECT lives_ok($$SELECT public.meet_pause('key-76-b-pause-000001', true)$$,
  'and still leave: pause, hide, delete');
RESET ROLE;
SELECT pg_temp.act('b7682222-2222-4222-8222-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_lift_suspension(%L, %L, NULL)',
                        'key-76-k-lift-b000001', (SELECT r ->> 'suspension_id' FROM results WHERE name = 'suspend_b')),
  'P0001', 'ERR_MEET_SUSPENSION_NOT_FOUND', 'a moderator out of scope cannot lift it');
RESET ROLE;
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_resolve_report('key-76-m-resolve-b0001',
    (SELECT (r ->> 'report_id')::uuid FROM results WHERE name = 'report_b'), 'suspended', NULL)
    ->> 'outcome', 'suspended', 'the money report closes as suspended against the 30-day suspension');
SELECT ok((public.admin_meet_lift_suspension('key-76-m-lift-b000001',
    (SELECT (r ->> 'suspension_id')::uuid FROM results WHERE name = 'suspend_b'),
    'Appeal upheld') ->> 'lifted')::boolean, 'the moderator who made it lifts it');
RESET ROLE;
SELECT ok(private.meet_access_refusal('b7622222-2222-4222-8222-767676767676', 'meet.v5', false) IS NULL
          AND private.meet_access_refusal('b7655555-5555-4555-8555-767676767676', 'meet.v5', false) IS NULL,
  'lifted, both the person and the other account on the phone are let back in');

-- A permanent ban needs a second person.
SELECT pg_temp.act('b7683333-3333-4333-8333-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.admin_meet_suspend('key-76-s1-suspend-366d1',
    'b7644444-4444-4444-8444-767676767676', now() + interval '366 days', 'scam', NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a super admin cannot suspend for more than a year');
INSERT INTO results VALUES ('ban_d', public.admin_meet_suspend('key-76-s1-ban-d000001',
  'b7644444-4444-4444-8444-767676767676', NULL, 'ban_evasion', 'Second account after a ban'));
RESET ROLE;
SELECT ok((SELECT ends_at IS NOT NULL AND ends_at <= now() + interval '365 days'
                  AND approval_id = (SELECT (r ->> 'approval_id')::uuid FROM results WHERE name = 'ban_d')
           FROM public.meet_suspensions
           WHERE id = (SELECT (r ->> 'suspension_id')::uuid FROM results WHERE name = 'ban_d')),
  'asking for a permanent ban suspends at once, for the asker''s maximum, and waits for a signature');
SELECT throws_ok(format('UPDATE public.meet_suspensions SET ends_at = NULL WHERE id = %L',
                        (SELECT r ->> 'suspension_id' FROM results WHERE name = 'ban_d')),
  '42501', 'ERR_PERMISSION_DENIED', 'no write path makes it permanent without the signature, not even a direct update');
SELECT pg_temp.act('b7683333-3333-4333-8333-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_approve_ban(%L, %L)', 'key-76-s1-approve-own1',
                        (SELECT r ->> 'approval_id' FROM results WHERE name = 'ban_d')),
  '42501', 'ERR_PERMISSION_DENIED', 'whoever asked cannot sign it');
RESET ROLE;
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_approve_ban(%L, %L)', 'key-76-m-approve-0001',
                        (SELECT r ->> 'approval_id' FROM results WHERE name = 'ban_d')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor can a meet moderator');
SELECT is((SELECT count(*)::int FROM public.approvals WHERE subject_kind = 'meet_ban'), 1,
  'a meet moderator in scope can see the pending ban');
RESET ROLE;
SELECT pg_temp.act('b7686666-6666-4666-8666-767676767676');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.approvals WHERE subject_kind = 'meet_ban'), 0,
  'a finance officer in the same country cannot (D25)');
RESET ROLE;
SELECT pg_temp.act('b7684444-4444-4444-8444-767676767676');
SET LOCAL ROLE authenticated;
SELECT ok((public.admin_meet_approve_ban('key-76-s2-approve-0001',
    (SELECT (r ->> 'approval_id')::uuid FROM results WHERE name = 'ban_d')) ->> 'permanent')::boolean,
  'a second super admin signs it');
RESET ROLE;
SELECT ok((SELECT ends_at IS NULL FROM public.meet_suspensions
           WHERE id = (SELECT (r ->> 'suspension_id')::uuid FROM results WHERE name = 'ban_d'))
          AND (SELECT status = 'approved' AND approved_by <> requested_by FROM public.approvals
               WHERE id = (SELECT (r ->> 'approval_id')::uuid FROM results WHERE name = 'ban_d')),
  'and it is permanent, with two different people on the record');
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_lift_suspension(%L, %L, NULL)',
                        'key-76-m-lift-d000001', (SELECT r ->> 'suspension_id' FROM results WHERE name = 'ban_d')),
  'P0001', 'ERR_MEET_SUSPENSION_NOT_FOUND', 'a meet moderator cannot lift a ban they did not make');
RESET ROLE;
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676', 'aal2', false);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.admin_meet_suspend('key-76-m-suspend-stale1',
    'b7622222-2222-4222-8222-767676767676', now() + interval '1 day', 'other', NULL)$$,
  'P0001', 'ERR_REAUTH_REQUIRED', 'suspending needs a fresh TOTP code');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The person's summary, and a birth-date correction.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7685555-5555-4555-8555-767676767676');
SET LOCAL ROLE authenticated;
SELECT set_eq($$SELECT jsonb_object_keys(public.admin_meet_user_summary('b7644444-4444-4444-8444-767676767676'))$$,
  ARRAY['has_profile', 'status', 'suspended_until'], 'support gets three fields and no more');
RESET ROLE;
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
INSERT INTO results VALUES ('summary_c',
  public.admin_meet_user_summary('b7633333-3333-4333-8333-767676767676'));
RESET ROLE;
SELECT ok((SELECT (r -> 'eligibility' ->> 'age')::int BETWEEN 30 AND 40
                  AND NOT r -> 'eligibility' ? 'birth_date'
                  AND (r -> 'safety_events_30d' ->> 'contact_blocked')::int = 5
                  AND jsonb_array_length(r -> 'restrictions') = 2
                  AND r::text !~ '(seeking|prefs|first_name|bio)'
           FROM results WHERE name = 'summary_c'),
  'a moderator sees age, strikes and restrictions, never the birth date, "show me" or the text');
SELECT ok((SELECT count(*) >= 2 FROM audit.log WHERE action = 'meet.user_summary.read'),
  'each summary read wrote an audit row');
SELECT pg_temp.act('b7682222-2222-4222-8222-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.admin_meet_user_summary('b7633333-3333-4333-8333-767676767676')$$,
  'P0001', 'ERR_PROFILE_NOT_FOUND', 'out of scope, the person is not found');
RESET ROLE;

SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.admin_meet_correct_birth_date('key-76-m-dob-00000001',
    'b7611111-1111-4111-8111-767676767676', '1990-05-05', 'Passport seen')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'a birth-date correction is a super admin''s');
RESET ROLE;
SELECT pg_temp.act('b7683333-3333-4333-8333-767676767676');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_correct_birth_date('key-76-s1-dob-0000001',
    'b7611111-1111-4111-8111-767676767676', '1990-05-05', 'Passport seen on a video call')
    ->> 'method', 'support_corrected', 'a super admin corrects a date on evidence');
SELECT is(public.admin_meet_correct_birth_date('key-76-s1-dob-0000002',
    'b7655555-5555-4555-8555-767676767676', (current_date - interval '15 years')::date,
    'School ID shows 15') ->> 'status', 'refused_minor',
  'a corrected date under 18 makes the account a refusal');
RESET ROLE;
SELECT ok((SELECT status = 'refused_minor' AND birth_date IS NULL FROM public.meet_eligibility
           WHERE user_id = 'b7655555-5555-4555-8555-767676767676'),
  'and stores no date');
SELECT is((SELECT count(*)::int FROM audit.log
           WHERE action = 'meet.birth_date.correct'
             AND (after::text ~ '1990-05-05' OR after::text ~ '[0-9]{4}-[0-9]{2}-[0-9]{2}')),
  0, 'the audit row records the correction and the evidence note, never the date');
-- A date somebody typed bars no phone and may be tried again after 30 days (20261222130000). What
-- staff found on evidence is neither.
SELECT ok((SELECT count(*) = 1 AND bool_and(expires_at > now() + interval '364 days')
           FROM public.meet_age_refusal_devices r JOIN public.user_devices d
             ON d.device_fingerprint_hash = r.device_fingerprint_hash
           WHERE d.user_id = 'b7655555-5555-4555-8555-767676767676'),
  'and bars the phone that account uses for a year');
UPDATE public.meet_eligibility SET attested_at = now() - interval '31 days'
WHERE user_id = 'b7655555-5555-4555-8555-767676767676';
SELECT pg_temp.act('b7655555-5555-4555-8555-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_state() ->> 'eligibility', 'refused',
  'a month later the account is still refused: typing another date does not undo it');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Risk rules (§8.8): flags for a person, never a sanction.
-- ---------------------------------------------------------------------------
SELECT private.meet_screen_outgoing((SELECT id FROM ids WHERE name = 'd'), NULL, t, 'message')
FROM unnest(ARRAY['send me money', 'transport fare please', 'buy me a gift card']) t;
SELECT ok(private.run_risk_rules() >= 1, 'the hourly sweep runs the Meet rules');
SELECT is((SELECT count(*)::int FROM public.moderation_cases
           WHERE subject_kind = 'meet_profile' AND status = 'open'
             AND subject_id = (SELECT id FROM ids WHERE name = 'd')::text
             AND labels @> '[{"review": "risk", "rule_key": "solicitation_strikes"}]'),
  1, 'three money requests blocked in a week open a review for a meet moderator');
SELECT is((SELECT count(*)::int FROM public.fraud_flags WHERE rule_key LIKE 'meet\_%solicit%'),
  0, 'and not an errands fraud flag, which support reads (D25)');
SELECT is(private.meet_risk_rules(), 0, 'one open review per person per rule: a second run adds none');
SELECT is(private.meet_suspended_until('b7633333-3333-4333-8333-767676767676'), NULL,
  'no rule suspends anybody');

-- ---------------------------------------------------------------------------
-- The SLA health check, and erasure keeping the evidence.
-- ---------------------------------------------------------------------------
UPDATE public.meet_reports SET sla_due_at = now() - interval '1 minute'
WHERE id = (SELECT id FROM ids WHERE name = 'g_review');
SELECT is(private.record_meet_moderation_sla(), 'fail',
  'a child-safety review past its SLA fails the meet_moderation_sla check');

SELECT private.meet_erase_profile('b7666666-6666-4666-8666-767676767676');
SELECT ok(EXISTS (SELECT 1 FROM private.outbox o
                  WHERE o.event_type = 'storage.erase_prefix'
                    AND o.aggregate_id = (SELECT id FROM ids WHERE name = 'g')::text
                    AND o.payload -> 'preserve' @> jsonb_build_array(jsonb_build_object(
                          'to', (SELECT media_copies[1] FROM public.meet_report_evidence
                                 WHERE report_id = (SELECT id FROM ids WHERE name = 'g_review'))))),
  'deleting the profile asks the worker to make every pending evidence copy before it empties the folder');
SELECT ok(EXISTS (SELECT 1 FROM public.meet_report_evidence
                  WHERE report_id = (SELECT id FROM ids WHERE name = 'g_review')),
  'and the report and its evidence stay');

-- ---------------------------------------------------------------------------
-- Staff have Meet profiles too. A meet moderator reported by somebody reads none of it: not the
-- case, not the report, not the evidence, not the block, not their own full summary. A super
-- admin who is not the subject reads all of it, so the exclusion is the subject, not the scope.
-- ---------------------------------------------------------------------------
INSERT INTO ids VALUES
  ('m', pg_temp.member('b7681111-1111-4111-8111-767676767676', 'Mojisola', 6.4410, 3.4150,
                       '1990-04-04'));
INSERT INTO ids SELECT 'm_photo', ph.id FROM public.meet_photos ph
WHERE ph.profile_id = (SELECT id FROM ids WHERE name = 'm');
SELECT pg_temp.act('b7633333-3333-4333-8333-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
INSERT INTO results SELECT 'm_report', public.meet_report('key-76-c-rep-m-00001', 'meet_photo',
  (SELECT id FROM ids WHERE name = 'm_photo')::text, 'harassment', NULL, true);
RESET ROLE;
INSERT INTO ids SELECT 'm_report', (r ->> 'report_id')::uuid FROM results WHERE name = 'm_report';
INSERT INTO results SELECT 'm_evidence', to_jsonb(ev.media_copies[1])
FROM public.meet_report_evidence ev WHERE ev.report_id = (SELECT id FROM ids WHERE name = 'm_report');

SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.moderation_cases
           WHERE author_id = 'b7681111-1111-4111-8111-767676767676'), 0,
  'a meet moderator does not read a case about their own Meet content either');
SELECT is((SELECT count(*)::int FROM public.admin_meet_moderation_queue() q
           WHERE q.author_profile_id = (SELECT id FROM ids WHERE name = 'm')), 0,
  'nor find it in their queue');
SELECT is((SELECT count(*)::int FROM public.admin_meet_report_queue('open') r
           WHERE (r ->> 'report_id')::uuid = (SELECT id FROM ids WHERE name = 'm_report')), 0,
  'nor the report about them in the report queue');
SELECT throws_ok(format('SELECT public.admin_meet_report_detail(%L)',
                        (SELECT id FROM ids WHERE name = 'm_report')),
  'P0001', 'ERR_MEET_REPORT_NOT_FOUND', 'nor its detail, which names the reporter');
SELECT is((SELECT count(*)::int FROM public.blocks
           WHERE blocked_id = 'b7681111-1111-4111-8111-767676767676'), 0,
  'nor the Meet block the reporter made on them');
SELECT throws_ok($$SELECT public.admin_meet_user_summary('b7681111-1111-4111-8111-767676767676')$$,
  'P0001', 'ERR_PROFILE_NOT_FOUND', 'nor their own full summary, which counts reports received');
RESET ROLE;
SELECT ok(NOT private.meet_media_visible_to((SELECT r #>> '{}' FROM results WHERE name = 'm_evidence'),
                                            'b7681111-1111-4111-8111-767676767676'),
  'nor the evidence copy of their own photo');

SELECT pg_temp.act('b7683333-3333-4333-8333-767676767676');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT count(*) = 1 FROM public.admin_meet_moderation_queue() q
           WHERE q.author_profile_id = (SELECT id FROM ids WHERE name = 'm'))
          AND (SELECT count(*) = 1 FROM public.admin_meet_report_queue('open') r
               WHERE (r ->> 'report_id')::uuid = (SELECT id FROM ids WHERE name = 'm_report'))
          AND (SELECT count(*) = 1 FROM public.blocks
               WHERE blocked_id = 'b7681111-1111-4111-8111-767676767676' AND source = 'meet')
          AND private.meet_media_visible_to((SELECT r #>> '{}' FROM results WHERE name = 'm_evidence'),
                                            'b7683333-3333-4333-8333-767676767676'),
  'a super admin who is not the subject reads the case, the report, the block and the evidence');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Nobody decides content they reported, staff included.
-- ---------------------------------------------------------------------------
INSERT INTO ids SELECT 'a_photo', ph.id FROM public.meet_photos ph
WHERE ph.profile_id = (SELECT id FROM ids WHERE name = 'a') AND ph.status = 'approved';
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
INSERT INTO results SELECT 'm_reports_a', public.meet_report('key-76-m-rep-a-00001', 'meet_photo',
  (SELECT id FROM ids WHERE name = 'a_photo')::text, 'sexual_content', NULL, false);
RESET ROLE;
INSERT INTO ids SELECT 'a_photo_case', r.case_id FROM public.meet_reports r
WHERE r.id = (SELECT (r ->> 'report_id')::uuid FROM results WHERE name = 'm_reports_a');
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.admin_meet_decide_case(%L, %L, true, %L)',
                        'key-76-m-decide-own01', (SELECT id FROM ids WHERE name = 'a_photo_case'),
                        'explicit'),
  '42501', 'ERR_PERMISSION_DENIED', 'a meet moderator cannot decide the case their own report opened');
SELECT throws_ok(format('SELECT public.admin_meet_decide_photo(%L, %L, false, %L)',
                        'key-76-m-photo-own01', (SELECT id FROM ids WHERE name = 'a_photo'),
                        'explicit'),
  '42501', 'ERR_PERMISSION_DENIED', 'nor take down the photo they reported');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- An escalation is a super admin's to resolve (§8.8).
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7611111-1111-4111-8111-767676767676', 'aal1');
SET LOCAL ROLE authenticated;
INSERT INTO results SELECT 'report_c_money', public.meet_report('key-76-a-report-cm001',
  'meet_profile', (SELECT id FROM ids WHERE name = 'c')::text, 'scam_or_money_request', NULL, false);
RESET ROLE;
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_resolve_report('key-76-m-escalate-c01',
    (SELECT (r ->> 'report_id')::uuid FROM results WHERE name = 'report_c_money'), 'escalated',
    'Second money report this month') ->> 'status', 'escalated',
  'a meet moderator escalates a money report');
SELECT throws_ok(format('SELECT public.admin_meet_resolve_report(%L, %L, %L, NULL)',
    'key-76-m-dismiss-c001', (SELECT r ->> 'report_id' FROM results WHERE name = 'report_c_money'),
    'dismissed'),
  '42501', 'ERR_PERMISSION_DENIED', 'and cannot then close it themselves');
RESET ROLE;
SELECT pg_temp.act('b7683333-3333-4333-8333-767676767676');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_resolve_report('key-76-s1-dismiss-c01',
    (SELECT (r ->> 'report_id')::uuid FROM results WHERE name = 'report_c_money'), 'dismissed',
    'Reviewed: a joke between friends') ->> 'status', 'dismissed',
  'a super admin does');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- A permanent ban keeps its phone bar whatever happens to other suspensions.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
INSERT INTO results VALUES ('ban_p', public.admin_meet_suspend('key-76-m-ban-p000001',
  'b7691111-1111-4111-8111-767676767676', NULL, 'ban_evasion', 'Back on a new number'));
RESET ROLE;
SELECT pg_temp.act('b7683333-3333-4333-8333-767676767676');
SET LOCAL ROLE authenticated;
INSERT INTO results VALUES ('s300_p', public.admin_meet_suspend('key-76-s1-susp-p00001',
  'b7691111-1111-4111-8111-767676767676', now() + interval '300 days', 'other', NULL));
RESET ROLE;
SELECT is((SELECT suspension_id FROM public.meet_banned_devices
           WHERE device_fingerprint_hash = '\xb76d1d1d'),
  (SELECT (r ->> 'suspension_id')::uuid FROM results WHERE name = 's300_p'),
  'a longer suspension takes over the phone bar while the ban waits for its signature');
SELECT pg_temp.act('b7684444-4444-4444-8444-767676767676');
SET LOCAL ROLE authenticated;
SELECT public.admin_meet_approve_ban('key-76-s2-approve-p01',
  (SELECT (r ->> 'approval_id')::uuid FROM results WHERE name = 'ban_p'));
RESET ROLE;
SELECT ok((SELECT suspension_id = (SELECT (r ->> 'suspension_id')::uuid FROM results WHERE name = 'ban_p')
                  AND expires_at IS NULL
           FROM public.meet_banned_devices WHERE device_fingerprint_hash = '\xb76d1d1d'),
  'signing the ban bars the phone for good under the ban itself');
SELECT pg_temp.act('b7683333-3333-4333-8333-767676767676');
SET LOCAL ROLE authenticated;
SELECT public.admin_meet_lift_suspension('key-76-s1-lift-p00001',
  (SELECT (r ->> 'suspension_id')::uuid FROM results WHERE name = 's300_p'), 'Superseded by the ban');
RESET ROLE;
SELECT ok(private.meet_device_refused('b7692222-2222-4222-8222-767676767676'),
  'so lifting the other suspension leaves the phone barred: a second account on it stays out');

SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
INSERT INTO results VALUES ('s10_r', public.admin_meet_suspend('key-76-m-susp-r00001',
  'b7693333-3333-4333-8333-767676767676', now() + interval '10 days', 'harassment', NULL));
RESET ROLE;
SELECT pg_temp.act('b7683333-3333-4333-8333-767676767676');
SET LOCAL ROLE authenticated;
INSERT INTO results VALUES ('s200_r', public.admin_meet_suspend('key-76-s1-susp-r00001',
  'b7693333-3333-4333-8333-767676767676', now() + interval '200 days', 'harassment', NULL));
SELECT public.admin_meet_lift_suspension('key-76-s1-lift-r00001',
  (SELECT (r ->> 'suspension_id')::uuid FROM results WHERE name = 's200_r'), 'Appeal upheld');
RESET ROLE;
SELECT ok((SELECT suspension_id = (SELECT (r ->> 'suspension_id')::uuid FROM results WHERE name = 's10_r')
                  AND expires_at = (SELECT ends_at FROM public.meet_suspensions
                                    WHERE id = (SELECT (r ->> 'suspension_id')::uuid
                                                FROM results WHERE name = 's10_r'))
           FROM public.meet_banned_devices WHERE device_fingerprint_hash = '\xb76d2d2d'),
  'lifting the suspension that held a phone bar passes it to the one still running');
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT public.admin_meet_lift_suspension('key-76-m-lift-r000001',
  (SELECT (r ->> 'suspension_id')::uuid FROM results WHERE name = 's10_r'), NULL);
RESET ROLE;
SELECT ok(NOT EXISTS (SELECT 1 FROM public.meet_banned_devices
                      WHERE device_fingerprint_hash = '\xb76d2d2d'),
  'and lifting the last one frees the phone');

-- ---------------------------------------------------------------------------
-- A ban request is not read by the person it names, staff included.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b7683333-3333-4333-8333-767676767676');
SET LOCAL ROLE authenticated;
INSERT INTO results VALUES ('ban_m', public.admin_meet_suspend('key-76-s1-ban-m000001',
  'b7681111-1111-4111-8111-767676767676', NULL, 'child_safety', NULL));
RESET ROLE;
SELECT pg_temp.act('b7681111-1111-4111-8111-767676767676');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT count(*) = 0 FROM public.approvals
           WHERE subject_kind = 'meet_ban' AND payload ->> 'user_id' = 'b7681111-1111-4111-8111-767676767676')
          AND (SELECT count(*) >= 2 FROM public.approvals WHERE subject_kind = 'meet_ban'),
  'a meet moderator a ban request names cannot read it, and still reads the others in scope');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
