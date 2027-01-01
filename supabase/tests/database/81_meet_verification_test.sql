-- Meet v5 M1-PR9 (20261126120800): photo verification and photo statuses (design §2.7, §3.2.7,
-- §4.2, §4.3, §8.5; D3, D13, D25; OD-41).
--
-- What has to hold: a selfie is submitted only with the person's biometric consent, only for their
-- own issued pose, and only as the one file that pose is waiting for; nobody reviews or opens their
-- own attempt; opening a selfie needs aal2, a TOTP code in the last five minutes and the scope, and
-- writes `audit.kyc_access` before the path comes back, while a refusal writes nothing; approval
-- gives the blue tick; an under-18 rejection holds the profile; the selfie is erased 30 days after
-- the decision (later only while an under-18 report holds the person), and an erasure takes it. A
-- photo status reaches nobody but staff and its poster until a person has cleared it.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(94);
-- This file tests the human review path (OD-41). ADR-0031 replaced it with automatic approval in
-- Nigeria and Rwanda (`meet.photos.auto_approve`), so it is switched off here; pgTAP 92 tests the
-- automatic path and the switch between the two.
UPDATE public.remote_config SET value = 'false' WHERE key = 'meet.photos.auto_approve';

INSERT INTO auth.users (id, phone) VALUES
  ('b8111111-1111-4111-8111-818181818181', '2348000008101'),   -- V: verifies
  ('b8122222-2222-4222-8222-818181818181', '2348000008102'),   -- W: rejected as under 18
  ('b8133333-3333-4333-8333-818181818181', '2348000008103'),   -- X: a member who is also an officer
  ('b8144444-4444-4444-8444-818181818181', '2348000008104'),   -- B: V's match
  ('b8155555-5555-4555-8555-818181818181', '2348000008105'),   -- E: a stranger
  ('b8166666-6666-4666-8666-818181818181', '2348000008106'),   -- O: verification officer, NG
  ('b8177777-7777-4777-8777-818181818181', '2348000008107'),   -- K: verification officer, KE
  ('b8188888-8888-4888-8888-818181818181', '2348000008108'),   -- M: meet moderator, NG
  ('b8199999-9999-4999-8999-818181818181', '2348000008109'),   -- P: support agent, NG
  ('b81aaaaa-aaaa-4aaa-8aaa-818181818181', '2348000008110');   -- R: deletes the profile in review
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b81%-818181818181';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('b8133333-3333-4333-8333-818181818181', ARRAY['verification_officer']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('b8166666-6666-4666-8666-818181818181', ARRAY['verification_officer']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('b8177777-7777-4777-8777-818181818181', ARRAY['verification_officer']::public.admin_role[], ARRAY['KE']::char(2)[]),
  ('b8188888-8888-4888-8888-818181818181', ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('b8199999-9999-4999-8999-818181818181', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]);
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b81%-818181818181';

CREATE FUNCTION pg_temp.act(p_user text, p_aal text DEFAULT 'aal1', p_fresh boolean DEFAULT true)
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

CREATE FUNCTION pg_temp.member(p_user uuid, p_name text)
RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', '1994-04-04', 1);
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
GRANT ALL ON ids TO authenticated, service_role;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  EXECUTE p_sql;
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;

INSERT INTO ids VALUES
  ('v', pg_temp.member('b8111111-1111-4111-8111-818181818181', 'Vera')),
  ('w', pg_temp.member('b8122222-2222-4222-8222-818181818181', 'Wale')),
  ('x', pg_temp.member('b8133333-3333-4333-8333-818181818181', 'Xola')),
  ('b', pg_temp.member('b8144444-4444-4444-8444-818181818181', 'Bisi')),
  ('e', pg_temp.member('b8155555-5555-4555-8555-818181818181', 'Efe')),
  ('r', pg_temp.member('b81aaaaa-aaaa-4aaa-8aaa-818181818181', 'Rita'));
INSERT INTO ids SELECT 'v_photo', ph.id FROM public.meet_photos ph WHERE ph.profile_id = pg_temp.id('v');
INSERT INTO ids SELECT 'e_photo', ph.id FROM public.meet_photos ph WHERE ph.profile_id = pg_temp.id('e');
INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
VALUES (least(pg_temp.id('v'), pg_temp.id('b')), greatest(pg_temp.id('v'), pg_temp.id('b')),
        'mutual_like', now() + interval '24 hours');
INSERT INTO ids
SELECT 'conv_vb', private.meet_open_conversation(m.id) FROM public.meet_matches m
WHERE m.profile_low = least(pg_temp.id('v'), pg_temp.id('b'));

-- ---------------------------------------------------------------------------
-- Structure.
-- ---------------------------------------------------------------------------
SELECT ok((SELECT relrowsecurity AND relforcerowsecurity FROM pg_class
           WHERE oid = 'public.meet_verifications'::regclass),
  'meet_verifications has row level security enabled and forced');
SELECT ok(NOT has_table_privilege('authenticated', 'public.meet_verifications', 'SELECT')
          AND NOT has_table_privilege('anon', 'public.meet_verifications', 'SELECT')
          AND NOT has_table_privilege('service_role', 'public.meet_verifications', 'SELECT'),
  'no client role, and not the service role, reads it: the functions are the only door');
SELECT ok(NOT has_function_privilege('authenticated', 'private.meet_purge_verifications()', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'private.meet_verification_held(uuid)', 'EXECUTE'),
  'the purge and its helpers are nobody''s to call');
