-- The blue tick belongs to the photos a selfie was compared with (20261230230000), and every selfie
-- gets an end (20261230230100). ADR-0072.
--
-- What has to hold: an approval remembers which photos it was compared with; the tick shows exactly as
-- long as the main photo others see is one of them, whichever way that photo changed (the member's
-- order, a photo taken away, the worker's check, staff, the backlog); it is back without a new selfie
-- when a compared photo is first again, but not after a person said that the face is not theirs; the
-- member is told once and may start again at once, and nobody is told so whom Meet would refuse;
-- staff cannot say yes to a photo they were not shown, whether their console names the photos or not;
-- and the members who had the tick before keep it on the photos of that day. A selfie nobody answers is
-- closed after its days and its picture erased, whoever it belongs to, unless a child-safety report
-- keeps it; one without a picture is closed after a day; neither is a refusal or a try.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(157);

-- ---------------------------------------------------------------------------
-- People and helpers.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE people (name text PRIMARY KEY, id uuid NOT NULL);
INSERT INTO people
SELECT u.name, ('c8800000-0000-4000-8000-1881880000' || lpad(u.n::text, 2, '0'))::uuid
FROM unnest(ARRAY['officer', 'moderator', 'viewer', 'ada', 'bola', 'chika', 'dayo', 'efe', 'femi',
                  'gozie', 'hauwa', 'ife', 'jide', 'kemi', 'lola', 'musa', 'ngozi', 'obi', 'pelumi',
                  'quadri', 'rita', 'sola', 'tolu', 'uche', 'vera', 'wale', 'xena', 'yemi', 'zara',
                  'amara', 'bayo', 'clara', 'dele', 'ebele', 'farida', 'gbenga', 'halima', 'ikenna',
                  'joke', 'kunle', 'lami', 'mide', 'nkem', 'ola', 'peju', 'remi', 'sade', 'tara',
                  'titi', 'ufoma', 'vivi', 'wura', 'abel', 'bisi'])
     WITH ORDINALITY u (name, n);
INSERT INTO auth.users (id, phone)
SELECT p.id, '23480018800' || right(p.id::text, 2) FROM people p;
UPDATE public.profiles SET country_code = 'NG' WHERE user_id IN (SELECT id FROM people);
INSERT INTO public.admin_users (user_id, roles, country_scope)
SELECT p.id, ARRAY[r.role]::public.admin_role[], ARRAY['NG']::char(2)[]
FROM people p JOIN (VALUES ('officer', 'verification_officer'), ('moderator', 'meet_moderator'))
     r (name, role) USING (name);
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.photo_verification', 'meet.statuses') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id) SELECT id FROM people;

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT SELECT ON people, ids TO authenticated;
CREATE FUNCTION pg_temp.uid(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM people WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.ids(VARIADIC p_names text[]) RETURNS uuid[] LANGUAGE sql AS $fn$
  SELECT array_agg(i.id ORDER BY n.o) FROM unnest(p_names) WITH ORDINALITY n (name, o)
  JOIN ids i USING (name);
$fn$;

-- Acts as this person, with a second factor entered just now (only staff functions ask for it).
CREATE FUNCTION pg_temp.act(p_name text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims', jsonb_build_object(
    'sub', pg_temp.uid(p_name), 'role', 'authenticated', 'aal', 'aal2',
    'amr', jsonb_build_array(jsonb_build_object('method', 'totp',
             'timestamp', extract(epoch FROM now())::bigint)))::text, true);
  SELECT NULL::void;
$fn$;

-- A member of Meet with an area and no photo yet.
CREATE FUNCTION pg_temp.member(p_name text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (pg_temp.uid(p_name), 'eligible', '1994-04-04', 1) ON CONFLICT (user_id) DO NOTHING;
  INSERT INTO public.consents (user_id, kind, granted) VALUES (pg_temp.uid(p_name), 'biometric', true);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash, area_point,
                                    area_set_at, area_city_code)
  VALUES (pg_temp.uid(p_name), 'NG', initcap(p_name), v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day', 'lagos')
  RETURNING id INTO v_profile;
  INSERT INTO ids VALUES (p_name, v_profile)
  ON CONFLICT (name) DO UPDATE SET id = EXCLUDED.id;
  RETURN v_profile;
END $fn$;

-- A photo as the worker leaves it, called <member>_<label>.
CREATE FUNCTION pg_temp.photo(p_name text, p_label text, p_position integer,
                              p_status text DEFAULT 'approved', p_created timestamptz DEFAULT now())
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_id      uuid := gen_random_uuid();
  v_profile uuid := pg_temp.id(p_name);
BEGIN
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                  height, mime, status, created_at)
  VALUES (v_id, v_profile, p_position, v_profile || '/p/' || v_id || '.jpg',
          v_profile || '/pt/' || v_id || '.jpg', sha256(convert_to(v_id::text, 'UTF8')), 1080, 1350,
          'image/jpeg', p_status, p_created);
  INSERT INTO ids VALUES (p_name || '_' || p_label, v_id);
  PERFORM private.meet_refresh_profile(v_profile);
  RETURN v_id;
END $fn$;

-- A photo the member sends from the app, still to be looked at by the worker.
CREATE FUNCTION pg_temp.send(p_name text, p_label text, p_position integer)
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_main  text := pg_temp.uid(p_name) || '/' || gen_random_uuid() || '.jpg';
  v_thumb text := pg_temp.uid(p_name) || '/' || gen_random_uuid() || '.jpg';
  v_id    uuid;
BEGIN
  PERFORM pg_temp.act(p_name);
  INSERT INTO storage.objects (bucket_id, name) VALUES ('meet-inbox', v_main), ('meet-inbox', v_thumb);
  v_id := (public.meet_submit_photo('key-188-send-' || p_name || '-' || p_label, v_main, v_thumb,
                                    p_position) ->> 'photo_id')::uuid;
  INSERT INTO ids VALUES (p_name || '_' || p_label, v_id);
  RETURN v_id;
END $fn$;

-- The worker's report about it: nothing found, or something a person has to look at.
CREATE FUNCTION pg_temp.check_photo(p_photo text, p_clean boolean DEFAULT true)
RETURNS text LANGUAGE sql AS $fn$
  SELECT public.gateway_meet_media_ingested('photo', ph.id,
           ph.profile_id || '/p/' || ph.id || '.jpg', ph.profile_id || '/pt/' || ph.id || '.jpg',
           encode(sha256(convert_to(ph.id::text, 'UTF8')), 'hex'), 1080, 1350, 'image/jpeg',
           jsonb_build_object('main', l.levels, 'thumb', l.levels))::text
  FROM public.meet_photos ph,
       (SELECT jsonb_build_object('adult', CASE WHEN p_clean THEN 'VERY_UNLIKELY' ELSE 'LIKELY' END,
                                  'spoof', 'UNLIKELY', 'medical', 'UNLIKELY',
                                  'violence', 'VERY_UNLIKELY', 'racy', 'UNLIKELY') AS levels) l
  WHERE ph.id = pg_temp.id(p_photo);
  SELECT ph.status FROM public.meet_photos ph WHERE ph.id = pg_temp.id(p_photo);
$fn$;

-- The time at which that check ended, and at which a person decided about a photo it held back. (Here
-- everything has the one `now()` of this transaction, while the audit log has the time of the clock.)
CREATE FUNCTION pg_temp.checked_at(p_photo text, p_at timestamptz, p_decided timestamptz DEFAULT NULL)
RETURNS void LANGUAGE sql AS $fn$
  UPDATE public.moderation_cases SET created_at = p_at
  WHERE subject_kind = 'meet_photo' AND subject_id = pg_temp.id(p_photo)::text;
  UPDATE public.meet_photos ph
  SET reviewed_at = CASE WHEN EXISTS (SELECT 1 FROM public.moderation_cases c
                                      WHERE c.subject_kind = 'meet_photo' AND c.subject_id = ph.id::text)
                         THEN p_decided ELSE p_at END
  WHERE ph.id = pg_temp.id(p_photo);
$fn$;

-- The member's new order, as the app sends it.
CREATE FUNCTION pg_temp.reorder(p_name text, p_key text, VARIADIC p_photos text[])
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_name);
  PERFORM public.meet_reorder_photos('key-188-order-' || p_key, pg_temp.ids(VARIADIC p_photos));
END $fn$;
CREATE FUNCTION pg_temp.remove(p_name text, p_photo text) RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_name);
  PERFORM public.meet_remove_photo('key-188-remove-' || p_photo, pg_temp.id(p_photo));
END $fn$;

-- A selfie sent for review, called <member>_<label>.
CREATE FUNCTION pg_temp.selfie(p_name text, p_label text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_id   uuid;
  v_path text;
BEGIN
  PERFORM pg_temp.act(p_name);
  v_id := (public.meet_verification_pose('key-188-pose-' || p_name || '-' || p_label)
             ->> 'verification_id')::uuid;
  v_path := pg_temp.uid(p_name) || '/' || v_id || '.jpg';
  INSERT INTO storage.objects (bucket_id, name) VALUES ('meet-verify', v_path);
  PERFORM public.meet_submit_verification('key-188-selfie-' || p_name || '-' || p_label, v_id, v_path);
  INSERT INTO ids VALUES (p_name || '_' || p_label, v_id);
  RETURN v_id;
END $fn$;

-- The officer's answer, in the words of the console that is there today (four arguments).
CREATE FUNCTION pg_temp.decide(p_attempt text, p_approve boolean, p_reason text DEFAULT NULL,
                               p_who text DEFAULT 'officer')
RETURNS jsonb LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_who);
  RETURN public.admin_meet_decide_verification(
    p_idempotency_key => 'key-188-decide-' || p_attempt, p_verification_id => pg_temp.id(p_attempt),
    p_approve => p_approve, p_reason_code => p_reason);
END $fn$;

-- A member with two photos and the tick.
CREATE FUNCTION pg_temp.ticked(p_name text) RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.member(p_name);
  PERFORM pg_temp.photo(p_name, 'one', 0);
  PERFORM pg_temp.photo(p_name, 'two', 1);
  PERFORM pg_temp.selfie(p_name, 'selfie');
  PERFORM pg_temp.decide(p_name || '_selfie', true);
