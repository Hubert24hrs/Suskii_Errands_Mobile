-- Meet for everyone (20261202120000, ADR-0031): photos approved automatically, automatic safety
-- holds, and the readiness gate that lets Meet go general with no moderator on staff.
--
-- What has to hold: an ingested photo in Nigeria or Rwanda is approved at once, recorded as the
-- system's decision with no reviewer and no case, and switching the key off restores the human
-- review exactly; a photo status goes live the same way unless its caption was held; three
-- different members reporting one person hold them, two do not and one member three times does
-- not; a child-safety report holds at once; a held person disappears from discovery, likes,
-- matches, chat and everybody's view of their photos but their own, is not told, and stays held
-- until a person resolves every report that holds them; and `meet.v5` goes general with no
-- moderator once the legal pages are published in both countries and the owner has ticked the
-- items that are theirs to tick.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(64);

INSERT INTO auth.users (id, phone) VALUES
  ('b9211111-1111-4111-8111-929292929292', '2348000009201'),   -- O: uploads photos, NG
  ('b9222222-2222-4222-8222-929292929292', '2348000009202'),   -- V: viewer, NG
  ('b9233333-3333-4333-8333-929292929292', '2348000009203'),   -- T: reported by three, NG
  ('b9244444-4444-4444-8444-929292929292', '2348000009204'),   -- C: reported for child safety
  ('b9255555-5555-4555-8555-929292929292', '2348000009205'),   -- R1: reporter
  ('b9266666-6666-4666-8666-929292929292', '2348000009206'),   -- R2: reporter
  ('b9277777-7777-4777-8777-929292929292', '2348000009207'),   -- R3: reporter
  ('b92aaaaa-aaaa-4aaa-8aaa-929292929292', '2348000009210'),   -- D: reported three times by R1
  ('b9299999-9999-4999-8999-929292929292', '2348000009209');   -- S: super admin
INSERT INTO auth.users (id, phone) VALUES
  ('b9288888-8888-4888-8888-929292929292', '250780009208');     -- W: Rwanda, not a tester
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b92%-929292929292';
UPDATE public.profiles SET country_code = 'RW'
WHERE user_id = 'b9288888-8888-4888-8888-929292929292';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('b9299999-9999-4999-8999-929292929292', ARRAY['super_admin']::public.admin_role[], NULL);
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users
WHERE id::text LIKE 'b92%-929292929292' AND id <> 'b9288888-8888-4888-8888-929292929292';
-- The Meet legal pages start unpublished, whatever a migration has inserted.
UPDATE public.legal_documents SET published_at = NULL
WHERE type IN ('child_safety', 'meet_guidelines');

CREATE FUNCTION pg_temp.act(p_user text)
RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object('method', 'totp',
                                                  'timestamp', extract(epoch FROM now())::bigint)))::text,
    true);
  SELECT NULL::void;
$fn$;

CREATE FUNCTION pg_temp.member(p_user uuid, p_name text, p_lat double precision,
                               p_lng double precision)
RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', '1995-05-05', 1);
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

CREATE FUNCTION pg_temp.error_detail(p_sql text)
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v text;
BEGIN
  EXECUTE p_sql;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v = PG_EXCEPTION_DETAIL;
  RETURN v;
END $fn$;

-- Ingests a photo row the way the media worker reports it. Run as the test owner: pgTAP 74 holds
-- the gateway's grants, and the service role reads no Meet table directly.
CREATE FUNCTION pg_temp.ingest(p_photo uuid)
RETURNS jsonb
LANGUAGE sql AS $fn$
  SELECT public.gateway_meet_media_ingested('photo', ph.id,
           ph.profile_id || '/p/' || ph.id || '.jpg', ph.profile_id || '/pt/' || ph.id || '.jpg',
           encode(sha256(convert_to(ph.id::text, 'UTF8')), 'hex'), 1080, 1350, 'image/jpeg')
  FROM public.meet_photos ph WHERE ph.id = p_photo;