SELECT CASE WHEN to_regclass('cron.job') IS NULL THEN skip('pg_cron is not installed here', 1)
  ELSE results_eq(
    $$SELECT schedule, command FROM cron.job WHERE jobname = 'meet-verify-purge'$$,
    $$VALUES ('20 2 * * *'::text, 'SELECT private.meet_purge_verifications()'::text)$$,
    'meet-verify-purge runs daily at 02:20')
  END;

-- ---------------------------------------------------------------------------
-- The pose.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.meet_verification_pose('key-81-pose-00000001')$$,
  'P0001', 'ERR_FEATURE_UNAVAILABLE', 'nothing while meet.photo_verification is off');
RESET ROLE;
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.photo_verification', 'meet.statuses') AND country_code IS NULL;

SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'pose1', (public.meet_verification_pose('key-81-pose-00000001') ->> 'verification_id')::uuid;
SELECT is(public.meet_verification_pose('key-81-pose-00000001') ->> 'verification_id',
  pg_temp.id('pose1')::text, 'a replayed key answers the same pose');
INSERT INTO ids SELECT 'pose2', (public.meet_verification_pose('key-81-pose-00000002') ->> 'verification_id')::uuid;
RESET ROLE;
SELECT results_eq(
  format($$SELECT status, pose_key IN ('two_fingers_left', 'thumb_up', 'hand_on_chin', 'touch_ear',
                                       'wave_right', 'point_up'),
                  pose_expires_at BETWEEN now() + interval '9 minutes' AND now() + interval '11 minutes'
           FROM public.meet_verifications WHERE id IN (%L, %L) ORDER BY id = %L$$,
         pg_temp.id('pose1'), pg_temp.id('pose2'), pg_temp.id('pose2')),
  $$VALUES ('expired'::text, true, true), ('issued'::text, true, true)$$,
  'a pose lasts ten minutes, and asking for another lapses the one before');

-- ---------------------------------------------------------------------------
-- The upload: only the file an issued pose of one's own is waiting for.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
SELECT lives_ok(
  format($$INSERT INTO storage.objects (bucket_id, name) VALUES ('meet-verify', %L)$$,
         'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('pose2') || '.jpg'),
  'the selfie goes in under the issued pose''s id');
SELECT throws_ok(
  format($$INSERT INTO storage.objects (bucket_id, name) VALUES ('meet-verify', %L)$$,
         'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('pose1') || '.jpg'),
  '42501', NULL, 'not under a lapsed pose');
SELECT throws_ok(
  $$INSERT INTO storage.objects (bucket_id, name)
    VALUES ('meet-verify', 'b8111111-1111-4111-8111-818181818181/a0000000-0000-4000-8000-818181818181.jpg')$$,
  '42501', NULL, 'and not under any other name: a script cannot fill the bucket');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Submitting.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_submit_verification('key-81-submit-000001', %L, %L)$$,
                        pg_temp.id('pose2'),
                        'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('pose2') || '.jpg'),
  'P0001', 'ERR_CONSENT_REQUIRED', 'no biometric consent, no submission');
RESET ROLE;
SELECT is((SELECT status || ':' || coalesce(selfie_path, '-') FROM public.meet_verifications
           WHERE id = pg_temp.id('pose2')), 'issued:-', 'and the refusal wrote nothing');
INSERT INTO public.consents (user_id, kind, granted) VALUES
  ('b8111111-1111-4111-8111-818181818181', 'biometric', true),
  ('b8122222-2222-4222-8222-818181818181', 'biometric', true),
  ('b8133333-3333-4333-8333-818181818181', 'biometric', true),
  ('b81aaaaa-aaaa-4aaa-8aaa-818181818181', 'biometric', true);
SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_submit_verification('key-81-submit-000002', %L, %L)$$,
                        pg_temp.id('pose2'),
                        'b8155555-5555-4555-8555-818181818181/' || pg_temp.id('pose2') || '.jpg'),
  '22023', 'ERR_INVALID_ARGUMENT', 'the path is the caller''s own folder and the attempt''s id');
SELECT throws_ok(format($$SELECT public.meet_submit_verification('key-81-submit-000003', %L, %L)$$,
                        pg_temp.id('pose1'),
                        'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('pose1') || '.jpg'),
  'P0001', 'ERR_MEET_VERIFICATION_NOT_FOUND', 'a lapsed pose cannot be submitted');
RESET ROLE;
SELECT pg_temp.act('b8155555-5555-4555-8555-818181818181');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_submit_verification('key-81-submit-000004', %L, %L)$$,
                        pg_temp.id('pose2'),
                        'b8155555-5555-4555-8555-818181818181/' || pg_temp.id('pose2') || '.jpg'),
  'P0001', 'ERR_CONSENT_REQUIRED', 'somebody else''s attempt: E has not even consented');
RESET ROLE;
INSERT INTO public.consents (user_id, kind, granted) VALUES
  ('b8155555-5555-4555-8555-818181818181', 'biometric', true);
SELECT pg_temp.act('b8155555-5555-4555-8555-818181818181');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_submit_verification('key-81-submit-000005', %L, %L)$$,
                        pg_temp.id('pose2'),
                        'b8155555-5555-4555-8555-818181818181/' || pg_temp.id('pose2') || '.jpg'),
  'P0001', 'ERR_MEET_VERIFICATION_NOT_FOUND', 'and having consented, still not theirs to submit');