END $fn$;

-- The tick, and what the member was told about it since the start, oldest first.
CREATE FUNCTION pg_temp.tick(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT CASE WHEN mp.photo_verified_at IS NULL THEN 'none' ELSE 'tick' END || ' | ' ||
         coalesce((SELECT string_agg(replace(n.body_key, 'notification.meet.verification.', ''), ', '
                                     ORDER BY n.id)
                   FROM public.notifications n
                   WHERE n.user_id = mp.user_id
                     AND n.title_key = 'notification.meet.verification.title'), 'nothing')
  FROM public.meet_profiles mp WHERE mp.user_id = pg_temp.uid(p_name);
$fn$;
CREATE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  EXECUTE p_sql;
  RETURN 'done';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;

SELECT pg_temp.member('viewer');
SELECT pg_temp.photo('viewer', 'one', 0);

-- ---------------------------------------------------------------------------
-- Who may do what.
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT array_agg(DISTINCT p.proname::text ORDER BY p.proname::text)
   FROM pg_proc p, unnest(ARRAY['anon', 'authenticated', 'service_role']) r (role)
   WHERE p.pronamespace = 'private'::regnamespace
     AND p.proname IN ('meet_main_photo', 'meet_may_take_selfie', 'meet_ask_for_selfie',
                       'meet_refresh_tick', 'meet_photo_shown_from', 'meet_approve_verification',
                       'meet_adopt_ticks', 'meet_verification_daily')
     AND has_function_privilege(r.role, p.oid, 'EXECUTE')),
  NULL, 'the rule, the approval, the daily job and their helpers are nobody''s to call');
SELECT is(
  (SELECT array_agg(p.oid::regprocedure::text) FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'admin_meet_decide_verification'),
  ARRAY['admin_meet_decide_verification(text,uuid,boolean,text,uuid[])'],
  'there is one decision function, so a call without the photos is never ambiguous');
SELECT ok(
  has_function_privilege('authenticated',
    'public.admin_meet_decide_verification(text,uuid,boolean,text,uuid[])', 'EXECUTE')
  AND NOT has_function_privilege('anon',
    'public.admin_meet_decide_verification(text,uuid,boolean,text,uuid[])', 'EXECUTE'),
  'signed-in staff reach it, and nobody without an account');
SELECT is(
  (SELECT string_agg(r.role || ' ' || p.privilege || ' ' || c.name, ', ')
   FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) r (role),
        unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'REFERENCES']) p (privilege),
        (VALUES ('public.meet_profiles', 'photo_verification_id'),
                ('public.meet_verifications', 'compared_photo_ids')) c (relation, name)
   WHERE has_column_privilege(r.role, c.relation, c.name, p.privilege)),
  NULL, 'and no role reads or writes the two new columns');

-- The rule is a function that has to be called. One that changes a photo and forgets it fails here.
CREATE TEMP VIEW photo_writers AS
SELECT p.oid::regprocedure::text AS name, p.prosrc ~ 'meet_refresh_(profile|tick)\(' AS asks
FROM pg_proc p
WHERE p.pronamespace IN ('public'::regnamespace, 'private'::regnamespace)
  AND p.prosrc ~* '(insert into|update|delete from)\s+(only\s+)?public\.meet_photos\M';
SELECT is((SELECT array_agg(w.name ORDER BY w.name) FROM photo_writers w WHERE NOT w.asks), NULL,
  'every function that writes a photo asks the rule afterwards');
SELECT cmp_ok((SELECT count(*)::int FROM photo_writers), '>=', 7, 'and this file knows how to find them');
-- A function that takes the tick for a reason of its own has to empty `photo_verification_id` too, or
-- the rule brings the tick back. Think of it before this list grows.
SELECT is(
  (SELECT array_agg(p.oid::regprocedure::text ORDER BY p.oid::regprocedure::text COLLATE "C")
   FROM pg_proc p
   WHERE p.pronamespace IN ('public'::regnamespace, 'private'::regnamespace)
     AND p.prosrc ~ 'photo_verified_at\s*='),
  ARRAY['admin_meet_decide_verification(text,uuid,boolean,text,uuid[])',
        'private.meet_approve_verification(uuid,uuid[],uuid)', 'private.meet_refresh_tick(uuid)'],
  'three functions write the tick itself: the officer''s answer, the approval and the rule');

-- ---------------------------------------------------------------------------
-- An approval remembers its photos.
-- ---------------------------------------------------------------------------
SELECT pg_temp.member('ada');
SELECT pg_temp.photo('ada', 'one', 0);
SELECT pg_temp.photo('ada', 'two', 1);
SELECT pg_temp.photo('ada', 'refused', 4, 'rejected');
SELECT pg_temp.selfie('ada', 'selfie');
SELECT is(pg_temp.decide('ada_selfie', true),
  jsonb_build_object('verification_id', pg_temp.id('ada_selfie'), 'status', 'approved',
                     'verified', true, 'can_try_again', true),
  'today''s console approves with the four arguments it knows, and reads that the tick shows');
SELECT results_eq(
  $$SELECT v.compared_photo_ids, mp.photo_verification_id = v.id, mp.photo_verified_at = v.decided_at
    FROM public.meet_verifications v JOIN public.meet_profiles mp USING (user_id)
    WHERE v.id = pg_temp.id('ada_selfie')$$,
  $$VALUES (pg_temp.ids('ada_one', 'ada_two'), true, true)$$,
  'the approval keeps the photos that could be seen, in their order, and the profile keeps the approval');
SELECT is(private.meet_card(pg_temp.id('viewer'), pg_temp.id('ada'), 'full') ->> 'verified', 'true',
  'and others see the tick');
SELECT throws_ok(
  $$UPDATE public.meet_verifications SET status = 'expired', decided_at = NULL
    WHERE id = pg_temp.id('ada_selfie')$$,
  '23514', NULL, 'only an approval can carry compared photos');

-- ---------------------------------------------------------------------------
-- The member's own order.
-- ---------------------------------------------------------------------------
SELECT pg_temp.reorder('ada', 'ada-1', 'ada_two', 'ada_one');
SELECT is(pg_temp.tick('ada'), 'tick | approved',
  'another order among the compared photos changes nothing');
SELECT pg_temp.send('ada', 'three', 2);
SELECT is(pg_temp.check_photo('ada_three'), 'approved', 'a third photo is checked and approved');
SELECT is(pg_temp.tick('ada'), 'tick | approved', 'which changes nothing while it is not the first');

SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
SELECT is(
  (SELECT jsonb_build_object('verified', r -> 'profile' -> 'verified', 'compared',
            (SELECT jsonb_agg(p -> 'compared' ORDER BY p ->> 'position') FROM jsonb_array_elements(r -> 'photos') p),
            'verification', r -> 'verification')
   FROM (SELECT public.meet_get_my_profile() AS r) q),
  '{"verified": true, "compared": [true, true, false, false],
    "verification": {"main_photo_changed": false, "in_review": false}}'::jsonb,
  'the member''s app reads which photos carry the tick, so it can say beforehand what a new first photo does');
SELECT is(
  (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(public.meet_get_my_profile()) k),
  ARRAY['catalogue', 'photos', 'prefs', 'privacy', 'profile', 'prompts', 'verification'],
  'and everything older apps read is still there');
SELECT lives_ok($$SELECT public.meet_reorder_photos('key-188-order-ada-2',
                    pg_temp.ids('ada_three', 'ada_two', 'ada_one'))$$,
  'the member puts the new photo first');
RESET ROLE;
SELECT is(pg_temp.tick('ada'), 'none | approved, photo_changed',
  'the tick goes in the same moment, and the member is told once');
SELECT is(
  (SELECT jsonb_build_object('kind', n.kind, 'title', n.title_key, 'link', n.deep_link, 'params', n.params)
   FROM public.notifications n WHERE n.user_id = pg_temp.uid('ada') ORDER BY n.id DESC LIMIT 1),
  '{"kind": "meet_account", "title": "notification.meet.verification.title",
    "link": "/meet/me/verify", "params": {}}'::jsonb,
  'the notice leads to the selfie page and carries nothing else');
SELECT is(
  (SELECT jsonb_build_object('lite', private.meet_card(pg_temp.id('viewer'), mp.id, 'lite') -> 'verified',
                             'full', private.meet_card(pg_temp.id('viewer'), mp.id, 'full') -> 'verified',
                             'explore', private.meet_card(pg_temp.id('viewer'), mp.id, 'explore') -> 'verified',
                             'own', private.meet_own_profile_json(mp.id) -> 'verified')
   FROM public.meet_profiles mp WHERE mp.id = pg_temp.id('ada')),
  '{"lite": false, "full": false, "explore": false, "own": false}'::jsonb,
  'every screen that shows the tick stops showing it');
SELECT is(
  (SELECT count(*)::int || ':' || string_agg(v.status, ',') FROM public.meet_verifications v
   WHERE v.user_id = pg_temp.uid('ada')), '1:approved',
  'nothing is written that would count as a try');
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_my_profile() -> 'verification',
  '{"main_photo_changed": true, "in_review": false}'::jsonb, 'the app knows why the tick is away');
SELECT is(public.meet_get_state() -> 'profile' ->> 'verified', 'false', 'and so does an older one');
SELECT throws_ok(
  $$SELECT public.meet_post_status('key-188-status-000001', 'photo', NULL, NULL,
      pg_temp.uid('ada') || '/c8800000-0000-4000-8000-188188188101.jpg',
      pg_temp.uid('ada') || '/c8800000-0000-4000-8000-188188188102.jpg', 'matches')$$,
  'P0001', 'ERR_MEET_VERIFICATION_REQUIRED', 'photo statuses still need the tick');
RESET ROLE;

-- Going back.
SELECT pg_temp.reorder('ada', 'ada-3', 'ada_one', 'ada_three', 'ada_two');
SELECT is(pg_temp.tick('ada'), 'tick | approved, photo_changed',
  'with a compared photo first again the tick is back, without a new selfie');
