-- "Please let a person look" (20261231100100, 20261231100200), and the settings of the picture check
-- (20261231100000). ADR-0073.
--
-- What has to hold: every app gets the one setting for its own check and no app gets the server's
-- switches; the apps in use call `meet_submit_photo` and `meet_post_status` with the arguments they know
-- and get the answers they know; a photo sent with the wish is checked for safety as every photo is and
-- then waits for a person, also where clean photos are approved at once, also when automatic approval is
-- switched on later, and whatever the worker is; the officer's page says that its owner asked, and the
-- card, the count and the alarm of the photo queue have it; nobody but its owner and staff sees it before
-- a person said yes; the wish has an allowance a day that no setting takes away whole and that taking the
-- photo back, posting a status, moving to another time zone or deleting the profile does not return; a
-- repeated request is one request; and a new member whose only photo waits for a person is neither shown
-- nor stuck.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(68);

INSERT INTO auth.users (id, phone) VALUES
  ('b8911111-1111-4111-8111-898989898989', '2348000018901'),   -- O: has a profile, and a tick
  ('b8922222-2222-4222-8222-898989898989', '2348000018902'),   -- V: O's match
  ('b8933333-3333-4333-8333-898989898989', '2348000018903'),   -- N: new, no photo yet
  ('b8944444-4444-4444-8444-898989898989', '2348000018904'),   -- R: new, no photo yet
  ('b8955555-5555-4555-8555-898989898989', '2348000018905'),   -- X: no Meet profile at all
  ('b8988888-8888-4888-8888-898989898989', '2348000018908'),   -- M: a Meet moderator
  ('b8999999-9999-4999-8999-898989898989', '2348000018909');   -- S: a super admin
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b89%-898989898989';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('b8988888-8888-4888-8888-898989898989', ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG']),
  ('b8999999-9999-4999-8999-898989898989', ARRAY['super_admin']::public.admin_role[], NULL);
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.statuses') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b89%-898989898989';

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
-- A member by one letter.
CREATE FUNCTION pg_temp.uid(p_who text)
RETURNS text
LANGUAGE sql AS $fn$
  SELECT CASE p_who WHEN 'o' THEN 'b8911111-1111-4111-8111-898989898989'
                    WHEN 'v' THEN 'b8922222-2222-4222-8222-898989898989'
                    WHEN 'n' THEN 'b8933333-3333-4333-8333-898989898989'
                    WHEN 'r' THEN 'b8944444-4444-4444-8444-898989898989'
                    WHEN 'x' THEN 'b8955555-5555-4555-8555-898989898989'
                    WHEN 'm' THEN 'b8988888-8888-4888-8888-898989898989'
                    WHEN 's' THEN 'b8999999-9999-4999-8999-898989898989' END;
$fn$;

CREATE FUNCTION pg_temp.member(p_who text, p_name text, p_first_photo boolean DEFAULT true)
RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_user    uuid := pg_temp.uid(p_who)::uuid;
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (v_user, 'eligible', '1994-04-04', 1) ON CONFLICT DO NOTHING;
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash, area_point,
                                    area_set_at, area_city_code, last_active_on)
  VALUES (v_user, 'NG', p_name, v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day', 'lagos', private.meet_local_today(v_user))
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
  INSERT INTO ids VALUES (p_who, v_profile) ON CONFLICT (name) DO UPDATE SET id = EXCLUDED.id;
  RETURN v_profile;
END $fn$;

-- The two files an app puts into its inbox folder before it sends a photo. Once: a repeated request
-- does not upload again.
CREATE FUNCTION pg_temp.inbox(p_who text, p_file text)
RETURNS text
LANGUAGE sql AS $fn$ SELECT pg_temp.uid(p_who) || '/' || md5(p_file)::uuid || '.jpg'; $fn$;
CREATE FUNCTION pg_temp.upload(p_who text, p_name text)
RETURNS void
LANGUAGE sql AS $fn$
  INSERT INTO storage.objects (bucket_id, name)
  SELECT 'meet-inbox', f.path
  FROM unnest(ARRAY[pg_temp.inbox(p_who, p_name), pg_temp.inbox(p_who, p_name || ' small')]) f (path)
  WHERE NOT EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id = 'meet-inbox' AND o.name = f.path);
$fn$;