$fn$;

CREATE FUNCTION pg_temp.ingest_status(p_status uuid)
RETURNS jsonb
LANGUAGE sql AS $fn$
  SELECT public.gateway_meet_media_ingested('status', s.id,
           s.profile_id || '/s/' || s.id || '.jpg',
           s.profile_id || '/s/' || md5(s.id::text || ':thumb')::uuid || '.jpg',
           encode(sha256(convert_to(s.id::text, 'UTF8')), 'hex'), 1080, 1920, 'image/jpeg')
  FROM public.meet_statuses s WHERE s.id = p_status;
$fn$;

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated, service_role;
INSERT INTO ids VALUES
  ('o',  pg_temp.member('b9211111-1111-4111-8111-929292929292', 'Ojo', 6.4300, 3.4200)),
  ('v',  pg_temp.member('b9222222-2222-4222-8222-929292929292', 'Vera', 6.4310, 3.4210)),
  ('t',  pg_temp.member('b9233333-3333-4333-8333-929292929292', 'Tolu', 6.4320, 3.4220)),
  ('c',  pg_temp.member('b9244444-4444-4444-8444-929292929292', 'Chidi', 6.4330, 3.4230)),
  ('r1', pg_temp.member('b9255555-5555-4555-8555-929292929292', 'Remi', 6.4340, 3.4240)),
  ('r2', pg_temp.member('b9266666-6666-4666-8666-929292929292', 'Rotimi', 6.4350, 3.4250)),
  ('r3', pg_temp.member('b9277777-7777-4777-8777-929292929292', 'Ronke', 6.4360, 3.4260)),
  ('d',  pg_temp.member('b92aaaaa-aaaa-4aaa-8aaa-929292929292', 'Dupe', 6.4370, 3.4270));
INSERT INTO ids VALUES ('p1', gen_random_uuid()), ('p2', gen_random_uuid()),
  ('s1', gen_random_uuid()), ('s2', gen_random_uuid());

-- ---------------------------------------------------------------------------
-- Configuration.
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT array_agg(coalesce(country_code, '--') || '=' || value::text ORDER BY country_code NULLS FIRST)
   FROM public.remote_config WHERE key = 'meet.photos.auto_approve'),
  ARRAY['--=false', 'NG=true', 'RW=true'],
  'automatic approval is on in Nigeria and Rwanda and off by default elsewhere');
SELECT ok(private.meet_photos_auto_approve('NG') AND private.meet_photos_auto_approve('RW')
          AND NOT private.meet_photos_auto_approve('KE'),
  'and a country with no row of its own gets a person''s review');
SELECT is((SELECT value FROM public.remote_config
           WHERE key = 'meet.reports.auto_hold' AND country_code IS NULL),
  '{"distinct_reporters": 3, "window_days": 30}'::jsonb, 'three reporters in thirty days');
SELECT is((SELECT client_visible FROM public.remote_config
           WHERE key = 'meet.reports.auto_hold' AND country_code IS NULL), false,
  'and the hold rule never reaches an app');
SELECT is((SELECT distinct_reporters || '/' || window_days FROM private.meet_auto_hold_config('NG')),
  '3/30', 'the hold rule reads as configured');
UPDATE public.remote_config SET value = '{"distinct_reporters": 1, "window_days": 400}'
WHERE key = 'meet.reports.auto_hold' AND country_code IS NULL;
SELECT is((SELECT distinct_reporters || '/' || window_days FROM private.meet_auto_hold_config('NG')),
  '2/90', 'and is clamped: one person can never hide another alone');
UPDATE public.remote_config SET value = '{"distinct_reporters": 3, "window_days": 30}'
WHERE key = 'meet.reports.auto_hold' AND country_code IS NULL;

-- ---------------------------------------------------------------------------
-- Photos approved on ingest.
-- ---------------------------------------------------------------------------
INSERT INTO public.meet_photos (id, profile_id, position, status)
VALUES ((SELECT id FROM ids WHERE name = 'p1'), (SELECT id FROM ids WHERE name = 'o'), 1,
        'processing');