SELECT is((SELECT mp.photo_verified_at = v.decided_at FROM public.meet_profiles mp
           JOIN public.meet_verifications v ON v.id = mp.photo_verification_id
           WHERE mp.id = pg_temp.id('ada')), true, 'from the day of the comparison');
SELECT pg_temp.reorder('ada', 'ada-4', 'ada_three', 'ada_one', 'ada_two');
SELECT is(pg_temp.tick('ada'), 'none | approved, photo_changed',
  'to and fro on one day is one notice');
-- On the first day of a month yesterday has no partition in a new database.
CREATE TABLE public.notifications_backdated PARTITION OF public.notifications DEFAULT;
UPDATE public.notifications SET created_at = now() - interval '25 hours'
WHERE user_id = pg_temp.uid('ada');
SELECT pg_temp.reorder('ada', 'ada-5', 'ada_two', 'ada_one', 'ada_three');
SELECT pg_temp.reorder('ada', 'ada-6', 'ada_three', 'ada_two', 'ada_one');
SELECT is(pg_temp.tick('ada'), 'none | approved, photo_changed, photo_changed',
  'another day it is said again');
SELECT is(
  pg_temp.err($$SELECT public.meet_verification_pose('key-188-pose-ada-again')$$), 'done',
  'and a new selfie can be started at once');
SELECT is(
  (SELECT count(*)::int FROM public.meet_photos ph JOIN public.meet_profiles mp ON mp.id = ph.profile_id
   WHERE mp.user_id = pg_temp.uid('ada') AND ph.status = 'approved'), 3,
  'the photos themselves are untouched');

-- A new comparison, and then another first photo on the same day: the last word was "verified".
SELECT pg_temp.checked_at('ada_three', now() - interval '1 hour');
SELECT pg_temp.selfie('ada', 'selfie2');
SELECT pg_temp.decide('ada_selfie2', true);
SELECT is(pg_temp.tick('ada'), 'tick | approved, photo_changed, photo_changed, approved',
  'the new selfie, compared with the photos of today, brings the tick to the new first photo');
SELECT pg_temp.photo('ada', 'four', 3);
SELECT pg_temp.reorder('ada', 'ada-7', 'ada_four', 'ada_three', 'ada_two', 'ada_one');
SELECT is(pg_temp.tick('ada'),
  'none | approved, photo_changed, photo_changed, approved, photo_changed',
  'after a yes the next change is told again, on the same day as well');
SELECT pg_temp.selfie('ada', 'selfie3');
SELECT pg_temp.reorder('ada', 'ada-8', 'ada_one', 'ada_four', 'ada_three', 'ada_two');
UPDATE public.notifications SET created_at = now() - interval '25 hours'
WHERE user_id = pg_temp.uid('ada');
SELECT pg_temp.reorder('ada', 'ada-9', 'ada_four', 'ada_one', 'ada_three', 'ada_two');
SELECT is(pg_temp.tick('ada'),
  'none | approved, photo_changed, photo_changed, approved, photo_changed',
  'nobody is asked for a selfie while one waits for its answer');
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_my_profile() -> 'verification',
  '{"main_photo_changed": true, "in_review": true}'::jsonb, 'and the app reads that one is on its way');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The other ways a main photo changes.
-- ---------------------------------------------------------------------------

-- Taking photos away, and the worker's check.
SELECT pg_temp.ticked('bola');
SELECT pg_temp.remove('bola', 'bola_one');
SELECT is(pg_temp.tick('bola'), 'tick | approved',
  'the first photo is taken away and a compared one is next: the tick stays');
SELECT pg_temp.send('bola', 'new', 0);
SELECT is(
  (SELECT string_agg(ph.position || ' ' || ph.status, ', ' ORDER BY ph.position) FROM public.meet_photos ph
   WHERE ph.profile_id = pg_temp.id('bola') AND ph.status <> 'removed'), '0 processing, 1 approved',
  'a new photo is sent for the first place');
SELECT is(pg_temp.tick('bola'), 'tick | approved', 'and the tick stays while it is being checked');
SELECT is(pg_temp.check_photo('bola_new'), 'approved', 'the worker finds nothing');
SELECT is(pg_temp.tick('bola'), 'none | approved, photo_changed',
  'so others see the new photo, and the tick goes in that moment');
SELECT pg_temp.remove('bola', 'bola_new');
SELECT is(pg_temp.tick('bola'), 'tick | approved, photo_changed',
  'taking the new photo away brings the compared one, and the tick, back');
SELECT pg_temp.send('bola', 'broken', 0);
SELECT public.gateway_meet_media_failed('photo', pg_temp.id('bola_broken'), 'corrupt');
SELECT is((SELECT ph.status FROM public.meet_photos ph WHERE ph.id = pg_temp.id('bola_broken')),
  'failed', 'a photo the worker cannot read');
SELECT is(pg_temp.tick('bola'), 'tick | approved, photo_changed', 'changes nothing');

-- The only photo is taken away: nobody sees anything, so the tick waits for the next one.
SELECT pg_temp.remove('bola', 'bola_two');
SELECT is(pg_temp.tick('bola') || ' | ' || (SELECT status FROM public.meet_profiles
                                            WHERE id = pg_temp.id('bola')),
  'tick | approved, photo_changed | draft', 'without any photo there is nothing to correct');
SELECT pg_temp.send('bola', 'last', 0);
SELECT pg_temp.check_photo('bola_last');
SELECT is(split_part(pg_temp.tick('bola'), ' | ', 1), 'none', 'the next photo nobody compared takes it');

-- Staff: a photo that waited for a person is approved, on the photo page and on the case page.
SELECT pg_temp.ticked('chika');
SELECT pg_temp.remove('chika', 'chika_one');
SELECT pg_temp.send('chika', 'new', 0);
SELECT is(pg_temp.check_photo('chika_new', false), 'pending_review', 'a photo that a person has to see');
SELECT is(pg_temp.tick('chika'), 'tick | approved', 'takes nothing while it waits');
SELECT pg_temp.act('moderator');
SELECT is(public.admin_meet_decide_photo('key-188-photo-000001', pg_temp.id('chika_new'), true, NULL)
            ->> 'status', 'approved', 'a moderator approves it');
SELECT is(pg_temp.tick('chika'), 'none | approved, photo_changed', 'and the tick goes');
SELECT is(public.admin_meet_decide_photo('key-188-photo-000002', pg_temp.id('chika_new'), false,
            'not_you') ->> 'status', 'removed', 'a moderator takes the same photo down');
SELECT is(pg_temp.tick('chika'), 'tick | approved, photo_changed',
  'and the compared one is first again, with its tick');

SELECT pg_temp.ticked('dayo');
SELECT pg_temp.remove('dayo', 'dayo_one');
SELECT pg_temp.send('dayo', 'new', 0);
SELECT pg_temp.check_photo('dayo_new', false);
SELECT pg_temp.act('moderator');
SELECT is(public.admin_meet_decide_case('key-188-case-0000001',
            (SELECT c.id FROM public.moderation_cases c
             WHERE c.subject_kind = 'meet_photo' AND c.subject_id = pg_temp.id('dayo_new')::text
               AND c.status = 'open'), false, NULL) ->> 'status',
  'overturned', 'a moderator clears the case of a waiting photo');
SELECT is(pg_temp.tick('dayo'), 'none | approved, photo_changed', 'and the tick goes there as well');

-- Staff take the compared photo down, and one nobody compared moves up.
SELECT pg_temp.ticked('efe');
SELECT pg_temp.remove('efe', 'efe_two');
SELECT pg_temp.photo('efe', 'later', 3);
SELECT is(pg_temp.tick('efe'), 'tick | approved', 'one compared photo first, another photo behind it');
SELECT pg_temp.act('moderator');
SELECT public.admin_meet_decide_photo('key-188-photo-000003', pg_temp.id('efe_one'), false, 'explicit');
SELECT is(pg_temp.tick('efe'), 'none | approved, photo_changed',
  'taken down by staff, the next photo is first and the tick goes');

-- The backlog, over two people in one run.
SELECT pg_temp.ticked('femi');
SELECT pg_temp.ticked('gozie');
UPDATE public.remote_config SET value = 'false' WHERE key = 'meet.photos.auto_approve';
SELECT pg_temp.remove('femi', 'femi_one');
SELECT pg_temp.send('femi', 'new', 0);
SELECT pg_temp.remove('gozie', 'gozie_one');
SELECT pg_temp.send('gozie', 'new', 0);
SELECT is(pg_temp.check_photo('femi_new') || ', ' || pg_temp.check_photo('gozie_new'),
  'pending_review, pending_review', 'two photos wait where a person looks at every one');
UPDATE public.remote_config SET value = 'true'
WHERE key = 'meet.photos.auto_approve' AND country_code = 'NG';
SELECT is(private.meet_auto_approve_backlog() ->> 'photos', '2', 'the backlog approves both');
SELECT is(pg_temp.tick('femi') || '; ' || pg_temp.tick('gozie'),
  'none | approved, photo_changed; none | approved, photo_changed', 'and both ticks go, each with its notice');

-- A photo that waited when the selfie was compared: staff saw it, so it carries the tick.
SELECT pg_temp.member('ife');
SELECT pg_temp.photo('ife', 'one', 0, 'pending_review');
SELECT pg_temp.selfie('ife', 'selfie');
SELECT is(pg_temp.decide('ife_selfie', true) ->> 'verified', 'true',
  'a selfie is compared while the only photo waits for its check');
SELECT pg_temp.act('moderator');
SELECT public.admin_meet_decide_photo('key-188-photo-000004', pg_temp.id('ife_one'), true, NULL);
SELECT is(pg_temp.tick('ife'), 'tick | approved', 'the photo is approved later and the tick stays');

