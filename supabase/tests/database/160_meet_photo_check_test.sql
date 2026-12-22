-- Meet photos are checked by Google before anybody sees them (20261222140000, ADR-0065).
--
-- What has to hold: a photo Google found nothing in appears at once with no person involved, and
-- its audit row keeps the answer; one with a watched category at its limit or above waits for a
-- person, whichever of its two pictures it was found in, and so does one that was not checked, one
-- whose answer cannot be read, one with a category at UNKNOWN, and one reported by the worker that
-- was running before this; nobody but its owner and staff sees it meanwhile; no setting, however
-- wrong, lets a photo through; a later, cleaner report changes nothing; photo statuses follow the
-- same rules and a held caption still waits; where a person looks at every photo the case reads as
-- it did; the case says what was found or why nothing was, staff meet flagged photos before
-- unchecked ones and child safety before both; switching automatic approval on approves only what
-- Google found clean; and the person whose photo waits reads "in review" and nothing about why.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(89);

INSERT INTO auth.users (id, phone) VALUES
  ('b4611111-1111-4111-8111-464646464646', '2348000014601'),   -- O: posts photos
  ('b4622222-2222-4222-8222-464646464646', '2348000014602'),   -- V: O's match, looks at them
  ('b4633333-3333-4333-8333-464646464646', '2348000014603'),   -- N: new, no photo yet
  ('b4644444-4444-4444-8444-464646464646', '2348000014604'),   -- B: photos that were waiting
  ('b4688888-8888-4888-8888-464646464646', '2348000014608');   -- M: a Meet moderator
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b46%-464646464646';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('b4688888-8888-4888-8888-464646464646', ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG']);
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.statuses') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b46%-464646464646';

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

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated, service_role;
CREATE FUNCTION pg_temp.id(p_name text)
RETURNS uuid
LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;

CREATE FUNCTION pg_temp.member(p_user uuid, p_name text, p_first_photo boolean DEFAULT true)
RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', '1994-04-04', 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash, area_point,
                                    area_set_at, area_city_code, last_active_on)
  VALUES (p_user, 'NG', p_name, v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day', 'lagos', private.meet_local_today(p_user))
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
  RETURN v_profile;
END $fn$;

-- What Google says of one picture. `spoof` and `medical` are always at their highest here: nobody
-- watches them, and no answer below may depend on them.
CREATE FUNCTION pg_temp.levels(p_adult text DEFAULT 'VERY_UNLIKELY',
                               p_violence text DEFAULT 'VERY_UNLIKELY',
                               p_racy text DEFAULT 'UNLIKELY')
RETURNS jsonb
LANGUAGE sql AS $fn$
  SELECT jsonb_build_object('adult', p_adult, 'spoof', 'VERY_LIKELY', 'medical', 'VERY_LIKELY',
                            'violence', p_violence, 'racy', p_racy);
$fn$;
-- What the worker reports: the photo's answer and its thumbnail's, the same unless said otherwise.
CREATE FUNCTION pg_temp.scan(p_main jsonb DEFAULT pg_temp.levels(), p_thumb jsonb DEFAULT NULL)
RETURNS jsonb
LANGUAGE sql AS $fn$
  SELECT jsonb_build_object('main', p_main, 'thumb', coalesce(p_thumb, p_main));
$fn$;
CREATE FUNCTION pg_temp.one(p_category text, p_level text)
RETURNS jsonb
LANGUAGE sql AS $fn$
  SELECT pg_temp.levels() || jsonb_build_object(p_category, p_level);
$fn$;

-- The level from which each category is held for a Nigerian profile, "adult/violence/racy", after
-- the global setting has become p_setting.
CREATE FUNCTION pg_temp.limits(p_setting jsonb)
RETURNS text
LANGUAGE plpgsql AS $fn$
BEGIN
  UPDATE public.remote_config SET value = p_setting
  WHERE key = 'meet.photos.scan_hold' AND country_code IS NULL;
  RETURN (
    SELECT string_agg(coalesce((
             SELECT l.level
             FROM unnest(ARRAY['VERY_UNLIKELY', 'UNLIKELY', 'POSSIBLE', 'LIKELY', 'VERY_LIKELY'])
                    WITH ORDINALITY l (level, n)
             WHERE private.meet_photo_scan_verdict(
                     pg_temp.scan(jsonb_build_object('adult', 'VERY_UNLIKELY',
                                                     'violence', 'VERY_UNLIKELY',
                                                     'racy', 'VERY_UNLIKELY')
                                  || jsonb_build_object(c.category, l.level)), 'NG')
                   -> 'found' ? c.category
             ORDER BY l.n LIMIT 1), 'never'), '/' ORDER BY c.n)
    FROM unnest(ARRAY['adult', 'violence', 'racy']) WITH ORDINALITY c (category, n));
END $fn$;

-- One photo, from "with the worker" to what the worker reports about it.
CREATE FUNCTION pg_temp.photo(p_name text, p_position integer, p_scan jsonb, p_owner text DEFAULT 'o')
RETURNS jsonb
LANGUAGE plpgsql AS $fn$
DECLARE
  v_id      uuid := gen_random_uuid();
  v_profile uuid := pg_temp.id(p_owner);
BEGIN
  INSERT INTO ids VALUES (p_name, v_id);
  INSERT INTO public.meet_photos (id, profile_id, position, status)
  VALUES (v_id, v_profile, p_position, 'processing');
  RETURN public.gateway_meet_media_ingested('photo', v_id, v_profile || '/p/' || v_id || '.jpg',
    v_profile || '/pt/' || v_id || '.jpg', encode(sha256(convert_to(v_id::text, 'UTF8')), 'hex'),
    1080, 1350, 'image/jpeg', p_scan);
END $fn$;
CREATE FUNCTION pg_temp.status(p_name text, p_scan jsonb, p_caption jsonb DEFAULT NULL,
                               p_owner text DEFAULT 'o')
RETURNS jsonb
LANGUAGE plpgsql AS $fn$
DECLARE
  v_id      uuid := gen_random_uuid();
  v_profile uuid := pg_temp.id(p_owner);
BEGIN
  INSERT INTO ids VALUES (p_name, v_id);
  INSERT INTO public.meet_statuses (id, profile_id, kind, state, expires_at, caption_labels)
  VALUES (v_id, v_profile, 'photo', 'processing', now() + interval '24 hours', p_caption);
  RETURN public.gateway_meet_media_ingested('status', v_id, v_profile || '/s/' || v_id || '.jpg',
    v_profile || '/s/' || md5(v_id::text || ':thumb')::uuid || '.jpg',
    encode(sha256(convert_to(v_id::text, 'UTF8')), 'hex'), 1080, 1920, 'image/jpeg', p_scan);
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
CREATE FUNCTION pg_temp.sees(p_user text, p_name text)
RETURNS text
LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_user);
  RETURN (
    SELECT private.meet_media_visible_to(x.media_path, p_user::uuid)::text || '/'
           || private.meet_media_visible_to(x.thumb_path, p_user::uuid)::text
    FROM (SELECT ph.id, ph.media_path, ph.thumb_path FROM public.meet_photos ph
          UNION ALL
          SELECT s.id, s.media_path, s.thumb_path FROM public.meet_statuses s) x
    WHERE x.id = pg_temp.id(p_name));