-- A member sends a photo over the API, as an app does: with the wish, without it, or (NULL) as the apps
-- in use do, which do not know there is one. Says "taken", or the refusal.
CREATE FUNCTION pg_temp.send(p_who text, p_name text, p_position integer, p_ask boolean DEFAULT NULL,
                             p_key text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_key    text := coalesce(p_key, 'key-189-photo-' || p_name);
  v_answer jsonb;
  v_said   text := 'taken';
BEGIN
  PERFORM pg_temp.upload(p_who, p_name);
  PERFORM pg_temp.act(pg_temp.uid(p_who));
  BEGIN
    SET LOCAL ROLE authenticated;
    IF p_ask IS NULL THEN
      v_answer := public.meet_submit_photo(p_idempotency_key => v_key,
        p_inbox_path => pg_temp.inbox(p_who, p_name),
        p_thumb_inbox_path => pg_temp.inbox(p_who, p_name || ' small'), p_position => p_position);
    ELSE
      v_answer := public.meet_submit_photo(p_idempotency_key => v_key,
        p_inbox_path => pg_temp.inbox(p_who, p_name),
        p_thumb_inbox_path => pg_temp.inbox(p_who, p_name || ' small'), p_position => p_position,
        p_ask_person => p_ask);
    END IF;
    RESET ROLE;
    INSERT INTO ids VALUES (p_name, (v_answer ->> 'photo_id')::uuid) ON CONFLICT DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    v_said := SQLERRM;
  END;
  RESET ROLE;
  RETURN v_said;
END $fn$;
CREATE FUNCTION pg_temp.post(p_who text, p_name text, p_ask boolean DEFAULT NULL,
                             p_kind text DEFAULT 'photo', p_key text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_key    text := coalesce(p_key, 'key-189-status-' || p_name);
  v_main   text := CASE WHEN p_kind = 'photo' THEN pg_temp.inbox(p_who, p_name) END;
  v_small  text := CASE WHEN p_kind = 'photo' THEN pg_temp.inbox(p_who, p_name || ' small') END;
  v_body   text := CASE WHEN p_kind = 'text' THEN 'Sunday jollof' END;
  v_ground text := CASE WHEN p_kind = 'text' THEN 'g1' END;
  v_answer jsonb;
  v_said   text := 'taken';
BEGIN
  PERFORM pg_temp.upload(p_who, p_name);
  PERFORM pg_temp.act(pg_temp.uid(p_who));
  BEGIN
    SET LOCAL ROLE authenticated;
    IF p_ask IS NULL THEN
      v_answer := public.meet_post_status(p_idempotency_key => v_key, p_kind => p_kind, p_body => v_body,
        p_background_key => v_ground, p_inbox_path => v_main, p_thumb_inbox_path => v_small,
        p_audience => 'matches');
    ELSE
      v_answer := public.meet_post_status(p_idempotency_key => v_key, p_kind => p_kind, p_body => v_body,
        p_background_key => v_ground, p_inbox_path => v_main, p_thumb_inbox_path => v_small,
        p_audience => 'matches', p_ask_person => p_ask);
    END IF;
    RESET ROLE;
    INSERT INTO ids VALUES (p_name, (v_answer ->> 'status_id')::uuid) ON CONFLICT DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    v_said := SQLERRM;
  END;
  RESET ROLE;
  RETURN v_said;
END $fn$;

-- What the worker reports about one that is with it: found clean unless said otherwise.
CREATE FUNCTION pg_temp.levels(p_adult text DEFAULT 'VERY_UNLIKELY')
RETURNS jsonb
LANGUAGE sql AS $fn$
  SELECT jsonb_build_object('adult', p_adult, 'spoof', 'UNLIKELY', 'medical', 'UNLIKELY',
                            'violence', 'UNLIKELY', 'racy', 'UNLIKELY');
$fn$;
CREATE FUNCTION pg_temp.clean()
RETURNS jsonb
LANGUAGE sql AS $fn$ SELECT jsonb_build_object('main', pg_temp.levels(), 'thumb', pg_temp.levels()); $fn$;
CREATE FUNCTION pg_temp.report(p_name text, p_scan jsonb DEFAULT pg_temp.clean())
RETURNS jsonb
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
    encode(sha256(convert_to(v_id::text, 'UTF8')), 'hex'), 1080, 1350, 'image/jpeg', p_scan);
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
LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(pg_temp.uid(p_who));
  RETURN (
    SELECT private.meet_media_visible_to(x.media_path, pg_temp.uid(p_who)::uuid)
           AND private.meet_media_visible_to(x.thumb_path, pg_temp.uid(p_who)::uuid)
    FROM (SELECT ph.id, ph.media_path, ph.thumb_path FROM public.meet_photos ph
          UNION ALL
          SELECT s.id, s.media_path, s.thumb_path FROM public.meet_statuses s) x
    WHERE x.id = pg_temp.id(p_name));
END $fn$;
-- A moderator decides the case about it.
CREATE FUNCTION pg_temp.decide(p_name text, p_uphold boolean, p_reason text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_case uuid := (SELECT c.id FROM public.moderation_cases c
                  WHERE c.subject_id = pg_temp.id(p_name)::text AND c.status = 'open');
  v_said text;
BEGIN
  PERFORM pg_temp.act(pg_temp.uid('m'));
  SET LOCAL ROLE authenticated;
  v_said := public.admin_meet_decide_case('key-189-decide-' || p_name || '-0001', v_case, p_uphold, p_reason)
              ->> 'status';
  RESET ROLE;
  RETURN v_said;
END $fn$;
CREATE FUNCTION pg_temp.asks(p_who text)
RETURNS integer
LANGUAGE sql AS $fn$
  SELECT coalesce(sum(c.hits), 0)::integer FROM private.rate_limit_counters c
  WHERE c.subject = pg_temp.uid(p_who)::uuid AND c.action = 'meet_ask_person';
$fn$;

SELECT pg_temp.member('o', 'Ojo'), pg_temp.member('v', 'Vera'), pg_temp.member('n', 'Nneka', false),
       pg_temp.member('r', 'Remi', false);
UPDATE public.meet_profiles SET photo_verified_at = now() WHERE id = pg_temp.id('o');
INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
VALUES (least(pg_temp.id('o'), pg_temp.id('v')), greatest(pg_temp.id('o'), pg_temp.id('v')),
        'mutual_like', now() + interval '24 hours');

-- ---------------------------------------------------------------------------
-- The settings, and who is told which.
-- ---------------------------------------------------------------------------
SELECT results_eq(
  $$SELECT key, country_code::text, value, client_visible FROM public.remote_config
    WHERE key IN ('photos.quality', 'meet.photos.quality_checks', 'meet.photos.ask_person_per_day')
    ORDER BY key$$,
  $$VALUES
    ('meet.photos.ask_person_per_day', NULL::text, '6'::jsonb, false),
    ('meet.photos.quality_checks', NULL,
     '{"count_light": true, "ask_blur": false, "refuse_blur": false}'::jsonb, false),
    ('photos.quality', NULL,
     '{"mode": "ask", "sharp_ask": 12, "sharp_hint": 20, "light_ask": 90, "light_hint": 130, "white_hint": 30}'::jsonb,
     true)$$,
  'one setting for the apps and two for the server; the server itself judges nothing at first');
SELECT set_config('request.jwt.claims', '{"role": "anon"}', true);
SET LOCAL ROLE anon;
SELECT is(
  (SELECT jsonb_build_object('quality', b -> 'photos.quality',
                             'the server''s', b ?| ARRAY['meet.photos.quality_checks', 'meet.photos.ask_person_per_day',
                                                         'meet.photos.scan_hold'])
   FROM (SELECT public.get_bootstrap('NG') -> 'remote_config' AS b) x),
  '{"quality": {"mode": "ask", "sharp_ask": 12, "sharp_hint": 20, "light_ask": 90, "light_hint": 130, "white_hint": 30},
    "the server''s": false}'::jsonb,
  'an app that nobody is signed in to gets its own setting and nothing of the server''s');
RESET ROLE;
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('photos.quality', 'RW', '{"mode": "off"}', true), ('photos.quality', 'NG', '{"mode": "hint"}', false);
SELECT pg_temp.act(pg_temp.uid('o'));
SET LOCAL ROLE authenticated;
SELECT is(
  ARRAY[public.get_bootstrap() #>> '{remote_config,photos.quality,mode}',
        public.get_bootstrap('RW') #>> '{remote_config,photos.quality,mode}'],
  ARRAY['ask', 'ask'],
  'a member gets the row of their own country, never one that is not meant for the apps');
SELECT is((SELECT count(*)::int FROM public.remote_config), 0, 'reads nothing past it');
SELECT throws_ok($$UPDATE public.remote_config SET value = '"off"' WHERE key = 'photos.quality'$$,
  '42501', NULL, 'or change it');
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"role": "anon"}', true);
SELECT is(public.get_bootstrap('RW') #>> '{remote_config,photos.quality,mode}', 'off',
  'a country can have its own, and only there');
DELETE FROM public.remote_config WHERE key = 'photos.quality' AND country_code IS NOT NULL;

-- ---------------------------------------------------------------------------
-- One function each: PostgREST finds it whichever way it is called.
-- ---------------------------------------------------------------------------
SELECT is((SELECT array_agg(p.oid::regprocedure::text || ' ' || p.pronargdefaults ORDER BY p.proname)
           FROM pg_proc p WHERE p.proname IN ('meet_submit_photo', 'meet_post_status')
             AND p.pronamespace = 'public'::regnamespace),
  ARRAY['meet_post_status(text,text,text,text,text,text,text,boolean) 1',
        'meet_submit_photo(text,text,text,integer,boolean) 1'],
  'neither has a second version, and only the wish may be left out');
SELECT ok(has_function_privilege('authenticated', f.name, 'EXECUTE')
          AND NOT has_function_privilege('anon', f.name, 'EXECUTE'), f.name || ' is for people who are signed in')
FROM (VALUES ('public.meet_submit_photo(text, text, text, integer, boolean)'),
             ('public.meet_post_status(text, text, text, text, text, text, text, boolean)')) f (name);
SELECT ok(NOT has_function_privilege('authenticated', 'private.meet_person_asks_per_day()', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'private.meet_person_asks_per_day()', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'private.meet_take_person_ask(uuid)', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'private.meet_take_person_ask(uuid)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'private.meet_auto_approve_backlog()', 'EXECUTE')
          AND NOT has_column_privilege('authenticated', 'public.meet_photos', 'needs_person', 'SELECT')
          AND NOT has_column_privilege('authenticated', 'public.meet_photos', 'needs_person', 'UPDATE')
          AND NOT has_column_privilege('authenticated', 'public.meet_statuses', 'needs_person', 'SELECT')
          AND NOT has_table_privilege('authenticated', 'private.rate_limit_counters', 'SELECT, UPDATE, DELETE'),
  'nobody reads or writes the wish or the allowance past these two');

-- ---------------------------------------------------------------------------
-- The apps in use.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.send('o', 'old', 1), 'taken', 'an app in use sends a photo with the four arguments it knows');
CREATE FUNCTION pg_temp.remembered(p_who text, p_what text, p_name text)
RETURNS private.idempotency_keys
LANGUAGE sql AS $fn$
  SELECT k FROM private.idempotency_keys k
  WHERE k.user_id = pg_temp.uid(p_who)::uuid AND k.key = concat_ws('-', 'key', 189, p_what, p_name);
$fn$;
SELECT is((pg_temp.remembered('o', 'photo', 'old')).response,
  jsonb_build_object('photo_id', pg_temp.id('old'), 'status', 'processing'), 'and gets the answer it knows');
SELECT is((pg_temp.remembered('o', 'photo', 'old')).request_hash,
  sha256(convert_to(jsonb_build_object('inbox_path', pg_temp.inbox('o', 'old'),
                                       'thumb_inbox_path', pg_temp.inbox('o', 'old small'),
                                       'position', 1)::text, 'UTF8')),
  'its request is remembered as before, so one sent before this and repeated after it is still one');
SELECT pg_temp.report('old');
SELECT is(pg_temp.outcome('old'), '{"is": "approved", "case": null}'::jsonb,
  'found clean, its photo appears at once, as before');
SELECT is(ARRAY[pg_temp.post('o', 's_old'), pg_temp.report('s_old') ->> 'accepted', pg_temp.outcome('s_old') ->> 'is'],
  ARRAY['taken', 'true', 'live'], 'and so does its photo status, sent with the seven arguments it knows');
SELECT is(pg_temp.asks('o'), 0, 'neither uses up the allowance');

-- ---------------------------------------------------------------------------
-- A photo whose owner asks for a person, where clean photos are approved at once (Nigeria).
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.send('o', 'asked', 2, true), 'taken', 'a member sends a photo and asks for a person');
SELECT is(pg_temp.asks('o'), 1, 'which uses one of the day');
SELECT is(
  (SELECT array_agg(o.payload - 'id' - 'profile_id' ORDER BY o.id) FROM private.outbox o
   WHERE o.aggregate = 'meet_media' AND o.payload ->> 'id' = pg_temp.id('asked')::text),
  ARRAY[jsonb_build_object('kind', 'photo', 'inbox_path', pg_temp.inbox('o', 'asked'),
                           'thumb_inbox_path', pg_temp.inbox('o', 'asked small'))],
  'the worker is asked to check it like any other');