-- A new country, and a new profile.
SELECT pg_temp.ticked('hauwa');
SELECT pg_temp.act('hauwa');
SELECT public.change_my_country('key-188-country-000001', 'RW');
SELECT is(pg_temp.tick('hauwa'), 'tick | approved', 'another country does not change the photo');
SELECT public.meet_delete_profile('key-188-delete-000001');
SELECT pg_temp.member('hauwa');
SELECT pg_temp.photo('hauwa', 'again', 0);
SELECT is(
  (SELECT jsonb_build_object('tick', split_part(pg_temp.tick('hauwa'), ' | ', 1),
                             'approval', mp.photo_verification_id)
   FROM public.meet_profiles mp WHERE mp.id = pg_temp.id('hauwa')),
  '{"tick": "none", "approval": null}'::jsonb,
  'a profile that is made again starts without the old tick and without the old approval');

-- ---------------------------------------------------------------------------
-- Staff say yes only to what they were shown.
-- ---------------------------------------------------------------------------
SELECT pg_temp.member('jide');
SELECT pg_temp.photo('jide', 'one', 1);
SELECT pg_temp.selfie('jide', 'selfie');
UPDATE public.meet_verifications SET submitted_at = now() - interval '2 hours'
WHERE id = pg_temp.id('jide_selfie');
UPDATE public.meet_photos SET created_at = now() - interval '3 hours' WHERE id = pg_temp.id('jide_one');
SELECT pg_temp.photo('jide', 'new', 0, 'approved', now() - interval '1 hour');
SELECT pg_temp.act('officer');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.admin_meet_decide_verification('key-188-shown-000001', pg_temp.id('jide_selfie'),
                                                 true, NULL, pg_temp.ids('jide_one'))$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION',
  'the first photo changed while the officer was looking: no yes, look again');
SELECT throws_ok(
  $$SELECT public.admin_meet_decide_verification('key-188-shown-000002', pg_temp.id('jide_selfie'),
                                                 true, NULL, pg_temp.ids('jide_new', 'ada_one'))$$,
  'P0001', 'ERR_MEET_PHOTO_NOT_FOUND', 'somebody else''s photo is not one of this member''s');
SELECT throws_ok(
  $$SELECT public.admin_meet_decide_verification('key-188-shown-000003', pg_temp.id('jide_selfie'),
                                                 true, NULL, '{}')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a yes to no photo at all is none');
SELECT throws_ok(
  $$SELECT public.admin_meet_decide_verification('key-188-shown-000004', pg_temp.id('jide_selfie'),
                                                 true, NULL, ARRAY[pg_temp.id('jide_new'), NULL])$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'nor to one without an id');
SELECT throws_ok(
  $$SELECT public.admin_meet_decide_verification('key-188-shown-000005', pg_temp.id('jide_selfie'),
      true, NULL, (SELECT array_agg(pg_temp.id('jide_new')) FROM generate_series(1, 21)))$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'nor to an endless list');
RESET ROLE;
SELECT is(
  (SELECT count(*)::int FROM audit.log l
   WHERE l.target_table = 'public.meet_verifications' AND l.target_id = pg_temp.id('jide_selfie')::text),
  0, 'and the audit log does not name a yes that was none');
SELECT is((SELECT v.status || ' | ' || pg_temp.tick('jide') FROM public.meet_verifications v
           WHERE v.id = pg_temp.id('jide_selfie')), 'submitted | none | nothing',
  'after all of that the selfie still waits and nothing was said');
SELECT pg_temp.act('jide');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.admin_meet_decide_verification('key-188-shown-000006', pg_temp.id('jide_selfie'),
                                                 true, NULL, pg_temp.ids('jide_new'))$$,
  '42501', 'ERR_PERMISSION_DENIED', 'the member cannot say it for themselves');
RESET ROLE;
SELECT pg_temp.act('officer');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_decide_verification('key-188-shown-000007', pg_temp.id('jide_selfie'),
            true, NULL, pg_temp.ids('jide_new')) - 'verification_id',
  '{"status": "approved", "verified": true, "can_try_again": true}'::jsonb,
  'shown the photo of now, the officer says yes');
SELECT is(public.admin_meet_decide_verification('key-188-shown-000007', pg_temp.id('jide_selfie'),
            true, NULL, pg_temp.ids('jide_new')) ->> 'verified', 'true',
  'the same key answers the same');
SELECT throws_ok(
  $$SELECT public.admin_meet_decide_verification('key-188-shown-000007', pg_temp.id('jide_selfie'),
                                                 true, NULL, pg_temp.ids('jide_one', 'jide_new'))$$,
  'P0001', 'ERR_IDEMPOTENCY_KEY_REUSED', 'and not for other photos');
RESET ROLE;
SELECT is((SELECT v.compared_photo_ids FROM public.meet_verifications v
           WHERE v.id = pg_temp.id('jide_selfie')), pg_temp.ids('jide_new'),
  'only the photo that was shown is remembered');
SELECT pg_temp.reorder('jide', 'jide-1', 'jide_one', 'jide_new');
SELECT is(pg_temp.tick('jide'), 'none | approved, photo_changed', 'so the other one does not carry the tick');

-- A console that does not say what it showed, and a first photo nobody has seen on the list.
SELECT pg_temp.member('kemi');
SELECT pg_temp.photo('kemi', 'one', 1);
SELECT pg_temp.selfie('kemi', 'selfie');
UPDATE public.meet_verifications SET submitted_at = now() - interval '2 hours'
WHERE id = pg_temp.id('kemi_selfie');
UPDATE public.meet_photos SET created_at = now() - interval '3 hours' WHERE id = pg_temp.id('kemi_one');
SELECT pg_temp.photo('kemi', 'new', 0, 'approved', now() - interval '1 hour');
SELECT is(pg_temp.decide('kemi_selfie', true) - 'verification_id',
  '{"status": "approved", "verified": false, "can_try_again": true}'::jsonb,
  'a photo sent after the selfie was on no list this officer has read, and the answer says that no tick shows');
SELECT is(pg_temp.tick('kemi'), 'none | photo_changed',
  'the member is asked for a new selfie instead of being told that they are verified');
SELECT pg_temp.remove('kemi', 'kemi_new');
SELECT is(pg_temp.tick('kemi'), 'tick | photo_changed', 'and has the tick as soon as the compared photo is first');
SELECT pg_temp.remove('kemi', 'kemi_one');
SELECT pg_temp.selfie('kemi', 'selfie2');
SELECT is(pg_temp.err($$SELECT pg_temp.decide('kemi_selfie2', true)$$), 'ERR_MEET_PHOTO_NOT_FOUND',
  'without any photo there is nothing to compare a selfie with');
SELECT is((SELECT v.status FROM public.meet_verifications v WHERE v.id = pg_temp.id('kemi_selfie2')),
  'submitted', 'and the selfie goes on waiting');
SELECT pg_temp.act('officer');
SELECT is(
  public.admin_meet_decide_verification('key-188-shown-000008', pg_temp.id('kemi_selfie2'), false,
                                        'not_clear', '{}') ->> 'status',
  'rejected', 'a no needs no photos, and what the console sends about them is not looked at');