END $fn$;

INSERT INTO ids VALUES
  ('o', pg_temp.member('b4611111-1111-4111-8111-464646464646', 'Ojo')),
  ('v', pg_temp.member('b4622222-2222-4222-8222-464646464646', 'Vera')),
  ('n', pg_temp.member('b4633333-3333-4333-8333-464646464646', 'Nneka', false)),
  ('b', pg_temp.member('b4644444-4444-4444-8444-464646464646', 'Bisi'));
INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
VALUES (least(pg_temp.id('o'), pg_temp.id('v')), greatest(pg_temp.id('o'), pg_temp.id('v')),
        'mutual_like', now() + interval '24 hours');

-- ---------------------------------------------------------------------------
-- The setting, and what an answer means.
-- ---------------------------------------------------------------------------
SELECT results_eq(
  $$SELECT country_code::text, value, client_visible FROM public.remote_config
    WHERE key = 'meet.photos.scan_hold'$$,
  $$VALUES (NULL::text,
            '{"adult": "POSSIBLE", "violence": "LIKELY", "racy": "VERY_LIKELY"}'::jsonb, false)$$,
  'one setting for every country, which no app is told');
SELECT results_eq(
  $$SELECT c.category,
           array_agg(private.meet_photo_scan_verdict(pg_temp.scan(pg_temp.one(c.category, l.level)),
                                                     'NG') ->> 'scan' ORDER BY l.n)
    FROM unnest(ARRAY['adult', 'violence', 'racy']) WITH ORDINALITY c (category, n)
    CROSS JOIN unnest(ARRAY['VERY_UNLIKELY', 'UNLIKELY', 'POSSIBLE', 'LIKELY', 'VERY_LIKELY',
                            'UNKNOWN']) WITH ORDINALITY l (level, n)
    GROUP BY c.category, c.n ORDER BY c.n$$,
  $$VALUES
    ('adult',    ARRAY['clean', 'clean', 'flagged', 'flagged', 'flagged', 'unavailable']),
    ('violence', ARRAY['clean', 'clean', 'clean', 'flagged', 'flagged', 'unavailable']),
    ('racy',     ARRAY['clean', 'clean', 'clean', 'clean', 'flagged', 'unavailable'])$$,
  'each category is held from its own level up, and UNKNOWN is never clean');
SELECT is(private.meet_photo_scan_verdict(pg_temp.scan(), 'NG'), '{"scan": "clean"}'::jsonb,
  'spoof and medical are not watched, however sure Google is');
SELECT is(
  private.meet_photo_scan_verdict(
    pg_temp.scan(pg_temp.levels('LIKELY', 'VERY_LIKELY', 'VERY_LIKELY'), pg_temp.one('adult', 'POSSIBLE')),
    'NG'),
  '{"scan": "flagged", "found": ["adult", "violence", "racy"]}'::jsonb,
  'everything found is named once, in a fixed order, from both pictures');
SELECT is(
  private.meet_photo_scan_verdict(pg_temp.scan(pg_temp.levels(), pg_temp.one('racy', 'VERY_LIKELY')), 'NG'),
  '{"scan": "flagged", "found": ["racy"], "thumb_only": true}'::jsonb,
  'a thumbnail that is not the photo it stands for is held, and staff are told to look at it');
SELECT is(
  private.meet_photo_scan_verdict(pg_temp.scan(pg_temp.levels('UNKNOWN', 'LIKELY')), 'NG'),
  '{"scan": "flagged", "found": ["violence"]}'::jsonb,
  'what was found counts even when another category came back UNKNOWN');
SELECT is(
  (SELECT array_agg(private.meet_photo_scan_verdict(x.answer, 'NG') ORDER BY x.n)
   FROM (VALUES
     (1, '{}'::jsonb),
     (2, pg_temp.scan() - 'thumb'),
     (3, pg_temp.scan() - 'main'),
     (4, pg_temp.scan(pg_temp.levels() - 'racy')),
     (5, pg_temp.scan(pg_temp.levels(), pg_temp.levels() - 'adult')),
     (6, pg_temp.scan(pg_temp.one('adult', 'MAYBE'))),
     (7, pg_temp.scan(pg_temp.one('adult', 'very_unlikely'))),
     (8, pg_temp.scan(pg_temp.levels() || '{"adult": null}')),
     (9, pg_temp.scan(pg_temp.levels() || '{"violence": 1}')),
     (10, pg_temp.scan(jsonb_build_array(pg_temp.levels()))),
     (11, pg_temp.scan('"VERY_UNLIKELY"')),
     (12, jsonb_build_array(pg_temp.scan())),
     (13, 'null'::jsonb), (14, 'true'::jsonb), (15, '"clean"'::jsonb),
     (16, '{"scan": "clean"}'::jsonb)) x (n, answer)),
  array_fill('{"scan": "unavailable", "reason": "bad_answer"}'::jsonb, ARRAY[16]),
  'an answer that is not whole, or not understood, is never clean');
SELECT is(
  (SELECT array_agg(private.meet_photo_scan_verdict(jsonb_build_object('reason', x.reason), 'NG')
                      ->> 'reason' ORDER BY x.n)
   FROM unnest(ARRAY['not_configured', 'refused', 'unavailable', 'bad_answer', 'clean'])
          WITH ORDINALITY x (reason, n)),
  ARRAY['not_configured', 'refused', 'unavailable', 'bad_answer', 'bad_answer'],
  'the worker''s four reasons are kept, and no other word is passed on');
SELECT is(private.meet_photo_scan_verdict(NULL, 'NG'), '{"scan": "unavailable"}'::jsonb,
  'no report about the check at all is "not checked"');
-- Google could rate one of the two pictures.
SELECT is(
  ARRAY[private.meet_photo_scan_verdict(
          jsonb_build_object('main', pg_temp.one('adult', 'VERY_LIKELY'), 'reason', 'refused'), 'NG'),
        private.meet_photo_scan_verdict(
          jsonb_build_object('thumb', pg_temp.one('adult', 'VERY_LIKELY'), 'reason', 'unavailable'), 'NG')],
  ARRAY['{"scan": "flagged", "found": ["adult"], "reason": "refused"}',
        '{"scan": "flagged", "found": ["adult"], "thumb_only": true, "reason": "unavailable"}']::jsonb[],
  'what it found in one picture counts, and the reason says that the other was not checked');
