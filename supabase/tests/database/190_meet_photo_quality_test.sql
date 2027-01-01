-- What the media worker measures about a Meet photo, and what becomes of it (20261231100000,
-- 20261231100200, 20261231100300). ADR-0073.
--
-- What has to hold: the worker is told what to measure and is never told to ask about a face in a photo
-- status; no setting, however wrong, switches anything on or stops a photo; light is only counted, by
-- the limits the apps were given; the count knows a day, a version of the app, a result and a number,
-- and nobody but the database reads it; a photo is counted once, and one that cannot be counted goes on
-- all the same; sending back a photo Google calls very likely blurred is off at first, needs both of its
-- switches, comes after the check for safety, spares a photo whose owner asked for a person, and never
-- happens for the light; after a profile's first refusal a person decides, for as many photos as the
-- day's allowance of looks by a person has left; the owner is told why, nobody else sees anything, staff
-- read whose decision it was, and a new member whose only photo came back can send another.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(76);

INSERT INTO auth.users (id, phone) VALUES
  ('b9011111-1111-4111-8111-909090909090', '2348000019001'),   -- O: posts photos
  ('b9022222-2222-4222-8222-909090909090', '2348000019002'),   -- V: O's match, looks at them
  ('b9033333-3333-4333-8333-909090909090', '2348000019003'),   -- N: new, no photo yet
  ('b9044444-4444-4444-8444-909090909090', '2348000019004'),   -- T: new, no photo yet
  ('b9055555-5555-4555-8555-909090909090', '2348000019005'),   -- R: a member in Rwanda
  ('b9088888-8888-4888-8888-909090909090', '2348000019008');   -- M: a Meet moderator
UPDATE public.profiles SET country_code = CASE user_id WHEN 'b9055555-5555-4555-8555-909090909090' THEN 'RW' ELSE 'NG' END
WHERE user_id::text LIKE 'b90%-909090909090';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('b9088888-8888-4888-8888-909090909090', ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG', 'RW']);
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.statuses') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b90%-909090909090';

CREATE FUNCTION pg_temp.uid(p_who text)
RETURNS text
LANGUAGE sql AS $fn$
  SELECT CASE p_who WHEN 'o' THEN 'b9011111-1111-4111-8111-909090909090'
                    WHEN 'v' THEN 'b9022222-2222-4222-8222-909090909090'
                    WHEN 'n' THEN 'b9033333-3333-4333-8333-909090909090'
                    WHEN 't' THEN 'b9044444-4444-4444-8444-909090909090'
                    WHEN 'r' THEN 'b9055555-5555-4555-8555-909090909090'
                    WHEN 'm' THEN 'b9088888-8888-4888-8888-909090909090' END;
$fn$;
CREATE FUNCTION pg_temp.act(p_who text)
RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.uid(p_who), 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object('method', 'totp',
                                                  'timestamp', extract(epoch FROM now())::bigint)))::text,
    true);
  SELECT NULL::void;
$fn$;
CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated, service_role;
CREATE FUNCTION pg_temp.id(p_name text)
RETURNS uuid
LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;

CREATE FUNCTION pg_temp.member(p_who text, p_name text, p_country text DEFAULT 'NG',
                               p_first_photo boolean DEFAULT true)
RETURNS void
LANGUAGE plpgsql AS $fn$
DECLARE
  v_user    uuid := pg_temp.uid(p_who)::uuid;
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (v_user, 'eligible', '1994-04-04', 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash, area_point,
                                    area_set_at, area_city_code, last_active_on)
  VALUES (v_user, p_country, p_name, v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day', CASE p_country WHEN 'NG' THEN 'lagos' END, private.meet_local_today(v_user))
  RETURNING id INTO v_profile;
  IF p_first_photo THEN
    INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                    height, mime, status)
    VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg',
            v_profile || '/pt/' || v_photo || '.jpg', sha256(convert_to(p_name, 'UTF8')), 1080,
            1350, 'image/jpeg', 'approved');
    PERFORM private.meet_refresh_profile(v_profile);
    UPDATE public.meet_profiles SET discoverable = true WHERE id = v_profile;
  END IF;
  INSERT INTO ids VALUES (p_who, v_profile);
END $fn$;

-- What Google says of both pictures, and what the worker measured beside it.
CREATE FUNCTION pg_temp.scan(p_adult text DEFAULT 'VERY_UNLIKELY')
RETURNS jsonb
LANGUAGE sql AS $fn$
  SELECT jsonb_build_object('main', x.levels, 'thumb', x.levels)
  FROM (SELECT jsonb_build_object('adult', p_adult, 'spoof', 'UNLIKELY', 'medical', 'UNLIKELY',
                                  'violence', 'UNLIKELY', 'racy', 'UNLIKELY')) x (levels);
$fn$;
CREATE FUNCTION pg_temp.blur(p_level text)
RETURNS jsonb
LANGUAGE sql AS $fn$ SELECT jsonb_build_object('light', 200, 'white', 2.5, 'blur', p_level); $fn$;

-- The worker's report about one that is with it.
CREATE FUNCTION pg_temp.report(p_name text, p_quality jsonb, p_scan jsonb DEFAULT pg_temp.scan())
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_id      uuid := pg_temp.id(p_name);
  v_profile uuid;
  v_kind    text := 'photo';
BEGIN
  SELECT profile_id INTO v_profile FROM public.meet_photos WHERE id = v_id;
  IF NOT FOUND THEN
    v_kind := 'status';
    SELECT profile_id INTO v_profile FROM public.meet_statuses WHERE id = v_id;
  END IF;
  RETURN public.gateway_meet_media_ingested(v_kind, v_id,
    v_profile || CASE v_kind WHEN 'photo' THEN '/p/' ELSE '/s/' END || v_id || '.jpg',
    v_profile || CASE v_kind WHEN 'photo' THEN '/pt/' || v_id
                             ELSE '/s/' || md5(v_id::text || ':thumb')::uuid END || '.jpg',
    encode(sha256(convert_to(v_id::text, 'UTF8')), 'hex'), 1080, 1350, 'image/jpeg',
    CASE WHEN p_quality IS NULL THEN p_scan ELSE p_scan || jsonb_build_object('quality', p_quality) END)
    ->> 'accepted';