-- What the list shows next to a waiting selfie, read by this person.
CREATE FUNCTION pg_temp.listed(p_who text, p_attempt text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_names text;
BEGIN
  PERFORM pg_temp.act(p_who);
  SELECT string_agg(i.name || ' ' || (ph.j ->> 'status'), ', ' ORDER BY ph.o) INTO v_names
  FROM public.admin_meet_verification_queue(200) q,
       jsonb_array_elements(q -> 'photos') WITH ORDINALITY ph (j, o)
  JOIN ids i ON i.id = (ph.j ->> 'photo_id')::uuid
  WHERE (q ->> 'verification_id')::uuid = pg_temp.id(p_attempt);
  RETURN v_names;
END $fn$;
CREATE FUNCTION pg_temp.compared(p_attempt text) RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce(string_agg(i.name, ', ' ORDER BY c.o), 'nothing')
  FROM public.meet_verifications v, unnest(v.compared_photo_ids) WITH ORDINALITY c (id, o)
  JOIN ids i ON i.id = c.id
  WHERE v.id = pg_temp.id(p_attempt);
$fn$;

-- A photo that was still being checked when the officer read the list, and was let through before the yes.
SELECT pg_temp.member('farida');
SELECT pg_temp.photo('farida', 'one', 0, 'approved', now() - interval '10 days');
SELECT pg_temp.send('farida', 'new', 1);
SELECT pg_temp.reorder('farida', 'farida-1', 'farida_new', 'farida_one');
SELECT pg_temp.selfie('farida', 'selfie');
SELECT is(pg_temp.listed('officer', 'farida_selfie'), 'farida_one approved',
  'a photo that is still being checked is not on the list');
SELECT is(pg_temp.check_photo('farida_new'), 'approved', 'a moment later it has passed, and is the first one');
SELECT pg_temp.checked_at('farida_new', clock_timestamp());
SELECT is(pg_temp.decide('farida_selfie', true) - 'verification_id',
  '{"status": "approved", "verified": false, "can_try_again": true}'::jsonb,
  'a yes without photo ids says nothing about it');
SELECT is(pg_temp.compared('farida_selfie') || '; ' || pg_temp.tick('farida'),
  'farida_one; none | photo_changed',
  'the approval is about the photo that was listed, and the member is asked for a new selfie');
SELECT pg_temp.reorder('farida', 'farida-2', 'farida_one', 'farida_new');
SELECT is(pg_temp.tick('farida'), 'tick | photo_changed', 'whose tick shows as soon as it is first');

-- A newcomer: two photos and the selfie at once, the list read after both checks. One photo has to wait
-- for a person, who decides after the list was read.
SELECT pg_temp.member('gbenga');
SELECT pg_temp.send('gbenga', 'one', 0);
SELECT pg_temp.send('gbenga', 'two', 1);
SELECT pg_temp.selfie('gbenga', 'selfie');
SELECT is(pg_temp.check_photo('gbenga_one', false) || ', ' || pg_temp.check_photo('gbenga_two'),
  'pending_review, approved', 'one photo is held back, the other let through');
UPDATE public.meet_photos SET created_at = now() - interval '11 minutes' WHERE profile_id = pg_temp.id('gbenga');
UPDATE public.meet_verifications
SET created_at = now() - interval '10 minutes', submitted_at = now() - interval '10 minutes'
WHERE id = pg_temp.id('gbenga_selfie');
SELECT pg_temp.checked_at(n, now() - interval '9 minutes') FROM unnest(ARRAY['gbenga_one', 'gbenga_two']) n;
SELECT is(pg_temp.listed('officer', 'gbenga_selfie'), 'gbenga_one pending_review, gbenga_two approved',
  'photos that were checked after the selfie came in are both on the list');
SELECT is(
  (SELECT count(*) || ' ' || bool_and(
            private.meet_media_visible_to(ph ->> 'media_path', pg_temp.uid('officer'))
            AND private.meet_media_visible_to(ph ->> 'thumb_path', pg_temp.uid('officer'))
            AND ph ->> 'media_path' <> ph ->> 'thumb_path')
   FROM public.admin_meet_verification_queue(200) q, jsonb_array_elements(q -> 'photos') ph
   WHERE (q ->> 'verification_id')::uuid = pg_temp.id('gbenga_selfie')), '2 true',
  'with the large and the small picture of each, and staff may open both');
SELECT pg_temp.act('moderator');
SELECT public.admin_meet_decide_photo('key-188-photo-000005', pg_temp.id('gbenga_one'), true, NULL);
SELECT pg_temp.checked_at('gbenga_one', now() - interval '9 minutes', clock_timestamp() + interval '1 minute');
SELECT is(pg_temp.decide('gbenga_selfie', true) ->> 'verified', 'true',
  'the yes counts for them, whenever a moderator decides about the one that waits');
SELECT is(pg_temp.compared('gbenga_selfie') || '; ' || pg_temp.tick('gbenga'),
  'gbenga_one, gbenga_two; tick | approved', 'and nobody is asked for a second selfie');

-- The same with a photo that was held back only after the list was read.
SELECT pg_temp.member('halima');
SELECT pg_temp.photo('halima', 'one', 1, 'approved', now() - interval '10 days');
SELECT pg_temp.send('halima', 'new', 0);
SELECT pg_temp.selfie('halima', 'selfie');
SELECT is(pg_temp.listed('officer', 'halima_selfie'), 'halima_one approved', 'the list is read during the check');
SELECT pg_temp.check_photo('halima_new', false);
SELECT pg_temp.act('moderator');
SELECT public.admin_meet_decide_photo('key-188-photo-000006', pg_temp.id('halima_new'), true, NULL);
SELECT pg_temp.checked_at('halima_new', clock_timestamp(), clock_timestamp());
SELECT is((pg_temp.decide('halima_selfie', true) ->> 'verified') || ', ' || pg_temp.compared('halima_selfie'),
  'false, halima_one', 'a moderator''s yes to a photo is not the officer''s yes to the face on it');

-- Which list counts. Each member has put a new photo first. `p_sent` and `p_checked` are when it was sent
-- and when its check ended, and the lists are when they were read, all counted from the selfie, which
-- comes in `p_hour` hours from now. (Not in the past: the audit log may have no place for a line from last
-- month.) In between the officer has answered somebody else's selfie.
CREATE FUNCTION pg_temp.new_first_photo(p_name text, p_hour integer, p_sent interval, p_checked interval,
                                        p_lists interval[], p_colleague interval DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_selfie timestamptz := now() + make_interval(hours => p_hour);
BEGIN
  PERFORM pg_temp.member(p_name);
  PERFORM pg_temp.photo(p_name, 'one', 1, 'approved', now() - interval '10 days');
  PERFORM pg_temp.photo(p_name, 'new', 0, 'approved', v_selfie + p_sent);
  PERFORM pg_temp.checked_at(p_name || '_new', v_selfie + p_checked);
  PERFORM pg_temp.selfie(p_name, 'selfie');
  UPDATE public.meet_verifications SET created_at = v_selfie, submitted_at = v_selfie
  WHERE id = pg_temp.id(p_name || '_selfie');
  INSERT INTO audit.log (actor_id, actor_role, action, target_table, created_at, hash)
  SELECT pg_temp.uid(l.who), 'authenticated', l.action, 'public.meet_verifications', v_selfie + l.after, '\x00'
  FROM (SELECT 'officer' AS who, 'meet.verification_queue.read' AS action, unnest(p_lists) AS after
        UNION ALL SELECT 'officer', 'meet.verification.decide', interval '30 seconds'
        UNION ALL SELECT 'moderator', 'meet.verification_queue.read', p_colleague
        WHERE p_colleague IS NOT NULL) l
  WHERE p_hour > 0;
END $fn$;

-- Somebody who has read no list since the selfie: what was ready when it came in.
SELECT pg_temp.new_first_photo('peju', -1, interval '-1 minute', interval '-30 seconds', '{}');
SELECT pg_temp.new_first_photo('remi', -1, interval '-1 minute', interval '1 minute', '{}');
SELECT is(
  (pg_temp.decide('peju_selfie', true, NULL, 'moderator') ->> 'verified') || ' '
  || (pg_temp.decide('remi_selfie', true, NULL, 'moderator') ->> 'verified'), 'true false',
  'a yes without any list counts for the photos that were ready when the selfie came in');

SELECT pg_temp.new_first_photo(v.name, v.hour, v.sent, v.checked, v.lists, v.colleague)
FROM (VALUES
  ('ikenna', 1, interval '-1 minute', interval '-30 seconds', ARRAY[interval '5 minutes'], NULL::interval),
  ('joke', 2, interval '-1 minute', interval '1 minute', ARRAY[interval '5 minutes'], NULL),
  ('tara', 3, interval '20 seconds', interval '1 minute', ARRAY[interval '5 minutes'], NULL),
  ('nkem', 4, interval '-1 minute', interval '1 minute', ARRAY[interval '-1 minute', interval '5 minutes'], NULL),
  ('ola', 5, interval '-1 minute', interval '1 minute', ARRAY[interval '5 minutes'], interval '30 seconds'),
  ('kunle', 6, interval '-1 minute', interval '1 minute', ARRAY[interval '30 seconds', interval '5 minutes'], NULL),
  ('lami', 7, interval '-1 minute', interval '1 minute', ARRAY[interval '65 seconds', interval '5 minutes'], NULL),
  ('mide', 8, interval '-1 minute', interval '1 minute', ARRAY[interval '-5 seconds', interval '5 minutes'], NULL))
  v (name, hour, sent, checked, lists, colleague);
CREATE TEMP TABLE answers AS
SELECT n AS name, pg_temp.decide(n || '_selfie', true) ->> 'verified' AS verified
FROM unnest(ARRAY['ikenna', 'joke', 'tara', 'nkem', 'ola', 'kunle', 'lami', 'mide']) n;
SELECT is((SELECT string_agg(a.name, ', ' ORDER BY a.name) FROM answers a WHERE a.verified = 'true'),
  'ikenna, joke, nkem, ola, tara',
  'a photo counts when the first list after the selfie had it: sent before or after the selfie, and whatever '
  || 'an earlier list or a colleague''s did not have');
SELECT is((SELECT string_agg(a.name, ', ' ORDER BY a.name) FROM answers a WHERE a.verified = 'false'),
  'kunle, lami, mide',
  'not when only a later list had it, and not when ten seconds decide whether the first one did');

-- A console that names the photos needs none of this.
SELECT pg_temp.new_first_photo('sade', 9, interval '-1 minute', interval '1 minute', ARRAY[interval '30 seconds']);
SELECT pg_temp.act('officer');
SELECT is(public.admin_meet_decide_verification('key-188-shown-000009', pg_temp.id('sade_selfie'), true, NULL,
            pg_temp.ids('sade_new', 'sade_one')) ->> 'verified', 'true',
  'with photo ids the yes is about those, whenever the list was read');

-- A yes that no person gives, as an automatic check would write it: the audit line and the approval in
-- one block, so that neither is there without the other.
CREATE FUNCTION pg_temp.automatic_yes(p_attempt text, VARIADIC p_photos text[])
RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM set_config('request.jwt.claims', '{"role": "service_role"}', true);
  PERFORM private.audit_write('meet.verification.decide', 'public.meet_verifications',
                              pg_temp.id(p_attempt)::text, '{"status": "submitted"}',
                              '{"status": "approved", "automatic": true}');
  IF private.meet_approve_verification(pg_temp.id(p_attempt), pg_temp.ids(VARIADIC p_photos),
                                       NULL) IS NULL THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  RETURN 'approved';
EXCEPTION WHEN SQLSTATE 'P0001' THEN
  RETURN 'left to a person';
END $fn$;
CREATE FUNCTION pg_temp.answer(p_attempt text) RETURNS text LANGUAGE sql AS $fn$
  SELECT v.status || ' by ' || CASE WHEN v.decided_by IS NULL THEN 'nobody' ELSE 'staff' END
         || ', audit lines: ' || (SELECT count(*) FROM audit.log l
                                  WHERE l.target_table = 'public.meet_verifications'
                                    AND l.target_id = v.id::text)
  FROM public.meet_verifications v WHERE v.id = pg_temp.id(p_attempt);
$fn$;
SELECT pg_temp.member('ebele');
SELECT pg_temp.photo('ebele', 'one', 0);
SELECT pg_temp.photo('ebele', 'two', 1);
SELECT pg_temp.selfie('ebele', 'selfie');
SELECT pg_temp.reorder('ebele', 'ebele-1', 'ebele_two', 'ebele_one');
SELECT is(pg_temp.automatic_yes('ebele_selfie', 'ebele_one'), 'left to a person',
  'the first photo changed while an automatic check was comparing: no yes either');
SELECT is(pg_temp.automatic_yes('ebele_selfie', VARIADIC '{}'::text[]), 'left to a person',
  'nor is there one that names neither a photo nor a person');
SELECT is(pg_temp.answer('ebele_selfie') || '; ' || pg_temp.tick('ebele'),
  'submitted by nobody, audit lines: 0; none | nothing', 'and nothing at all is written');
SELECT pg_temp.reorder('ebele', 'ebele-2', 'ebele_one', 'ebele_two');
SELECT is(pg_temp.automatic_yes('ebele_selfie', 'ebele_one'), 'approved',
  'with the compared photo first it is a yes');
SELECT is(pg_temp.answer('ebele_selfie') || '; ' || pg_temp.tick('ebele'),
  'approved by nobody, audit lines: 1; tick | approved', 'which names no person, and the tick shows');

-- ---------------------------------------------------------------------------
-- A person said the face is not theirs: no way back by the photos.
-- ---------------------------------------------------------------------------
SELECT pg_temp.ticked('lola');
SELECT pg_temp.photo('lola', 'three', 2);
SELECT pg_temp.reorder('lola', 'lola-1', 'lola_three', 'lola_one', 'lola_two');
SELECT pg_temp.selfie('lola', 'selfie2');
SELECT is(pg_temp.decide('lola_selfie2', false, 'not_same_person') - 'verification_id',
  '{"status": "rejected", "verified": false, "can_try_again": true}'::jsonb,
  'the tick is away, and the new selfie shows somebody else');
SELECT pg_temp.reorder('lola', 'lola-2', 'lola_one', 'lola_two', 'lola_three');
SELECT is(pg_temp.tick('lola'), 'none | approved, photo_changed, rejected',
  'the old first photo does not bring the tick back');
SELECT pg_temp.ticked('musa');
SELECT pg_temp.photo('musa', 'three', 2);
SELECT pg_temp.reorder('musa', 'musa-1', 'musa_three', 'musa_one', 'musa_two');
SELECT pg_temp.selfie('musa', 'selfie2');
SELECT is(pg_temp.decide('musa_selfie2', false, 'not_clear') ->> 'verified', 'false',
  'a picture that is not clear says nothing about the face');
SELECT pg_temp.reorder('musa', 'musa-2', 'musa_one', 'musa_two', 'musa_three');
SELECT is(pg_temp.tick('musa'), 'tick | approved, photo_changed, rejected',
  'so the first comparison still counts');

-- ---------------------------------------------------------------------------
-- Nobody is asked for a selfie that Meet would refuse.
-- ---------------------------------------------------------------------------
SELECT pg_temp.ticked('ngozi');
SELECT pg_temp.photo('ngozi', 'three', 2);
SELECT pg_temp.ticked('obi');
SELECT pg_temp.photo('obi', 'three', 2);
SELECT pg_temp.ticked('pelumi');
SELECT pg_temp.photo('pelumi', 'three', 2);
SELECT pg_temp.selfie('obi', 'selfie2');
INSERT INTO public.meet_suspensions (user_id, reason_code, ends_at, decided_by)
SELECT pg_temp.uid(n), 'harassment', now() + interval '10 days', pg_temp.uid('moderator')
FROM unnest(ARRAY['ngozi', 'obi']) n;
SELECT pg_temp.remove('ngozi', 'ngozi_one');
SELECT pg_temp.remove('ngozi', 'ngozi_two');
SELECT is(pg_temp.tick('ngozi'), 'none | approved',
  'a suspended member takes photos away: the tick goes, and nothing asks for a selfie');
SELECT is(pg_temp.decide('obi_selfie2', false, 'not_clear') -> 'can_try_again', 'false'::jsonb,
  'staff read that this person cannot start again');
SELECT is(pg_temp.tick('obi'), 'tick | approved', 'and nobody tells the person that they can');
UPDATE public.remote_config SET value = '2' WHERE key = 'meet.guidelines_version';
SELECT is(private.meet_access_refusal(pg_temp.uid('obi'), 'meet.photo_verification', false) || ' '
          || private.meet_access_refusal(pg_temp.uid('pelumi'), 'meet.photo_verification', false),
  'ERR_MEET_GUIDELINES_OUTDATED ERR_MEET_GUIDELINES_OUTDATED',
  'newer guidelines look the same for a suspended member and for everybody else');
SELECT is(private.meet_may_take_selfie(pg_temp.uid('obi')) || ' '
          || private.meet_may_take_selfie(pg_temp.uid('pelumi')) || ' '
          || private.meet_may_take_selfie(pg_temp.uid('officer')), 'false true false',
  'but only somebody who can read and accept them can go on');
SELECT pg_temp.remove('pelumi', 'pelumi_one');
SELECT pg_temp.remove('pelumi', 'pelumi_two');
SELECT is(pg_temp.tick('pelumi'), 'none | approved, photo_changed', 'and is told');
UPDATE public.remote_config SET value = '1' WHERE key = 'meet.guidelines_version';

-- ---------------------------------------------------------------------------
-- The photo check never fails because of the tick.
-- ---------------------------------------------------------------------------
SELECT pg_temp.ticked('quadri');
SELECT pg_temp.remove('quadri', 'quadri_one');
SELECT pg_temp.send('quadri', 'new', 0);
CREATE FUNCTION pg_temp.no_notices() RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN
  RAISE EXCEPTION 'the notices are broken';
END $fn$;
CREATE TRIGGER no_notices BEFORE INSERT ON public.notifications
  FOR EACH ROW EXECUTE FUNCTION pg_temp.no_notices();
SET LOCAL client_min_messages = error;
SELECT is(pg_temp.check_photo('quadri_new'), 'approved', 'a notice that cannot be written stops no photo');
RESET client_min_messages;
DROP TRIGGER no_notices ON public.notifications;
SELECT is(pg_temp.tick('quadri'), 'none | approved', 'and does not keep the tick either');

-- ---------------------------------------------------------------------------
-- The members who had the tick before.
-- ---------------------------------------------------------------------------
-- As the old functions left them: an approval that remembers nothing and a profile that points nowhere.
SELECT pg_temp.ticked('rita');
SELECT pg_temp.ticked('sola');
SELECT pg_temp.member('tolu');
SELECT pg_temp.photo('tolu', 'one', 0);
UPDATE public.meet_profiles SET photo_verification_id = NULL
WHERE id IN (pg_temp.id('rita'), pg_temp.id('sola'));
UPDATE public.meet_verifications SET compared_photo_ids = NULL, decided_at = now() - interval '9 days',
                                     submitted_at = now() - interval '10 days'
WHERE id IN (pg_temp.id('rita_selfie'), pg_temp.id('sola_selfie'));
UPDATE public.meet_profiles SET created_at = now() - interval '20 days',
                                photo_verified_at = now() - interval '9 days'
WHERE id IN (pg_temp.id('rita'), pg_temp.id('sola'), pg_temp.id('tolu'));
UPDATE public.meet_photos SET created_at = now() - interval '15 days'
WHERE profile_id IN (pg_temp.id('rita'), pg_temp.id('sola'));
-- One of Rita's photos was sent a minute before that decision and checked a minute after it.
SELECT pg_temp.photo('rita', 'late', 3, 'approved', now() - interval '9 days 1 minute');
SELECT pg_temp.checked_at('rita_late', now() - interval '9 days' + interval '1 minute');
-- Tolu's only approval is older than the profile: it was given to photos that went with another one.
INSERT INTO public.meet_verifications (user_id, pose_key, pose_expires_at, status, submitted_at,
                                       created_at, decided_by, decided_at, purged_at)
VALUES (pg_temp.uid('tolu'), 'thumb_up', now() - interval '30 days', 'approved', now() - interval '30 days',
        now() - interval '30 days', pg_temp.uid('officer'), now() - interval '30 days', now());
-- Rita added a photo at the end since then, Sola put a new one first.
SELECT pg_temp.photo('rita', 'new', 2);
SELECT pg_temp.remove('sola', 'sola_one');
SELECT pg_temp.photo('sola', 'new', 0);
SELECT is(pg_temp.tick('rita') || '; ' || pg_temp.tick('sola') || '; ' || pg_temp.tick('tolu'),
  'tick | approved; tick | approved; tick | nothing', 'three members have the tick, one of them set by hand');
SELECT is(private.meet_adopt_ticks(), 2, 'the two whose approval is about these photos get it');
SELECT is(
  (SELECT jsonb_agg(v.compared_photo_ids ORDER BY v.id = pg_temp.id('sola_selfie'))
   FROM public.meet_verifications v WHERE v.id IN (pg_temp.id('rita_selfie'), pg_temp.id('sola_selfie'))),
  jsonb_build_array(pg_temp.ids('rita_one', 'rita_two'), pg_temp.ids('sola_two')),
  'each with the photos staff could see when it was decided');
SELECT is(pg_temp.tick('rita') || '; ' || pg_temp.tick('sola') || '; ' || pg_temp.tick('tolu'),
  'tick | approved; none | approved, photo_changed; tick | nothing',
  'who still shows a photo of that day keeps the tick, a newer first photo loses it, and the third is left alone');
SELECT is(private.meet_adopt_ticks(), 0, 'and once is enough');
SELECT pg_temp.reorder('sola', 'sola-1', 'sola_two', 'sola_new');
SELECT is(pg_temp.tick('sola'), 'tick | approved, photo_changed', 'the photo of that day brings it back');

-- ---------------------------------------------------------------------------
-- A selfie nobody answers, and one whose picture is not there.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.sent_ago(p_attempt text, p_ago interval) RETURNS void LANGUAGE sql AS $fn$
  UPDATE public.meet_verifications SET created_at = now() - p_ago, submitted_at = now() - p_ago
  WHERE id = pg_temp.id(p_attempt);
$fn$;
-- As a restore leaves it: the attempt is there, its picture is not. (Storage lets nobody delete a file
-- by hand, and `meet_submit_verification` refuses to send one that is missing: pgTAP 81.)
CREATE FUNCTION pg_temp.lost_selfie(p_name text, p_ago interval) RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_id uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.meet_verifications (id, user_id, pose_key, pose_expires_at, selfie_path,
                                         consent_id, status, submitted_at, created_at)
  SELECT v_id, c.user_id, 'thumb_up', now() - p_ago, c.user_id || '/' || v_id || '.jpg', c.id,
         'submitted', now() - p_ago, now() - p_ago
  FROM public.consents c WHERE c.user_id = pg_temp.uid(p_name) AND c.kind = 'biometric';
  INSERT INTO ids VALUES (p_name || '_selfie', v_id);
END $fn$;
CREATE FUNCTION pg_temp.under_18_report(p_name text) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.meet_reports (origin, subject_user_id, subject_profile_id, subject_kind,
                                   subject_id, reason_code, priority, held_subject, sla_due_at)
  VALUES ('system', pg_temp.uid(p_name), pg_temp.id(p_name), 'meet_profile', pg_temp.id(p_name)::text,
          'underage', 1, false, now() + interval '2 hours');
$fn$;
-- An attempt in one line: its status, whether it still names a picture, and how often that picture was
-- given to the storage worker to erase.
CREATE FUNCTION pg_temp.attempt(p_attempt text) RETURNS text LANGUAGE sql AS $fn$
  SELECT v.status || CASE WHEN v.selfie_path IS NULL THEN ', no picture' ELSE ', picture kept' END
         || ', erased ' || (SELECT count(*) FROM private.outbox o
                            WHERE o.event_type = 'storage.erase_object'
                              AND o.payload = jsonb_build_object('bucket', 'meet-verify',
                                    'path', v.user_id || '/' || v.id || '.jpg'))
  FROM public.meet_verifications v WHERE v.id = pg_temp.id(p_attempt);
$fn$;

SELECT is(
  (SELECT value -> 'verification_undecided_days' FROM public.remote_config
   WHERE key = 'meet.retention' AND country_code IS NULL), '30'::jsonb,
  'the days are a setting beside the ones for an answered selfie');
SELECT CASE WHEN to_regclass('cron.job') IS NULL THEN skip('pg_cron is not installed here', 1)
  ELSE results_eq(
    $$SELECT schedule, command FROM cron.job WHERE jobname = 'meet-verify-daily'$$,
    $$VALUES ('35 9 * * *'::text, 'SELECT private.meet_verification_daily()'::text)$$,
    'meet-verify-daily runs once a day, by day')
  END;
SELECT is(private.meet_verification_daily(),
  '{"unanswered_closed": 0, "without_picture_closed": 0, "told": 0, "ticks_adopted": 0,
    "ticks_corrected": 0}'::jsonb,
  'after everything above there is nothing to close and no tick to put right');

SELECT pg_temp.member(n) FROM unnest(ARRAY['uche', 'vera', 'wale', 'xena', 'yemi', 'zara', 'amara',
                                           'bayo', 'clara', 'dele']) n;
SELECT pg_temp.photo(n, 'one', 0) FROM unnest(ARRAY['uche', 'vera', 'wale', 'xena', 'yemi', 'zara',
                                                    'amara', 'bayo', 'clara', 'dele']) n;
SELECT pg_temp.selfie(n, 'selfie') FROM unnest(ARRAY['uche', 'vera', 'wale', 'xena', 'bayo', 'clara',
                                                     'dele']) n;
SELECT pg_temp.sent_ago(n || '_selfie', interval '30 days')
FROM unnest(ARRAY['uche', 'vera', 'wale', 'xena', 'clara', 'dele']) n;
SELECT pg_temp.sent_ago('bayo_selfie', interval '29 days');
SELECT pg_temp.lost_selfie('yemi', interval '1 day');
SELECT pg_temp.lost_selfie('zara', interval '23 hours');
SELECT pg_temp.lost_selfie('amara', interval '2 days');
SELECT pg_temp.under_18_report(n) FROM unnest(ARRAY['xena', 'amara', 'clara']) n;
-- Vera is banned for good, Wale was turned away as under 18, Dele has deleted the Meet profile, and
-- Clara the whole account while the report was open.
WITH ban AS (
  INSERT INTO public.approvals (subject_kind, subject_id, action, requested_by, approved_by, status,
                                decided_at)
  VALUES ('meet_ban', 'c8800000-0000-4000-8000-188188188201', 'ban', pg_temp.uid('moderator'),
          pg_temp.uid('officer'), 'approved', now())
  RETURNING id)
INSERT INTO public.meet_suspensions (id, user_id, reason_code, approval_id, decided_by)
SELECT 'c8800000-0000-4000-8000-188188188201', pg_temp.uid('vera'), 'ban_evasion', ban.id,
       pg_temp.uid('moderator') FROM ban;
UPDATE public.meet_eligibility SET status = 'refused_minor', birth_date = NULL,
                                   method = 'support_corrected'
WHERE user_id = pg_temp.uid('wale');
DELETE FROM public.meet_profiles WHERE id = pg_temp.id('dele');
SELECT private.meet_erase_account(pg_temp.uid('clara'));
-- Rita has the tick and sent another selfie, which nobody answered either.
SELECT pg_temp.selfie('rita', 'selfie2');
SELECT pg_temp.sent_ago('rita_selfie2', interval '45 days');

SELECT is(private.meet_access_refusal(pg_temp.uid('vera'), 'meet.photo_verification', false) || ' '
          || private.meet_access_refusal(pg_temp.uid('wale'), 'meet.photo_verification', false),
  'ERR_MEET_SUSPENDED ERR_MEET_UNAVAILABLE', 'Meet lets two of them in no more');
SELECT is(private.meet_verification_daily(),
  '{"unanswered_closed": 5, "without_picture_closed": 2, "told": 4, "ticks_adopted": 0,
    "ticks_corrected": 0}'::jsonb,
  'one run closes five selfies that waited their days and two without a picture, and tells four people');