SELECT is(
  ARRAY[private.meet_photo_scan_verdict(jsonb_build_object('main', pg_temp.levels(), 'reason', 'refused'), 'NG'),
        private.meet_photo_scan_verdict(jsonb_build_object('thumb', pg_temp.levels(), 'reason', 'refused'), 'NG'),
        private.meet_photo_scan_verdict(pg_temp.scan() || '{"reason": "refused"}', 'NG')],
  array_fill('{"scan": "unavailable", "reason": "refused"}'::jsonb, ARRAY[3]),
  'one clean picture does not make the photo clean, nor do two with a reason beside them');

-- No setting lets a photo through.
SELECT is(
  (SELECT array_agg(DISTINCT pg_temp.limits(x.setting))
   FROM unnest(ARRAY['{}', 'null', '[]', '["adult"]', '5', 'true', '"VERY_LIKELY"',
                     '{"adult": "NEVER", "violence": "OFF", "racy": "UNKNOWN"}',
                     '{"adult": null, "violence": 6, "racy": ["VERY_LIKELY"]}',
                     '{"adult": "very_likely", "violence": "", "racy": {"from": "LIKELY"}}']::jsonb[]) x (setting)),
  ARRAY['POSSIBLE/LIKELY/VERY_LIKELY'],
  'a setting that cannot be read falls back to the default limits, never to "let through"');
SELECT is(pg_temp.limits('{"racy": "POSSIBLE"}'), 'POSSIBLE/LIKELY/POSSIBLE',
  'a category the setting names moves, and one it leaves out keeps its default');
SELECT is(pg_temp.limits('{"adult": "VERY_LIKELY", "violence": "VERY_LIKELY", "racy": "UNLIKELY"}'),
  'VERY_LIKELY/VERY_LIKELY/UNLIKELY', 'and each can be made looser or stricter');
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('meet.photos.scan_hold', 'NG', '{"adult": "UNLIKELY"}', false);
SELECT is(pg_temp.limits('{"adult": "VERY_LIKELY"}'), 'UNLIKELY/LIKELY/VERY_LIKELY',
  'a country''s own row comes before the global one');
SELECT is(private.meet_photo_scan_verdict(pg_temp.scan(pg_temp.one('adult', 'LIKELY')), 'RW') ->> 'scan',
  'clean', 'and only for that country');
DELETE FROM public.remote_config WHERE key = 'meet.photos.scan_hold';
SELECT is(pg_temp.limits('{}'), 'POSSIBLE/LIKELY/VERY_LIKELY',
  'with no row at all the default limits hold');
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('meet.photos.scan_hold', NULL,
        '{"adult": "POSSIBLE", "violence": "LIKELY", "racy": "VERY_LIKELY"}', false);

-- ---------------------------------------------------------------------------
-- A profile photo, where automatic approval is on (Nigeria).
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE before AS SELECT count(*)::int AS told FROM public.notifications
WHERE user_id = 'b4611111-1111-4111-8111-464646464646';

SELECT is(pg_temp.photo('clean', 1, pg_temp.scan(pg_temp.levels('UNLIKELY', 'POSSIBLE', 'LIKELY'))),
  '{"accepted": true}'::jsonb, 'the worker reports a photo with every category just below its limit');
SELECT is(pg_temp.outcome('clean'), '{"is": "approved", "case": null}'::jsonb,
  'it is approved at once, with no case');
SELECT is((SELECT review_source || ':' || (reviewed_by IS NULL)::text FROM public.meet_photos
           WHERE id = pg_temp.id('clean')), 'auto:true', 'by the system, with no person involved');
SELECT is((SELECT array_agg(a.after) FROM audit.log a
           WHERE a.action = 'meet.photo.auto_approve' AND a.target_id = pg_temp.id('clean')::text),
  ARRAY[jsonb_build_object('status', 'approved', 'review_source', 'auto', 'scan',
                           pg_temp.scan(pg_temp.levels('UNLIKELY', 'POSSIBLE', 'LIKELY')))],
  'and one audit row keeps what Google answered');
SELECT is(pg_temp.sees('b4622222-2222-4222-8222-464646464646', 'clean'), 'true/true',
  'another member sees it straight away');
SELECT is(
  (SELECT count(*)::int FROM pg_locks l
   JOIN public.meet_photos ph ON ph.id = pg_temp.id('clean')
   WHERE l.locktype = 'advisory' AND l.pid = pg_backend_pid() AND l.objsubid = 1
     AND ((l.classid::bigint << 32) | l.objid::bigint)
         = hashtextextended('meet_photo_reuse:' || encode(ph.sha256, 'hex'), 0)),
  1, 'its report holds the picture until it is committed, so a copy reported with it finds it');

SELECT is(pg_temp.photo('flagged', 2, pg_temp.scan(pg_temp.levels('POSSIBLE', 'VERY_UNLIKELY', 'VERY_LIKELY'))),
  '{"accepted": true}'::jsonb, 'the worker reports a photo Google found something in');
SELECT is(pg_temp.outcome('flagged'),
  '{"is": "pending_review",
    "case": [{"review": "photo", "first_photo": false, "scan": "flagged", "found": ["adult", "racy"]}]}'::jsonb,
  'it waits for a person, and its case says what was found');
SELECT is((SELECT scan FROM public.meet_photos WHERE id = pg_temp.id('flagged')),
  pg_temp.scan(pg_temp.levels('POSSIBLE', 'VERY_UNLIKELY', 'VERY_LIKELY')),
  'the raw answer stays on its row');
SELECT is((SELECT count(*)::int FROM audit.log
           WHERE action = 'meet.photo.auto_approve' AND target_id = pg_temp.id('flagged')::text), 0,
  'and nothing says the system approved it');
SELECT is(ARRAY[pg_temp.sees('b4611111-1111-4111-8111-464646464646', 'flagged'),
                pg_temp.sees('b4688888-8888-4888-8888-464646464646', 'flagged'),
                pg_temp.sees('b4622222-2222-4222-8222-464646464646', 'flagged')],
  ARRAY['true/true', 'true/true', 'false/false'],
  'its owner and a moderator see it; their match sees neither the photo nor the thumbnail');
SELECT is(public.gateway_meet_media_ingested('photo', pg_temp.id('flagged'),
            pg_temp.id('o') || '/p/' || pg_temp.id('flagged') || '.jpg',
            pg_temp.id('o') || '/pt/' || pg_temp.id('flagged') || '.jpg',
            encode(sha256(convert_to(pg_temp.id('flagged')::text, 'UTF8')), 'hex'), 1080, 1350,
            'image/jpeg', pg_temp.scan()),
  '{"accepted": true}'::jsonb, 'the same photo reported again, clean this time, is answered as before');