END $fn$;
-- One photo, from "with the worker" to the worker's report, in a place that is made free for it.
CREATE FUNCTION pg_temp.photo(p_name text, p_quality jsonb, p_who text DEFAULT 'o',
                              p_scan jsonb DEFAULT pg_temp.scan(), p_needs text DEFAULT NULL,
                              p_position integer DEFAULT 1)
RETURNS text
LANGUAGE plpgsql AS $fn$
BEGIN
  UPDATE public.meet_photos SET status = 'removed'
  WHERE profile_id = pg_temp.id(p_who) AND position = p_position AND status <> 'removed';
  INSERT INTO ids VALUES (p_name, gen_random_uuid());
  INSERT INTO public.meet_photos (id, profile_id, position, status, needs_person)
  VALUES (pg_temp.id(p_name), pg_temp.id(p_who), p_position, 'processing', p_needs);
  RETURN pg_temp.report(p_name, p_quality, p_scan);
END $fn$;
CREATE FUNCTION pg_temp.status(p_name text, p_quality jsonb)
RETURNS text
LANGUAGE plpgsql AS $fn$
BEGIN
  INSERT INTO ids VALUES (p_name, gen_random_uuid());
  INSERT INTO public.meet_statuses (id, profile_id, kind, state, expires_at)
  VALUES (pg_temp.id(p_name), pg_temp.id('o'), 'photo', 'processing', now() + interval '24 hours');
  RETURN pg_temp.report(p_name, p_quality);
END $fn$;
-- What became of it: its state, and the labels of the case it waits behind.
CREATE FUNCTION pg_temp.outcome(p_name text)
RETURNS jsonb
LANGUAGE sql AS $fn$
  SELECT jsonb_build_object('is', coalesce(ph.status, s.state), 'case', c.labels)
  FROM ids i
  LEFT JOIN public.meet_photos ph ON ph.id = i.id
  LEFT JOIN public.meet_statuses s ON s.id = i.id
  LEFT JOIN public.moderation_cases c ON c.subject_id = i.id::text AND c.status = 'open'
  WHERE i.name = p_name;
$fn$;
CREATE FUNCTION pg_temp.sees(p_who text, p_name text)
RETURNS boolean
LANGUAGE sql AS $fn$
  SELECT pg_temp.act(p_who);
  SELECT private.meet_media_visible_to(ph.media_path, pg_temp.uid(p_who)::uuid)
         AND private.meet_media_visible_to(ph.thumb_path, pg_temp.uid(p_who)::uuid)
  FROM public.meet_photos ph WHERE ph.id = pg_temp.id(p_name);
$fn$;
CREATE FUNCTION pg_temp.counted()
RETURNS text
LANGUAGE sql AS $fn$
  SELECT string_agg(concat_ws(' ', c.app_version, c.measure, c.result, c.photos), ', '
                    ORDER BY c.app_version, c.measure, c.result)
  FROM private.meet_photo_quality_counts c;
$fn$;
-- What one more of O's photos, or photo statuses, adds to the count.
CREATE FUNCTION pg_temp.adds(p_quality jsonb, p_kind text DEFAULT 'photo')
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_name text := gen_random_uuid()::text;
BEGIN
  DELETE FROM private.meet_photo_quality_counts;
  IF p_kind = 'photo' THEN
    PERFORM pg_temp.photo(v_name, p_quality);
  ELSE
    PERFORM pg_temp.status(v_name, p_quality);
  END IF;
  RETURN coalesce(pg_temp.counted(), 'nothing') || CASE WHEN pg_temp.outcome(v_name) ->> 'is' IN ('approved', 'live')
                                                        THEN '' ELSE ', and is not shown' END;
END $fn$;
CREATE FUNCTION pg_temp.set(p_key text, p_value jsonb)
RETURNS void
LANGUAGE sql AS $fn$
  UPDATE public.remote_config SET value = p_value WHERE key = p_key AND country_code IS NULL;
$fn$;

SELECT pg_temp.member('o', 'Ojo'), pg_temp.member('v', 'Vera'), pg_temp.member('r', 'Rukundo', 'RW'),
       pg_temp.member('n', 'Nneka', 'NG', false), pg_temp.member('t', 'Tayo', 'NG', false);
INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
VALUES (least(pg_temp.id('o'), pg_temp.id('v')), greatest(pg_temp.id('o'), pg_temp.id('v')),
        'mutual_like', now() + interval '24 hours');

-- ---------------------------------------------------------------------------
-- What the worker is told to measure.
-- ---------------------------------------------------------------------------
INSERT INTO ids SELECT x, gen_random_uuid() FROM unnest(ARRAY['w_photo', 'w_status', 'w_rwanda', 'w_gone']) x;
INSERT INTO public.meet_photos (id, profile_id, position, status)
VALUES (pg_temp.id('w_photo'), pg_temp.id('o'), 4, 'processing'), (pg_temp.id('w_rwanda'), pg_temp.id('r'), 4, 'processing');
INSERT INTO public.meet_statuses (id, profile_id, kind, state, expires_at)
VALUES (pg_temp.id('w_status'), pg_temp.id('o'), 'photo', 'processing', now() + interval '24 hours');
-- "light", "blur", "light blur" or "nothing" for the photo, the photo status and the photo from Rwanda.
CREATE FUNCTION pg_temp.asked()
RETURNS text
LANGUAGE sql AS $fn$
  SELECT string_agg(coalesce(nullif(concat_ws(' ', CASE WHEN (w.m ->> 'light')::boolean THEN 'light' END,
                                                   CASE WHEN (w.m ->> 'blur')::boolean THEN 'blur' END), ''), 'nothing'),
                    ', ' ORDER BY x.n)
  FROM (VALUES (1, 'photo', 'w_photo'), (2, 'status', 'w_status'), (3, 'photo', 'w_rwanda')) x (n, kind, name)
  CROSS JOIN LATERAL (SELECT public.gateway_meet_media_waiting(x.kind, pg_temp.id(x.name)) -> 'measure') w (m);