CREATE TEMP TABLE before AS
  SELECT (SELECT count(*)::int FROM private.staff_queue_items() q WHERE q.queue = 'meet_content') AS queue,
         private.record_meet_moderation_sla() AS alarm;
SELECT is(pg_temp.report('asked'), '{"accepted": true}'::jsonb, 'the worker reports that it is clean');
SELECT is(pg_temp.outcome('asked'),
  '{"is": "pending_review", "case": [{"review": "photo", "first_photo": false, "needs_person": "asked"}]}'::jsonb,
  'it waits for a person all the same, and its case says that its owner asked');
SELECT is((SELECT count(*)::int FROM audit.log a WHERE a.target_id = pg_temp.id('asked')::text
             AND a.action LIKE 'meet.photo.auto%'), 0, 'nothing says that the system decided it');
SELECT is(ARRAY[pg_temp.sees('o', 'asked'), pg_temp.sees('m', 'asked'), pg_temp.sees('v', 'asked')],
  ARRAY[true, true, false], 'its owner and a moderator see it, their match does not');
SELECT is((SELECT count(*)::int FROM private.staff_queue_items() q WHERE q.queue = 'meet_content')
          - (SELECT queue FROM before), 1, 'the staff queue counts it');
SELECT pg_temp.act(pg_temp.uid('s'));
SET LOCAL ROLE authenticated;
SELECT is((SELECT v.meet_reports_waiting FROM public.admin_overview() v WHERE v.country_code = 'NG'), 1,
  'the card on the overview has it');