SELECT ok(pg_temp.outcome('flagged') ->> 'is' = 'pending_review'
          AND (SELECT scan -> 'main' ->> 'adult' = 'POSSIBLE' FROM public.meet_photos
               WHERE id = pg_temp.id('flagged')),
  'and still waits: only the first answer counts');

SELECT pg_temp.photo('thumb', 3, pg_temp.scan(pg_temp.levels(), pg_temp.one('adult', 'VERY_LIKELY')));
SELECT is(pg_temp.outcome('thumb'),
  '{"is": "pending_review",
    "case": [{"review": "photo", "first_photo": false, "scan": "flagged", "found": ["adult"],
              "thumb_only": true}]}'::jsonb,
  'a photo whose thumbnail alone was flagged waits too, and its case says where to look');
SELECT pg_temp.photo('unknown', 4, pg_temp.scan(pg_temp.one('racy', 'UNKNOWN')));
SELECT is(pg_temp.outcome('unknown'),
  '{"is": "pending_review",
    "case": [{"review": "photo", "first_photo": false, "scan": "unavailable", "reason": "bad_answer"}]}'::jsonb,
  'a category Google could not judge waits for a person');

UPDATE public.meet_photos SET status = 'removed' WHERE id = pg_temp.id('unknown');
SELECT pg_temp.photo('half', 4, jsonb_build_object('main', pg_temp.levels(), 'reason', 'refused'));
SELECT is(pg_temp.outcome('half'),
  '{"is": "pending_review",
    "case": [{"review": "photo", "first_photo": false, "scan": "unavailable", "reason": "refused"}]}'::jsonb,
  'a photo whose thumbnail Google could not rate waits, however clean the photo itself is');

UPDATE public.meet_photos SET status = 'removed'
WHERE id IN (pg_temp.id('thumb'), pg_temp.id('half'));
SELECT is(
  (SELECT array_agg(x.accepted ->> 'accepted') FROM (
     SELECT pg_temp.photo('not_configured', 3, '{"reason": "not_configured"}') AS accepted
     UNION ALL SELECT pg_temp.photo('refused', 4, '{"reason": "refused"}')
     UNION ALL SELECT pg_temp.photo('unavailable', 5, '{"reason": "unavailable"}')) x),
  ARRAY['true', 'true', 'true'], 'the worker reports three photos it could not have checked');
SELECT is(
  (SELECT array_agg(pg_temp.outcome(x.name) ORDER BY x.n)
   FROM unnest(ARRAY['not_configured', 'refused', 'unavailable']) WITH ORDINALITY x (name, n)),
  (SELECT array_agg(jsonb_build_object('is', 'pending_review', 'case', jsonb_build_array(
            jsonb_build_object('review', 'photo', 'first_photo', false, 'scan', 'unavailable',
                               'reason', x.name))) ORDER BY x.n)
   FROM unnest(ARRAY['not_configured', 'refused', 'unavailable']) WITH ORDINALITY x (name, n)),
  'each waits for a person, and its case says why it was not checked');
SELECT is(pg_temp.sees('b4622222-2222-4222-8222-464646464646', 'unavailable'), 'false/false',
  'and nobody else sees one meanwhile');

UPDATE public.meet_photos SET status = 'removed'
WHERE id IN (pg_temp.id('not_configured'), pg_temp.id('refused'), pg_temp.id('unavailable'));
SELECT is(pg_temp.photo('strange', 3, '["VERY_UNLIKELY"]'), '{"accepted": true}'::jsonb,
  'a report that is not an object is taken, not refused: a refusal would leave the photo stuck');
SELECT is(pg_temp.outcome('strange')
          || jsonb_build_object('kept', (SELECT scan FROM public.meet_photos WHERE id = pg_temp.id('strange'))),
  '{"is": "pending_review", "kept": {"reason": "bad_answer"},
    "case": [{"review": "photo", "first_photo": false, "scan": "unavailable", "reason": "bad_answer"}]}'::jsonb,
  'and the photo waits for a person');

INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('meet.photos.scan_hold', 'NG', '{"racy": "POSSIBLE"}', false);
SELECT pg_temp.photo('stricter', 4, pg_temp.scan(pg_temp.one('racy', 'POSSIBLE')));
SELECT is(pg_temp.outcome('stricter') #> '{case,0,found}', '["racy"]'::jsonb,
  'a photo is measured by its own country''s limits');
DELETE FROM public.remote_config WHERE key = 'meet.photos.scan_hold' AND country_code = 'NG';

-- A first photo: clean, the new profile goes live by itself; held, it waits like any other.
SELECT pg_temp.photo('first', 0, pg_temp.scan(pg_temp.one('violence', 'LIKELY')), 'n');
SELECT is(pg_temp.outcome('first') #> '{case,0}',
  '{"review": "photo", "first_photo": true, "scan": "flagged", "found": ["violence"]}'::jsonb,
  'a new member''s first photo says it is the first');
SELECT is((SELECT status FROM public.meet_profiles WHERE id = pg_temp.id('n')), 'pending_review',
  'and their profile is not live while it waits');
UPDATE public.meet_photos SET status = 'removed' WHERE id = pg_temp.id('first');
SELECT pg_temp.photo('first_clean', 0, pg_temp.scan(), 'n');
SELECT is((SELECT status FROM public.meet_profiles WHERE id = pg_temp.id('n')), 'active',
  'a clean one puts the profile live at once');

-- ---------------------------------------------------------------------------
-- During a deploy: the worker that was running before knows nothing of the check, and PostgREST
-- finds one function whichever way it is called.
-- ---------------------------------------------------------------------------
SELECT is((SELECT array_agg(n.nspname || '.' || p.proname || ':' || p.pronargs || ':' || p.pronargdefaults
                            ORDER BY n.nspname)
           FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE p.proname IN ('gateway_meet_media_ingested', 'meet_media_ingested')),
  ARRAY['private.meet_media_ingested:9:1', 'public.gateway_meet_media_ingested:9:1'],
  'the eight-argument functions are gone and the new ones take their calls');
INSERT INTO ids VALUES ('old_worker', gen_random_uuid()), ('new_worker', gen_random_uuid());
INSERT INTO public.meet_photos (id, profile_id, position, status)
VALUES (pg_temp.id('old_worker'), pg_temp.id('n'), 1, 'processing'),
       (pg_temp.id('new_worker'), pg_temp.id('n'), 2, 'processing');