SELECT is(
  (SELECT string_agg(n || ': ' || pg_temp.attempt(n), '; ' ORDER BY o)
   FROM unnest(ARRAY['uche_selfie', 'vera_selfie', 'wale_selfie', 'dele_selfie', 'rita_selfie2'])
        WITH ORDINALITY u (n, o)),
  'uche_selfie: expired, no picture, erased 1; vera_selfie: expired, no picture, erased 1; '
  || 'wale_selfie: expired, no picture, erased 1; dele_selfie: expired, no picture, erased 1; '
  || 'rita_selfie2: expired, no picture, erased 1',
  'the banned and the turned-away included: closed, the picture queued for erasure, and the row names it no longer');
SELECT is(pg_temp.attempt('yemi_selfie') || '; ' || pg_temp.attempt('amara_selfie'),
  'expired, no picture, erased 0; expired, no picture, erased 0',
  'without a picture a day is enough, and an open report keeps nothing that is not there');
SELECT is(
  pg_temp.attempt('bayo_selfie') || '; ' || pg_temp.attempt('xena_selfie') || '; '
  || pg_temp.attempt('zara_selfie') || '; ' || pg_temp.attempt('clara_selfie'),
  'submitted, picture kept, erased 0; submitted, picture kept, erased 0; '
  || 'submitted, picture kept, erased 0; submitted, picture kept, erased 0',
  'a day too early, held by a report, sent less than a day ago, and kept for the purge: all four go on waiting');