RESET ROLE;
SELECT pg_temp.act(pg_temp.uid('m'));
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT q.subject_id, q.priority::integer, q.context -> 'photo_label'
    FROM public.admin_meet_moderation_queue() q$$,
  format($$VALUES (%L, 4, '{"review": "photo", "first_photo": false, "needs_person": "asked"}'::jsonb)$$,
         pg_temp.id('asked')),
  'and the officer''s page is told why it is there');
RESET ROLE;
UPDATE public.moderation_cases SET created_at = now() - interval '30 days'
WHERE subject_id = pg_temp.id('asked')::text;
SELECT is((SELECT alarm FROM before) || ', then ' || private.record_meet_moderation_sla(), 'ok, then warn',
  'left lying, it raises the alarm that every waiting photo raises');
SELECT pg_temp.act(pg_temp.uid('o'));
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT p ->> 'position', p ->> 'status', p ->> 'reason_code', p ->> 'failure_reason', p ? 'needs_person'
    FROM jsonb_array_elements(public.meet_get_my_profile() -> 'photos') p
    WHERE p ->> 'id' = pg_temp.id('asked')::text$$,
  $$VALUES ('2', 'pending_review', NULL::text, NULL::text, false)$$,
  'its owner reads what every app in use knows: in review');
RESET ROLE;
SELECT is(pg_temp.decide('asked', false), 'overturned', 'a person says yes');
SELECT ok(pg_temp.outcome('asked') ->> 'is' = 'approved' AND pg_temp.sees('v', 'asked'),
  'and then the match sees it');