SET LOCAL ROLE service_role;
SELECT is(public.gateway_meet_media_ingested(
            p_kind => 'photo', p_id => pg_temp.id('old_worker'),
            p_media_path => pg_temp.id('n') || '/p/' || pg_temp.id('old_worker') || '.jpg',
            p_thumb_path => pg_temp.id('n') || '/pt/' || pg_temp.id('old_worker') || '.jpg',
            p_sha256 => repeat('c', 64), p_width => 1080, p_height => 1350, p_mime => 'image/jpeg'),
  '{"accepted": true}'::jsonb, 'the old worker''s eight arguments are still taken');
SELECT is(public.gateway_meet_media_ingested(
            p_kind => 'photo', p_id => pg_temp.id('new_worker'),
            p_media_path => pg_temp.id('n') || '/p/' || pg_temp.id('new_worker') || '.jpg',
            p_thumb_path => pg_temp.id('n') || '/pt/' || pg_temp.id('new_worker') || '.jpg',
            p_sha256 => repeat('d', 64), p_width => 1080, p_height => 1350, p_mime => 'image/jpeg',
            p_scan => pg_temp.scan()),
  '{"accepted": true}'::jsonb, 'and so are the new worker''s nine');
RESET ROLE;
SELECT is(pg_temp.outcome('old_worker'),
  '{"is": "pending_review", "case": [{"review": "photo", "first_photo": false, "scan": "unavailable"}]}'::jsonb,
  'a photo the old worker sends waits for a person: nothing looked at it');
SELECT is(pg_temp.outcome('new_worker') ->> 'is', 'approved', 'one the new worker had checked does not');

-- ---------------------------------------------------------------------------
-- Photo statuses.
-- ---------------------------------------------------------------------------
SELECT pg_temp.status('s_clean', pg_temp.scan());
SELECT is(pg_temp.outcome('s_clean'), '{"is": "live", "case": null}'::jsonb,
  'a clean photo status is live at once');
SELECT is((SELECT a.after -> 'scan' FROM audit.log a WHERE a.action = 'meet.status.auto_approve'
             AND a.target_id = pg_temp.id('s_clean')::text), pg_temp.scan(),
  'its audit row keeps the answer too');
SELECT pg_temp.status('s_flagged', pg_temp.scan(pg_temp.one('violence', 'VERY_LIKELY')));
SELECT is(pg_temp.outcome('s_flagged'),
  '{"is": "pending_review", "case": [{"review": "photo", "scan": "flagged", "found": ["violence"]}]}'::jsonb,
  'a flagged one waits, and its case says what was found');
SELECT is((SELECT array_agg(s.scan ORDER BY i.name) FROM ids i JOIN public.meet_statuses s ON s.id = i.id
           WHERE i.name IN ('s_clean', 's_flagged')),
  ARRAY[pg_temp.scan(), pg_temp.scan(pg_temp.one('violence', 'VERY_LIKELY'))],
  'the answer is kept on the status, as it is on a photo');
SELECT is(pg_temp.sees('b4622222-2222-4222-8222-464646464646', 's_clean')
          || ' ' || pg_temp.sees('b4622222-2222-4222-8222-464646464646', 's_flagged'),
  'true/true false/false', 'the match sees the clean one and nothing of the other');
SELECT pg_temp.status('s_unchecked', '{"reason": "unavailable"}');
SELECT is(pg_temp.outcome('s_unchecked'),
  '{"is": "pending_review",
    "case": [{"review": "photo", "scan": "unavailable", "reason": "unavailable"}]}'::jsonb,
  'one that could not be checked waits');
SELECT pg_temp.status('s_old_worker', NULL);
SELECT is(pg_temp.outcome('s_old_worker'),
  '{"is": "pending_review", "case": [{"review": "photo", "scan": "unavailable"}]}'::jsonb,
  'and so does one the old worker sends');
SELECT pg_temp.status('s_caption', pg_temp.scan(), '[{"review": "text", "category": "contact"}]');
SELECT is(pg_temp.outcome('s_caption'),
  '{"is": "pending_review", "case": [{"review": "photo"}, {"review": "text", "category": "contact"}]}'::jsonb,
  'a clean photo with a held caption still waits for a person, as before');
SELECT pg_temp.status('s_both', pg_temp.scan(pg_temp.one('adult', 'LIKELY')),
                      '[{"review": "text", "category": "underage"}]');
SELECT is(pg_temp.outcome('s_both') -> 'case',
  '[{"review": "photo", "scan": "flagged", "found": ["adult"]}, {"review": "text", "category": "underage"}]'::jsonb,
  'one case carries a flagged photo and its held caption');