SELECT is(
  (SELECT count(*)::int FROM public.meet_verifications v
   WHERE v.id = ANY (pg_temp.ids('uche_selfie', 'yemi_selfie'))
     AND v.purged_at IS NOT NULL AND v.reason_code IS NULL AND v.decided_by IS NULL
     AND v.decided_at IS NULL), 2, 'an end is no decision: no reason, no name, no answer');
SELECT is(
  (SELECT string_agg(n || ': ' || split_part(pg_temp.tick(n), ' | ', 2), '; ' ORDER BY o)
   FROM unnest(ARRAY['uche', 'yemi', 'amara', 'vera', 'wale']) WITH ORDINALITY u (n, o)),
  'uche: expired; yemi: expired; amara: expired; vera: nothing; wale: nothing',
  'who can start again is told, and the two Meet would refuse are not');
SELECT is(
  (SELECT jsonb_build_object('kind', n.kind, 'title', n.title_key, 'link', n.deep_link, 'params', n.params)
   FROM public.notifications n WHERE n.user_id = pg_temp.uid('uche') ORDER BY n.id DESC LIMIT 1),
  '{"kind": "meet_account", "title": "notification.meet.verification.title",
    "link": "/meet/me/verify", "params": {}}'::jsonb, 'with the way to the selfie page');
SELECT is(pg_temp.tick('rita'), 'tick | approved, expired', 'a tick from an earlier selfie stays');
SELECT is(private.meet_verification_daily() - 'ticks_adopted' - 'ticks_corrected',
  '{"unanswered_closed": 0, "without_picture_closed": 0, "told": 0}'::jsonb,
  'the next run finds nothing more');

SELECT pg_temp.act('officer');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.admin_meet_decide_verification('key-188-late-0000001', pg_temp.id('uche_selfie'),
                                                 true, NULL)$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'an officer who had it open cannot answer it any more');
SELECT throws_ok(
  $$SELECT public.admin_meet_verification_access(pg_temp.id('uche_selfie'), 'meet_verification_review')$$,
  'P0001', 'ERR_MEET_VERIFICATION_NOT_FOUND', 'nor open the picture');
RESET ROLE;
SELECT pg_temp.selfie('uche', 'selfie2');
SELECT pg_temp.selfie('yemi', 'selfie2');
SELECT pg_temp.act('officer');
SET LOCAL ROLE authenticated;
SELECT is(
  (SELECT jsonb_agg(q -> 'attempts_30d') FROM public.admin_meet_verification_queue() q
   WHERE (q ->> 'verification_id')::uuid = ANY (pg_temp.ids('uche_selfie2', 'yemi_selfie2'))),
  '[1, 1]'::jsonb, 'both send a new selfie at once, and staff read it as the first try');
RESET ROLE;
SELECT is(pg_temp.decide('yemi_selfie2', true) ->> 'verified', 'true', 'which can be answered as usual');

UPDATE public.meet_reports SET status = 'dismissed', outcome = 'dismissed', resolved_at = now()
WHERE subject_user_id IN (pg_temp.uid('xena'), pg_temp.uid('clara'));
SELECT is(private.meet_verification_daily() ->> 'unanswered_closed', '1',
  'when the report is closed, the selfie it kept ends as well');
SELECT is(pg_temp.attempt('xena_selfie') || '; ' || pg_temp.attempt('clara_selfie'),
  'expired, no picture, erased 1; submitted, picture kept, erased 0',
  'an erased account''s is left to the purge, which takes the whole row');