-- The check for safety comes first, whoever asks.
SELECT pg_temp.send('o', 'unsafe', 3, true), pg_temp.send('o', 'unchecked', 4, true), pg_temp.send('o', 'unreported', 5, true);
SELECT pg_temp.report('unsafe', jsonb_build_object('main', pg_temp.levels('LIKELY'), 'thumb', pg_temp.levels())),
       pg_temp.report('unchecked', '{"reason": "not_configured"}'), pg_temp.report('unreported', NULL);
SELECT is(
  ARRAY[pg_temp.outcome('unsafe'), pg_temp.outcome('unchecked'), pg_temp.outcome('unreported')],
  ARRAY['{"is": "pending_review", "case": [{"review": "photo", "first_photo": false, "scan": "flagged",
          "found": ["adult"], "needs_person": "asked"}]}',
        '{"is": "pending_review", "case": [{"review": "photo", "first_photo": false, "scan": "unavailable",
          "reason": "not_configured", "needs_person": "asked"}]}',
        '{"is": "pending_review", "case": [{"review": "photo", "first_photo": false, "scan": "unavailable",
          "needs_person": "asked"}]}']::jsonb[],
  'a photo that was flagged, not checked, or sent by an older worker says so beside the wish');
SELECT is(pg_temp.decide('unsafe', true, 'explicit'), 'upheld', 'a person says no');
SELECT is(pg_temp.outcome('unsafe') ->> 'is', 'rejected', 'and the photo is not shown');