-- A case that is already open for the status (a member's report, say) gains the photo's label.
INSERT INTO ids VALUES ('s_open', gen_random_uuid());
INSERT INTO public.meet_statuses (id, profile_id, kind, state, expires_at)
VALUES (pg_temp.id('s_open'), pg_temp.id('o'), 'photo', 'processing', now() + interval '24 hours');
SELECT private.open_moderation_case('meet_status', pg_temp.id('s_open')::text,
  'b4611111-1111-4111-8111-464646464646', '{"action": "hold", "labels": [{"review": "report"}]}');
SELECT public.gateway_meet_media_ingested('status', pg_temp.id('s_open'),
  pg_temp.id('o') || '/s/' || pg_temp.id('s_open') || '.jpg',
  pg_temp.id('o') || '/s/' || md5(pg_temp.id('s_open')::text || ':thumb')::uuid || '.jpg',
  repeat('e', 64), 1080, 1920, 'image/jpeg', pg_temp.scan(pg_temp.one('racy', 'VERY_LIKELY')));
SELECT is(pg_temp.outcome('s_open') -> 'case',
  '[{"review": "report"}, {"review": "photo", "scan": "flagged", "found": ["racy"]}]'::jsonb,
  'an open case about the same status is added to, not doubled');

-- ---------------------------------------------------------------------------
-- An event the worker handles a second time. It asks before it writes: does the photo still wait
-- for its files, and if not, does the database know of files it must leave alone?
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.asks(p_kind text, p_name text)
RETURNS text
LANGUAGE sql AS $fn$
  SELECT CASE WHEN (w ->> 'waiting')::boolean THEN 'waits'
              WHEN (w ->> 'stored')::boolean THEN 'has its files' ELSE 'has none' END
  FROM public.gateway_meet_media_waiting(p_kind, pg_temp.id(p_name)) w;
$fn$;
INSERT INTO ids SELECT x, gen_random_uuid() FROM unnest(ARRAY['w_waits', 'w_failed', 'w_removed', 'w_gone',
                                                              'sw_waits', 'sw_removed', 'sw_late']) x;
CREATE FUNCTION pg_temp.inbox(p_file text)
RETURNS text
LANGUAGE sql AS $fn$ SELECT pg_temp.id('o') || '/' || md5(p_file)::uuid || '.jpg'; $fn$;
INSERT INTO storage.objects (bucket_id, name, metadata)
VALUES ('meet-inbox', pg_temp.inbox('photo'), '{"size": 300000}'), ('meet-inbox', pg_temp.inbox('small'), '{"size": 30000}'),
       ('meet-inbox', pg_temp.inbox('unsized'), NULL);
INSERT INTO public.meet_photos (id, profile_id, position, status, failure_reason, inbox_path, thumb_inbox_path)
VALUES (pg_temp.id('w_waits'), pg_temp.id('b'), 1, 'processing', NULL, pg_temp.inbox('photo'), pg_temp.inbox('unsized')),
       (pg_temp.id('w_failed'), pg_temp.id('b'), 2, 'failed', 'corrupt', NULL, NULL),
       (pg_temp.id('w_removed'), pg_temp.id('b'), 3, 'removed', NULL, pg_temp.inbox('photo'), pg_temp.inbox('small'));
INSERT INTO public.meet_statuses (id, profile_id, kind, state, created_at, expires_at, removed_at, inbox_path,
                                  thumb_inbox_path)
VALUES (pg_temp.id('sw_waits'), pg_temp.id('b'), 'photo', 'processing', now(), now() + interval '24 hours', NULL,
        pg_temp.inbox('photo'), pg_temp.inbox('small')),
       (pg_temp.id('sw_removed'), pg_temp.id('b'), 'photo', 'removed', now(), now() + interval '24 hours', now(), NULL,
        NULL),
       (pg_temp.id('sw_late'), pg_temp.id('b'), 'photo', 'processing', now() - interval '25 hours',
        now() - interval '1 hour', NULL, NULL, NULL);
SELECT is(
  (SELECT array_agg(x.name || ' ' || pg_temp.asks('photo', x.name) ORDER BY x.n)
   FROM unnest(ARRAY['w_waits', 'clean', 'flagged', 'thumb', 'w_failed', 'w_removed', 'w_gone'])
          WITH ORDINALITY x (name, n)),
  ARRAY['w_waits waits', 'clean has its files', 'flagged has its files', 'thumb has its files',
        'w_failed has none', 'w_removed has none', 'w_gone has none'],
  'a photo that is approved, waits for a person or was removed since is not written to again');
SELECT is(
  (SELECT array_agg(x.name || ' ' || pg_temp.asks('status', x.name) ORDER BY x.n)
   FROM unnest(ARRAY['sw_waits', 's_clean', 's_flagged', 'sw_removed', 'sw_late', 'w_waits'])
          WITH ORDINALITY x (name, n)),
  ARRAY['sw_waits waits', 's_clean has its files', 's_flagged has its files', 'sw_removed has none',
        'sw_late has none', 'w_waits has none'],
  'nor is a photo status, and one that has run out no longer waits');
SELECT is(
  (SELECT jsonb_agg(public.gateway_meet_media_waiting(x.kind, pg_temp.id(x.name)) -> 'bytes' ORDER BY x.n)
   FROM (VALUES (1, 'photo', 'w_removed'), (2, 'status', 'sw_waits'), (3, 'photo', 'w_waits'),
                (4, 'photo', 'w_gone')) x (n, kind, name)),
  '[330000, 330000, null, null]'::jsonb,
  'it learns the size of both uploads together, or that Storage does not say');
SELECT is(public.gateway_meet_media_ingested('photo', pg_temp.id('clean'),
            pg_temp.id('o') || '/p/' || pg_temp.id('clean') || '.jpg',
            pg_temp.id('o') || '/pt/' || pg_temp.id('clean') || '.jpg', repeat('f', 64), 1080, 1350,
            'image/jpeg', pg_temp.scan(pg_temp.one('adult', 'VERY_LIKELY'))),
  '{"accepted": false}'::jsonb,
  'another picture stored over an approved photo is not accepted, so the worker takes it away');
SELECT ok(has_function_privilege('service_role', f.name, 'EXECUTE')
          AND NOT has_function_privilege('authenticated', f.name, 'EXECUTE')
          AND NOT has_function_privilege('anon', f.name, 'EXECUTE'), f.name || ' is for the worker alone')
FROM (VALUES ('public.gateway_meet_media_waiting(text, uuid)'),
             ('public.gateway_meet_media_unanswered(bigint)')) f (name);
DELETE FROM public.meet_photos WHERE id IN (pg_temp.id('w_waits'), pg_temp.id('w_failed'), pg_temp.id('w_removed'));
DELETE FROM public.meet_statuses WHERE id IN (pg_temp.id('sw_waits'), pg_temp.id('sw_removed'), pg_temp.id('sw_late'));

-- ---------------------------------------------------------------------------
-- Google gave no answer: the photo's event goes back at once, and says how often that was.
-- ---------------------------------------------------------------------------
UPDATE private.outbox SET dispatched_at = now() WHERE dispatched_at IS NULL;
CREATE TEMP TABLE asked ON COMMIT DROP AS
  SELECT private.emit_event('meet_media', pg_temp.id('b')::text, 'meet.media.ingest', '{"kind": "photo"}') AS photo,
         private.emit_event('storage', pg_temp.id('b')::text, 'storage.erase_object', '{"path": "x"}') AS other;
CREATE FUNCTION pg_temp.claimed()
RETURNS text
LANGUAGE sql AS $fn$
  SELECT string_agg(e.attempts || ' ' || e.payload::text, '; ' ORDER BY e.id)
  FROM public.gateway_claim_outbox(ARRAY['meet_media']) e;
$fn$;
SELECT pg_temp.claimed();
SELECT public.gateway_meet_media_unanswered(photo) FROM asked;
SELECT is(pg_temp.claimed(), '2 {"kind": "photo", "unanswered": 1}',
  'another run can take it at once, and is told that Google was asked before');
SELECT public.gateway_fail_outbox((SELECT photo FROM asked), 'ERR_STORAGE_UNAVAILABLE');
SELECT pg_temp.claimed();
SELECT public.gateway_meet_media_unanswered(photo) FROM asked;
SELECT is((SELECT o.attempts || ' ' || o.last_error || ' ' || (o.payload ->> 'unanswered')
           FROM private.outbox o JOIN asked ON asked.photo = o.id), '3 PHOTO_CHECK_UNAVAILABLE 2',
  'a claim that ended on Storage is not counted, and the queue names Google as the reason');
SELECT public.gateway_complete_outbox((SELECT photo FROM asked));
SELECT public.gateway_meet_media_unanswered(photo), public.gateway_meet_media_unanswered(other) FROM asked;
SELECT results_eq(
  $$SELECT o.dispatched_at IS NOT NULL, o.last_error, o.payload ->> 'unanswered'
    FROM private.outbox o JOIN asked ON o.id IN (asked.photo, asked.other) ORDER BY o.id$$,
  $$VALUES (true, NULL::text, '2'), (false, NULL, NULL)$$,
  'an event that is closed, or not a photo''s, stays as it is');

-- ---------------------------------------------------------------------------
-- What the person is told: "in review", and nothing about why.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b4611111-1111-4111-8111-464646464646');
SET LOCAL ROLE authenticated;
CREATE TEMP TABLE told ON COMMIT DROP AS SELECT public.meet_get_my_profile() AS profile,
  (SELECT jsonb_agg(to_jsonb(r)) FROM public.meet_status_ring() r) AS ring;
RESET ROLE;
SELECT ok((SELECT jsonb_path_exists(profile, '$.photos[*] ? (@.status == "pending_review")')
                  AND jsonb_path_exists(ring, '$[*].statuses[*] ? (@.state == "pending_review")')
           FROM told),
  'the person sees that their photo and their status are in review');
SELECT is((SELECT count(*)::int FROM (
             SELECT profile - 'catalogue' AS said FROM told
             UNION ALL SELECT ring FROM told
             UNION ALL SELECT private.meet_collect_personal_data('b4611111-1111-4111-8111-464646464646')) x
           WHERE x.said::text ~* '(scan|flagged|adult|violence|racy|thumb_only|not_configured|bad_answer|likely)'),
  0, 'and neither their profile, their status ring nor their data export says why');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'b4611111-1111-4111-8111-464646464646'),
  (SELECT told FROM before), 'nor does a notification');