INSERT INTO ids SELECT 'pose_e', (public.meet_verification_pose('key-81-pose-00000003') ->> 'verification_id')::uuid;
SELECT throws_ok(format($$SELECT public.meet_submit_verification('key-81-submit-000006', %L, %L)$$,
                        pg_temp.id('pose_e'),
                        'b8155555-5555-4555-8555-818181818181/' || pg_temp.id('pose_e') || '.jpg'),
  'P0001', 'ERR_UPLOAD_NOT_FOUND', 'no file, no submission');
RESET ROLE;

SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_submit_verification('key-81-submit-000007', pg_temp.id('pose2'),
            'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('pose2') || '.jpg') ->> 'status',
  'submitted', 'with consent, the pose and the file, the attempt waits for a person');
RESET ROLE;
SELECT is((SELECT consent_id FROM public.meet_verifications WHERE id = pg_temp.id('pose2')),
  (SELECT max(id) FROM public.consents WHERE user_id = 'b8111111-1111-4111-8111-818181818181'
     AND kind = 'biometric'),
  'the consent that allowed it is recorded on the attempt');
SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
SELECT is((SELECT r ->> 'status' || ':' || (r ->> 'verification_id')
           FROM (SELECT public.meet_verification_pose('key-81-pose-00000005') AS r) q),
  'submitted:' || pg_temp.id('pose2'),
  'asking for a pose while one waits answers that one: the app shows "in review"');
RESET ROLE;
-- The interleaving the profile lock now prevents (M1-PR9 review): a pose issued while a submission
-- was in flight. Staged directly, since one session cannot race itself.
WITH v AS (
  INSERT INTO public.meet_verifications (user_id, pose_key, pose_expires_at)
  VALUES ('b8111111-1111-4111-8111-818181818181', 'thumb_up', now() + interval '10 minutes')
  RETURNING id)
INSERT INTO ids SELECT 'pose_race', v.id FROM v;
INSERT INTO storage.objects (bucket_id, name)
VALUES ('meet-verify', 'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('pose_race') || '.jpg');
SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_submit_verification('key-81-submit-000008', %L, %L)$$,
                        pg_temp.id('pose_race'),
                        'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('pose_race') || '.jpg'),
  'P0001', 'ERR_MEET_VERIFICATION_NOT_FOUND',
  'a second pose cannot be submitted while an attempt is in review: one attempt per person in the queue');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.meet_verifications
           WHERE user_id = 'b8111111-1111-4111-8111-818181818181' AND status = 'submitted'), 1,
  'and only one of V''s attempts waits for a person');
-- Its file stays (storage forbids a direct delete); under a day old, the purge's orphan sweep
-- leaves it alone in this test.
UPDATE public.meet_verifications SET status = 'expired' WHERE id = pg_temp.id('pose_race');

-- W (rejected later), X (an officer's own attempt) and R (deletes the profile meanwhile) submit.
CREATE FUNCTION pg_temp.submit(p_user text, p_key text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_id uuid;
BEGIN
  PERFORM pg_temp.act(p_user);
  v_id := (public.meet_verification_pose('key-81-p-' || p_key) ->> 'verification_id')::uuid;
  INSERT INTO storage.objects (bucket_id, name) VALUES ('meet-verify', p_user || '/' || v_id || '.jpg');
  PERFORM public.meet_submit_verification('key-81-s-' || p_key, v_id, p_user || '/' || v_id || '.jpg');
  RETURN v_id;
END $fn$;
INSERT INTO ids VALUES
  ('att_w', pg_temp.submit('b8122222-2222-4222-8222-818181818181', 'w0000001')),
  ('att_x', pg_temp.submit('b8133333-3333-4333-8333-818181818181', 'x0000001')),
  ('att_r', pg_temp.submit('b81aaaaa-aaaa-4aaa-8aaa-818181818181', 'r0000001'));

-- ---------------------------------------------------------------------------
-- The queue.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.admin_meet_verification_queue()$$, '42501',
  'ERR_PERMISSION_DENIED', 'a member cannot read the queue');
RESET ROLE;
SELECT pg_temp.act('b8199999-9999-4999-8999-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.admin_meet_verification_queue()$$, '42501',
  'ERR_PERMISSION_DENIED', 'nor can a support agent (D25)');
RESET ROLE;
SELECT pg_temp.act('b8166666-6666-4666-8666-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT set_eq($$SELECT (q ->> 'verification_id')::uuid FROM public.admin_meet_verification_queue() q$$,
  ARRAY[pg_temp.id('pose2'), pg_temp.id('att_w'), pg_temp.id('att_x'), pg_temp.id('att_r')],
  'an officer in Nigeria sees the four attempts waiting there');
SELECT is((SELECT q -> 'photos' -> 0 ->> 'media_path' FROM public.admin_meet_verification_queue() q
           WHERE q ->> 'verification_id' = pg_temp.id('pose2')::text),
  pg_temp.id('v') || '/p/' || pg_temp.id('v_photo') || '.jpg',
  'each with the profile''s photos to compare, and never the selfie''s path');
SELECT is((SELECT count(*)::int FROM public.admin_meet_verification_queue() q
           WHERE q ? 'selfie_path'), 0, 'the selfie is reached only through kyc-document-url');
SELECT ok(private.meet_media_visible_to(pg_temp.id('v') || '/p/' || pg_temp.id('v_photo') || '.jpg',
                                        'b8166666-6666-4666-8666-818181818181'),
  'and the officer may load those photos while the attempt waits');
SELECT ok(NOT private.meet_media_visible_to(pg_temp.id('e') || '/p/'
            || pg_temp.id('e_photo') || '.jpg',
          'b8166666-6666-4666-8666-818181818181'),
  'but not the photos of somebody with nothing waiting');
RESET ROLE;
SELECT ok((SELECT count(*) >= 1 FROM audit.log
           WHERE action = 'meet.verification_queue.read'
             AND actor_id = 'b8166666-6666-4666-8666-818181818181'),
  'reading the queue is audited');
SELECT pg_temp.act('b8177777-7777-4777-8777-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.admin_meet_verification_queue()), 0,
  'an officer scoped to Kenya sees none of them');
RESET ROLE;
SELECT pg_temp.act('b8133333-3333-4333-8333-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT ok(NOT EXISTS (SELECT 1 FROM public.admin_meet_verification_queue() q
                      WHERE q ->> 'verification_id' = pg_temp.id('att_x')::text)
          AND EXISTS (SELECT 1 FROM public.admin_meet_verification_queue() q
                      WHERE q ->> 'verification_id' = pg_temp.id('pose2')::text),
  'an officer''s own attempt is not in their queue, everybody else''s is');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Opening a selfie (`kyc-document-url`'s call).
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b8166666-6666-4666-8666-818181818181', 'aal2', false);
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.admin_meet_verification_access(%L, 'meet_verification_review')$$,
                        pg_temp.id('pose2')),
  'P0001', 'ERR_REAUTH_REQUIRED', 'an hour-old TOTP code is not enough to open a selfie');