-- ---------------------------------------------------------------------------
-- The allowance: six a day, for photos and photo statuses together.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.asks('o'), 4, 'four of the day are used');
SELECT is(pg_temp.post('o', 's_asked', true), 'taken', 'a photo status can ask for a person too');
SELECT is(pg_temp.asks('o'), 5, 'out of the same allowance');
SELECT pg_temp.send('o', 'sixth', 3, true);
SELECT is(pg_temp.asks('o'), 6, 'the sixth wish of the day is the last');
CREATE FUNCTION pg_temp.take_back(p_who text, p_name text)
RETURNS void
LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(pg_temp.uid(p_who));
  SET LOCAL ROLE authenticated;
  PERFORM public.meet_remove_photo('key-189-remove-' || p_name, pg_temp.id(p_name));
  RESET ROLE;
END $fn$;
SELECT pg_temp.take_back('o', 'sixth');
SELECT is(pg_temp.send('o', 'seventh', 3, true), 'ERR_MEET_DAILY_LIMIT',
  'taking the photo back does not return the wish: the seventh is refused');
SELECT is(pg_temp.post('o', 's_seventh', true), 'ERR_MEET_DAILY_LIMIT', 'a status is no way round it');
SELECT is(
  (SELECT count(*)::int FROM public.meet_photos WHERE inbox_path = pg_temp.inbox('o', 'seventh'))
  + (SELECT count(k.key)::int FROM (VALUES ('photo', 'seventh'), ('status', 's_seventh')) x (what, name),
                                   pg_temp.remembered('o', x.what, x.name) k),
  0, 'a refusal leaves nothing behind');
SELECT is(pg_temp.send('o', 'seventh', 3, false), 'taken', 'so the same photo can be sent without the wish');
SELECT pg_temp.report('seventh');
SELECT is(pg_temp.outcome('seventh') ->> 'is', 'approved', 'and is decided like any other');
SELECT is(pg_temp.asks('v'), 0, 'nobody else''s day is touched');

-- Another time zone brings no new day, and neither does a new profile. The zone is the member's own to
-- write, and in these two it is never the same date.
CREATE FUNCTION pg_temp.move(p_who text, p_zone text)
RETURNS void
LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(pg_temp.uid(p_who));
  SET LOCAL ROLE authenticated;
  UPDATE public.profiles SET timezone = p_zone WHERE user_id = pg_temp.uid(p_who)::uuid;
  RESET ROLE;
END $fn$;
SELECT results_eq(
  $$SELECT c.window_start, c.window_secs, c.hits FROM private.rate_limit_counters c
    WHERE c.subject = pg_temp.uid('o')::uuid AND c.action = 'meet_ask_person'$$,
  $$VALUES (date_trunc('day', now(), 'UTC'), 86400, 6)$$, 'the day is the one of UTC, and the six are in it');
SELECT pg_temp.move('o', 'Etc/GMT+12');
SELECT is(pg_temp.send('o', 'west', 2, true), 'ERR_MEET_DAILY_LIMIT', 'a member who goes far west has the same day');
SELECT pg_temp.move('o', 'Etc/GMT-14');
SELECT is(pg_temp.send('o', 'east', 2, true), 'ERR_MEET_DAILY_LIMIT', 'and far east');
SELECT private.meet_erase_profile(pg_temp.uid('o')::uuid);
SELECT pg_temp.member('o', 'Ojo');
SELECT is(pg_temp.send('o', 'reborn', 1, true), 'ERR_MEET_DAILY_LIMIT', 'neither does deleting the profile and making a new one');
UPDATE private.rate_limit_counters SET window_start = window_start - interval '1 day'
WHERE subject = pg_temp.uid('o')::uuid AND action = 'meet_ask_person';
SELECT is(pg_temp.send('o', 'reborn', 1, true), 'taken', 'the next day does');