SELECT pg_temp.act('b4611111-1111-4111-8111-464646464646');
SET LOCAL ROLE authenticated;
SELECT throws_ok('SELECT scan FROM public.meet_photos', '42501', NULL,
  'they cannot read the answer from the photo');
SELECT throws_ok('SELECT scan FROM public.meet_statuses', '42501', NULL, 'or from the status');
SELECT is((SELECT count(*)::int FROM public.moderation_cases), 0, 'and they see no case');
RESET ROLE;
SELECT ok(NOT has_function_privilege('authenticated', 'private.meet_photo_scan_verdict(jsonb, char)', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'private.meet_photo_scan_verdict(jsonb, char)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated',
            'public.gateway_meet_media_ingested(text, uuid, text, text, text, integer, integer, text, jsonb)',
            'EXECUTE'),
  'nor may an app ask what an answer would mean, or report one');

-- ---------------------------------------------------------------------------
-- Staff: flagged photos first, unchecked ones after, child safety and reports before both.
-- ---------------------------------------------------------------------------
SELECT is(
  ARRAY[private.meet_case_priority('meet_photo', '[{"review": "photo", "first_photo": false, "scan": "flagged"}]'),
        private.meet_case_priority('meet_status', '[{"review": "photo", "scan": "flagged"}]'),
        private.meet_case_priority('meet_photo', '[{"review": "photo", "first_photo": true, "scan": "unavailable"}]'),
        private.meet_case_priority('meet_photo', '[{"review": "photo", "first_photo": true}]'),
        private.meet_case_priority('meet_photo', '[{"review": "photo", "first_photo": false}]'),
        private.meet_case_priority('meet_status', '[{"review": "photo", "scan": "flagged"}, {"category": "underage"}]'),
        private.meet_case_priority('meet_photo', '[{"review": "photo", "scan": "unavailable"}, {"review": "report"}]')],
  ARRAY[3, 3, 4, 3, 4, 1, 2]::smallint[],
  'flagged is 3 and unchecked is 4; child safety stays 1 and a report stays 2');
SELECT pg_temp.act('b4688888-8888-4888-8888-464646464646');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT max(q.place) FILTER (WHERE q.subject_id = pg_temp.id('flagged')::text)
                  < min(q.place) FILTER (WHERE q.subject_id IN (pg_temp.id('strange')::text,
                                                                pg_temp.id('old_worker')::text))
           FROM (SELECT c.subject_id, row_number() OVER () AS place
                 FROM public.admin_meet_moderation_queue('meet_photo') c) q),
  'in the queue a flagged photo comes before the unchecked ones');
SELECT is(public.admin_meet_decide_photo('key-146-decide-00001', pg_temp.id('flagged'), true, NULL) ->> 'status',
  'approved', 'a person clears a flagged photo');
RESET ROLE;
SELECT is(pg_temp.sees('b4622222-2222-4222-8222-464646464646', 'flagged'), 'true/true',
  'and then others see it');

-- ---------------------------------------------------------------------------
-- A case ends with the picture it is about. One with a member's report or a child-safety category
-- is about the person too, and stays for staff.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.case_of(p_name text)
RETURNS text
LANGUAGE sql AS $fn$
  SELECT c.status::text || CASE WHEN c.labels @> '[{"superseded": true}]' THEN ', superseded' ELSE '' END
         || CASE WHEN c.reviewer_id IS NOT NULL THEN ', by a person' ELSE '' END
  FROM ids i JOIN public.moderation_cases c ON c.subject_id = i.id::text
  WHERE i.name = p_name;
$fn$;
UPDATE before SET told = (SELECT count(*) FROM public.notifications
                          WHERE user_id = 'b4611111-1111-4111-8111-464646464646');
SELECT pg_temp.photo('taken_back', 5, pg_temp.scan(pg_temp.one('adult', 'LIKELY')));
SELECT pg_temp.status('s_taken_back', '{"reason": "unavailable"}');
SELECT pg_temp.status('s_ran_out', pg_temp.scan(pg_temp.one('racy', 'VERY_LIKELY')));
SELECT pg_temp.status('s_caption_ran_out', pg_temp.scan(), '[{"review": "text", "category": "contact"}]');
SELECT pg_temp.act('b4611111-1111-4111-8111-464646464646');
SET LOCAL ROLE authenticated;
SELECT public.meet_remove_photo('key-160-remove-00001', pg_temp.id('taken_back'));
SELECT public.meet_delete_status('key-160-delete-00001', pg_temp.id('s_taken_back'));
SELECT public.meet_delete_status('key-160-delete-00002', pg_temp.id('s_both'));
RESET ROLE;
UPDATE public.meet_statuses SET created_at = now() - interval '25 hours', expires_at = now() - interval '1 hour'
WHERE id IN (pg_temp.id('s_ran_out'), pg_temp.id('s_caption_ran_out'), pg_temp.id('s_open'));
SELECT is(private.meet_expire_statuses(), 3, 'three statuses that wait for a person run out');
SELECT is(
  (SELECT array_agg(pg_temp.case_of(x.name) ORDER BY x.n)
   FROM unnest(ARRAY['taken_back', 's_taken_back', 's_ran_out', 's_caption_ran_out']) WITH ORDINALITY x (name, n)),
  array_fill('overturned, superseded'::text, ARRAY[4]),
  'nobody has to decide a photo its owner took back, or a status that was deleted or ran out');