SELECT private.meet_purge_verifications();
SELECT is(pg_temp.attempt('clara_selfie'), NULL, 'and does');
UPDATE public.remote_config SET value = value || '{"verification_undecided_days": 29}'
WHERE key = 'meet.retention' AND country_code IS NULL;
SELECT is(private.meet_verification_daily() ->> 'unanswered_closed', '1', 'the setting is what counts');

-- Somebody who writes that they are under 18 is on hold for a case and not for a report, and the selfie
-- waits as long as the case does. Titi writes it; Ufoma writes it while on hold for something else
-- already; Vivi is on hold for that other thing alone; Wura shares a phone with Titi.
SELECT pg_temp.member(n), pg_temp.photo(n, 'one', 0), pg_temp.selfie(n, 'selfie'),
       pg_temp.sent_ago(n || '_selfie', interval '45 days')
FROM unnest(ARRAY['titi', 'ufoma', 'vivi', 'wura']) n;
INSERT INTO public.meet_reports (origin, subject_user_id, subject_profile_id, subject_kind,
                                 subject_id, reason_code, priority, held_subject, sla_due_at)
SELECT 'system', pg_temp.uid(n), pg_temp.id(n), 'meet_profile', pg_temp.id(n)::text, 'harassment', 2,
       true, now() + interval '24 hours' FROM unnest(ARRAY['ufoma', 'vivi']) n;
UPDATE public.meet_profiles SET hold_reason = 'report_threshold', hold_at = now()
WHERE id = ANY (pg_temp.ids('ufoma', 'vivi'));
INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash)
SELECT pg_temp.uid(n), 'android', 'handset-of-titi-188' FROM unnest(ARRAY['titi', 'wura']) n;
CREATE FUNCTION pg_temp.writes_an_age(p_name text) RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_name);
  PERFORM public.meet_save_profile('key-188-writes-' || p_name, NULL, 'I am 16 years old and love music',
                                   NULL, NULL, NULL, NULL, NULL);
END $fn$;
SELECT pg_temp.writes_an_age(n) FROM unnest(ARRAY['titi', 'ufoma']) n;
SELECT is((SELECT string_agg(n || ' ' || coalesce(mp.hold_reason, 'free'), ', ' ORDER BY n)
           FROM unnest(ARRAY['titi', 'ufoma', 'vivi', 'wura']) n
           JOIN public.meet_profiles mp ON mp.id = pg_temp.id(n)),
  'titi underage_report, ufoma report_threshold, vivi report_threshold, wura free',
  'the profile keeps the first reason it was put on hold for');
SELECT is(private.meet_verification_daily() ->> 'unanswered_closed', '2', 'two of the four selfies end');
SELECT is((SELECT string_agg(n || ': ' || pg_temp.attempt(n || '_selfie'), '; ' ORDER BY n)
           FROM unnest(ARRAY['titi', 'ufoma', 'vivi', 'wura']) n),
  'titi: submitted, picture kept, erased 0; ufoma: submitted, picture kept, erased 0; '
  || 'vivi: expired, no picture, erased 1; wura: expired, no picture, erased 1',
  'the one of somebody whose age is being looked at waits, whatever else they are on hold for');
SELECT pg_temp.act('moderator');
SELECT is((SELECT string_agg(public.admin_meet_decide_case('key-188-case-' || n, c.id, false, NULL)
                             ->> 'status', ' ')
           FROM unnest(ARRAY['titi', 'ufoma']) n
           JOIN public.moderation_cases c ON c.subject_kind = 'meet_profile'
                                         AND c.subject_id = pg_temp.id(n)::text AND c.status = 'open'),
  'overturned overturned', 'a person decides both cases');
SELECT is(private.meet_verification_daily() ->> 'unanswered_closed', '2', 'and the next run ends the other two');

-- Bisi makes her profile on the phone of Abel, who is held for a report about a child. She is on hold for
-- it too, no report names her, and her selfie waits as long as that one does.
SELECT pg_temp.member('abel');
INSERT INTO public.meet_reports (origin, subject_user_id, subject_profile_id, subject_kind,
                                 subject_id, reason_code, priority, held_subject, sla_due_at)
VALUES ('system', pg_temp.uid('abel'), pg_temp.id('abel'), 'meet_profile', pg_temp.id('abel')::text,
        'child_safety', 1, true, now() + interval '2 hours');
INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash)
SELECT pg_temp.uid(n), 'android', 'handset-of-abel-188' FROM unnest(ARRAY['abel', 'bisi']) n;
SELECT pg_temp.member('bisi'), pg_temp.photo('bisi', 'one', 0), pg_temp.selfie('bisi', 'selfie'),
       pg_temp.sent_ago('bisi_selfie', interval '45 days');
SELECT is((SELECT mp.hold_reason FROM public.meet_profiles mp WHERE mp.id = pg_temp.id('bisi')) || ', '
          || (private.meet_verification_daily() ->> 'unanswered_closed') || ', '
          || pg_temp.attempt('bisi_selfie'),
  'child_safety_report, 0, submitted, picture kept, erased 0',
  'a report about a child keeps the selfie of whoever is on hold with the person it names');
UPDATE public.meet_reports SET status = 'dismissed', outcome = 'dismissed', resolved_at = now()
WHERE subject_user_id = pg_temp.uid('abel');
SELECT is((private.meet_verification_daily() ->> 'unanswered_closed') || ', '
          || pg_temp.attempt('bisi_selfie'),
  '1, expired, no picture, erased 1', 'and it ends with the run after that report is closed');

-- The same run looks after the ticks.
UPDATE public.meet_photos ph
SET position = CASE ph.id WHEN pg_temp.id('musa_three') THEN 0 WHEN pg_temp.id('musa_one') THEN 2
                          ELSE ph.position END
WHERE ph.profile_id = pg_temp.id('musa');
UPDATE public.meet_profiles SET photo_verification_id = NULL WHERE id = pg_temp.id('rita');
SELECT is(private.meet_verification_daily() - 'told',
  '{"unanswered_closed": 0, "without_picture_closed": 0, "ticks_adopted": 1, "ticks_corrected": 1}'::jsonb,
  'an order changed by hand and a tick without its approval are put right');
SELECT is(split_part(pg_temp.tick('musa'), ' | ', 1) || ' ' || split_part(pg_temp.tick('rita'), ' | ', 1),
  'none tick', 'one goes with its photo, the other stays');

-- The picture of an answered selfie goes after its days. The approval and its photos stay.
UPDATE public.meet_verifications SET purge_after = now() WHERE id = pg_temp.id('rita_selfie');
SELECT private.meet_purge_verifications();
SELECT pg_temp.reorder('rita', 'rita-1', 'rita_new', 'rita_one', 'rita_two', 'rita_late');
SELECT is(pg_temp.attempt('rita_selfie') || '; ' || split_part(pg_temp.tick('rita'), ' | ', 1),
  'approved, no picture, erased 1; none',
  'with the picture of the selfie long gone, a new first photo still takes the tick');
SELECT pg_temp.reorder('rita', 'rita-2', 'rita_two', 'rita_new', 'rita_one', 'rita_late');
SELECT is(split_part(pg_temp.tick('rita'), ' | ', 1), 'tick', 'and a compared one still brings it back');

-- ---------------------------------------------------------------------------
-- One idea of the main photo.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE cards AS
SELECT mp.id, private.meet_main_photo(mp.id) AS main,
       private.meet_card(pg_temp.id('viewer'), mp.id, 'lite') AS card
FROM public.meet_profiles mp WHERE mp.user_id IN (SELECT id FROM people);
SELECT is(
  (SELECT count(*)::int FROM cards c
   WHERE c.card IS NOT NULL AND c.main::text IS DISTINCT FROM c.card -> 'photo' ->> 'photo_id'), 0,
  'the rule looks at the same photo as the card others see');
SELECT cmp_ok((SELECT count(*)::int FROM cards c WHERE c.card IS NOT NULL), '>', 20,
  'for every member in this file who has a card');

-- ---------------------------------------------------------------------------
-- An account that goes takes its tick with it.
-- ---------------------------------------------------------------------------
SELECT pg_temp.under_18_report('yemi');
SELECT is(split_part(pg_temp.tick('sola'), ' | ', 1) || ' ' || split_part(pg_temp.tick('yemi'), ' | ', 1),
  'tick tick', 'two members with the tick, one of them under an open report');
SELECT is(
  (SELECT jsonb_agg(v -> 'compared_photo_ids')
   FROM jsonb_array_elements(private.meet_collect_personal_data(pg_temp.uid('yemi')) -> 'verifications') v
   WHERE v ->> 'id' = pg_temp.id('yemi_selfie2')::text),
  (SELECT jsonb_agg(to_jsonb(v.compared_photo_ids)) FROM public.meet_verifications v
   WHERE v.id = pg_temp.id('yemi_selfie2') AND cardinality(v.compared_photo_ids) > 0),
  'the copy of their data names the photos that were compared with the selfie');
SELECT private.meet_erase_account(pg_temp.uid(n)) FROM unnest(ARRAY['sola', 'yemi']) n;
SELECT is(
  (SELECT count(*) FROM public.meet_profiles mp
   WHERE mp.user_id IN (pg_temp.uid('sola'), pg_temp.uid('yemi'))) || ' profiles; '
  || coalesce(pg_temp.attempt('sola_selfie'), 'gone') || '; '
  || coalesce(pg_temp.attempt('yemi_selfie2'), 'gone'),
  '0 profiles; gone; approved, picture kept, erased 0',
  'nothing is left of the profile and the approval, except what the report keeps');
UPDATE public.meet_reports SET status = 'dismissed', outcome = 'dismissed', resolved_at = now()
WHERE subject_user_id = pg_temp.uid('yemi');
SELECT private.meet_purge_verifications();
SELECT is(pg_temp.attempt('yemi_selfie2'), NULL, 'and that goes when the report is closed');

SELECT * FROM finish();
ROLLBACK;