RESET ROLE;
SELECT pg_temp.act('b8166666-6666-4666-8666-818181818181', 'aal1');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.admin_meet_verification_access(%L, 'meet_verification_review')$$,
                        pg_temp.id('pose2')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor is a session without a second factor');
RESET ROLE;
SELECT pg_temp.act('b8199999-9999-4999-8999-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.admin_meet_verification_access(%L, 'meet_verification_review')$$,
                        pg_temp.id('pose2')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor a support agent');
RESET ROLE;
SELECT pg_temp.act('b8177777-7777-4777-8777-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.admin_meet_verification_access(%L, 'meet_verification_review')$$,
                        pg_temp.id('pose2')),
  'P0001', 'ERR_MEET_VERIFICATION_NOT_FOUND', 'nor an officer out of scope');
RESET ROLE;
SELECT pg_temp.act('b8133333-3333-4333-8333-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.admin_meet_verification_access(%L, 'meet_verification_review')$$,
                        pg_temp.id('att_x')),
  '42501', 'ERR_PERMISSION_DENIED', 'nobody opens their own selfie through the review path');
RESET ROLE;
SELECT pg_temp.act('b8166666-6666-4666-8666-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.admin_meet_verification_access(%L, 'Because I want to')$$,
                        pg_temp.id('pose2')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a reason is a code, not a sentence');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM audit.kyc_access
           WHERE upload_ref LIKE 'meet-verify/b81%'), 0,
  'none of those refusals left an access row: nothing was opened');

CREATE TEMP TABLE opened (path text);
GRANT ALL ON opened TO authenticated;
SELECT pg_temp.act('b8166666-6666-4666-8666-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
INSERT INTO opened
SELECT public.admin_meet_verification_access(pg_temp.id('pose2'), 'meet_verification_review');
RESET ROLE;
SELECT is((SELECT path FROM opened),
  'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('pose2') || '.jpg',
  'in scope, with a fresh code, the officer gets the path for kyc-document-url to sign');
SELECT results_eq(
  $$SELECT officer_id::text, subject_id::text, upload_ref, reason_code FROM audit.kyc_access
    WHERE upload_ref LIKE 'meet-verify/b81%'$$,
  format($$VALUES ('b8166666-6666-4666-8666-818181818181'::text,
                   'b8111111-1111-4111-8111-818181818181'::text, %L::text,
                   'meet_verification_review'::text)$$,
         'meet-verify/b8111111-1111-4111-8111-818181818181/' || pg_temp.id('pose2') || '.jpg'),
  'and audit.kyc_access holds who opened whose selfie and why');
SELECT ok((SELECT count(*) >= 1 FROM audit.log WHERE action = 'meet.verification.access'),
  'as does audit.log');
SELECT is(
  (SELECT p.prosrc ~ 'INSERT INTO audit\.kyc_access[\s\S]*RETURN v_row\.selfie_path'
          AND p.prosrc !~ 'RETURN v_row\.selfie_path[\s\S]*INSERT INTO audit\.kyc_access'
   FROM pg_proc p WHERE p.oid = 'public.admin_meet_verification_access(uuid, text)'::regprocedure),
  true, 'the access row is written before the path is returned, never after');
SELECT throws_ok($$UPDATE audit.kyc_access SET reason_code = 'x' WHERE upload_ref LIKE 'meet-verify/%'$$,
  NULL, NULL, 'and the access log cannot be edited afterwards');

-- ---------------------------------------------------------------------------
-- Deciding.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b8166666-6666-4666-8666-818181818181', 'aal2', false);
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.admin_meet_decide_verification('key-81-decide-000001', %L, true, NULL)$$,
                        pg_temp.id('pose2')),
  'P0001', 'ERR_REAUTH_REQUIRED', 'a decision needs a fresh code too');
RESET ROLE;
SELECT pg_temp.act('b8133333-3333-4333-8333-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.admin_meet_decide_verification('key-81-decide-000002', %L, true, NULL)$$,
                        pg_temp.id('att_x')),
  '42501', 'ERR_PERMISSION_DENIED', 'no self-review: an officer cannot approve their own attempt');
RESET ROLE;
SELECT is((SELECT status FROM public.meet_verifications WHERE id = pg_temp.id('att_x')), 'submitted',
  'and it is still waiting');