SELECT is((SELECT count(*)::int FROM private.outbox o
           JOIN public.meet_statuses s ON o.payload ->> 'path' IN (s.media_path, s.thumb_path)
           WHERE o.event_type = 'storage.erase_object' AND s.id = pg_temp.id('s_taken_back')), 2,
  'and both files of the deleted one are erased');
SELECT is(ARRAY[pg_temp.case_of('s_both'), pg_temp.case_of('s_open')], ARRAY['open', 'open'],
  'a status with a child-safety caption or a member''s report ends, and its case does not');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'b4611111-1111-4111-8111-464646464646'),
  (SELECT told FROM before), 'and nobody is told about something they deleted themselves');
UPDATE public.meet_statuses SET created_at = now() - interval '5 days', expires_at = now() - interval '4 days'
WHERE state = 'expired';
SELECT private.meet_daily_maintenance();
SELECT is((SELECT array_agg(i.name) FROM ids i JOIN public.meet_statuses s ON s.id = i.id
           WHERE s.state = 'expired'), ARRAY['s_open'],
  'a day later the reported one is the only one kept, and Google''s answer goes with the others');

SELECT pg_temp.status('n_waits', '{"reason": "refused"}', NULL, 'n');
SELECT private.meet_erase_profile('b4633333-3333-4333-8333-464646464646');
SELECT is(ARRAY[pg_temp.case_of('old_worker'), pg_temp.case_of('n_waits')],
  ARRAY['overturned, superseded', 'overturned, superseded'],
  'a deleted profile takes the cases of its waiting photo and its waiting status with it');

-- Staff change an approved photo first and close its case after, a status the other way round.
-- Neither order may read as the owner's doing.
SELECT private.open_moderation_case('meet_photo', pg_temp.id('clean')::text,
  'b4611111-1111-4111-8111-464646464646', '{"action": "hold", "labels": [{"review": "photo"}]}');
SELECT pg_temp.status('s_upheld', pg_temp.scan(pg_temp.one('adult', 'VERY_LIKELY')));
SELECT pg_temp.act('b4688888-8888-4888-8888-464646464646');
SET LOCAL ROLE authenticated;
SELECT public.admin_meet_decide_photo('key-160-decide-00002', pg_temp.id('clean'), false, 'explicit');
SELECT public.admin_meet_decide_case('key-160-decide-00003',
  (SELECT c.id FROM public.moderation_cases c WHERE c.subject_id = pg_temp.id('s_upheld')::text), true, 'explicit');
RESET ROLE;
SELECT is(ARRAY[(SELECT status FROM public.meet_photos WHERE id = pg_temp.id('clean')), pg_temp.case_of('clean'),
                (SELECT state FROM public.meet_statuses WHERE id = pg_temp.id('s_upheld')),
                pg_temp.case_of('s_upheld')],
  ARRAY['removed', 'upheld, by a person', 'removed', 'upheld, by a person'],
  'what a moderator takes down is closed as the moderator''s decision');

-- ---------------------------------------------------------------------------
-- Where a person looks at every photo, and what happens when that is switched off.
-- ---------------------------------------------------------------------------
UPDATE public.remote_config SET value = 'false'
WHERE key = 'meet.photos.auto_approve' AND country_code = 'NG';
SELECT pg_temp.photo('b_clean', 1, pg_temp.scan(), 'b');
SELECT pg_temp.photo('b_flagged', 2, pg_temp.scan(pg_temp.one('adult', 'POSSIBLE')), 'b');
SELECT pg_temp.photo('b_unchecked', 3, '{"reason": "refused"}', 'b');
SELECT pg_temp.photo('b_no_report', 4, NULL, 'b');
SELECT is(
  (SELECT array_agg(pg_temp.outcome(x.name) ORDER BY x.n)
   FROM unnest(ARRAY['b_clean', 'b_flagged', 'b_unchecked', 'b_no_report']) WITH ORDINALITY x (name, n)),
  ARRAY['{"is": "pending_review", "case": [{"review": "photo", "first_photo": false}]}',
        '{"is": "pending_review",
          "case": [{"review": "photo", "first_photo": false, "scan": "flagged", "found": ["adult"]}]}',
        '{"is": "pending_review",
          "case": [{"review": "photo", "first_photo": false, "scan": "unavailable", "reason": "refused"}]}',
        '{"is": "pending_review", "case": [{"review": "photo", "first_photo": false}]}']::jsonb[],
  'every photo waits for a person, whatever Google said, and a case says so only when it said something');
SELECT pg_temp.status('sb_clean', pg_temp.scan(), NULL, 'b');
SELECT pg_temp.status('sb_flagged', pg_temp.scan(pg_temp.one('adult', 'POSSIBLE')), NULL, 'b');
SELECT pg_temp.status('sb_unchecked', '{"reason": "refused"}', NULL, 'b');
SELECT pg_temp.status('sb_no_report', NULL, NULL, 'b');
SELECT is(
  (SELECT array_agg(pg_temp.outcome(x.name) ORDER BY x.n)
   FROM unnest(ARRAY['sb_clean', 'sb_flagged', 'sb_unchecked', 'sb_no_report']) WITH ORDINALITY x (name, n)),
  ARRAY['{"is": "pending_review", "case": [{"review": "photo"}]}',
        '{"is": "pending_review", "case": [{"review": "photo", "scan": "flagged", "found": ["adult"]}]}',
        '{"is": "pending_review", "case": [{"review": "photo", "scan": "unavailable", "reason": "refused"}]}',
        '{"is": "pending_review", "case": [{"review": "photo"}]}']::jsonb[],
  'and so does every photo status');
UPDATE public.remote_config SET value = 'true'
WHERE key = 'meet.photos.auto_approve' AND country_code = 'NG';
SELECT is(private.meet_auto_approve_backlog(), '{"photos": 2, "statuses": 1}'::jsonb,
  'switching automatic approval on approves two waiting photos and one status');
SELECT is(
  (SELECT array_agg(pg_temp.outcome(x.name) ->> 'is' ORDER BY x.n)
   FROM unnest(ARRAY['b_clean', 'stricter', 'b_flagged', 'b_unchecked', 'b_no_report', 'sb_clean', 'sb_flagged',
                     'sb_unchecked', 'sb_no_report', 's_flagged', 's_unchecked']) WITH ORDINALITY x (name, n)),
  ARRAY['approved', 'approved', 'pending_review', 'pending_review', 'pending_review', 'live', 'pending_review',
        'pending_review', 'pending_review', 'pending_review', 'pending_review'],
  'those Google found clean and the one only a stricter limit held; the rest still need a person');

SELECT * FROM finish();
ROLLBACK;