SELECT is(pg_temp.ingest((SELECT id FROM ids WHERE name = 'p1')), '{"accepted": true}'::jsonb,
  'the worker reports the stored files');
SELECT is((SELECT status || ':' || review_source || ':' || (reviewed_by IS NULL)::text
                  || ':' || (reviewed_at IS NOT NULL)::text
           FROM public.meet_photos WHERE id = (SELECT id FROM ids WHERE name = 'p1')),
  'approved:auto:true:true', 'the photo is approved at once, by the system, with no reviewer');
SELECT is((SELECT count(*)::int FROM public.moderation_cases
           WHERE subject_kind = 'meet_photo'
             AND subject_id = (SELECT id FROM ids WHERE name = 'p1')::text), 0,
  'and no case waits in a queue nobody works');
SELECT is((SELECT count(*)::int FROM audit.log
           WHERE action = 'meet.photo.auto_approve'
             AND target_id = (SELECT id FROM ids WHERE name = 'p1')::text
             AND after ->> 'review_source' = 'auto' AND actor_id IS NULL), 1,
  'an audit row records the decision and its source');
SELECT is(pg_temp.ingest((SELECT id FROM ids WHERE name = 'p1')), '{"accepted": true}'::jsonb,
  'the same report again is harmless');
SELECT is((SELECT count(*)::int FROM audit.log
           WHERE action = 'meet.photo.auto_approve'
             AND target_id = (SELECT id FROM ids WHERE name = 'p1')::text), 1,
  'and writes nothing twice');
SELECT pg_temp.act('b9222222-2222-4222-8222-929292929292');
SELECT ok(private.meet_media_visible_to(
            (SELECT id FROM ids WHERE name = 'o') || '/p/' || (SELECT id FROM ids WHERE name = 'p1') || '.jpg',
            'b9222222-2222-4222-8222-929292929292'),
  'a viewer sees the new photo straight away');

-- Off again: the human review comes back exactly.
UPDATE public.remote_config SET value = 'false' WHERE key = 'meet.photos.auto_approve'
  AND country_code = 'NG';
INSERT INTO public.meet_photos (id, profile_id, position, status)
VALUES ((SELECT id FROM ids WHERE name = 'p2'), (SELECT id FROM ids WHERE name = 'o'), 2,
        'processing');
SELECT is(pg_temp.ingest((SELECT id FROM ids WHERE name = 'p2')), '{"accepted": true}'::jsonb,
  'with the key off for Nigeria, the worker reports another photo');
SELECT is((SELECT status || ':' || coalesce(review_source, '-')
           FROM public.meet_photos WHERE id = (SELECT id FROM ids WHERE name = 'p2')),
  'pending_review:-', 'it waits for a person');
SELECT is((SELECT count(*)::int FROM public.moderation_cases
           WHERE subject_kind = 'meet_photo' AND status = 'open'
             AND subject_id = (SELECT id FROM ids WHERE name = 'p2')::text
             AND labels @> '[{"review": "photo"}]'), 1, 'behind its review case, as before');
SELECT ok(NOT private.meet_media_visible_to(
            (SELECT id FROM ids WHERE name = 'o') || '/p/' || (SELECT id FROM ids WHERE name = 'p2') || '.jpg',
            'b9222222-2222-4222-8222-929292929292'),
  'and nobody else sees it meanwhile');
UPDATE public.remote_config SET value = 'true' WHERE key = 'meet.photos.auto_approve'
  AND country_code = 'NG';

-- Photo statuses: live at once, unless the caption was held.
INSERT INTO public.meet_statuses (id, profile_id, kind, state, expires_at, caption_labels)
VALUES ((SELECT id FROM ids WHERE name = 's1'), (SELECT id FROM ids WHERE name = 'o'), 'photo',
        'processing', now() + interval '24 hours', NULL),
       ((SELECT id FROM ids WHERE name = 's2'), (SELECT id FROM ids WHERE name = 'o'), 'photo',
        'processing', now() + interval '24 hours', '[{"category": "contact", "surface": "status"}]');
