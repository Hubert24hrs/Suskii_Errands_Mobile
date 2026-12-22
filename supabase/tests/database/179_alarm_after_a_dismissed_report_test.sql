-- What the safety alarm says about a case with two reports when the one about a child is closed first.
--
-- What has to hold: dismissing the report about a child ends its alarm, although its reason stays on
-- the case and another report keeps that case open; and a case still counts when our own check found
-- the words, when a report about a child was upheld and the case left, and when nothing says what
-- became of the report.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(11);

INSERT INTO auth.users (id, phone) VALUES
  ('e6011111-1111-4111-8111-606060606060', '2348000060601'),   -- the photo is theirs
  ('e6022222-2222-4222-8222-606060606060', '2348000060602'),   -- reports it for sexual content
  ('e6033333-3333-4333-8333-606060606060', '2348000060603'),   -- reports it about a child
  ('e6044444-4444-4444-8444-606060606060', '2348000060604');   -- Meet moderator
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e60%-606060606060';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e6044444-4444-4444-8444-606060606060', ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG']::char(2)[]);
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id) SELECT id FROM auth.users WHERE id::text LIKE 'e60%-606060606060';

CREATE FUNCTION pg_temp.member(p_user uuid, p_name text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', '1995-02-02', 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash, area_point, area_set_at)
  SELECT p_user, 'NG', p_name, c.cell,
         extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(c.cell), 4326)::extensions.geography, now() - interval '1 day'
  FROM (SELECT extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5) AS cell) c
  RETURNING id INTO v_profile;
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width, height, mime, status)
  VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg', v_profile || '/pt/' || v_photo || '.jpg',
          sha256(convert_to(p_name, 'UTF8')), 1080, 1350, 'image/jpeg', 'approved');
  PERFORM private.meet_refresh_profile(v_profile);
  UPDATE public.meet_profiles SET discoverable = true WHERE id = v_profile;
  RETURN v_photo;
END $fn$;
CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated;
INSERT INTO ids VALUES ('photo', pg_temp.member('e6011111-1111-4111-8111-606060606060', 'Ada'));
SELECT pg_temp.member('e6022222-2222-4222-8222-606060606060', 'Bola') IS NOT NULL
   AND pg_temp.member('e6033333-3333-4333-8333-606060606060', 'Chidi') IS NOT NULL AS members;

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims', jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
    'amr', jsonb_build_array(jsonb_build_object('method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.alarm() RETURNS text LANGUAGE sql AS $fn$
  SELECT concat_ws(':', a ->> 'status', a ->> 'meet_child_safety_open', a ->> 'meet_child_safety_late',
                   a ->> 'child_safety_cases_late') FROM public.get_safety_alarm() a;
$fn$;

SELECT pg_temp.act('e6022222-2222-4222-8222-606060606060');
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'other', (public.meet_report('key-60-other-000001', 'meet_photo',
  (SELECT id::text FROM ids WHERE name = 'photo'), 'sexual_content', NULL, false) ->> 'report_id')::uuid;
RESET ROLE;
SELECT pg_temp.act('e6033333-3333-4333-8333-606060606060');
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'child', (public.meet_report('key-60-child-000001', 'meet_photo',
  (SELECT id::text FROM ids WHERE name = 'photo'), 'child_safety', NULL, false) ->> 'report_id')::uuid;
RESET ROLE;
INSERT INTO ids SELECT DISTINCT 'case', r.case_id FROM public.meet_reports r
WHERE r.id IN (SELECT id FROM ids WHERE name IN ('other', 'child'));
SELECT is((SELECT count(*)::int FROM ids WHERE name = 'case' AND id IS NOT NULL), 1, 'two reports about one photo share a case');
UPDATE public.moderation_cases SET created_at = now() - interval '3 hours' WHERE id = (SELECT id FROM ids WHERE name = 'case');
SELECT is(pg_temp.alarm(), 'fail:1:0:0', 'the one about a child rings, by itself and not through its case');

SELECT pg_temp.act('e6044444-4444-4444-8444-606060606060');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_resolve_report('key-60-dismiss-00001', (SELECT id FROM ids WHERE name = 'child'), 'dismissed',
  'She is 31.') ->> 'status', 'dismissed', 'a moderator dismisses it');
RESET ROLE;
SELECT is((SELECT c.status FROM public.moderation_cases c WHERE c.id = (SELECT id FROM ids WHERE name = 'case'))::text, 'open',
  'and the case stays open for the other report');
SELECT is(pg_temp.alarm(), 'ok:0:0:0', 'which is not about a child, so nobody is paged');

-- What still counts.
UPDATE public.moderation_cases SET labels = labels || '[{"category": "underage", "rule_key": "age_text"}]'
WHERE id = (SELECT id FROM ids WHERE name = 'case');
SELECT is(pg_temp.alarm(), 'fail:0:0:1', 'words our own check found are for a person, whatever became of the report');
UPDATE public.moderation_cases SET labels = labels - (jsonb_array_length(labels) - 1)
WHERE id = (SELECT id FROM ids WHERE name = 'case');
UPDATE public.meet_reports SET status = 'actioned', outcome = 'suspended' WHERE id = (SELECT id FROM ids WHERE name = 'child');
SELECT is(pg_temp.alarm(), 'fail:0:0:1', 'a report about a child that was upheld leaves its case to decide');
UPDATE public.meet_reports SET case_id = NULL WHERE id = (SELECT id FROM ids WHERE name = 'child');
SELECT is(pg_temp.alarm(), 'fail:0:0:1', 'and so does one that nothing says the end of');
UPDATE public.meet_reports SET status = 'dismissed', outcome = 'dismissed', case_id = (SELECT id FROM ids WHERE name = 'case')
WHERE id = (SELECT id FROM ids WHERE name = 'child');
SELECT is(pg_temp.alarm(), 'ok:0:0:0', 'dismissed it is quiet again');

SELECT pg_temp.act('e6044444-4444-4444-8444-606060606060');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_resolve_report('key-60-dismiss-00002', (SELECT id FROM ids WHERE name = 'other'), 'dismissed',
  'Beach photo.') ->> 'status', 'dismissed', 'the other report is dismissed too');
RESET ROLE;
SELECT is((SELECT c.status FROM public.moderation_cases c WHERE c.id = (SELECT id FROM ids WHERE name = 'case'))::text, 'overturned',
  'which closes the case');
SELECT * FROM finish();
ROLLBACK;