SELECT pg_temp.act('b8166666-6666-4666-8666-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.admin_meet_decide_verification('key-81-decide-000003', %L, true, 'other')$$,
                        pg_temp.id('pose2')),
  '22023', 'ERR_INVALID_ARGUMENT', 'an approval carries no reason');
SELECT throws_ok(format($$SELECT public.admin_meet_decide_verification('key-81-decide-000004', %L, false, NULL)$$,
                        pg_temp.id('pose2')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a rejection needs one');
SELECT is(public.admin_meet_decide_verification('key-81-decide-000005', pg_temp.id('pose2'), true, NULL) ->> 'status',
  'approved', 'the officer approves V');
SELECT is(public.admin_meet_decide_verification('key-81-decide-000005', pg_temp.id('pose2'), true, NULL) ->> 'status',
  'approved', 'a replayed key answers the same');
SELECT throws_ok(format($$SELECT public.admin_meet_decide_verification('key-81-decide-000006', %L, false, 'other')$$,
                        pg_temp.id('pose2')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'a decided attempt is not decided again');
SELECT ok(NOT private.meet_media_visible_to(pg_temp.id('v') || '/p/' || pg_temp.id('v_photo') || '.jpg',
                                            'b8166666-6666-4666-8666-818181818181'),
  'with nothing waiting any more, the officer''s read of V''s photos ends');
RESET ROLE;
SELECT results_eq(
  format($$SELECT v.decided_by::text, v.purge_after BETWEEN now() + interval '29 days' AND now() + interval '31 days',
                  mp.photo_verified_at IS NOT NULL
           FROM public.meet_verifications v JOIN public.meet_profiles mp ON mp.user_id = v.user_id
           WHERE v.id = %L$$, pg_temp.id('pose2')),
  $$VALUES ('b8166666-6666-4666-8666-818181818181'::text, true, true)$$,
  'approval gives the profile its tick; the selfie is due for erasure in 30 days');
SELECT is(private.meet_card(pg_temp.id('b'), pg_temp.id('v'), 'lite') ->> 'verified', 'true',
  'and the blue tick shows on V''s card');
SELECT is((SELECT body_key FROM public.notifications
           WHERE user_id = 'b8111111-1111-4111-8111-818181818181' AND kind = 'meet_account'
           ORDER BY id DESC LIMIT 1),
  'notification.meet.verification.approved', 'V is told, by key');

-- An under-18 rejection, by a meet moderator.
SELECT pg_temp.act('b8188888-8888-4888-8888-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_decide_verification('key-81-decide-000007', pg_temp.id('att_w'), false,
            'underage_appearance') ->> 'status',
  'rejected', 'a meet moderator rejects W as appearing under 18');
RESET ROLE;
SELECT results_eq(
  format($$SELECT mp.hold_reason, mp.photo_verified_at IS NULL,
                  (SELECT r.priority::int || ':' || r.reason_code || ':' || r.held_subject
                   FROM public.meet_reports r WHERE r.subject_user_id = mp.user_id)
           FROM public.meet_profiles mp WHERE mp.id = %L$$, pg_temp.id('w')),
  $$VALUES ('underage_report'::text, true, '1:underage:true'::text)$$,
  'W is held from discovery with a priority-1 child-safety review, and has no tick');
SELECT is((SELECT body_key FROM public.notifications
           WHERE user_id = 'b8122222-2222-4222-8222-818181818181' AND kind = 'meet_account'
           ORDER BY id DESC LIMIT 1),
  'notification.meet.verification.rejected', 'W is told it was not approved, never why');

-- ---------------------------------------------------------------------------
-- The purge.
-- ---------------------------------------------------------------------------
-- R deletes the Meet profile while the attempt waits; W's selfie is due but held; V's is due.
DELETE FROM public.meet_profiles WHERE id = pg_temp.id('r');
UPDATE public.meet_verifications SET purge_after = now() - interval '1 minute'
WHERE id IN (pg_temp.id('pose2'), pg_temp.id('att_w'));
-- An issued pose past its time, and a file under a pose nobody submitted, two days old.
UPDATE public.meet_verifications SET pose_expires_at = now() - interval '1 minute'
WHERE id = pg_temp.id('pose_e');
INSERT INTO storage.objects (bucket_id, name, created_at) VALUES
  ('meet-verify', 'b8155555-5555-4555-8555-818181818181/' || pg_temp.id('pose_e') || '.jpg',
   now() - interval '2 days');
SELECT is(private.meet_purge_verifications(),
  '{"poses_expired": 1, "selfies_purged": 2, "orphans_erased": 1}'::jsonb,
  'one pose lapses, two selfies are erased (V''s, due; R''s, its profile gone), and one orphan');
SELECT results_eq(
  $$SELECT o.aggregate_id, o.payload ->> 'bucket', o.payload ->> 'path' FROM private.outbox o
    WHERE o.event_type = 'storage.erase_object' AND o.payload ->> 'bucket' = 'meet-verify'
    ORDER BY o.payload ->> 'path'$$,
  format($$VALUES ('b8111111-1111-4111-8111-818181818181'::text, 'meet-verify'::text, %L::text),
                  ('b8155555-5555-4555-8555-818181818181', 'meet-verify', %L),
                  ('b81aaaaa-aaaa-4aaa-8aaa-818181818181', 'meet-verify', %L)$$,
         'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('pose2') || '.jpg',
         'b8155555-5555-4555-8555-818181818181/' || pg_temp.id('pose_e') || '.jpg',
         'b81aaaaa-aaaa-4aaa-8aaa-818181818181/' || pg_temp.id('att_r') || '.jpg'),
  'each as storage.erase_object on meet-verify, foldered by the uid the storage worker checks');
SELECT results_eq(
  format($$SELECT id, status, selfie_path IS NULL, purged_at IS NOT NULL FROM public.meet_verifications
           WHERE id IN (%1$L, %2$L, %3$L, %4$L)
           ORDER BY array_position(ARRAY[%1$L, %2$L, %3$L, %4$L]::uuid[], id)$$,
         pg_temp.id('pose2'), pg_temp.id('pose_e'), pg_temp.id('att_w'), pg_temp.id('att_r')),
  format($$VALUES (%L::uuid, 'approved'::text, true, true), (%L::uuid, 'expired', true, false),
                  (%L::uuid, 'rejected', false, false), (%L::uuid, 'expired', true, true)$$,
         pg_temp.id('pose2'), pg_temp.id('pose_e'), pg_temp.id('att_w'), pg_temp.id('att_r')),
  'V''s decision stays without the selfie; the lapsed pose never had one; W''s selfie waits for the open child-safety report');
SELECT pg_temp.act('b8166666-6666-4666-8666-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.admin_meet_verification_access(%L, 'meet_verification_review')$$,
                        pg_temp.id('pose2')),
  'P0001', 'ERR_MEET_VERIFICATION_NOT_FOUND', 'an erased selfie cannot be opened');
RESET ROLE;
UPDATE public.meet_reports SET status = 'dismissed', outcome = 'dismissed', resolved_at = now()
WHERE subject_user_id = 'b8122222-2222-4222-8222-818181818181';
SELECT is(private.meet_purge_verifications() ->> 'selfies_purged', '1',
  'once the report closes, W''s selfie goes too');

-- ---------------------------------------------------------------------------
-- Export and erasure.
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT jsonb_agg(v - 'id' - 'created_at' - 'submitted_at' - 'decided_at' - 'pose_key')
   FROM jsonb_array_elements(private.meet_collect_personal_data('b8122222-2222-4222-8222-818181818181')
                             -> 'verifications') v),
  '[{"status": "rejected", "reason_code": "other", "selfie_kept": false, "compared_photo_ids": null}]'::jsonb,
  'the export lists the attempt; an under-18 rejection reads `other`, and nobody''s name is in it');