-- No setting, however wrong, takes the last way to a person away, breaks it, or opens it wide.
CREATE FUNCTION pg_temp.allowance(p_value jsonb)
RETURNS integer
LANGUAGE plpgsql AS $fn$
BEGIN
  UPDATE public.remote_config SET value = p_value WHERE key = 'meet.photos.ask_person_per_day';
  RETURN private.meet_person_asks_per_day();
END $fn$;
SELECT is(
  (SELECT array_agg(pg_temp.allowance(x.value) ORDER BY x.n)
   FROM unnest(ARRAY['3', '0', '-5', '2.4', '1e40', '"many"', 'null', '{}', '[3]', 'true']::jsonb[])
          WITH ORDINALITY x (value, n)),
  ARRAY[3, 1, 1, 2, 100, 6, 6, 6, 6, 6], 'the allowance is a whole number from 1 to 100, else six');
DELETE FROM public.remote_config WHERE key = 'meet.photos.ask_person_per_day';
SELECT is(private.meet_person_asks_per_day(), 6, 'and six with no setting at all');
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('meet.photos.ask_person_per_day', NULL, '6', false);

-- ---------------------------------------------------------------------------
-- One request is one request.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.asks('o'), 7, 'yesterday''s six and one of today');
SELECT is(pg_temp.send('o', 'reborn', 1, true), 'taken', 'the same request again is answered');
SELECT is((SELECT count(*)::int FROM public.meet_photos WHERE inbox_path = pg_temp.inbox('o', 'reborn')) || ' photo, '
          || pg_temp.asks('o') || ' wishes', '1 photo, 7 wishes', 'and is neither sent nor counted twice');
SELECT is(ARRAY[pg_temp.send('o', 'reborn', 1, false), pg_temp.send('o', 'reborn', 1)],
  ARRAY['ERR_IDEMPOTENCY_KEY_REUSED', 'ERR_IDEMPOTENCY_KEY_REUSED'],
  'a key that asked for a person does not stand for a request that does not');
SELECT is(ARRAY[pg_temp.send('o', 'plain', 2), pg_temp.send('o', 'plain', 2, false), pg_temp.send('o', 'plain', 2, true)],
  ARRAY['taken', 'taken', 'ERR_IDEMPOTENCY_KEY_REUSED'],
  'nor the other way round, while leaving the wish out and saying no are the same');