SELECT is(pg_temp.ingest_status((SELECT id FROM ids WHERE name = 's1'))
          || pg_temp.ingest_status((SELECT id FROM ids WHERE name = 's2')),
  '{"accepted": true}'::jsonb, 'the worker reports two photo statuses');
SELECT is((SELECT state FROM public.meet_statuses WHERE id = (SELECT id FROM ids WHERE name = 's1')),
  'live', 'a photo status goes live at once');
SELECT is((SELECT count(*)::int FROM public.moderation_cases
           WHERE subject_kind = 'meet_status'
             AND subject_id = (SELECT id FROM ids WHERE name = 's1')::text), 0,
  'with no case');
SELECT is((SELECT state FROM public.meet_statuses WHERE id = (SELECT id FROM ids WHERE name = 's2')),
  'pending_review', 'one whose caption the text screen held still waits for a person');
SELECT is((SELECT count(*)::int FROM public.moderation_cases
           WHERE subject_kind = 'meet_status' AND status = 'open'
             AND subject_id = (SELECT id FROM ids WHERE name = 's2')::text
             AND labels @> '[{"review": "photo"}, {"category": "contact"}]'), 1,
  'in one case carrying the photo and the caption, as before');

-- ---------------------------------------------------------------------------
-- The threshold hold.
-- ---------------------------------------------------------------------------
INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
VALUES (least((SELECT id FROM ids WHERE name = 'v'), (SELECT id FROM ids WHERE name = 't')),
        greatest((SELECT id FROM ids WHERE name = 'v'), (SELECT id FROM ids WHERE name = 't')),
        'mutual_like', now() + interval '24 hours');
SELECT ok(private.meet_reachable((SELECT id FROM ids WHERE name = 'v'),
                                 (SELECT id FROM ids WHERE name = 't'), true)
          AND EXISTS (SELECT 1 FROM private.meet_pool('b9222222-2222-4222-8222-929292929292', NULL) p
                      WHERE p.profile_id = (SELECT id FROM ids WHERE name = 't')),
  'before any report, V can reach T and T is in V''s pool');
SELECT pg_temp.act('b9222222-2222-4222-8222-929292929292');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.meet_matches()), 1, 'and V has the match with T');
RESET ROLE;

SELECT pg_temp.act('b9255555-5555-4555-8555-929292929292');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_report('key-92-r1-report-t01', 'meet_profile',
    (SELECT id FROM ids WHERE name = 't')::text, 'harassment', NULL, false)$$,
  'R1 reports T');
RESET ROLE;
SELECT pg_temp.act('b9266666-6666-4666-8666-929292929292');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_report('key-92-r2-report-t01', 'meet_profile',
    (SELECT id FROM ids WHERE name = 't')::text, 'spam', NULL, false)$$,
  'R2 reports T for something else');
RESET ROLE;
SELECT is((SELECT hold_reason FROM public.meet_profiles WHERE id = (SELECT id FROM ids WHERE name = 't')),
  NULL, 'two reporters hold nobody');
SELECT pg_temp.act('b9277777-7777-4777-8777-929292929292');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_report('key-92-r3-report-t01', 'meet_profile',
    (SELECT id FROM ids WHERE name = 't')::text, 'fake_or_impersonation', NULL, false)$$,
  'R3 reports T');
RESET ROLE;
SELECT is((SELECT hold_reason FROM public.meet_profiles WHERE id = (SELECT id FROM ids WHERE name = 't')),
  'report_threshold', 'the third different reporter holds T at once');
SELECT is((SELECT count(*)::int FROM public.meet_reports
           WHERE subject_user_id = 'b9233333-3333-4333-8333-929292929292' AND held_subject), 3,
  'and all three reports hold T, so a person must resolve each of them');