SELECT pg_temp.act('b8133333-3333-4333-8333-818181818181');
SELECT private.meet_erase_account('b8133333-3333-4333-8333-818181818181');
SELECT is((SELECT count(*)::int FROM public.meet_verifications
           WHERE user_id = 'b8133333-3333-4333-8333-818181818181'), 0,
  'an erasure deletes the attempts');
SELECT is((SELECT count(*)::int FROM private.outbox o
           WHERE o.event_type = 'storage.erase_object'
             AND o.payload ->> 'path' = 'b8133333-3333-4333-8333-818181818181/' || pg_temp.id('att_x') || '.jpg'),
  1, 'and erases the selfie that was waiting');

-- A verified person re-verifies and is rejected as not the same person (M1-PR9 review): the tick
-- goes. A rejection for the picture leaves it.
INSERT INTO ids VALUES ('att_v2', pg_temp.submit('b8111111-1111-4111-8111-818181818181', 'v0000002'));
SELECT pg_temp.act('b8166666-6666-4666-8666-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_decide_verification('key-81-decide-000008', pg_temp.id('att_v2'), false,
            'not_clear') ->> 'status',
  'rejected', 'V''s second attempt is rejected as not clear');
RESET ROLE;
SELECT is(private.meet_card(pg_temp.id('b'), pg_temp.id('v'), 'lite') ->> 'verified', 'true',
  'a rejection for the picture leaves the tick');
INSERT INTO ids VALUES ('att_e', pg_temp.submit('b8155555-5555-4555-8555-818181818181', 'e0000002'));
SELECT pg_temp.act('b8166666-6666-4666-8666-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_decide_verification('key-81-decide-000009', pg_temp.id('att_e'), true,
            NULL) ->> 'status', 'approved', 'E is verified');
RESET ROLE;
INSERT INTO ids VALUES ('att_e2', pg_temp.submit('b8155555-5555-4555-8555-818181818181', 'e0000003'));
SELECT pg_temp.act('b8166666-6666-4666-8666-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is((SELECT q ->> 'already_verified' FROM public.admin_meet_verification_queue() q
           WHERE q ->> 'verification_id' = pg_temp.id('att_e2')::text), 'true',
  'E re-verifies, and the queue says E already has a tick');
SELECT is(public.admin_meet_decide_verification('key-81-decide-000010', pg_temp.id('att_e2'), false,
            'not_same_person') ->> 'status',
  'rejected', 'and the officer rejects the new attempt as not the same person');
RESET ROLE;
SELECT is(private.meet_card(pg_temp.id('b'), pg_temp.id('e'), 'lite') ->> 'verified', 'false',
  'which takes the tick off E''s card: a tick cannot outlive a person saying the face is not theirs');

-- An erasure an under-18 report holds back: the selfie waits, and then the row goes with it.
UPDATE public.meet_verifications SET status = 'expired'
WHERE user_id = 'b8155555-5555-4555-8555-818181818181' AND status = 'issued';
INSERT INTO public.meet_reports (origin, subject_user_id, subject_profile_id, subject_kind,
                                 subject_id, reason_code, priority, held_subject, sla_due_at)