$fn$;
SET LOCAL ROLE service_role;
SELECT is(public.gateway_meet_media_waiting('photo', pg_temp.id('w_photo')),
  '{"waiting": true, "stored": false, "bytes": null, "measure": {"light": true, "blur": false}}'::jsonb,
  'the worker is told what to measure beside what it was told before');
RESET ROLE;
SELECT is(pg_temp.asked(), 'light, light, light', 'at first that is the light alone, and no question about a face');
SELECT pg_temp.set('meet.photos.quality_checks', '{"count_light": true, "ask_blur": true, "refuse_blur": false}');
SELECT is(pg_temp.asked(), 'light blur, light, light blur', 'Google can be asked about a profile photo, never about a status');
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('meet.photos.quality_checks', 'RW', '{"count_light": false}', false);
SELECT is(pg_temp.asked(), 'light blur, light, nothing', 'a country can have its own');
DELETE FROM public.remote_config WHERE key = 'meet.photos.quality_checks' AND country_code = 'RW';
CREATE FUNCTION pg_temp.asked_with(p_value jsonb)
RETURNS text
LANGUAGE sql AS $fn$
  SELECT pg_temp.set('meet.photos.quality_checks', p_value);
  SELECT pg_temp.asked();
$fn$;
SELECT is(
  (SELECT array_agg(DISTINCT pg_temp.asked_with(x))
   FROM unnest(ARRAY['null', '[]', '5', 'true', '"on"', '{}', '["count_light", "ask_blur"]',
                     '{"count_light": "true", "ask_blur": 1}', '{"count_light": null, "ask_blur": [true]}']::jsonb[]) x),
  ARRAY['nothing, nothing, nothing'], 'only the value true switches anything on, and no value is an error');
DELETE FROM public.remote_config WHERE key = 'meet.photos.quality_checks';
SELECT is(pg_temp.asked(), 'nothing, nothing, nothing', 'nor is having no setting at all');
SELECT is(public.gateway_meet_media_waiting('photo', pg_temp.id('w_gone')) - 'measure',
  '{"waiting": false, "stored": false, "bytes": null}'::jsonb, 'or a photo that is gone');
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('meet.photos.quality_checks', NULL, '{"count_light": true, "ask_blur": false, "refuse_blur": false}', false);
DELETE FROM public.meet_photos WHERE id IN (pg_temp.id('w_photo'), pg_temp.id('w_rwanda'));
DELETE FROM public.meet_statuses WHERE id = pg_temp.id('w_status');

-- ---------------------------------------------------------------------------
-- What an amount of light means.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.light(p_light jsonb, p_white jsonb, p_country text DEFAULT 'NG')
RETURNS text
LANGUAGE sql AS $fn$
  SELECT private.meet_photo_light(jsonb_build_object('light', p_light, 'white', p_white), p_country::char(2));
$fn$;
-- On both sides of each limit that was shipped.
CREATE FUNCTION pg_temp.at_the_limits()
RETURNS text
LANGUAGE sql AS $fn$
  SELECT string_agg(pg_temp.light(x.light, x.white), ', ' ORDER BY x.n)
  FROM (VALUES (1, '0', '0'), (2, '89', '0'), (3, '90', '0'), (4, '129', '0'), (5, '130', '0'), (6, '255', '30'),
               (7, '255', '30.1'), (8, '100', '80')) y (n, light, white)
  CROSS JOIN LATERAL (SELECT y.n, y.light::jsonb, y.white::jsonb) x;
$fn$;
SELECT is(pg_temp.at_the_limits(), 'would_ask, would_ask, hint, hint, fine, fine, bright, hint',
  'too dark under 90, a hint under 130, very bright when more than 30 percent are white, and dark comes first');
SELECT is(
  ARRAY[pg_temp.light('null', 'null'), pg_temp.light('200', 'null'), pg_temp.light('"200"', '1'), pg_temp.light('[200]', '1'),
        pg_temp.light('200', '"1"'), private.meet_photo_light('{"light": 200}', 'NG')],
  array_fill('not_measured'::text, ARRAY[6]), 'half an answer, or one that is no number, is not measured');
SELECT is(
  ARRAY[private.meet_photo_light(NULL, 'NG'), private.meet_photo_light('{}', 'NG'),
        private.meet_photo_light('{"blur": "NO_FACE"}', 'NG')],
  array_fill(NULL::text, ARRAY[3]), 'and nothing is what it is when nobody measured');
SELECT pg_temp.set('photos.quality', '{"light_ask": 100, "light_hint": 200, "white_hint": 5}');
SELECT is(ARRAY[pg_temp.light('99', '0'), pg_temp.light('199', '0'), pg_temp.light('200', '5'), pg_temp.light('200', '5.1')],
  ARRAY['would_ask', 'hint', 'fine', 'bright'], 'the limits are the ones the apps were given');
CREATE FUNCTION pg_temp.limits_with(p_value jsonb)
RETURNS text
LANGUAGE sql AS $fn$
  SELECT pg_temp.set('photos.quality', p_value);
  SELECT pg_temp.at_the_limits();