-- Gone from every path.
SELECT ok(NOT private.meet_reachable((SELECT id FROM ids WHERE name = 'v'),
                                     (SELECT id FROM ids WHERE name = 't'), false),
  'V can no longer reach T: likes, chat and statuses all ask this');
SELECT ok(NOT EXISTS (SELECT 1 FROM private.meet_pool('b9222222-2222-4222-8222-929292929292', NULL) p
                      WHERE p.profile_id = (SELECT id FROM ids WHERE name = 't')),
  'T leaves discovery');
SELECT pg_temp.act('b9222222-2222-4222-8222-929292929292');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.meet_matches()), 0, 'T leaves V''s matches');
RESET ROLE;
SELECT pg_temp.act('b9222222-2222-4222-8222-929292929292');
SELECT ok(NOT private.meet_media_visible_to(
            (SELECT media_path FROM public.meet_photos
             WHERE profile_id = (SELECT id FROM ids WHERE name = 't') AND position = 0),
            'b9222222-2222-4222-8222-929292929292'),
  'T''s photos are hidden from V');
SELECT pg_temp.act('b9233333-3333-4333-8333-929292929292');
SELECT ok(private.meet_media_visible_to(
            (SELECT media_path FROM public.meet_photos
             WHERE profile_id = (SELECT id FROM ids WHERE name = 't') AND position = 0),
            'b9233333-3333-4333-8333-929292929292'),
  'but not from T');
SET LOCAL ROLE authenticated;
SELECT is((SELECT (public.meet_get_state() -> 'profile' ->> 'held')::boolean), false,
  'and T is not told: their own state does not say held');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'b9233333-3333-4333-8333-929292929292'), 0,
  'and nothing is sent to T');

-- Sticky: re-creating the profile, or a reporter going away, changes nothing.
DELETE FROM public.meet_profiles WHERE user_id = 'b9233333-3333-4333-8333-929292929292';
INSERT INTO public.meet_profiles (user_id, country_code, first_name)
VALUES ('b9233333-3333-4333-8333-929292929292', 'NG', 'Tolu');
SELECT is((SELECT hold_reason FROM public.meet_profiles
           WHERE user_id = 'b9233333-3333-4333-8333-929292929292'),
  'report_threshold', 'a new profile inherits the hold');
UPDATE public.meet_reports SET reporter_user_id = NULL
WHERE reporter_user_id = 'b9255555-5555-4555-8555-929292929292'
  AND subject_user_id = 'b9233333-3333-4333-8333-929292929292';
SELECT is((SELECT hold_reason FROM public.meet_profiles
           WHERE user_id = 'b9233333-3333-4333-8333-929292929292'),
  'report_threshold', 'and a reporter''s account going away does not lift it');

-- Only a person lifts it, one report at a time.
INSERT INTO ids
SELECT 'rep' || row_number() OVER (ORDER BY r.created_at, r.id), r.id
FROM public.meet_reports r WHERE r.subject_user_id = 'b9233333-3333-4333-8333-929292929292';
SELECT pg_temp.act('b9299999-9999-4999-8999-929292929292');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM (
    SELECT public.admin_meet_resolve_report('key-92-s-resolve-' || i.name, i.id, 'dismissed', NULL)
    FROM ids i WHERE i.name IN ('rep1', 'rep2')) x), 2,
  'a super admin dismisses two of the three reports');
RESET ROLE;
SELECT is((SELECT hold_reason FROM public.meet_profiles
           WHERE user_id = 'b9233333-3333-4333-8333-929292929292'),
  'report_threshold', 'one report still holds T');
SELECT pg_temp.act('b9299999-9999-4999-8999-929292929292');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.admin_meet_resolve_report('key-92-s-resolve-rep3',
    (SELECT id FROM ids WHERE name = 'rep3'), 'dismissed', NULL)$$, 'and the third');