VALUES ('system', 'b8155555-5555-4555-8555-818181818181', pg_temp.id('e'), 'meet_profile',
        pg_temp.id('e')::text, 'underage', 1, false, now() + interval '2 hours');
SELECT private.meet_erase_account('b8155555-5555-4555-8555-818181818181');
SELECT is((SELECT count(*)::int || ':' || bool_and(delete_on_purge) FROM public.meet_verifications
           WHERE user_id = 'b8155555-5555-4555-8555-818181818181'), '2:true',
  'held by the report, E''s two attempts with a selfie stay, marked to go with it');
SELECT is(private.meet_purge_verifications() ->> 'selfies_purged', '0',
  'and the purge leaves them while the report is open');
UPDATE public.meet_reports SET status = 'dismissed', outcome = 'dismissed', resolved_at = now()
WHERE subject_user_id = 'b8155555-5555-4555-8555-818181818181' AND resolved_at IS NULL;
SELECT is(private.meet_purge_verifications() ->> 'selfies_purged', '2',
  'once it closes, both selfies are erased');
SELECT is((SELECT count(*)::int FROM public.meet_verifications
           WHERE user_id = 'b8155555-5555-4555-8555-818181818181'), 0,
  'and no attempt row of the erased account is left behind (§8.7)');

-- ---------------------------------------------------------------------------
-- Photo statuses (D13, OD-41): V is verified now.
-- ---------------------------------------------------------------------------
INSERT INTO ids VALUES ('in_main', 'c8100000-0000-4000-8000-818181818101'),
                       ('in_thumb', 'c8100000-0000-4000-8000-818181818102');
SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('meet-inbox', 'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('in_main') || '.jpg'),
  ('meet-inbox', 'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('in_thumb') || '.jpg');
INSERT INTO ids
SELECT 'st', (public.meet_post_status('key-81-status-000001', 'photo', NULL, NULL,
                'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('in_main') || '.jpg',
                'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('in_thumb') || '.jpg',
                'matches') ->> 'status_id')::uuid;
RESET ROLE;
SELECT is((SELECT state FROM public.meet_statuses WHERE id = pg_temp.id('st')), 'processing',
  'a verified member posts a photo status: it waits for the worker');
SELECT is(
  (SELECT o.payload - 'id' - 'profile_id' FROM private.outbox o
   WHERE o.aggregate = 'meet_media' AND o.payload ->> 'id' = pg_temp.id('st')::text),
  jsonb_build_object('kind', 'status',
    'inbox_path', 'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('in_main') || '.jpg',
    'thumb_inbox_path', 'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('in_thumb') || '.jpg',
    'thumb_id', md5(pg_temp.id('st')::text || ':thumb')::uuid),
  'the media worker is asked to ingest it, with the thumbnail''s id');
SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_post_status('key-81-status-000002', 'photo', NULL, NULL, %L, %L, 'matches')$$,
                        'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('in_main') || '.jpg',
                        'b8111111-1111-4111-8111-818181818181/' || pg_temp.id('in_thumb') || '.jpg'),
  '22023', 'ERR_INVALID_ARGUMENT', 'the same inbox files cannot be posted twice');
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT throws_ok(format('SELECT public.gateway_meet_media_ingested(%L, %L, %L, %L, %L, 1080, 1920, %L)',
    'status', pg_temp.id('st'),
    pg_temp.id('v') || '/s/' || pg_temp.id('st') || '.jpg',
    pg_temp.id('v') || '/s/' || pg_temp.id('st') || '.jpg', repeat('a', 64), 'image/jpeg'),
  '22023', 'ERR_INVALID_ARGUMENT', 'the thumbnail lives under its own id, not the photo''s');
SELECT is(public.gateway_meet_media_ingested('status', pg_temp.id('st'),
    pg_temp.id('v') || '/s/' || pg_temp.id('st') || '.jpg',
    pg_temp.id('v') || '/s/' || md5(pg_temp.id('st')::text || ':thumb')::uuid || '.jpg',
    repeat('a', 64), 1080, 1920, 'image/jpeg'),
  '{"accepted": true}'::jsonb, 'the worker reports the stored files');
RESET ROLE;
SELECT results_eq(
  format($$SELECT s.state, s.inbox_path IS NULL,
                  (SELECT c.labels FROM public.moderation_cases c
                   WHERE c.subject_kind = 'meet_status' AND c.subject_id = s.id::text AND c.status = 'open')
           FROM public.meet_statuses s WHERE s.id = %L$$, pg_temp.id('st')),
  $$VALUES ('pending_review'::text, true, '[{"review": "photo"}]'::jsonb)$$,
  'it waits for a person, behind a meet_status case');

CREATE FUNCTION pg_temp.sees(p_user text, p_name text) RETURNS boolean LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_user, CASE WHEN p_user LIKE 'b8188888%' THEN 'aal2' ELSE 'aal1' END);
  RETURN private.meet_media_visible_to(p_name, p_user::uuid);
END $fn$;
INSERT INTO ids VALUES ('st_thumb', md5(pg_temp.id('st')::text || ':thumb')::uuid);
SELECT is(
  ARRAY[pg_temp.sees('b8111111-1111-4111-8111-818181818181', pg_temp.id('v') || '/s/' || pg_temp.id('st') || '.jpg'),
        pg_temp.sees('b8188888-8888-4888-8888-818181818181', pg_temp.id('v') || '/s/' || pg_temp.id('st_thumb') || '.jpg'),
        pg_temp.sees('b8144444-4444-4444-8444-818181818181', pg_temp.id('v') || '/s/' || pg_temp.id('st') || '.jpg')],
  ARRAY[true, true, false],
  'in review: the poster and a moderator see it, V''s match does not (OD-41)');