$fn$;
SELECT is(
  (SELECT array_agg(DISTINCT pg_temp.limits_with(x))
   FROM unnest(ARRAY['null', '[]', '5', '"off"', '{}', '{"light_ask": "200", "light_hint": null, "white_hint": [1]}',
                     '{"mode": "off"}']::jsonb[]) x),
  ARRAY['would_ask, would_ask, hint, hint, fine, fine, bright, hint'], 'and the shipped ones where a setting cannot be read');
DELETE FROM public.remote_config WHERE key = 'photos.quality';
SELECT is(pg_temp.at_the_limits(), 'would_ask, would_ask, hint, hint, fine, fine, bright, hint', 'or is not there');
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('photos.quality', NULL,
   '{"mode": "ask", "sharp_ask": 12, "sharp_hint": 20, "light_ask": 90, "light_hint": 130, "white_hint": 30}', true),
  ('photos.quality', 'RW', '{"light_ask": 40}', true), ('photos.quality', 'NG', '{"light_ask": 250}', false);
SELECT is(ARRAY[pg_temp.light('60', '0', 'RW'), pg_temp.light('60', '0'), pg_temp.light('200', '0')],
  ARRAY['hint', 'would_ask', 'fine'], 'a country has its own when its apps were given it, and not when they were not');
DELETE FROM public.remote_config WHERE key = 'photos.quality' AND country_code IS NOT NULL;

-- ---------------------------------------------------------------------------
-- The count.
-- ---------------------------------------------------------------------------
INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash, app_version, last_seen_at)
VALUES (pg_temp.uid('o')::uuid, 'android', sha256('old phone'), '1.5.0', now() - interval '3 days'),
       (pg_temp.uid('o')::uuid, 'android', sha256('phone'), '1.6.1+40', now());
DELETE FROM private.meet_photo_quality_counts;
SELECT is(pg_temp.photo('seen', '{"light": 200, "white": 2.5}'), 'true', 'the worker reports a photo with its light');
SELECT results_eq('SELECT * FROM private.meet_photo_quality_counts',
  $$VALUES ((now() AT TIME ZONE 'UTC')::date, '1.6.1', 'light', 'fine', 1)$$,
  'a day, the version of the app on the phone last seen, a result and a number are all that is kept');
SELECT pg_temp.report('seen', '{"light": 200, "white": 2.5}');
SELECT is(pg_temp.counted(), '1.6.1 light fine 1', 'reported twice, it is counted once');
SELECT pg_temp.photo('seen_2', '{"light": 131, "white": 0}'), pg_temp.photo('dark', '{"light": 20, "white": 0}');
SELECT is(pg_temp.counted(), '1.6.1 light fine 2, 1.6.1 light would_ask 1', 'the next ones are added');
SELECT is(pg_temp.outcome('dark'), '{"is": "approved", "case": null}'::jsonb, 'and a dark photo is shown like any other');
SELECT is(
  (SELECT array_agg(pg_temp.adds('{"light": 100, "white": 0}'::jsonb || jsonb_build_object('blur', x.word)) ORDER BY x.n)
   FROM unnest(ARRAY['VERY_UNLIKELY', 'UNLIKELY', 'POSSIBLE', 'LIKELY', 'VERY_LIKELY', 'UNKNOWN', 'NO_FACE', 'NO_ANSWER',
                     'EXTREMELY', 'likely', NULL]) WITH ORDINALITY x (word, n)),
  (SELECT array_agg('1.6.1 blur ' || x.result || ' 1, 1.6.1 light hint 1' ORDER BY x.n)
   FROM unnest(ARRAY['very_unlikely', 'unlikely', 'possible', 'likely', 'very_likely', 'unknown', 'no_face', 'no_answer',
                     'no_answer', 'no_answer', 'no_answer']) WITH ORDINALITY x (result, n)),
  'each of Google''s levels has its own count, any other word is no answer, and the light is counted beside it');
SELECT is(pg_temp.adds('{"light": null, "white": null}'), '1.6.1 light not_measured 1', 'so is a photo whose light could not be measured');
SELECT is(pg_temp.adds('{"light": 200, "white": 40}', 'status'), '1.6.1 light bright 1', 'and a photo status');
SELECT is(
  (SELECT array_agg(DISTINCT pg_temp.adds(x))
   FROM unnest(ARRAY[NULL, 'null', '[]', '["light"]', '5', 'true', '"light"', '{}', '{"dark": 1}']::jsonb[]) x),
  ARRAY['nothing'], 'nothing is counted for a photo nobody measured, or whose measure makes no sense, and it is shown');
CREATE FUNCTION pg_temp.version_of(p_version text)
RETURNS text
LANGUAGE sql AS $fn$
  UPDATE public.user_devices SET app_version = p_version WHERE device_fingerprint_hash = sha256('phone');
  SELECT split_part(pg_temp.adds('{"light": 200, "white": 0}'), ' ', 1);
$fn$;
SELECT is(
  (SELECT array_agg(pg_temp.version_of(x.version) ORDER BY x.n)
   FROM unnest(ARRAY['1.7.0', '1.6.12-beta', '1.6.1+4567890123', '1234.5.6', '1.6.1234', NULL])
          WITH ORDINALITY x (version, n)),
  ARRAY['1.7.0', '1.6.12', '1.6.1', 'unknown', 'unknown', 'unknown'],
  'of a version only its three numbers are kept, and only when they look like one');
DELETE FROM public.user_devices WHERE user_id = pg_temp.uid('o')::uuid;
SELECT is(pg_temp.adds('{"light": 200, "white": 0}'), 'unknown light fine 1', 'a member whose phone is not known is counted too');
DELETE FROM private.meet_photo_quality_counts;
INSERT INTO ids VALUES ('taken_back', gen_random_uuid());
INSERT INTO public.meet_photos (id, profile_id, position, status)
VALUES (pg_temp.id('taken_back'), pg_temp.id('o'), 2, 'removed');
SELECT is(pg_temp.report('taken_back', '{"light": 200, "white": 0}') || coalesce(pg_temp.counted(), ', not counted'),
  'false, not counted', 'a photo its owner took back meanwhile is not');