RESET ROLE;
SELECT is((SELECT hold_reason FROM public.meet_profiles
           WHERE user_id = 'b9233333-3333-4333-8333-929292929292'),
  NULL, 'the hold comes off only when a person has resolved every report that held it');

-- One member reporting three times is one reporter.
SELECT pg_temp.act('b9266666-6666-4666-8666-929292929292');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_report('key-92-r2-report-d' || n, 'meet_profile',
    (SELECT id FROM ids WHERE name = 'd')::text, 'spam', NULL, false)
    FROM generate_series(1001, 1003) n$$, 'R2 reports D three times');
RESET ROLE;
SELECT is((SELECT hold_reason FROM public.meet_profiles WHERE id = (SELECT id FROM ids WHERE name = 'd')),
  NULL, 'which is one reporter, and holds nobody');

-- ---------------------------------------------------------------------------
-- The child-safety hold (OD-49), kept.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b9255555-5555-4555-8555-929292929292');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_report('key-92-r1-report-c01', 'meet_profile',
    (SELECT id FROM ids WHERE name = 'c')::text, 'child_safety', NULL, false)$$,
  'one member reports C for child safety');
RESET ROLE;
SELECT is((SELECT hold_reason FROM public.meet_profiles WHERE id = (SELECT id FROM ids WHERE name = 'c')),
  'child_safety_report', 'one report is enough: C is held at once');
SELECT ok(NOT private.meet_reachable((SELECT id FROM ids WHERE name = 'v'),
                                     (SELECT id FROM ids WHERE name = 'c'), false)
          AND NOT EXISTS (SELECT 1 FROM private.meet_pool('b9222222-2222-4222-8222-929292929292', NULL) p
                          WHERE p.profile_id = (SELECT id FROM ids WHERE name = 'c')),
  'and is out of reach and out of discovery');

-- ---------------------------------------------------------------------------
-- Readiness: general with no moderator, but never without the pages.
-- ---------------------------------------------------------------------------
SELECT is(private.meet_moderators_staffed(), false, 'there is no meet moderator');
SELECT is((SELECT done FROM private.meet_readiness_state() WHERE item = 'meet_moderators_staffed'),
  true, 'yet the staffing item is answered, because photo approval is automatic in NG and RW');
SELECT is((SELECT done FROM private.meet_readiness_state() WHERE item = 'meet_auto_holds_configured'),
  true, 'and the automatic holds are configured');
UPDATE public.remote_config SET value = 'false' WHERE key = 'meet.photos.auto_approve'
  AND country_code = 'RW';
SELECT is((SELECT done FROM private.meet_readiness_state() WHERE item = 'meet_moderators_staffed'),
  false, 'switching Rwanda back to human review needs moderators again');
UPDATE public.remote_config SET value = 'true' WHERE key = 'meet.photos.auto_approve'
  AND country_code = 'RW';
UPDATE public.remote_config SET value = '"three"' WHERE key = 'meet.reports.auto_hold'
  AND country_code IS NULL;
SELECT is((SELECT done FROM private.meet_readiness_state() WHERE item = 'meet_auto_holds_configured'),
  false, 'a malformed hold rule is not configured');
UPDATE public.remote_config SET value = '{"distinct_reporters": 3, "window_days": 30}'
WHERE key = 'meet.reports.auto_hold' AND country_code IS NULL;

SELECT is((SELECT array_agg(item ORDER BY item) FROM private.meet_readiness_state()
           WHERE item IN ('csae_page_live', 'meet_guidelines_page_live') AND NOT done),
  ARRAY['csae_page_live', 'meet_guidelines_page_live'], 'with no published pages, both are open');
INSERT INTO public.legal_documents (country_code, type, version, locale, url, published_at)
SELECT 'NG', t, 1, 'en', 'https://suskiierrand.com/en/meet/' || t, now()
FROM unnest(ARRAY['child_safety', 'meet_guidelines']) t
ON CONFLICT (country_code, type, version, locale)
  DO UPDATE SET url = EXCLUDED.url, published_at = EXCLUDED.published_at;