-- ---------------------------------------------------------------------------
-- Somebody whose only photo waits for a person is not shown, and not stuck.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.state_of(p_who text)
RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v_state jsonb;
BEGIN
  PERFORM pg_temp.act(pg_temp.uid(p_who));
  SET LOCAL ROLE authenticated;
  v_state := public.meet_get_state();
  RESET ROLE;
  RETURN (v_state #>> '{profile,status}') || CASE WHEN (v_state #>> '{profile,discoverable}')::boolean
                                                  THEN ', shown' ELSE ', not shown' END;
END $fn$;
SELECT is(pg_temp.state_of('n'), 'draft, not shown', 'a new member has no photo yet');
SELECT pg_temp.send('n', 'n_first', 0, true), pg_temp.send('r', 'r_first', 0, true);
SELECT is(pg_temp.state_of('n'), 'pending_review, not shown', 'with one on its way the sign-up is done, on their side');
SELECT pg_temp.report('n_first'), pg_temp.report('r_first');
SELECT is(pg_temp.outcome('n_first') #> '{case,0}',
  '{"review": "photo", "first_photo": true, "needs_person": "asked"}'::jsonb, 'it waits, as the first photo of a profile');
SELECT is(pg_temp.state_of('n'), 'pending_review, not shown', 'and nobody is shown meanwhile');
SELECT pg_temp.decide('n_first', false), pg_temp.decide('r_first', true, 'low_quality');
SELECT is(pg_temp.state_of('n'), 'active, shown', 'the person''s yes opens the profile');
SELECT is(pg_temp.state_of('r'), 'draft, not shown', 'a no puts the member back to the photo step');
SELECT is(pg_temp.send('r', 'r_second', 0), 'taken', 'where another photo can be sent to the same place');

-- ---------------------------------------------------------------------------
-- Photo statuses.
-- ---------------------------------------------------------------------------
-- How many statuses a day may have is tested in 79. Whether the far east, where this member still lives, has
-- a new day by now depends on the hour of the run.
UPDATE public.remote_config SET value = '10' WHERE key = 'meet.status.max_per_day' AND country_code IS NULL;
UPDATE public.meet_profiles SET photo_verified_at = now() WHERE id = pg_temp.id('o');
INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
VALUES (least(pg_temp.id('o'), pg_temp.id('v')), greatest(pg_temp.id('o'), pg_temp.id('v')),
        'mutual_like', now() + interval '24 hours');
SELECT pg_temp.post('o', 's_wish', true), pg_temp.post('o', 's_plain', false);
SELECT pg_temp.report('s_wish'), pg_temp.report('s_plain');
SELECT is(ARRAY[pg_temp.outcome('s_wish'), pg_temp.outcome('s_plain')],
  ARRAY['{"is": "pending_review", "case": [{"review": "photo", "needs_person": "asked"}]}',
        '{"is": "live", "case": null}']::jsonb[],
  'a clean status with the wish waits for a person, one without it is live');
SELECT is(ARRAY[pg_temp.sees('v', 's_wish'), pg_temp.sees('v', 's_plain')], ARRAY[false, true],
  'the match sees only the one that is live');
SELECT is(ARRAY[pg_temp.decide('s_wish', false), pg_temp.outcome('s_wish') ->> 'is'], ARRAY['overturned', 'live'],
  'until a person says yes');
SELECT is(ARRAY[pg_temp.post('o', 's_text', true, 'text'), pg_temp.post('v', 's_no_tick', true), pg_temp.post('x', 's_no_one', true),
                pg_temp.send('x', 'x_photo', 0, true)],
  ARRAY['ERR_INVALID_ARGUMENT', 'ERR_MEET_VERIFICATION_REQUIRED', 'ERR_MEET_ELIGIBILITY_REQUIRED',
        'ERR_MEET_ELIGIBILITY_REQUIRED'],
  'the wish is for a photo only, and opens no door that was closed');

-- ---------------------------------------------------------------------------
-- Automatic approval switched off, and on again: what is waiting for a person goes on waiting.
-- ---------------------------------------------------------------------------
UPDATE public.remote_config SET value = 'false'
WHERE key = 'meet.photos.auto_approve' AND country_code = 'NG';
SELECT pg_temp.send('v', 'v_wish', 1, true), pg_temp.send('v', 'v_plain', 2, false);
SELECT pg_temp.report('v_wish'), pg_temp.report('v_plain');
UPDATE public.meet_profiles SET photo_verified_at = now() WHERE id = pg_temp.id('v');
SELECT pg_temp.post('v', 'sv_wish', true), pg_temp.post('v', 'sv_plain');
SELECT pg_temp.report('sv_wish'), pg_temp.report('sv_plain');
SELECT is((SELECT array_agg(pg_temp.outcome(x) ->> 'is') FROM unnest(ARRAY['v_wish', 'v_plain', 'sv_wish', 'sv_plain']) x),
  array_fill('pending_review'::text, ARRAY[4]), 'where a person looks at every photo, all of them wait');
UPDATE public.remote_config SET value = 'true'
WHERE key = 'meet.photos.auto_approve' AND country_code = 'NG';
SELECT private.meet_auto_approve_backlog();
SELECT is((SELECT array_agg(pg_temp.outcome(x)) FROM unnest(ARRAY['v_wish', 'v_plain', 'sv_wish', 'sv_plain']) x),
  ARRAY['{"is": "pending_review", "case": [{"review": "photo", "first_photo": false, "needs_person": "asked"}]}',
        '{"is": "approved", "case": null}',
        '{"is": "pending_review", "case": [{"review": "photo", "needs_person": "asked"}]}',
        '{"is": "live", "case": null}']::jsonb[],
  'switching it on approves the clean ones, and not one whose owner asked for a person');

SELECT * FROM finish();
ROLLBACK;