-- Whatever goes wrong with the count, the photo goes on.
SET LOCAL client_min_messages = error;
ALTER TABLE private.meet_photo_quality_counts ADD CONSTRAINT broken CHECK (photos > 1000);
SELECT is(ARRAY[pg_temp.photo('uncounted', '{"light": 200, "white": 0}'), pg_temp.outcome('uncounted') ->> 'is',
                coalesce(pg_temp.counted(), 'not counted')],
  ARRAY['true', 'approved', 'not counted'], 'a count that fails does not hold the photo');
ALTER TABLE private.meet_photo_quality_counts DROP CONSTRAINT broken;
RESET client_min_messages;

-- What was measured is kept nowhere else, and nobody reads the count.
SELECT pg_temp.photo('kept', pg_temp.blur('LIKELY')), pg_temp.status('s_kept', '{"light": 20, "white": 0}');
SELECT is(ARRAY[(SELECT scan FROM public.meet_photos WHERE id = pg_temp.id('kept')),
                (SELECT scan FROM public.meet_statuses WHERE id = pg_temp.id('s_kept'))],
  ARRAY[pg_temp.scan(), pg_temp.scan()], 'the photo''s own row keeps the check for safety alone');
SELECT is((SELECT array_agg(DISTINCT a.after) FROM audit.log a WHERE a.target_id = pg_temp.id('kept')::text),
  ARRAY['{"status": "approved", "review_source": "auto", "scan": "clean"}'::jsonb], 'and the audit row says nothing of it');
SELECT is((SELECT array_agg(c.column_name::text ORDER BY c.ordinal_position) FROM information_schema.columns c
           WHERE c.table_schema = 'private' AND c.table_name = 'meet_photo_quality_counts'),
  ARRAY['day', 'app_version', 'measure', 'result', 'photos'], 'the count has no place for a person or a photo');
SELECT ok((SELECT bool_and(c.relrowsecurity AND c.relforcerowsecurity) FROM pg_class c
           WHERE c.oid = 'private.meet_photo_quality_counts'::regclass)
          AND NOT EXISTS (
            SELECT 1 FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) r (role)
            CROSS JOIN unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) p (privilege)
            WHERE has_table_privilege(r.role, 'private.meet_photo_quality_counts', p.privilege)),
  'no app, no signed-in person and no server key reads or writes it');
SELECT is(
  (SELECT count(*)::int FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) r (role)
   CROSS JOIN unnest(ARRAY['private.meet_photo_light(jsonb, char)', 'private.meet_photo_check_on(text, char)',
                           'private.meet_count_photo_quality(uuid, char, jsonb)']) f (name)
   WHERE has_function_privilege(r.role, f.name, 'EXECUTE')), 0, 'or calls what counts');

-- ---------------------------------------------------------------------------
-- Sending back what Google calls very likely blurred.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.switches(p_ask boolean, p_refuse boolean)
RETURNS void
LANGUAGE sql AS $fn$
  SELECT pg_temp.set('meet.photos.quality_checks',
    jsonb_build_object('count_light', true, 'ask_blur', p_ask, 'refuse_blur', p_refuse));
$fn$;
SELECT pg_temp.photo('b_off', pg_temp.blur('VERY_LIKELY'));
SELECT is(pg_temp.outcome('b_off') ->> 'is', 'approved', 'at first nothing is sent back');
SELECT pg_temp.switches(true, false);
SELECT pg_temp.photo('b_asked', pg_temp.blur('VERY_LIKELY'));
SELECT is(pg_temp.outcome('b_asked') ->> 'is', 'approved', 'nor when Google is asked and the answers are only counted');
SELECT pg_temp.switches(false, true);
SELECT pg_temp.photo('b_unasked', pg_temp.blur('VERY_LIKELY'));
SELECT is(pg_temp.outcome('b_unasked') ->> 'is', 'approved', 'nor by its own switch without the question');

SELECT pg_temp.switches(true, true);
CREATE FUNCTION pg_temp.shown_with(p_quality jsonb)
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_name text := gen_random_uuid()::text;
BEGIN
  PERFORM pg_temp.photo(v_name, p_quality);
  RETURN pg_temp.outcome(v_name) ->> 'is';
END $fn$;
SELECT is(
  (SELECT array_agg(DISTINCT pg_temp.shown_with(pg_temp.blur(x)))
   FROM unnest(ARRAY['LIKELY', 'POSSIBLE', 'UNLIKELY', 'VERY_UNLIKELY', 'UNKNOWN', 'NO_FACE', 'NO_ANSWER', 'very_likely',
                     NULL]) x),
  ARRAY['approved'], 'with both on, every other answer still lets a photo through');
SELECT is(
  ARRAY[pg_temp.shown_with('{"light": 0, "white": 0}'), pg_temp.shown_with('{"light": 0, "white": 0, "blur": "LIKELY"}'),
        pg_temp.shown_with('{"light": 255, "white": 100}'), pg_temp.shown_with('{"blur": ["VERY_LIKELY"]}')],
  array_fill('approved'::text, ARRAY[4]), 'and nothing is ever sent back for its light');

-- Safety first.
SELECT pg_temp.photo('b_unsafe', pg_temp.blur('VERY_LIKELY'), 'o', pg_temp.scan('LIKELY'), NULL, 2),
       pg_temp.photo('b_unchecked', pg_temp.blur('VERY_LIKELY'), 'o', '{"reason": "refused"}', NULL, 3),
       pg_temp.photo('b_wished', pg_temp.blur('VERY_LIKELY'), 'o', pg_temp.scan(), 'asked', 4);