INSERT INTO public.legal_documents (country_code, type, version, locale, url, published_at)
SELECT 'RW', t, 1, 'en', 'https://suskii.invalid/rw/' || t, now()
FROM unnest(ARRAY['child_safety', 'meet_guidelines']) t
ON CONFLICT (country_code, type, version, locale)
  DO UPDATE SET url = EXCLUDED.url, published_at = EXCLUDED.published_at;
SELECT is((SELECT count(*)::int FROM private.meet_readiness_state()
           WHERE item IN ('csae_page_live', 'meet_guidelines_page_live') AND done), 0,
  'Nigeria''s pages alone, with Rwanda''s on a placeholder address, are not enough');
UPDATE public.legal_documents SET url = 'https://suskiierrand.com/en/meet/' || type
WHERE country_code = 'RW' AND type IN ('child_safety', 'meet_guidelines');
SELECT is((SELECT count(*)::int FROM private.meet_readiness_state()
           WHERE item IN ('csae_page_live', 'meet_guidelines_page_live') AND done), 2,
  'with real pages in both countries, both items are done');

-- The owner's release, exactly as the PR gives it.
SELECT throws_ok(
  $$UPDATE public.feature_flags SET enabled = true, rollout_pct = 100, payload = '{}'
    WHERE key = 'meet.v5' AND country_code IS NULL$$,
  'P0001', 'ERR_MEET_NOT_READY', 'Meet does not go general while an owner item is open');
SELECT ok(
  (SELECT d NOT LIKE '%meet_moderators_staffed%' AND d NOT LIKE '%csae_page_live%'
          AND d NOT LIKE '%meet_auto_holds_configured%' AND d LIKE '%play_data_safety%'
   FROM (SELECT pg_temp.error_detail($$UPDATE public.feature_flags
           SET enabled = true, rollout_pct = 100, payload = '{}'
           WHERE key = 'meet.v5' AND country_code IS NULL$$) AS d) x),
  'and what is missing is the owner''s, never a moderator');
UPDATE private.meet_readiness
SET done = true, set_at = now(), note = 'Owner, 2026-12-01: Meet public (ADR-0031)'
WHERE item IN ('play_restrict_minor_access', 'play_child_safety_standards', 'play_content_rating',
               'play_data_safety', 'play_listing_meet_copy', 'childsafety_contact_live',
               'supabase_plan_upgraded', 'backups_running', 'counsel_od37_od38_od42')
  AND NOT auto;
SELECT is(private.meet_readiness_missing('m1'), '{}'::text[], 'the m1 checklist is complete');
SELECT lives_ok(
  $$UPDATE public.feature_flags SET enabled = true, rollout_pct = 100, payload = '{}'
    WHERE key = 'meet.v5' AND country_code IS NULL$$,
  'the owner''s release succeeds');
SELECT lives_ok(
  $$UPDATE public.feature_flags SET enabled = true, rollout_pct = 100
    WHERE key IN ('meet.discovery', 'meet.nearby', 'meet.chat', 'meet.statuses', 'meet.games')
      AND country_code IS NULL$$,
  'and so does switching on the M1 features');
SELECT ok(private.meet_flag_on('meet.v5', 'b9288888-8888-4888-8888-929292929292', 'RW')
          AND private.meet_flag_on('meet.chat', 'b9288888-8888-4888-8888-929292929292', 'RW'),
  'a Rwandan member who was never a tester gets Meet and chat');
SELECT ok(NOT private.meet_flag_on('meet.photo_verification',
                                   'b9288888-8888-4888-8888-929292929292', 'RW'),
  'photo verification stays off: it needs a person to review the selfie');
SELECT ok(NOT EXISTS (SELECT 1 FROM public.feature_flags WHERE key = 'meet.v5' AND country_code IN ('NG', 'RW')),
  'Nigeria and Rwanda both follow the global row');

SELECT * FROM finish();
ROLLBACK;