SELECT pg_temp.act('b8188888-8888-4888-8888-818181818181', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_decide_case('key-81-case-0000001',
            (SELECT c.id FROM public.moderation_cases c WHERE c.subject_kind = 'meet_status'
               AND c.subject_id = pg_temp.id('st')::text), false, NULL) ->> 'status',
  'overturned', 'a moderator clears the photo');
RESET ROLE;
SELECT is((SELECT state FROM public.meet_statuses WHERE id = pg_temp.id('st')), 'live',
  'and the status is live');
SELECT is(
  ARRAY[pg_temp.sees('b8144444-4444-4444-8444-818181818181', pg_temp.id('v') || '/s/' || pg_temp.id('st') || '.jpg'),
        pg_temp.sees('b8144444-4444-4444-8444-818181818181', pg_temp.id('v') || '/s/' || pg_temp.id('st_thumb') || '.jpg'),
        pg_temp.sees('b8155555-5555-4555-8555-818181818181', pg_temp.id('v') || '/s/' || pg_temp.id('st') || '.jpg')],
  ARRAY[true, true, false],
  'now V''s match sees the photo and its thumbnail; a stranger still does not (D13: never a feed)');
SELECT pg_temp.act('b8144444-4444-4444-8444-818181818181');
SELECT set_config('storage.operation', 'storage.object.sign', true);
SELECT is(private.meet_media_visible_to(pg_temp.id('v') || '/s/' || pg_temp.id('st') || '.jpg',
                                        'b8144444-4444-4444-8444-818181818181'), false,
  'and no member can sign a shareable link to it');
SELECT set_config('storage.operation', '', true);
SELECT is((SELECT jsonb_array_length(r.statuses) FROM public.meet_status_ring() r WHERE NOT r.is_me), 1,
  'it is in the match''s ring');

-- A second photo status the worker could not use.
SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('meet-inbox', 'b8111111-1111-4111-8111-818181818181/c8100000-0000-4000-8000-818181818103.jpg'),
  ('meet-inbox', 'b8111111-1111-4111-8111-818181818181/c8100000-0000-4000-8000-818181818104.jpg');
INSERT INTO ids
SELECT 'st2', (public.meet_post_status('key-81-status-000003', 'photo', 'Lagos sunset', NULL,
                'b8111111-1111-4111-8111-818181818181/c8100000-0000-4000-8000-818181818103.jpg',
                'b8111111-1111-4111-8111-818181818181/c8100000-0000-4000-8000-818181818104.jpg',
                'matches') ->> 'status_id')::uuid;
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT is(public.gateway_meet_media_failed('status', pg_temp.id('st2'), 'bad_dimensions'),
  '{"recorded": true}'::jsonb, 'the worker reports a photo it could not use');
RESET ROLE;
SELECT is((SELECT state || ':' || (removed_at IS NOT NULL) FROM public.meet_statuses WHERE id = pg_temp.id('st2')),
  'removed:true', 'and that status comes down');

-- A photo status whose caption the underage rules hold (M1-PR9 review): no case until there is a
-- photo, then one case that carries both reviews at the caption's priority.
SELECT pg_temp.act('b8111111-1111-4111-8111-818181818181');
SET LOCAL ROLE authenticated;
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('meet-inbox', 'b8111111-1111-4111-8111-818181818181/c8100000-0000-4000-8000-818181818105.jpg'),
  ('meet-inbox', 'b8111111-1111-4111-8111-818181818181/c8100000-0000-4000-8000-818181818106.jpg');
INSERT INTO ids
SELECT 'st3', (public.meet_post_status('key-81-status-000004', 'photo', 'Back to jss2 on Monday', NULL,
                'b8111111-1111-4111-8111-818181818181/c8100000-0000-4000-8000-818181818105.jpg',
                'b8111111-1111-4111-8111-818181818181/c8100000-0000-4000-8000-818181818106.jpg',
                'matches') ->> 'status_id')::uuid;
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.moderation_cases c
           WHERE c.subject_kind = 'meet_status' AND c.subject_id = pg_temp.id('st3')::text), 0,
  'a held caption opens no case while the photo is still with the worker');
SET LOCAL ROLE service_role;
SELECT is(public.gateway_meet_media_ingested('status', pg_temp.id('st3'),
    pg_temp.id('v') || '/s/' || pg_temp.id('st3') || '.jpg',
    pg_temp.id('v') || '/s/' || md5(pg_temp.id('st3')::text || ':thumb')::uuid || '.jpg',
    repeat('b', 64), 1080, 1920, 'image/jpeg'),
  '{"accepted": true}'::jsonb, 'the worker stores the photo');
RESET ROLE;
SELECT results_eq(
  format($$SELECT count(*)::int, bool_and(c.labels @> '[{"review": "photo"}]'),
                  bool_and(c.labels @> '[{"review": "text"}]'),
                  min(private.meet_case_priority(c.subject_kind, c.labels))::int,
                  bool_and(s.caption_labels IS NULL)
           FROM public.moderation_cases c JOIN public.meet_statuses s ON s.id::text = c.subject_id
           WHERE c.subject_kind = 'meet_status' AND c.subject_id = %L$$, pg_temp.id('st3')),
  $$VALUES (1, true, true, 1, true)$$,
  'then one case reviews photo and caption together, at the caption''s child-safety priority');

SELECT * FROM finish();
ROLLBACK;