SELECT is(ARRAY[pg_temp.outcome('b_unsafe'), pg_temp.outcome('b_unchecked'), pg_temp.outcome('b_wished')],
  ARRAY['{"is": "pending_review", "case": [{"review": "photo", "first_photo": false, "scan": "flagged", "found": ["adult"]}]}',
        '{"is": "pending_review", "case": [{"review": "photo", "first_photo": false, "scan": "unavailable", "reason": "refused"}]}',
        '{"is": "pending_review", "case": [{"review": "photo", "first_photo": false, "needs_person": "asked"}]}']::jsonb[],
  'a photo that is not known to be safe, or whose owner asked for a person, waits for that person');
SELECT pg_temp.status('s_blurred', pg_temp.blur('VERY_LIKELY'));
SELECT is(pg_temp.outcome('s_blurred') ->> 'is', 'live', 'and a status is never sent back, whatever a worker says');

-- The first one.
CREATE TEMP TABLE before AS SELECT coalesce(max(id), 0) AS notice FROM public.notifications;
SELECT is(pg_temp.photo('b_first', pg_temp.blur('VERY_LIKELY')), 'true', 'a blurred photo is taken from the worker');
SELECT is(pg_temp.outcome('b_first'), '{"is": "rejected", "case": null}'::jsonb, 'and sent back, with no work for anybody');
SELECT results_eq(
  $$SELECT reason_code, review_source, reviewed_by, reviewed_at = now(), needs_person, failure_reason, scan
    FROM public.meet_photos WHERE id = pg_temp.id('b_first')$$,
  $$VALUES ('low_quality', 'auto', NULL::uuid, true, NULL::text, NULL::text, pg_temp.scan())$$,
  'its row says why, that the system did it and when, and keeps the check for safety');
SELECT results_eq(
  $$SELECT a.action, a.before, a.after FROM audit.log a WHERE a.target_id = pg_temp.id('b_first')::text$$,
  $$VALUES ('meet.photo.auto_refuse', '{"status": "processing"}'::jsonb,
            '{"status": "rejected", "review_source": "auto", "scan": "clean", "reason_code": "low_quality"}'::jsonb)$$,
  'so does the audit log');
SELECT results_eq(
  $$SELECT n.user_id::text, n.kind::text, n.title_key, n.body_key, n.params, n.deep_link
    FROM public.notifications n JOIN before b ON n.id > b.notice$$,
  $$VALUES (pg_temp.uid('o'), 'meet_account', 'notification.meet.review.title', 'notification.meet.review.upheld',
            '{"reason_code": "low_quality"}'::jsonb, '/meet/me')$$,
  'its owner is told, in words that every app in use has, and an app that asks learns why');
SELECT is(ARRAY[pg_temp.sees('o', 'b_first'), pg_temp.sees('v', 'b_first')], ARRAY[true, false],
  'they can still look at it, and their match cannot');
SELECT pg_temp.act('o');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT p ->> 'position', p ->> 'status', p ->> 'reason_code', p ->> 'failure_reason'
    FROM jsonb_array_elements(public.meet_get_my_profile() -> 'photos') p
    WHERE p ->> 'id' = pg_temp.id('b_first')::text$$,
  $$VALUES ('1', 'rejected', 'low_quality', NULL::text)$$, 'their photos say why as well');
RESET ROLE;
SELECT is((SELECT status || CASE WHEN discoverable THEN ', shown' ELSE '' END FROM public.meet_profiles WHERE id = pg_temp.id('o')),
  'active, shown', 'a profile with another photo goes on as it was');
SELECT is(pg_temp.report('b_first', pg_temp.blur('VERY_UNLIKELY')) || ' ' || (pg_temp.outcome('b_first') ->> 'is') || ' '
          || (SELECT count(*) FROM public.notifications n JOIN before b ON n.id > b.notice),
  'true rejected 1', 'reported again it is answered as before, and nobody is told twice');
SELECT is(
  (SELECT count(*)::int FROM pg_locks l
   WHERE l.locktype = 'advisory' AND l.pid = pg_backend_pid() AND l.objsubid = 1
     AND ((l.classid::bigint << 32) | l.objid::bigint)
         = hashtextextended('meet_photo_refuse:' || pg_temp.id('o')::text, 0)),
  1, 'its report holds the profile''s turn until it is committed, so another one reported with it is the second');
SELECT is(
  (SELECT count(*)::int FROM pg_locks l
   WHERE l.locktype = 'advisory' AND l.pid = pg_backend_pid() AND l.objsubid = 1
     AND ((l.classid::bigint << 32) | l.objid::bigint)
         = hashtextextended('meet_photo_reuse:'
                            || encode(sha256(convert_to(pg_temp.id('b_first')::text, 'UTF8')), 'hex'), 0)),
  1, 'and the picture''s turn, so two accounts'' copies of one picture reported together find each other');

-- The next one goes to a person, for as long as the profile is there.
SELECT pg_temp.photo('b_second', pg_temp.blur('VERY_LIKELY'));
SELECT is((SELECT status FROM public.meet_photos WHERE id = pg_temp.id('b_first')), 'removed', 'another photo takes the place of the first');
SELECT is(pg_temp.outcome('b_second'),
  '{"is": "pending_review", "case": [{"review": "photo", "first_photo": false, "needs_person": "blurred"}]}'::jsonb,
  'blurred too, it is not sent back again: it waits for a person, and its case says why');
SELECT is(ARRAY[pg_temp.sees('o', 'b_second'), pg_temp.sees('v', 'b_second')], ARRAY[true, false], 'nobody else sees it meanwhile');
SELECT pg_temp.act('m');
SET LOCAL ROLE authenticated;
SELECT is((SELECT q.context -> 'photo_label' FROM public.admin_meet_moderation_queue() q
           WHERE q.subject_id = pg_temp.id('b_second')::text),
  '{"review": "photo", "first_photo": false, "needs_person": "blurred"}'::jsonb, 'the officer''s page is told');
SELECT is(public.admin_meet_decide_case('key-190-decide-second', (SELECT c.id FROM public.moderation_cases c
            WHERE c.subject_id = pg_temp.id('b_second')::text), false, NULL) ->> 'status', 'overturned', 'a person says yes');
RESET ROLE;
SELECT ok(pg_temp.outcome('b_second') ->> 'is' = 'approved' AND pg_temp.sees('v', 'b_second'), 'and then the match sees it');
SELECT pg_temp.photo('b_third', pg_temp.blur('VERY_LIKELY'), 'o', pg_temp.scan(), NULL, 5);
SELECT is(pg_temp.outcome('b_third') #>> '{case,0,needs_person}', 'blurred', 'the one after it goes to a person too');
SELECT is(pg_temp.shown_with(pg_temp.blur('UNLIKELY')), 'approved', 'and a sharp one is shown at once, as ever');
-- Each is one of the day's looks by a person, the same six as with the wish (189).
CREATE FUNCTION pg_temp.looks(p_who text)
RETURNS integer
LANGUAGE sql AS $fn$
  SELECT coalesce(sum(c.hits), 0)::integer FROM private.rate_limit_counters c
  WHERE c.subject = pg_temp.uid(p_who)::uuid AND c.action = 'meet_ask_person';
$fn$;
SELECT is(pg_temp.looks('o'), 2, 'those two took two of the day''s six looks by a person');
SELECT is((SELECT array_agg(pg_temp.shown_with(pg_temp.blur('VERY_LIKELY')) ORDER BY n) FROM generate_series(1, 4) n),
  array_fill('pending_review'::text, ARRAY[4]), 'four more take the rest');
SELECT pg_temp.photo('b_over', pg_temp.blur('VERY_LIKELY'));
SELECT is(pg_temp.outcome('b_over'), '{"is": "rejected", "case": null}'::jsonb,
  'with none left the next is sent back as the first was, with no work for anybody');
SELECT is(
  (SELECT count(*)::int FROM public.notifications n JOIN before b ON n.id > b.notice
   WHERE n.user_id = pg_temp.uid('o')::uuid AND n.params = '{"reason_code": "low_quality"}'),
  2, 'and its owner is told again');
INSERT INTO storage.objects (bucket_id, name)
SELECT 'meet-inbox', pg_temp.uid('o') || '/' || md5(x)::uuid || '.jpg' FROM unnest(ARRAY['wish', 'wish small']) x;
SELECT pg_temp.act('o');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.meet_submit_photo('key-190-photo-wish', pg_temp.uid('o') || '/' || md5('wish')::uuid || '.jpg',
      pg_temp.uid('o') || '/' || md5('wish small')::uuid || '.jpg', 2, true)$$,
  'P0001', 'ERR_MEET_DAILY_LIMIT', 'a wish has none left either');
RESET ROLE;
UPDATE private.rate_limit_counters SET window_start = window_start - interval '1 day'
WHERE subject = pg_temp.uid('o')::uuid AND action = 'meet_ask_person';
SELECT pg_temp.photo('b_next_day', pg_temp.blur('VERY_LIKELY'));
SELECT is(pg_temp.outcome('b_next_day') #>> '{case,0,needs_person}', 'blurred', 'the next day a person looks again');
-- Only the system's own answer is the first time, not a person's with the same reason.
SELECT pg_temp.photo('v_dull', pg_temp.blur('UNLIKELY'), 'v', pg_temp.scan(), 'asked', 1);
SELECT pg_temp.act('m');
SET LOCAL ROLE authenticated;
SELECT public.admin_meet_decide_photo('key-190-decide-v-dull', pg_temp.id('v_dull'), false, 'low_quality');
RESET ROLE;
SELECT pg_temp.photo('v_first', pg_temp.blur('VERY_LIKELY'), 'v', pg_temp.scan(), NULL, 2);
SELECT results_eq(
  $$SELECT i.name, ph.status, ph.reason_code, ph.review_source
    FROM ids i JOIN public.meet_photos ph ON ph.id = i.id WHERE i.name IN ('v_dull', 'v_first') ORDER BY i.name$$,
  $$VALUES ('v_dull', 'rejected', 'low_quality', 'person'), ('v_first', 'rejected', 'low_quality', 'auto')$$,
  'a photo that a person sent back is not the system''s first answer');
SELECT pg_temp.act('m');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT i.name, p ->> 'status', p ->> 'reason_code', p ->> 'review_source', p ->> 'decided_by'
    FROM unnest(ARRAY['o', 'v']) w (who)
    CROSS JOIN LATERAL jsonb_array_elements(
      public.admin_meet_user_summary(pg_temp.uid(w.who)::uuid) -> 'refused_photos') p
    JOIN ids i ON i.id = (p ->> 'photo_id')::uuid
    WHERE i.name IN ('b_first', 'v_dull', 'v_first') ORDER BY i.name$$,
  $$VALUES ('b_first', 'removed', 'low_quality', 'auto', NULL::text),
           ('v_dull', 'rejected', 'low_quality', 'person', pg_temp.uid('m')),
           ('v_first', 'rejected', 'low_quality', 'auto', NULL)$$,
  'staff read which of them the system sent back, also when another photo has taken its place');
RESET ROLE;

-- A new member whose only photo comes back is not stuck.
CREATE FUNCTION pg_temp.state_of(p_who text)
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_state jsonb;
BEGIN
  PERFORM pg_temp.act(p_who);
  SET LOCAL ROLE authenticated;
  v_state := public.meet_get_state() -> 'profile';
  RESET ROLE;
  RETURN (v_state ->> 'status') || CASE WHEN (v_state ->> 'discoverable')::boolean THEN ', shown' ELSE ', not shown' END;
END $fn$;
SELECT pg_temp.photo('n_first', pg_temp.blur('VERY_LIKELY'), 'n', pg_temp.scan(), NULL, 0);
SELECT is(ARRAY[pg_temp.outcome('n_first') ->> 'is', pg_temp.state_of('n')], ARRAY['rejected', 'draft, not shown'],
  'another profile has its own first time, and with no other photo it is at the photo step again');
INSERT INTO storage.objects (bucket_id, name)
SELECT 'meet-inbox', pg_temp.uid('n') || '/' || md5(x)::uuid || '.jpg' FROM unnest(ARRAY['next', 'next small']) x;
SELECT pg_temp.act('n');
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'n_next', (public.meet_submit_photo('key-190-photo-next', pg_temp.uid('n') || '/' || md5('next')::uuid || '.jpg',
  pg_temp.uid('n') || '/' || md5('next small')::uuid || '.jpg', 0) ->> 'photo_id')::uuid;
RESET ROLE;
SELECT is(pg_temp.report('n_next', pg_temp.blur('VERY_LIKELY')), 'true', 'they can send another, with the app they have');
SELECT is(ARRAY[pg_temp.outcome('n_next') #>> '{case,0,needs_person}', pg_temp.outcome('n_next') #>> '{case,0,first_photo}',
                pg_temp.state_of('n')],
  ARRAY['blurred', 'true', 'pending_review, not shown'], 'blurred again it waits for a person, as the first photo of a profile');

-- Where a person looks at every photo, and in a country where it is off.
UPDATE public.remote_config SET value = 'false' WHERE key = 'meet.photos.auto_approve' AND country_code = 'NG';
SELECT pg_temp.photo('t_first', pg_temp.blur('VERY_LIKELY'), 't', pg_temp.scan(), NULL, 0),
       pg_temp.photo('t_second', pg_temp.blur('VERY_LIKELY'), 't', pg_temp.scan(), NULL, 1),
       pg_temp.photo('t_sharp', pg_temp.blur('UNLIKELY'), 't', pg_temp.scan(), NULL, 2);
SELECT is((SELECT array_agg(pg_temp.outcome(x) ->> 'is') FROM unnest(ARRAY['t_first', 't_second', 't_sharp']) x),
  ARRAY['rejected', 'pending_review', 'pending_review'], 'where a person looks at every photo, the first clearly blurred one is spared them');
UPDATE public.remote_config SET value = 'true' WHERE key = 'meet.photos.auto_approve' AND country_code = 'NG';
SELECT private.meet_auto_approve_backlog();
SELECT is((SELECT array_agg(pg_temp.outcome(x) ->> 'is') FROM unnest(ARRAY['t_first', 't_second', 't_sharp', 'n_next']) x),
  ARRAY['rejected', 'pending_review', 'approved', 'pending_review'], 'approving what waits spares nobody the one that needs a person');
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('meet.photos.quality_checks', 'RW', '{"count_light": true, "ask_blur": true, "refuse_blur": false}', false);
SELECT pg_temp.photo('r_blurred', pg_temp.blur('VERY_LIKELY'), 'r');
SELECT is(pg_temp.outcome('r_blurred') ->> 'is', 'approved', 'a country can leave it off');

-- The worker that was running before this: it says nothing of a check, and nothing was measured.
DELETE FROM private.meet_photo_quality_counts;
SELECT pg_temp.photo('old_worker', NULL, 'o', NULL);
SELECT is(ARRAY[pg_temp.outcome('old_worker') #>> '{case,0,scan}', pg_temp.counted()], ARRAY['unavailable', NULL],
  'an older worker''s photo waits as it did, and is not counted');

-- ---------------------------------------------------------------------------
-- Nothing a member can read says what was measured, or that Google was asked.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('o');
SET LOCAL ROLE authenticated;
CREATE TEMP TABLE told ON COMMIT DROP AS SELECT public.meet_get_my_profile() - 'catalogue' AS said
  UNION ALL SELECT (SELECT jsonb_agg(to_jsonb(r)) FROM public.meet_status_ring() r)
  UNION ALL SELECT public.meet_get_state();
SELECT throws_ok('SELECT needs_person FROM public.meet_photos', '42501', NULL, 'a member cannot read why their photo waits');
RESET ROLE;
INSERT INTO told SELECT private.meet_collect_personal_data(pg_temp.uid('o')::uuid);
INSERT INTO told SELECT to_jsonb(n) FROM public.notifications n JOIN before b ON n.id > b.notice;
SELECT is((SELECT array_agg(DISTINCT m.found[1]) FROM told
           CROSS JOIN LATERAL regexp_matches(told.said::text,
             '(blurred|"blur"|needs_person|would_ask|not_measured|likely|"light"|"white"|"quality"|"scan")', 'gi') m (found)),
  NULL, 'and none of what they are told names it');
SELECT is(
  (SELECT array_agg(DISTINCT coalesce(ph.needs_person, 'nobody') || ' ' || (p ->> 'asked_for_a_person')
                    ORDER BY coalesce(ph.needs_person, 'nobody') || ' ' || (p ->> 'asked_for_a_person'))
   FROM jsonb_array_elements(private.meet_collect_personal_data(pg_temp.uid('o')::uuid) -> 'photos') p
   JOIN public.meet_photos ph ON ph.id::text = p ->> 'id'),
  ARRAY['asked true', 'blurred false', 'nobody false'],
  'the copy of their data says where they asked for a person, and nothing of a photo that was taken for blurred');

SELECT * FROM finish();
ROLLBACK;
