-- Tag along (migration 20261231180100, ADR-0071): the switch and what it hides; the tables nobody
-- reads directly; the gate, asked of both people; a post with its limits; what a stranger, somebody
-- who asked, the companion and the author each read, and that the exact place and time are in no
-- other answer; the list, page after page; the one number for somebody who does not take part; asking,
-- saying yes and no, taking back, calling off; the numbers; photos and profile.
-- The words, the reports and the staff side are 183, the endings from outside 184.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(148);

INSERT INTO auth.users (id, phone)
SELECT ('c82' || to_char(n, 'FM00000') || '-0000-4000-8000-182182182182')::uuid, '23480001820' || to_char(n, 'FM00')
FROM generate_series(1, 12) n;
UPDATE public.profiles SET country_code = CASE WHEN user_id::text LIKE 'c8200008%' THEN 'GH' ELSE 'NG' END
WHERE user_id::text LIKE 'c82%-182182182182';
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.discovery', 'meet.nearby', 'meet.chat', 'meet.photo_verification')
  AND country_code IS NULL;
-- The checklist of the paid plans is not what this file tests.
ALTER TABLE public.feature_flags DISABLE TRIGGER feature_flags_meet_readiness;
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible, payload)
VALUES ('meet.vip', NULL, true, 100, true, '{}')
ON CONFLICT (key, country_code) DO UPDATE SET enabled = true, rollout_pct = 100, payload = '{}';
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'c82%-182182182182';

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid, user_id uuid);
CREATE TEMP TABLE got (name text PRIMARY KEY, val jsonb);
GRANT ALL ON ids, got TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.uid(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT user_id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.member(p_name text, p_n integer, p_lat double precision DEFAULT 6.43,
                               p_lng double precision DEFAULT 3.42, p_country char(2) DEFAULT 'NG',
                               p_city text DEFAULT 'lagos') RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_user    uuid := ('c82' || to_char(p_n, 'FM00000') || '-0000-4000-8000-182182182182')::uuid;
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (v_user, 'eligible', '1994-02-02', 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash, area_point,
                                    area_set_at, area_city_code, last_active_on, photo_verified_at)
  VALUES (v_user, p_country, initcap(p_name), 'woman', v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day', p_city, private.meet_local_today(v_user), now())
  RETURNING id INTO v_profile;
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                  height, mime, status)
  VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg',
          v_profile || '/pt/' || v_photo || '.jpg', sha256(convert_to(p_name, 'UTF8')), 1080, 1350,
          'image/jpeg', 'approved');
  PERFORM private.meet_refresh_profile(v_profile);
  UPDATE public.meet_profiles SET discoverable = false WHERE id = v_profile;
  INSERT INTO ids VALUES (p_name, v_profile, v_user);
END $fn$;
CREATE FUNCTION pg_temp.plan_of(p_name text, p_ent text, p_on boolean) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.meet_subscriptions (user_id, entitlement, gives_access)
  VALUES (pg_temp.uid(p_name), p_ent, p_on)
  ON CONFLICT (user_id, entitlement) DO UPDATE SET gives_access = EXCLUDED.gives_access;
$fn$;
CREATE FUNCTION pg_temp.act(p_name text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.uid(p_name), 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
-- What a call answers: its result, or the error with its detail.
CREATE FUNCTION pg_temp.answer(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_state text; v_msg text; v_detail text; v_out text;
BEGIN
  EXECUTE p_sql INTO v_out;
  RETURN coalesce(v_out, 'nothing');
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
  RETURN btrim(v_state || ' ' || v_msg || ' ' || coalesce(v_detail, ''));
END $fn$;
-- Half past six in the evening in Lagos, so many days from now.
CREATE FUNCTION pg_temp.evening(p_days integer) RETURNS timestamptz LANGUAGE sql AS $fn$
  SELECT (date_trunc('day', now() AT TIME ZONE 'Africa/Lagos') + make_interval(days => p_days)
          + interval '18 hours 30 minutes') AT TIME ZONE 'Africa/Lagos';
$fn$;
CREATE FUNCTION pg_temp.create_post(
  p_key text, p_start timestamptz, p_for interval DEFAULT interval '3 hours',
  p_note text DEFAULT 'I want to see the new film.', p_title text DEFAULT 'cinema',
  p_place text DEFAULT 'Silverbird Galleria, Ahmadu Bello Way', p_lat double precision DEFAULT 6.4269,
  p_lng double precision DEFAULT 3.4094) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.answer(format('SELECT public.meet_create_tag_along(%L, %L, %L, %L, %L, %L, %L, %L)',
    'c1820000-0000-4000-8000-' || p_key, p_title, p_place, p_lat, p_lng, p_start, p_start + p_for, p_note));
$fn$;

SELECT pg_temp.member('ada', 1);
SELECT pg_temp.member('bola', 2, 6.60, 3.35);
SELECT pg_temp.member('chi', 3);
SELECT pg_temp.member('dayo', 4);
SELECT pg_temp.member('efe', 5);
SELECT pg_temp.member('femi', 6);
SELECT pg_temp.member('hassan', 8, 5.60, -0.19, 'GH', 'accra');
SELECT pg_temp.member('ike', 9);
SELECT pg_temp.member('joy', 10);
INSERT INTO ids VALUES ('gozi', NULL, 'c8200007-0000-4000-8000-182182182182');
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
VALUES (pg_temp.uid('gozi'), 'eligible', '1994-02-02', 1);
SELECT pg_temp.plan_of('ada', 'premium', true);
SELECT pg_temp.plan_of('bola', 'gold', true);
SELECT pg_temp.plan_of('chi', 'vip', true);
SELECT pg_temp.plan_of('efe', 'premium', true);
SELECT pg_temp.plan_of('femi', 'premium', true);
SELECT pg_temp.plan_of('hassan', 'premium', true);
SELECT pg_temp.plan_of('ike', 'premium', true);
SELECT pg_temp.plan_of('joy', 'premium', true);
UPDATE public.meet_profiles SET photo_verified_at = NULL WHERE id = pg_temp.id('efe');
UPDATE public.meet_profiles SET paused_at = now() WHERE id = pg_temp.id('femi');

-- ---------------------------------------------------------------------------
-- Nobody reads the tables, and only somebody signed in calls the functions.
-- ---------------------------------------------------------------------------
SELECT is((SELECT count(*)::integer
           FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) r (role_name),
                unnest(ARRAY['public.meet_tag_alongs', 'public.meet_tag_along_requests']) t (name),
                unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p (privilege)
           WHERE has_table_privilege(r.role_name, t.name, p.privilege)), 0,
  'no role of the outside world reads or writes either table');
SELECT is((SELECT count(*)::integer FROM pg_class c
           WHERE c.oid IN ('public.meet_tag_alongs'::regclass, 'public.meet_tag_along_requests'::regclass)
             AND c.relrowsecurity AND c.relforcerowsecurity
             AND NOT EXISTS (SELECT 1 FROM pg_policy p WHERE p.polrelid = c.oid)), 2,
  'both have row security forced, and no rule that opens them');
SELECT is((SELECT array_agg(p.proname::text ORDER BY p.proname)
           FROM pg_proc p
           WHERE p.pronamespace = 'public'::regnamespace AND p.proname LIKE '%tag\_along%'
             AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
             AND NOT has_function_privilege('anon', p.oid, 'EXECUTE') AND p.prosecdef),
  ARRAY['meet_ask_tag_along', 'meet_cancel_tag_along', 'meet_create_tag_along', 'meet_get_tag_along',
        'meet_my_tag_alongs', 'meet_respond_tag_along_request', 'meet_tag_along_count',
        'meet_tag_alongs', 'meet_withdraw_tag_along_request'],
  'nine functions, for somebody who is signed in');
SELECT is((SELECT array_agg(p.oid::regprocedure::text)
           FROM pg_proc p, unnest(ARRAY['anon', 'authenticated', 'service_role']) r (role_name)
           WHERE p.pronamespace = 'private'::regnamespace
             AND (p.proname LIKE '%tag\_along%' OR p.proname IN ('meet_paid_company', 'meet_plain_words',
                                                                 'meet_says_under_18', 'meet_area_waits'))
             AND has_function_privilege(r.role_name, p.oid, 'EXECUTE')), NULL,
  'and no helper for anybody');

-- ---------------------------------------------------------------------------
-- The switch: off, and nobody notices anything.
-- ---------------------------------------------------------------------------
SELECT is((SELECT enabled FROM public.feature_flags WHERE key = 'meet.tag_along' AND country_code IS NULL),
  false, 'it arrives switched off');
SELECT is((SELECT value FROM public.remote_config WHERE key = 'meet.tag_along' AND country_code IS NULL),
  '{"per_day": 3, "max_open": 2, "asks_per_day": 10, "texts_per_day": 30, "min_lead_minutes": 60,
    "max_ahead_days": 30, "max_stay_hours": 72, "note_max_chars": 300}'::jsonb, 'with its limits');
SELECT is((SELECT array_agg(t.tier ORDER BY t.tier)
           FROM public.remote_config c, jsonb_each(c.value) t (tier, def)
           WHERE c.key = 'meet.tiers' AND c.country_code IS NULL AND t.def -> 'perks' ? 'tag_along'),
  ARRAY['premium', 'vip'], 'Premium and VIP carry the perk, and Gold has it through Premium');
SELECT is(ARRAY[private.meet_has_perk(pg_temp.uid('ada'), 'tag_along'),
                private.meet_has_perk(pg_temp.uid('bola'), 'tag_along'),
                private.meet_has_perk(pg_temp.uid('chi'), 'tag_along'),
                private.meet_has_perk(pg_temp.uid('dayo'), 'tag_along')],
  ARRAY[true, true, true, false], 'so every plan on sale opens it, and no plan does not');

SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'off', public.meet_get_state();
SELECT is((SELECT val -> 'features' ? 'tag_along' FROM got WHERE name = 'off'), false,
  'with the switch off the feature is not listed');
SELECT is((SELECT array_agg(k ORDER BY k) FROM got, jsonb_object_keys(val -> 'unread') k WHERE name = 'off'),
  ARRAY['chats', 'likes', 'matches', 'requests'], 'and the numbers are the ones every app knows');
SELECT is(ARRAY[pg_temp.create_post('000000000001', pg_temp.evening(3)),
                pg_temp.answer('SELECT count(*) FROM public.meet_tag_alongs()'),
                pg_temp.answer('SELECT public.meet_tag_along_count()'),
                pg_temp.answer('SELECT public.meet_get_tag_along(gen_random_uuid())'),
                pg_temp.answer('SELECT public.meet_my_tag_alongs()'),
                pg_temp.answer($$SELECT public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000002', gen_random_uuid(), NULL)$$),
                pg_temp.answer($$SELECT public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000003', gen_random_uuid(), true)$$)],
  array_fill('P0001 ERR_FEATURE_UNAVAILABLE'::text, ARRAY[7]), 'and every way in is shut, the number too');
SELECT is(ARRAY[pg_temp.answer($$SELECT public.meet_cancel_tag_along('c1820000-0000-4000-8000-000000000004', gen_random_uuid())$$),
                pg_temp.answer($$SELECT public.meet_withdraw_tag_along_request('c1820000-0000-4000-8000-000000000005', gen_random_uuid())$$),
                pg_temp.answer($$SELECT public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000006', gen_random_uuid(), false)$$)],
  array_fill('P0001 ERR_MEET_TAG_ALONG_NOT_FOUND'::text, ARRAY[3]), 'only the ways out stay open');
RESET ROLE;

UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.tag_along' AND country_code IS NULL;

-- ---------------------------------------------------------------------------
-- The gate. One answer for each thing that is missing, the tick before the plan, and the same for a
-- post that exists as for one that does not.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
SELECT matches(pg_temp.create_post('000000000010', pg_temp.evening(3)),
  '^\{"field": null, "reason": null, "status": "posted", "tag_along_id": "[0-9a-f-]{36}", "restricted_until": null\}$',
  'somebody with the tick and a plan says where they are going');
RESET ROLE;
INSERT INTO ids SELECT 'post', p.id FROM public.meet_tag_alongs p WHERE p.profile_id = pg_temp.id('ada');

CREATE FUNCTION pg_temp.doors(p_name text) RETURNS text[] LANGUAGE plpgsql AS $fn$
DECLARE
  v_out text[];
BEGIN
  PERFORM pg_temp.act(p_name);
  v_out := ARRAY[
    pg_temp.answer('SELECT count(*) FROM public.meet_tag_alongs()'),
    pg_temp.answer(format('SELECT public.meet_get_tag_along(%L)', pg_temp.id('post'))),
    pg_temp.answer('SELECT public.meet_get_tag_along(gen_random_uuid())'),
    pg_temp.create_post('0000000000' || length(p_name)::text || '0', pg_temp.evening(2)),
    pg_temp.answer(format($$SELECT public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000020', %L, NULL)$$, pg_temp.id('post')))];
  RETURN v_out;
END $fn$;
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.doors('dayo'), array_fill('P0001 ERR_MEET_PERK_REQUIRED tag_along'::text, ARRAY[5]),
  'the tick without a plan opens nothing, and the plan is what is named');
SELECT is(pg_temp.doors('efe'), array_fill('P0001 ERR_MEET_VERIFICATION_REQUIRED'::text, ARRAY[5]),
  'a plan without the tick opens nothing either, and the tick is what is named');
SELECT is(pg_temp.doors('gozi'), array_fill('P0001 ERR_MEET_PROFILE_INCOMPLETE'::text, ARRAY[5]),
  'nor does no profile');
SELECT is(pg_temp.doors('femi'), array_fill('P0001 ERR_MEET_PROFILE_INCOMPLETE paused'::text, ARRAY[5]),
  'nor a paused one');
RESET ROLE;
UPDATE public.meet_profiles SET photo_verified_at = NULL WHERE id = pg_temp.id('dayo');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.doors('dayo'), array_fill('P0001 ERR_MEET_VERIFICATION_REQUIRED'::text, ARRAY[5]),
  'with neither the tick is asked for first');
RESET ROLE;
UPDATE public.meet_profiles SET photo_verified_at = now() WHERE id = pg_temp.id('dayo');
UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.chat' AND country_code IS NULL;
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.doors('chi'), array_fill('P0001 ERR_FEATURE_UNAVAILABLE'::text, ARRAY[5]),
  'without chats there is no Tag along');
RESET ROLE;
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.chat' AND country_code IS NULL;
SELECT pg_temp.act('dayo');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_my_tag_alongs(), '{"mine": [], "asked": []}'::jsonb,
  'their own page is there for everybody, and empty');
SELECT is((public.meet_get_state() -> 'features') ? 'tag_along', true,
  'and somebody without a plan is told the feature exists');
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"role": "authenticated"}', true);
SET LOCAL ROLE authenticated;
SELECT is(ARRAY[pg_temp.answer('SELECT count(*) FROM public.meet_tag_alongs()'), pg_temp.answer('SELECT public.meet_tag_along_count()')]::text
            ~ '^.*ERR_UNAUTHENTICATED.*ERR_UNAUTHENTICATED.*$', true, 'nobody without a sign-in');
RESET ROLE;

-- What somebody is answered after a change that is undone again.
CREATE FUNCTION pg_temp.if_so(p_change text, p_name text, p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_out text;
BEGIN
  EXECUTE replace(p_change, '$me', quote_literal(pg_temp.uid(p_name)));
  PERFORM pg_temp.act(p_name);
  SET LOCAL ROLE authenticated;
  v_out := pg_temp.answer(p_sql);
  RAISE EXCEPTION 'undo' USING ERRCODE = 'UNDO1';
EXCEPTION WHEN SQLSTATE 'UNDO1' THEN
  RETURN v_out;
END $fn$;
-- Somebody who can never take part, or not now, is not shown a door that is shut. One whom Meet holds
-- after a report is, or it would tell them.
CREATE FUNCTION pg_temp.shown_if(p_change text) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.if_so(p_change, 'dayo', $$SELECT (public.meet_get_state() -> 'features') ? 'tag_along'$$);
$fn$;
SELECT is(ARRAY[
    pg_temp.shown_if($$SELECT 1$$),
    pg_temp.shown_if($$UPDATE public.meet_eligibility SET status = 'refused_minor', birth_date = NULL WHERE user_id = $me$$),
    pg_temp.shown_if($$UPDATE public.meet_eligibility SET status = 'revoked', birth_date = NULL WHERE user_id = $me$$),
    pg_temp.shown_if($$INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash) VALUES ($me, 'android', '\x82');
                       INSERT INTO public.meet_age_refusal_devices (device_fingerprint_hash, expires_at) VALUES ('\x82', now() + interval '1 day')$$),
    pg_temp.shown_if($$INSERT INTO public.meet_suspensions (user_id, reason_code, decided_by, ends_at) VALUES ($me, 'harassment', $me, now() + interval '7 days')$$),
    pg_temp.shown_if($$INSERT INTO public.meet_suspensions (user_id, reason_code, decided_by, ends_at) VALUES ($me, 'harassment', $me, now() + interval '7 days');
                       UPDATE public.remote_config SET value = '2' WHERE key = 'meet.guidelines_version'$$)],
  ARRAY['true', 'false', 'false', 'false', 'false', 'false'],
  'nobody whom Meet has turned away, or has suspended, is shown the feature');
SELECT is(ARRAY[
    pg_temp.shown_if($$UPDATE public.meet_eligibility SET status = 'refused_minor', birth_date = NULL, attested_at = now() - interval '31 days' WHERE user_id = $me$$),
    pg_temp.shown_if($$DELETE FROM public.meet_eligibility WHERE user_id = $me$$),
    pg_temp.shown_if($$INSERT INTO public.meet_suspensions (user_id, reason_code, decided_by, starts_at, ends_at)
                       VALUES ($me, 'harassment', $me, now() - interval '9 days', now() - interval '2 days')$$),
    pg_temp.shown_if($$UPDATE public.meet_profiles SET hold_reason = 'report_threshold', hold_at = now() WHERE user_id = $me$$),
    pg_temp.shown_if($$UPDATE public.meet_profiles SET paused_at = now() WHERE user_id = $me$$)],
  array_fill('true'::text, ARRAY[5]),
  'whoever may begin again, has not begun, or whose suspension is over is, and whoever is held is not told by it');

-- The two answers about who may take part never disagree: whoever passes the gate sees the feature.
UPDATE public.feature_flags SET enabled = false
WHERE key IN ('meet.photo_verification', 'meet.vip') AND country_code IS NULL;
SELECT is((SELECT count(*)::integer FROM ids
           WHERE id IS NOT NULL AND name <> 'post' AND private.meet_tag_along_refusal(user_id) IS NULL
             AND NOT private.meet_tag_along_listed(user_id, CASE name WHEN 'hassan' THEN 'GH' ELSE 'NG' END)), 0,
  'whoever may take part is shown the feature, also when plans and selfies are no longer offered');
SELECT is((SELECT array_agg(name ORDER BY name) FROM ids
           WHERE name IN ('dayo', 'efe') AND private.meet_tag_along_listed(user_id, 'NG')), NULL,
  'and nobody is sent on a way that is closed');
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.photo_verification', 'meet.vip') AND country_code IS NULL;

-- ---------------------------------------------------------------------------
-- A post: what it needs, its limits, and a call that comes twice.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('joy');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY[
    pg_temp.create_post('000000000101', pg_temp.evening(3), p_title => 'somewhere nice'),
    pg_temp.create_post('000000000102', pg_temp.evening(3), p_title => NULL),
    pg_temp.create_post('000000000103', pg_temp.evening(3), p_place => ' '),
    pg_temp.create_post('000000000104', pg_temp.evening(3), p_place => repeat('a', 201)),
    pg_temp.create_post('000000000105', pg_temp.evening(3), p_lat => 'NaN'),
    pg_temp.create_post('000000000106', pg_temp.evening(3), p_lng => 181),
    pg_temp.create_post('000000000107', NULL),
    pg_temp.create_post('000000000108', 'infinity'),
    pg_temp.create_post('000000000109', pg_temp.evening(3), p_note => repeat('a ', 151) || 'b')],
  ARRAY['22023 ERR_INVALID_ARGUMENT title', '22023 ERR_INVALID_ARGUMENT title',
        '22023 ERR_INVALID_ARGUMENT place_name', '22023 ERR_INVALID_ARGUMENT place_name',
        '22023 ERR_INVALID_ARGUMENT place', '22023 ERR_INVALID_ARGUMENT place',
        '22023 ERR_INVALID_ARGUMENT starts_at', '22023 ERR_INVALID_ARGUMENT starts_at',
        '22023 ERR_INVALID_ARGUMENT note'],
  'a kind of outing from the list, a place, a start and an end, and a short note');
SELECT is(ARRAY[
    pg_temp.create_post('000000000111', now() + interval '59 minutes'),
    pg_temp.create_post('000000000112', now() - interval '1 day'),
    pg_temp.create_post('000000000113', now() + interval '30 days 1 minute'),
    pg_temp.create_post('000000000114', pg_temp.evening(3), interval '29 minutes'),
    pg_temp.create_post('000000000115', pg_temp.evening(3), interval '-2 hours'),
    pg_temp.create_post('000000000116', pg_temp.evening(3), interval '72 hours 1 minute')],
  ARRAY['P0001 ERR_MEET_TAG_ALONG_TIME_INVALID starts_too_soon', 'P0001 ERR_MEET_TAG_ALONG_TIME_INVALID starts_too_soon',
        'P0001 ERR_MEET_TAG_ALONG_TIME_INVALID starts_too_late', 'P0001 ERR_MEET_TAG_ALONG_TIME_INVALID stay_too_short',
        'P0001 ERR_MEET_TAG_ALONG_TIME_INVALID stay_too_short', 'P0001 ERR_MEET_TAG_ALONG_TIME_INVALID stay_too_long'],
  'an hour ahead, a month at most, and up to three days');
SELECT is(ARRAY[
    pg_temp.create_post('000000000121', pg_temp.evening(3), p_lat => -1.95, p_lng => 30.06),
    pg_temp.create_post('000000000122', pg_temp.evening(3), p_lat => 0, p_lng => -30),
    pg_temp.create_post('000000000123', pg_temp.evening(3), p_lat => 24, p_lng => 8)],
  array_fill('P0001 ERR_LOCATION_UNAVAILABLE'::text, ARRAY[3]),
  'a place in their own country, not in the sea, and not in a desert a thousand kilometres from its nearest city');
INSERT INTO got SELECT 'joy1', pg_temp.create_post('000000000131', pg_temp.evening(5), interval '72 hours', NULL,
                                                   'sightseeing', '  Jabi   Lake Mall ', 9.0765, 7.4250)::jsonb;
SELECT is(pg_temp.create_post('000000000131', pg_temp.evening(5), interval '72 hours', NULL, 'sightseeing',
                              'Jabi Lake Mall', 9.0765, 7.4250)::jsonb, (SELECT val FROM got WHERE name = 'joy1'),
  'a call that comes twice gives one post');
SELECT is(pg_temp.create_post('000000000131', pg_temp.evening(6)), 'P0001 ERR_IDEMPOTENCY_KEY_REUSED',
  'and its key is not good for another');
SELECT is(pg_temp.answer(format('SELECT public.meet_create_tag_along(%L, %L, %L, 6.43, 3.42, %L, %L, NULL)', 'short',
                                'food', 'Yellow Chilli', pg_temp.evening(3), pg_temp.evening(3) + interval '1 hour')),
  '22023 ERR_IDEMPOTENCY_KEY_INVALID', 'without a key nothing is written');
RESET ROLE;
SELECT is((SELECT ARRAY[p.place_name, p.city_code, p.status, p.moderation, coalesce(p.note, '-')]
           FROM public.meet_tag_alongs p WHERE p.profile_id = pg_temp.id('joy')),
  ARRAY['Jabi Lake Mall', 'abuja', 'open', 'clean', '-'],
  'the place is kept as it is called, with the nearest city');
SELECT pg_temp.act('joy');
SET LOCAL ROLE authenticated;
SELECT matches(pg_temp.create_post('000000000132', pg_temp.evening(6)), '"posted"', 'a second open post');
SELECT is(pg_temp.create_post('000000000133', pg_temp.evening(7)), 'P0001 ERR_MEET_TAG_ALONG_LIMIT',
  'but not a third at the same time');
SELECT is(public.meet_cancel_tag_along('c1820000-0000-4000-8000-000000000134',
            (SELECT (val ->> 'tag_along_id')::uuid FROM got WHERE name = 'joy1')) ->> 'status', 'cancelled',
  'one is called off');
SELECT matches(pg_temp.create_post('000000000135', pg_temp.evening(7)), '"posted"', 'which leaves room for another');
SELECT is(public.meet_cancel_tag_along('c1820000-0000-4000-8000-000000000136',
            (public.meet_my_tag_alongs() -> 'mine' -> 0 ->> 'tag_along_id')::uuid) ->> 'status', 'cancelled', 'and again');
SELECT is(pg_temp.create_post('000000000137', pg_temp.evening(8)), 'P0001 ERR_MEET_DAILY_LIMIT',
  'three in a day are enough, called off or not');
RESET ROLE;
UPDATE public.remote_config SET value = value || '{"max_open": 5, "per_day": 9}'
WHERE key = 'meet.tag_along' AND country_code IS NULL;
SELECT pg_temp.act('joy');
SET LOCAL ROLE authenticated;
SELECT matches(pg_temp.create_post('000000000138', pg_temp.evening(8)), '"posted"', 'both limits are the setting''s');
RESET ROLE;
DELETE FROM public.meet_tag_alongs WHERE profile_id = pg_temp.id('joy');

-- ---------------------------------------------------------------------------
-- What each of them reads.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('bola');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'list', jsonb_agg(l) FROM public.meet_tag_alongs() l;
INSERT INTO got SELECT 'stranger', public.meet_get_tag_along(pg_temp.id('post'));
RESET ROLE;
SELECT is((SELECT val -> 0 FROM got WHERE name = 'list'), (SELECT val FROM got WHERE name = 'stranger'),
  'the list and the page say the same');
SELECT is((SELECT val - 'person' - 'km' FROM got WHERE name = 'stranger'), jsonb_build_object(
    'tag_along_id', pg_temp.id('post'), 'role', 'other', 'status', 'open', 'title', 'cinema',
    'note', 'I want to see the new film.', 'city_code', 'lagos', 'area_label', 'Lagos',
    'day', (now() AT TIME ZONE 'Africa/Lagos')::date + 3, 'part_of_day', 'evening', 'hours', 3,
    'place', NULL, 'starts_at', NULL, 'ends_at', NULL, 'my_request', NULL, 'can_ask', true,
    'requests', NULL, 'companion', NULL, 'hidden_because', NULL, 'unseen', false, 'created_at', NULL),
  'a stranger reads the kind of outing, the note, the city, the day and the part of it');
SELECT is((SELECT array_agg(k ORDER BY k) FROM got, jsonb_object_keys(val -> 'person') k WHERE name = 'stranger'),
  ARRAY['first_name', 'photo', 'profile_id', 'verified'], 'and of the person a first name, a photo and the tick');
SELECT is((SELECT (val ->> 'km')::integer FROM got WHERE name = 'stranger'),
  (SELECT greatest(1, round(extensions.ST_Distance(mp.area_point, extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(
     extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.4094, 6.4269), 4326), 5)), 4326)::extensions.geography) / 1000))::integer
   FROM public.meet_profiles mp WHERE mp.id = pg_temp.id('bola')), 'with whole kilometres to the area, not to the place');
CREATE FUNCTION pg_temp.gives_away(p_answer jsonb) RETURNS boolean LANGUAGE sql AS $fn$
  SELECT p_answer::text ~* 'Silverbird|Ahmadu|6\.42|3\.40|18:30|17:30|21:30|20:30'
      OR p_answer::text ~ pg_temp.uid('ada')::text;
$fn$;
SELECT is((SELECT array_agg(name ORDER BY name) FROM got WHERE name IN ('list', 'stranger') AND pg_temp.gives_away(val)), NULL,
  'nowhere in either answer is the place, the hour or a login');
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'author', public.meet_get_tag_along(pg_temp.id('post'));
SELECT is((SELECT count(*)::integer FROM public.meet_tag_alongs()), 0, 'nobody meets their own post in the list');
SELECT is(pg_temp.answer(format($$SELECT public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000201', %L, NULL)$$, pg_temp.id('post'))),
  'P0001 ERR_MEET_TAG_ALONG_CLOSED', 'or asks to go with themselves');
RESET ROLE;
SELECT is((SELECT val - 'created_at' FROM got WHERE name = 'author'), jsonb_build_object(
    'tag_along_id', pg_temp.id('post'), 'role', 'author', 'status', 'open', 'title', 'cinema',
    'note', 'I want to see the new film.', 'city_code', 'lagos', 'area_label', 'Lagos', 'km', NULL,
    'day', (now() AT TIME ZONE 'Africa/Lagos')::date + 3, 'part_of_day', 'evening', 'hours', 3,
    'place', '{"name": "Silverbird Galleria, Ahmadu Bello Way", "lat": 6.4269, "lng": 3.4094}'::jsonb,
    'starts_at', pg_temp.evening(3), 'ends_at', pg_temp.evening(3) + interval '3 hours', 'person', NULL,
    'my_request', NULL, 'can_ask', false, 'requests', '[]'::jsonb, 'companion', NULL,
    'hidden_because', NULL, 'unseen', false),
  'its author reads the place and the times');
SELECT pg_temp.act('hassan');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY[(SELECT count(*)::text FROM public.meet_tag_alongs()),
                pg_temp.answer(format('SELECT public.meet_get_tag_along(%L)', pg_temp.id('post'))),
                pg_temp.answer('SELECT public.meet_get_tag_along(gen_random_uuid())')],
  ARRAY['0', 'P0001 ERR_MEET_TAG_ALONG_NOT_FOUND', 'P0001 ERR_MEET_TAG_ALONG_NOT_FOUND'],
  'in another country the post does not exist');
SELECT is(ARRAY[pg_temp.answer('SELECT count(*) FROM public.meet_tag_alongs(0)'),
                pg_temp.answer('SELECT count(*) FROM public.meet_tag_alongs(51)'),
                pg_temp.answer('SELECT public.meet_get_tag_along(NULL)')],
  ARRAY['22023 ERR_INVALID_ARGUMENT limit', '22023 ERR_INVALID_ARGUMENT limit', '22023 ERR_INVALID_ARGUMENT'],
  'and a page has a size');
RESET ROLE;

-- The order says no more than the cards: by day, by part of the day, then by distance.
SELECT pg_temp.act('chi');
SET LOCAL ROLE authenticated;
SELECT matches(pg_temp.create_post('000000000301', pg_temp.evening(3) + interval '6 hours 30 minutes', p_title => 'party'), '"posted"', 'one in the morning');
SELECT matches(pg_temp.create_post('000000000302', pg_temp.evening(3) + interval '15 hours', p_title => 'sport'), '"posted"', 'half past nine');
SELECT matches(pg_temp.create_post('000000000303', pg_temp.evening(3) - interval '1 hour', p_title => 'food', p_lat => 9.06, p_lng => 7.49), '"posted"', 'far away, an hour earlier');
RESET ROLE;
-- Its id is made the first of all, so that an order or a page that forgets the distance shows every time.
UPDATE public.meet_tag_alongs SET id = '00000000-0000-4000-8000-182182182182'
WHERE profile_id = pg_temp.id('chi') AND title = 'food';
SELECT pg_temp.act('bola');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg((l ->> 'title') || ' ' || ((l ->> 'day')::date - (now() AT TIME ZONE 'Africa/Lagos')::date)
                            || ' ' || (l ->> 'part_of_day') ORDER BY n)
           FROM public.meet_tag_alongs() WITH ORDINALITY t (l, n)),
  ARRAY['cinema 3 evening', 'food 3 evening', 'party 3 night', 'sport 4 morning'],
  'one in the morning belongs to the night before, and the nearer of two evenings comes first');
SELECT is((SELECT count(*)::integer FROM public.meet_tag_alongs(2)), 2, 'as many as asked for');
RESET ROLE;

-- Page after page: everything once and in the same order, also two posts that differ in nothing a
-- reader may know, and whatever becomes of the last one of a page.
SELECT pg_temp.act('ike');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY[pg_temp.create_post('000000000311', pg_temp.evening(4), p_title => 'food')::jsonb ->> 'status',
                pg_temp.create_post('000000000312', pg_temp.evening(4), p_title => 'food')::jsonb ->> 'status'],
  ARRAY['posted', 'posted'], 'two dinners on the same evening');
RESET ROLE;
CREATE FUNCTION pg_temp.page(p_size integer, p_after jsonb DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT coalesce(jsonb_agg(l ORDER BY n), '[]') FROM public.meet_tag_alongs(p_size, p_after) WITH ORDINALITY t (l, n);
$fn$;
CREATE FUNCTION pg_temp.walk(p_size integer) RETURNS jsonb LANGUAGE plpgsql AS $fn$
DECLARE
  v_page jsonb := pg_temp.page(p_size);
  v_all  jsonb := v_page;
BEGIN
  WHILE jsonb_array_length(v_page) = p_size AND jsonb_array_length(v_all) < 20 LOOP  -- a wrong place would never end
    v_page := pg_temp.page(p_size, v_page -> -1);
    v_all := v_all || v_page;
  END LOOP;
  RETURN v_all;
END $fn$;
SELECT pg_temp.act('bola');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'whole', pg_temp.page(50);
SELECT is((SELECT jsonb_array_length(val) FROM got WHERE name = 'whole'), 6, 'six posts');
SELECT is(ARRAY[pg_temp.walk(1), pg_temp.walk(2), pg_temp.walk(4)], (SELECT array_fill(val, ARRAY[3]) FROM got WHERE name = 'whole'),
  'one by one, two by two or four by four, it is the same list');
INSERT INTO got SELECT 'last', (SELECT val -> 1 FROM got WHERE name = 'whole');
INSERT INTO got SELECT 'rest', (SELECT val - 1 - 0 FROM got WHERE name = 'whole');
SELECT is((SELECT pg_temp.page(50, jsonb_build_object('day', val -> 'day', 'part_of_day', val -> 'part_of_day', 'km', val -> 'km',
                                                      'tag_along_id', val -> 'tag_along_id')) FROM got WHERE name = 'last'),
  (SELECT val FROM got WHERE name = 'rest'), 'four things say where to go on');
SELECT is(pg_temp.page(50, 'null'), (SELECT val FROM got WHERE name = 'whole'), 'and nothing is the beginning');
SELECT is((SELECT array_agg(DISTINCT pg_temp.answer(format('SELECT count(*) FROM public.meet_tag_alongs(30, %L)', g.val || b)))
           FROM got g, unnest(ARRAY['{"day": "2026-13-40"}', '{"day": "tomorrow"}', '{"day": null}', '{"part_of_day": "noon"}',
                                    '{"part_of_day": null}', '{"km": -1}', '{"km": 1.5}', '{"km": "near"}', '{"km": 12345678901}',
                                    '{"tag_along_id": "x"}', '{"tag_along_id": null}']::jsonb[]) b
           WHERE g.name = 'last')
          || ARRAY[pg_temp.answer($$SELECT count(*) FROM public.meet_tag_alongs(30, '{}')$$),
                   pg_temp.answer($$SELECT count(*) FROM public.meet_tag_alongs(30, '[]')$$),
                   pg_temp.answer($$SELECT count(*) FROM public.meet_tag_alongs(30, '"x"')$$)],
  array_fill('22023 ERR_INVALID_ARGUMENT after'::text, ARRAY[4]), 'anything else is refused');
RESET ROLE;
UPDATE public.meet_tag_alongs SET status = 'cancelled', cancelled_at = now()
WHERE id = (SELECT (val ->> 'tag_along_id')::uuid FROM got WHERE name = 'last');
SELECT pg_temp.act('bola');
SET LOCAL ROLE authenticated;
SELECT is((SELECT pg_temp.page(50, val) FROM got WHERE name = 'last'), (SELECT val FROM got WHERE name = 'rest'),
  'a post that is gone by then makes nothing skip or come twice');
RESET ROLE;
UPDATE public.meet_profiles SET hold_reason = 'report_threshold', hold_at = now() WHERE id = pg_temp.id('bola');
SELECT pg_temp.act('bola');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.page(50), '[]'::jsonb, 'whom nobody sees at the moment sees nobody, and is not told why');
RESET ROLE;
UPDATE public.meet_profiles SET hold_reason = NULL, hold_at = NULL WHERE id = pg_temp.id('bola');
DELETE FROM public.meet_tag_alongs WHERE profile_id IN (pg_temp.id('chi'), pg_temp.id('ike'));

-- ---------------------------------------------------------------------------
-- How many people are looking for company: the one thing that is said to somebody who does not take
-- part. People and not posts, and only those whom a member would meet in the list. A member has the
-- list and is given no number: next to each other the two would say how many people there keep out of
-- their way.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('joy');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY[pg_temp.create_post('000000000321', pg_temp.evening(3))::jsonb ->> 'status', pg_temp.create_post('000000000322', pg_temp.evening(4))::jsonb ->> 'status'],
  ARRAY['posted', 'posted'], 'one person, two posts');
RESET ROLE;
CREATE FUNCTION pg_temp.number_if(p_change text, p_name text DEFAULT 'dayo') RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.if_so(replace(p_change, '$joy', quote_literal(pg_temp.id('joy'))), p_name, 'SELECT public.meet_tag_along_count()');
$fn$;
SELECT is((SELECT array_agg(pg_temp.number_if('SELECT 1', n) ORDER BY o) FROM unnest(ARRAY['dayo', 'efe', 'gozi']) WITH ORDINALITY u (n, o)),
  array_fill('2'::text, ARRAY[3]), 'somebody without a plan, without the tick or without a profile reads of two people');
SELECT is((SELECT array_agg(pg_temp.number_if(c, n) ORDER BY o) FROM unnest(
    ARRAY['ada', 'bola', 'joy', 'femi', 'bola', 'bola', 'bola'],
    ARRAY['SELECT 1', 'SELECT 1', 'SELECT 1', 'SELECT 1',
          $$UPDATE public.meet_profiles SET hold_reason = 'report_threshold', hold_at = now() WHERE user_id = $me$$,
          $$UPDATE public.meet_profiles SET status = 'pending_review' WHERE user_id = $me$$,
          $$INSERT INTO public.blocks (blocker_id, blocked_id, source) SELECT mp.user_id, $me, 'meet' FROM public.meet_profiles mp WHERE mp.id = $joy$$]) WITH ORDINALITY u (n, c, o)),
  array_fill('nothing'::text, ARRAY[7]),
  'whoever has the tick and a plan reads none: with a post or without, paused, held, with an unfinished profile, or blocked by one of them');
SELECT is(ARRAY[pg_temp.number_if($$UPDATE public.meet_subscriptions SET gives_access = false WHERE user_id = $me$$, 'joy'),
                pg_temp.number_if($$UPDATE public.meet_profiles SET photo_verified_at = NULL WHERE user_id = $me$$, 'hassan')], ARRAY['1', '0'],
  'nobody reads of themselves, and every country has its own number');
-- The tick follows the main photo. Ada's selfie was compared with the first photo and not with the second.
INSERT INTO ids SELECT 'ada first photo', ph.id FROM public.meet_photos ph WHERE ph.profile_id = pg_temp.id('ada');
INSERT INTO ids VALUES ('ada second photo', gen_random_uuid()), ('ada selfie', gen_random_uuid());
INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width, height, mime, status)
SELECT i.id, pg_temp.id('ada'), 1, pg_temp.id('ada') || '/p/' || i.id || '.jpg', pg_temp.id('ada') || '/pt/' || i.id || '.jpg',
       sha256('ada second'), 1080, 1350, 'image/jpeg', 'approved'
FROM ids i WHERE i.name = 'ada second photo';
INSERT INTO public.meet_verifications (id, user_id, pose_key, pose_expires_at, status, submitted_at, decided_at, compared_photo_ids)
VALUES (pg_temp.id('ada selfie'), pg_temp.uid('ada'), 'thumb_up', now(), 'approved', now(), now(), ARRAY[pg_temp.id('ada first photo')]);
UPDATE public.meet_profiles SET photo_verification_id = pg_temp.id('ada selfie') WHERE id = pg_temp.id('ada');
CREATE FUNCTION pg_temp.with_first(p_first text, p_second text) RETURNS text[] LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act('ada');
  PERFORM public.meet_reorder_photos('c1820000-order-' || replace(p_first, ' ', '-'), ARRAY[pg_temp.id(p_first), pg_temp.id(p_second)]);
  RETURN ARRAY[(SELECT CASE WHEN mp.photo_verified_at IS NULL THEN 'no tick' ELSE 'tick' END FROM public.meet_profiles mp WHERE mp.id = pg_temp.id('ada')),
               pg_temp.answer('SELECT (count(*) > 0)::text FROM public.meet_tag_alongs()'),
               pg_temp.answer('SELECT public.meet_tag_along_count()')];
END $fn$;
SELECT is(ARRAY[pg_temp.with_first('ada second photo', 'ada first photo'), pg_temp.with_first('ada first photo', 'ada second photo')],
  ARRAY[ARRAY['no tick', 'P0001 ERR_MEET_VERIFICATION_REQUIRED', 'nothing'], ARRAY['tick', 'true', 'nothing']],
  'a member with a plan and an approved selfie reads none either while another main photo keeps the tick away');
SELECT is(ARRAY[pg_temp.number_if($$UPDATE public.meet_profiles SET photo_verified_at = NULL, photo_verification_id = NULL WHERE user_id = $me$$, 'ada'),
                pg_temp.number_if($$UPDATE public.meet_subscriptions SET gives_access = false WHERE user_id = $me$$, 'ada')], ARRAY['1', '1'],
  'without the approval or without the plan they do not take part, and read how many others do');
UPDATE public.meet_profiles SET photo_verification_id = NULL WHERE id = pg_temp.id('ada');
DELETE FROM public.meet_photos WHERE id = pg_temp.id('ada second photo');
DELETE FROM public.meet_verifications WHERE id = pg_temp.id('ada selfie');
DELETE FROM public.notifications WHERE user_id = pg_temp.uid('ada') AND title_key = 'notification.meet.verification.title';
SELECT is((SELECT array_agg(pg_temp.number_if(c) ORDER BY o) FROM unnest(ARRAY[
    $$UPDATE public.meet_profiles SET paused_at = now() WHERE id = $joy$$,
    $$UPDATE public.meet_profiles SET photo_verified_at = NULL WHERE id = $joy$$,
    $$UPDATE public.meet_profiles SET hold_reason = 'report_threshold', hold_at = now() WHERE id = $joy$$,
    $$UPDATE public.meet_subscriptions s SET gives_access = false FROM public.meet_profiles mp WHERE mp.user_id = s.user_id AND mp.id = $joy$$,
    $$INSERT INTO public.meet_suspensions (user_id, reason_code, decided_by, ends_at) SELECT mp.user_id, 'harassment', mp.user_id, now() + interval '7 days' FROM public.meet_profiles mp WHERE mp.id = $joy$$,
    $$UPDATE public.meet_tag_alongs SET moderation = 'held' WHERE profile_id = $joy$$,
    $$UPDATE public.meet_tag_alongs SET starts_at = now() - interval '1 minute' WHERE profile_id = $joy$$,
    $$UPDATE public.meet_tag_alongs SET status = 'filled' WHERE profile_id = $joy$$,
    $$UPDATE public.meet_tag_alongs SET status = 'cancelled', cancelled_at = now() WHERE profile_id = $joy$$]) WITH ORDINALITY u (c, o)),
  array_fill('1'::text, ARRAY[9]),
  'not somebody who is paused, has no tick, is held, whose plan has ended or who is suspended, and not for a post that is held, has begun, is taken or called off');
SELECT is(pg_temp.number_if($$UPDATE public.meet_tag_alongs SET status = 'filled' WHERE id = (SELECT p.id FROM public.meet_tag_alongs p WHERE p.profile_id = $joy LIMIT 1)$$),
  '2', 'one post that is still open is enough');
SELECT is(ARRAY[
    pg_temp.number_if($$INSERT INTO public.blocks (blocker_id, blocked_id, source) SELECT mp.user_id, $me, 'meet' FROM public.meet_profiles mp WHERE mp.id = $joy$$),
    pg_temp.number_if($$INSERT INTO public.blocks (blocker_id, blocked_id, source) SELECT $me, mp.user_id, 'meet' FROM public.meet_profiles mp WHERE mp.id = $joy$$)],
  ARRAY['2', '2'], 'a block does not show in it, whoever made it');
SELECT is(ARRAY[
    pg_temp.number_if($$UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.tag_along'$$),
    pg_temp.number_if($$UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.vip'$$),
    pg_temp.number_if($$DELETE FROM public.meet_eligibility WHERE user_id = $me$$),
    pg_temp.number_if($$UPDATE public.meet_eligibility SET status = 'refused_minor', birth_date = NULL WHERE user_id = $me$$),
    pg_temp.number_if($$INSERT INTO public.meet_suspensions (user_id, reason_code, decided_by, ends_at) VALUES ($me, 'harassment', $me, now() + interval '7 days')$$)],
  ARRAY['P0001 ERR_FEATURE_UNAVAILABLE', 'P0001 ERR_FEATURE_UNAVAILABLE', 'P0001 ERR_MEET_ELIGIBILITY_REQUIRED',
        'P0001 ERR_MEET_UNAVAILABLE', 'P0001 ERR_MEET_SUSPENDED'],
  'switched off there is none, and none for somebody who is not shown the feature or not in Meet');
-- A hundred and one more people, each with a post.
INSERT INTO auth.users (id, phone)
SELECT ('c82' || to_char(n, 'FM00000') || '-0000-4000-8000-182182182182')::uuid, '23480001820' || n FROM generate_series(200, 300) n;
CREATE TEMP TABLE crowd AS
SELECT u.id AS user_id, gen_random_uuid() AS photo_id FROM auth.users u WHERE u.id::text ~ '^c8200[23][0-9]{2}-.*182182182182$';
UPDATE public.profiles p SET country_code = 'NG' FROM crowd c WHERE p.user_id = c.user_id;
INSERT INTO private.meet_testers (user_id) SELECT user_id FROM crowd;
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version) SELECT user_id, 'eligible', '1994-02-02', 1 FROM crowd;
INSERT INTO public.meet_subscriptions (user_id, entitlement, gives_access) SELECT user_id, 'premium', true FROM crowd;
INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash, area_point, area_set_at, area_city_code, last_active_on, photo_verified_at)
SELECT c.user_id, 'NG', 'Ola', 'woman', mp.area_geohash, mp.area_point, mp.area_set_at, mp.area_city_code, mp.last_active_on, now()
FROM crowd c, public.meet_profiles mp WHERE mp.id = pg_temp.id('ada');
INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width, height, mime, status)
SELECT c.photo_id, mp.id, 0, mp.id || '/p/' || c.photo_id || '.jpg', mp.id || '/pt/' || c.photo_id || '.jpg',
       sha256(convert_to(c.user_id::text, 'UTF8')), 1080, 1350, 'image/jpeg', 'approved'
FROM crowd c JOIN public.meet_profiles mp ON mp.user_id = c.user_id;
SELECT count(private.meet_refresh_profile(mp.id)) FROM crowd c JOIN public.meet_profiles mp ON mp.user_id = c.user_id;
INSERT INTO public.meet_tag_alongs (profile_id, country_code, title, place_name, place_point, city_code, starts_at, ends_at)
SELECT mp.id, 'NG', 'cinema', 'Freedom Park', extensions.ST_SetSRID(extensions.ST_MakePoint(3.3963, 6.4487), 4326)::extensions.geography,
       'lagos', pg_temp.evening(3), pg_temp.evening(3) + interval '3 hours'
FROM crowd c JOIN public.meet_profiles mp ON mp.user_id = c.user_id;
SELECT is(pg_temp.number_if('SELECT 1'), '100', 'it stops at a hundred');
DELETE FROM public.meet_tag_alongs p USING public.meet_profiles mp, crowd c WHERE mp.id = p.profile_id AND mp.user_id = c.user_id;
DELETE FROM public.meet_tag_alongs WHERE profile_id = pg_temp.id('joy');

-- ---------------------------------------------------------------------------
-- Asking.
-- ---------------------------------------------------------------------------
-- Somebody whom Meet has stopped for a while: what stops a message request stops a request and a post
-- here, and no other stop does.
SELECT is((SELECT array_agg(split_part(pg_temp.if_so(format(
             $$INSERT INTO public.meet_restrictions (user_id, scope, source, ends_at) VALUES ($me, %L, 'moderator', now() + interval '1 day')$$,
             u.scope), 'bola', v.sql), ':', 1) ORDER BY v.n, u.n)
           FROM unnest(ARRAY['reach', 'new_conversations', 'all', 'messages', 'likes', 'statuses']) WITH ORDINALITY u (scope, n),
                unnest(ARRAY[
                  format($$SELECT public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000400', %L, NULL)$$, pg_temp.id('post')),
                  format($$SELECT public.meet_create_tag_along('c1820000-0000-4000-8000-000000000400', 'food', 'Freedom Park', 6.4487, 3.3963, %L, %L, NULL)$$,
                         pg_temp.evening(5), pg_temp.evening(5) + interval '2 hours')]) WITH ORDINALITY v (sql, n)),
  array_fill('P0001 ERR_MEET_RESTRICTED'::text, ARRAY[3]) || array_fill('{"reason"'::text, ARRAY[3])
  || array_fill('P0001 ERR_MEET_RESTRICTED'::text, ARRAY[3]) || array_fill('{"field"'::text, ARRAY[3]),
  'whoever may not write to somebody new may not do either here');
SELECT pg_temp.act('bola');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(pg_temp.answer(c) ORDER BY n) FROM unnest(ARRAY[
    $$SELECT public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000399', NULL, NULL)$$,
    $$SELECT public.meet_withdraw_tag_along_request('c1820000-0000-4000-8000-000000000399', NULL)$$,
    $$SELECT public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000399', NULL, true)$$,
    $$SELECT public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000399', gen_random_uuid(), NULL)$$,
    $$SELECT public.meet_cancel_tag_along('c1820000-0000-4000-8000-000000000399', NULL)$$]) WITH ORDINALITY u (c, n)),
  ARRAY['22023 ERR_INVALID_ARGUMENT tag_along_id'] || array_fill('22023 ERR_INVALID_ARGUMENT'::text, ARRAY[4]),
  'nothing is neither an id nor an answer');
SELECT is((SELECT array_agg(pg_temp.answer(c)) FROM unnest(ARRAY[
    $$SELECT public.meet_ask_tag_along(NULL, gen_random_uuid(), NULL)$$,
    $$SELECT public.meet_withdraw_tag_along_request('short', gen_random_uuid())$$,
    $$SELECT public.meet_respond_tag_along_request(NULL, gen_random_uuid(), true)$$,
    $$SELECT public.meet_respond_tag_along_request('short', gen_random_uuid(), false)$$,
    $$SELECT public.meet_cancel_tag_along(NULL, gen_random_uuid())$$]) c),
  array_fill('22023 ERR_IDEMPOTENCY_KEY_INVALID'::text, ARRAY[5]), 'and without a key nothing is done');
RESET ROLE;
SELECT pg_temp.act('bola');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'asked', public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000401', pg_temp.id('post'), '  I love films too.  ');
SELECT is((SELECT val - 'request_id' FROM got WHERE name = 'asked'),
  '{"status": "sent", "reason": null, "restricted_until": null}'::jsonb, 'one tap asks');
SELECT is(public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000402', pg_temp.id('post'), NULL), (SELECT val FROM got WHERE name = 'asked'),
  'a second tap finds the first request');
INSERT INTO got SELECT 'waiting', public.meet_get_tag_along(pg_temp.id('post'));
SELECT is((SELECT ARRAY[val ->> 'role', val ->> 'status', val ->> 'can_ask', val #>> '{my_request,status}', val #>> '{my_request,note}', val #>> '{person,first_name}']
           FROM got WHERE name = 'waiting'), ARRAY['asked', 'open', 'false', 'waiting', 'I love films too.', 'Ada'],
  'and the request waits');
SELECT is((SELECT array_agg(l #>> '{my_request,status}') FROM public.meet_tag_alongs() l), ARRAY['waiting'], 'also on its card in the list');
RESET ROLE;
SELECT ok(NOT (SELECT pg_temp.gives_away(val) FROM got WHERE name = 'waiting'), 'asking gives nothing away');
SELECT is((SELECT ARRAY[n.kind::text, n.title_key, n.body_key, n.params::text, n.deep_link] FROM public.notifications n WHERE n.user_id = pg_temp.uid('ada')),
  ARRAY['meet_request', 'notification.meet.tag_along.request.title', 'notification.meet.tag_along.request.body',
        jsonb_build_object('tag_along_id', pg_temp.id('post'), 'coalesce', 'tag_along_request:' || pg_temp.id('post'))::text,
        '/meet/tag-along/' || pg_temp.id('post')], 'the author is told that somebody asked, and no more');
SELECT pg_temp.act('chi');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'asked_chi', public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000411', pg_temp.id('post'), NULL);
SELECT is(pg_temp.answer(format($$SELECT public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000412', %L, %L)$$, pg_temp.id('post'), repeat('a ', 151) || 'b')),
  '22023 ERR_INVALID_ARGUMENT note', 'a long note is refused');
RESET ROLE;
SELECT pg_temp.act('ike');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'asked_ike', public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000413', pg_temp.id('post'), NULL);
RESET ROLE;
SELECT is((SELECT count(*)::integer FROM public.notifications n WHERE n.user_id = pg_temp.uid('ada')), 1, 'one notice an hour for a post, however many ask');
UPDATE public.remote_config SET value = value || '{"asks_per_day": 1}' WHERE key = 'meet.tag_along' AND country_code IS NULL;
SELECT pg_temp.act('ike');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_withdraw_tag_along_request('c1820000-0000-4000-8000-000000000414', (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'asked_ike')) ->> 'status',
  'withdrawn', 'a request can be taken back');
SELECT is(pg_temp.answer(format($$SELECT public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000415', %L, NULL)$$, pg_temp.id('post'))),
  'P0001 ERR_MEET_DAILY_LIMIT', 'and still counts for the day');
RESET ROLE;
UPDATE public.remote_config SET value = value || '{"asks_per_day": 10}' WHERE key = 'meet.tag_along' AND country_code IS NULL;
-- The clock stands still in a test.
UPDATE public.meet_tag_along_requests SET created_at = now() - interval '1 minute' WHERE from_profile_id = pg_temp.id('ike');
SELECT pg_temp.act('ike');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'again_ike', public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000416', pg_temp.id('post'), NULL);
SELECT is((SELECT val ->> 'status' FROM got WHERE name = 'again_ike'), 'sent', 'whoever took it back may ask again');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The author's side.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'author2', public.meet_get_tag_along(pg_temp.id('post'));
SELECT is((public.meet_get_state() #>> '{unread,tag_along}')::integer, 3, 'three people wait for an answer');
SELECT is(public.meet_get_state() #> '{unread,requests}', '0'::jsonb, 'which the number of message requests leaves alone');
RESET ROLE;
SELECT is((SELECT array_agg((r #>> '{person,first_name}') || ': ' || coalesce(r ->> 'note', '-') ORDER BY r #>> '{person,first_name}')
           FROM got, jsonb_array_elements(val -> 'requests') r WHERE name = 'author2'),
  ARRAY['Bola: I love films too.', 'Chi: -', 'Ike: -'], 'the author reads who asked');
SELECT is((SELECT count(*)::integer FROM got, jsonb_array_elements(val -> 'requests') r, jsonb_object_keys(r) k WHERE name = 'author2'
             AND k NOT IN ('request_id', 'person', 'note', 'created_at')), 0, 'and nothing else about them');

SELECT pg_temp.act('chi');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.answer(format($$SELECT public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000501', %L, true)$$,
                                (SELECT val ->> 'request_id' FROM got WHERE name = 'asked'))),
  'P0001 ERR_MEET_TAG_ALONG_NOT_FOUND', 'nobody answers for the author');
SELECT is(pg_temp.answer(format($$SELECT public.meet_withdraw_tag_along_request('c1820000-0000-4000-8000-000000000502', %L)$$,
                                (SELECT val ->> 'request_id' FROM got WHERE name = 'asked'))),
  'P0001 ERR_MEET_TAG_ALONG_NOT_FOUND', 'or takes back somebody else''s request');
SELECT is(pg_temp.answer(format($$SELECT public.meet_cancel_tag_along('c1820000-0000-4000-8000-000000000503', %L)$$, pg_temp.id('post'))),
  'P0001 ERR_MEET_TAG_ALONG_NOT_FOUND', 'or calls off somebody else''s post');
RESET ROLE;

-- No: told to nobody.
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000511', (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'asked_chi'), false)
            - 'request_id', '{"status": "declined", "conversation_id": null}'::jsonb, 'the author says no to one');
RESET ROLE;
SELECT pg_temp.act('chi');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'declined', public.meet_get_tag_along(pg_temp.id('post'));
SELECT is((SELECT count(*)::integer FROM public.meet_tag_alongs()), 0, 'who does not meet the post again');
SELECT is(pg_temp.answer(format($$SELECT public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000512', %L, NULL)$$, pg_temp.id('post'))),
  pg_temp.answer($$SELECT public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000513', gen_random_uuid(), NULL)$$),
  'and gets the answer of a post that never was');
RESET ROLE;
SELECT is((SELECT count(*)::integer FROM public.notifications n WHERE n.user_id = pg_temp.uid('chi')), 0, 'without a notice');

-- Yes: the place, a chat with the note in it, and the others closed without a word.
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'accepted', public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000521', (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'asked'), true);
SELECT is((SELECT val ->> 'status' FROM got WHERE name = 'accepted'), 'accepted', 'the author says yes to another');
SELECT is(public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000522', (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'asked'), true),
  (SELECT val FROM got WHERE name = 'accepted'), 'a second yes gives the same answer');
SELECT is(public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000523', (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'asked'), false),
  (SELECT val FROM got WHERE name = 'accepted'), 'and a no after it changes nothing');
SELECT is(ARRAY[public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000524', (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'again_ike'), true) - 'request_id',
                public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000525', (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'again_ike'), false) - 'request_id',
                public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000526', (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'asked_chi'), true) - 'request_id'],
  array_fill('{"status": "closed", "conversation_id": null}'::jsonb, ARRAY[3]), 'there is one companion, and a no stays a no');
INSERT INTO got SELECT 'author3', public.meet_get_tag_along(pg_temp.id('post'));
RESET ROLE;
SELECT is((SELECT jsonb_build_array(val -> 'status', val -> 'requests', val #> '{companion,person,first_name}', val #> '{companion,conversation_id}') FROM got WHERE name = 'author3'),
  (SELECT jsonb_build_array('filled', '[]'::jsonb, 'Bola', val -> 'conversation_id') FROM got WHERE name = 'accepted'), 'the author sees who is coming');
SELECT pg_temp.act('bola');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_state() #> '{unread,tag_along}', '1'::jsonb, 'the companion has news');
INSERT INTO got SELECT 'companion', public.meet_my_tag_alongs() -> 'asked' -> 0;
SELECT is(public.meet_get_state() #> '{unread,tag_along}', '0'::jsonb, 'until they have opened the page');
RESET ROLE;
SELECT is((SELECT val - 'km' - 'person' - 'my_request' FROM got WHERE name = 'companion'), jsonb_build_object(
    'tag_along_id', pg_temp.id('post'), 'role', 'companion', 'status', 'filled', 'title', 'cinema',
    'note', 'I want to see the new film.', 'city_code', 'lagos', 'area_label', 'Lagos',
    'day', (now() AT TIME ZONE 'Africa/Lagos')::date + 3, 'part_of_day', 'evening', 'hours', 3,
    'place', '{"name": "Silverbird Galleria, Ahmadu Bello Way", "lat": 6.4269, "lng": 3.4094}'::jsonb,
    'starts_at', pg_temp.evening(3), 'ends_at', pg_temp.evening(3) + interval '3 hours', 'can_ask', false,
    'requests', NULL, 'companion', NULL, 'hidden_because', NULL, 'unseen', true, 'created_at', NULL),
  'the companion reads the place and the times');
SELECT is((SELECT ARRAY[val #>> '{my_request,status}', val #>> '{person,first_name}'] || (val #>> '{my_request,conversation_id}') FROM got WHERE name = 'companion'),
  (SELECT ARRAY['accepted', 'Ada', val ->> 'conversation_id'] FROM got WHERE name = 'accepted'), 'with the chat');
SELECT is((SELECT array_agg(m.body) FROM public.meet_messages m WHERE m.conversation_id = (SELECT (val ->> 'conversation_id')::uuid FROM got WHERE name = 'accepted')),
  ARRAY['I love films too.'], 'their note is the first message of it');
SELECT is((SELECT ARRAY[m.origin, m.status] FROM public.meet_matches m WHERE m.profile_low = least(pg_temp.id('ada'), pg_temp.id('bola')) AND m.profile_high = greatest(pg_temp.id('ada'), pg_temp.id('bola'))),
  ARRAY['tag_along_accepted', 'active'], 'and the match says how it began');
SELECT is((SELECT ARRAY[n.kind::text, n.title_key, n.deep_link] FROM public.notifications n WHERE n.user_id = pg_temp.uid('bola') AND n.title_key LIKE '%tag_along%'),
  (SELECT ARRAY['meet_match', 'notification.meet.tag_along.accepted.title', '/meet/chats/' || (val ->> 'conversation_id')] FROM got WHERE name = 'accepted'), 'they are told, with the way to the chat');
SELECT is((SELECT count(*)::integer FROM public.notifications n WHERE n.user_id = pg_temp.uid('ike')), 0, 'the others are not');

-- Declined, overtaken: one answer, with nothing in it.
SELECT pg_temp.act('ike');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'overtaken', public.meet_get_tag_along(pg_temp.id('post'));
RESET ROLE;
SELECT pg_temp.act('chi');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'declined2', public.meet_get_tag_along(pg_temp.id('post'));
RESET ROLE;
SELECT is((SELECT val #- '{my_request,request_id}' FROM got WHERE name = 'declined'), (SELECT val #- '{my_request,request_id}' FROM got WHERE name = 'overtaken'),
  'somebody who was told no and somebody who came too late read the same');
SELECT is((SELECT val FROM got WHERE name = 'declined2'), (SELECT val FROM got WHERE name = 'declined'), 'before and after somebody else was accepted');
SELECT is((SELECT jsonb_build_array(val -> 'role', val -> 'status', val #> '{my_request,status}', val -> 'person', val -> 'note', val -> 'km', val -> 'can_ask') FROM got WHERE name = 'overtaken'),
  '["asked", "closed", "closed", null, null, null, false]'::jsonb, 'no longer open, and nobody named');
SELECT is((SELECT array_agg(name ORDER BY name) FROM got WHERE name IN ('declined', 'declined2', 'overtaken') AND pg_temp.gives_away(val)), NULL, 'nor any place or hour');

-- ---------------------------------------------------------------------------
-- The photos and the profile, for as long as a post brings two people together.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'post2', pg_temp.create_post('000000000601', pg_temp.evening(4), p_title => 'food', p_place => 'Terra Kulture')::jsonb;
RESET ROLE;
INSERT INTO ids SELECT 'post2', (val ->> 'tag_along_id')::uuid FROM got WHERE name = 'post2';
-- Whether p_name may open the profile and the photo of p_other.
CREATE FUNCTION pg_temp.opens(p_name text, p_other text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_photo boolean;
BEGIN
  PERFORM pg_temp.act(p_name);
  v_photo := (SELECT private.meet_media_visible_to(ph.thumb_path, pg_temp.uid(p_name)) FROM public.meet_photos ph WHERE ph.profile_id = pg_temp.id(p_other));
  RETURN CASE WHEN v_photo THEN 'photo ' ELSE 'no photo ' END
      || CASE WHEN pg_temp.answer(format('SELECT public.meet_get_profile(%L) ->> ''first_name''', pg_temp.id(p_other))) = initcap(p_other) THEN 'profile' ELSE 'no profile' END;
END $fn$;
SELECT is(ARRAY[pg_temp.opens('ike', 'ada'), pg_temp.opens('ada', 'ike'), pg_temp.opens('dayo', 'ada'), pg_temp.opens('efe', 'ada'), pg_temp.opens('hassan', 'ada')],
  ARRAY['photo profile', 'no photo no profile', 'no photo no profile', 'no photo no profile', 'no photo no profile'],
  'a post opens its author''s profile to people who may take part, and nobody''s to the author');
SELECT pg_temp.act('ike');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'ike2', public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000611', pg_temp.id('post2'), NULL);
RESET ROLE;
SELECT is(pg_temp.opens('ada', 'ike'), 'photo profile', 'a request opens the other way');
SELECT pg_temp.plan_of('ada', 'premium', false);
SELECT is(ARRAY[pg_temp.opens('ada', 'ike'), pg_temp.opens('ike', 'ada')], array_fill('no photo no profile'::text, ARRAY[2]), 'without a plan neither, on either side');
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
SELECT is((SELECT ARRAY[p ->> 'hidden_because', jsonb_array_length(p -> 'requests')::text, p #>> '{place,name}'] FROM public.meet_get_tag_along(pg_temp.id('post2')) p),
  ARRAY['plan', '0', 'Terra Kulture'], 'the author reads why nobody sees the post, and still what is theirs');
SELECT is((SELECT p #>> '{companion,person,first_name}' FROM public.meet_get_tag_along(pg_temp.id('post')) p), 'Bola', 'the one who is coming stays');
SELECT is(pg_temp.answer(format($$SELECT public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000612', %L, true)$$, (SELECT val ->> 'request_id' FROM got WHERE name = 'ike2'))),
  'P0001 ERR_MEET_PERK_REQUIRED tag_along', 'and nobody new is accepted without a plan');
RESET ROLE;
SELECT pg_temp.act('ike');
SET LOCAL ROLE authenticated;
SELECT is((SELECT ARRAY[p #>> '{my_request,status}', p -> 'person' = 'null'] ::text[] FROM public.meet_get_tag_along(pg_temp.id('post2')) p), ARRAY['waiting', 'true'], 'the request waits meanwhile, with nobody shown');
SELECT is((SELECT count(*)::integer FROM public.meet_tag_alongs()), 0, 'and the list is without the post');
RESET ROLE;
SELECT pg_temp.plan_of('ada', 'premium', true);
SELECT is(ARRAY[pg_temp.opens('ada', 'ike'), pg_temp.opens('ike', 'ada')], array_fill('photo profile'::text, ARRAY[2]), 'a plan that is back brings it all back');
SELECT pg_temp.plan_of('ike', 'premium', false);
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_respond_tag_along_request('c1820000-0000-4000-8000-000000000613', (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'ike2'), true) - 'request_id',
  '{"status": "closed", "conversation_id": null}'::jsonb, 'somebody whose own plan ran out is not accepted either');
RESET ROLE;
SELECT pg_temp.plan_of('ike', 'premium', true);
SELECT pg_temp.act('ike');
SET LOCAL ROLE authenticated;
SELECT is((SELECT p #>> '{my_request,status}' FROM public.meet_get_tag_along(pg_temp.id('post2')) p), 'closed', 'that request is over');
SELECT is(public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000614', pg_temp.id('post2'), NULL) ->> 'status', 'sent', 'and with a plan they may ask again');
RESET ROLE;
-- Everything in this file happens at one moment, and the newer request is the one that counts.
UPDATE public.meet_tag_along_requests SET created_at = created_at - interval '1 minute'
WHERE id = (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'ike2');

-- ---------------------------------------------------------------------------
-- Not coming after all, and calling it off.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('bola');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_withdraw_tag_along_request('c1820000-0000-4000-8000-000000000701', (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'asked')) ->> 'status', 'withdrawn', 'the companion is not coming');
SELECT is(public.meet_withdraw_tag_along_request('c1820000-0000-4000-8000-000000000702', (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'asked')) ->> 'status', 'withdrawn', 'saying so twice is one answer');
INSERT INTO got SELECT 'left', public.meet_get_tag_along(pg_temp.id('post'));
RESET ROLE;
SELECT ok(NOT (SELECT pg_temp.gives_away(val) FROM got WHERE name = 'left'), 'the place is hidden again');
SELECT is((SELECT ARRAY[n.kind::text, n.title_key] FROM public.notifications n WHERE n.user_id = pg_temp.uid('ada') AND n.title_key LIKE '%left%'), ARRAY['meet_account', 'notification.meet.tag_along.left.title'], 'the author is told');
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_state() #> '{unread,tag_along}', '2'::jsonb, 'news, and somebody who waits for an answer about the other post');
SELECT is((SELECT ARRAY[p ->> 'status', p ->> 'unseen'] FROM public.meet_get_tag_along(pg_temp.id('post')) p), ARRAY['open', 'true'], 'and the post is open again');
SELECT is((SELECT p ->> 'unseen' FROM public.meet_get_tag_along(pg_temp.id('post')) p), 'false', 'news once read');
SELECT is(public.meet_get_state() #> '{unread,tag_along}', '1'::jsonb, 'whoever waits still waits');
SELECT is(public.meet_cancel_tag_along('c1820000-0000-4000-8000-000000000711', pg_temp.id('post2')), jsonb_build_object('tag_along_id', pg_temp.id('post2'), 'status', 'cancelled'), 'the author calls the other one off');
SELECT is(public.meet_cancel_tag_along('c1820000-0000-4000-8000-000000000712', pg_temp.id('post2')) ->> 'status', 'cancelled', 'twice is one answer');
RESET ROLE;
SELECT pg_temp.act('ike');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'called_off', public.meet_get_tag_along(pg_temp.id('post2'));
RESET ROLE;
SELECT is((SELECT jsonb_build_array(val -> 'role', val -> 'status', val #> '{my_request,status}', val -> 'person', val -> 'place', val -> 'unseen') FROM got WHERE name = 'called_off'),
  '["asked", "closed", "called_off", null, null, true]'::jsonb, 'whoever asked reads that it is off');
SELECT is((SELECT ARRAY[n.kind::text, n.title_key, n.deep_link] FROM public.notifications n WHERE n.user_id = pg_temp.uid('ike')),
  ARRAY['meet_account', 'notification.meet.tag_along.called_off.title', '/meet/tag-along/' || pg_temp.id('post2')], 'and is told');

-- ---------------------------------------------------------------------------
-- Two people who already know each other keep the match and the chat they have.
-- ---------------------------------------------------------------------------
UPDATE public.remote_config SET value = value || '{"per_day": 50, "max_open": 20, "asks_per_day": 100}'
WHERE key = 'meet.tag_along' AND country_code IS NULL;
CREATE FUNCTION pg_temp.knows(p_name text, p_status text) RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_match uuid;
BEGIN
  INSERT INTO public.meet_matches (profile_low, profile_high, origin, status, engaged_at, expires_at)
  VALUES (least(pg_temp.id('joy'), pg_temp.id(p_name)), greatest(pg_temp.id('joy'), pg_temp.id(p_name)), 'mutual_like',
          CASE p_status WHEN 'pending' THEN 'pending' ELSE 'active' END,
          CASE p_status WHEN 'pending' THEN NULL ELSE now() END, now() + interval '20 hours')
  RETURNING id INTO v_match;
  INSERT INTO ids VALUES ('match ' || p_name, v_match, NULL), ('chat ' || p_name, private.meet_open_conversation(v_match), NULL);
  IF p_status <> 'pending' THEN
    INSERT INTO public.meet_messages (conversation_id, sender_profile_id, kind, body)
    VALUES (pg_temp.id('chat ' || p_name), pg_temp.id(p_name), 'text', 'Hello Joy');
  END IF;
  IF p_status = 'closed' THEN
    UPDATE public.meet_matches SET status = 'expired', closed_at = now() WHERE id = v_match;
    PERFORM private.meet_close_conversation(v_match, 'expired');
  END IF;
END $fn$;
SELECT pg_temp.knows('ike', 'pending'), pg_temp.knows('chi', 'active'), pg_temp.knows('bola', 'closed');
-- One evening each: they ask, Joy says yes. What is left of the match and what the chat holds.
CREATE FUNCTION pg_temp.goes_with_joy(p_name text, p_n integer) RETURNS text[] LANGUAGE plpgsql AS $fn$
DECLARE
  v_post uuid; v_ask uuid; v_chat uuid; v_out text[];
BEGIN
  PERFORM pg_temp.act('joy');
  SET LOCAL ROLE authenticated;
  v_post := (pg_temp.create_post('00000000080' || p_n, pg_temp.evening(6 + p_n))::jsonb ->> 'tag_along_id')::uuid;
  PERFORM pg_temp.act(p_name);
  v_ask := (public.meet_ask_tag_along('c1820000-0000-4000-8000-00000000081' || p_n, v_post, 'May I come?') ->> 'request_id')::uuid;
  PERFORM pg_temp.act('joy');
  v_chat := (public.meet_respond_tag_along_request('c1820000-0000-4000-8000-00000000082' || p_n, v_ask, true) ->> 'conversation_id')::uuid;
  RESET ROLE;
  SELECT ARRAY[CASE WHEN v_chat = pg_temp.id('chat ' || p_name) THEN 'the same chat' ELSE 'another chat' END,
               string_agg(m.origin || ' ' || m.status || CASE WHEN m.engaged_at IS NULL THEN ' waiting' ELSE '' END, ', ' ORDER BY m.origin),
               (SELECT string_agg(g.body, ', ' ORDER BY g.id) FROM public.meet_messages g WHERE g.conversation_id = v_chat),
               (SELECT c.status FROM public.meet_conversations c WHERE c.id = v_chat)]
  INTO v_out
  FROM public.meet_matches m
  WHERE m.profile_low = least(pg_temp.id('joy'), pg_temp.id(p_name)) AND m.profile_high = greatest(pg_temp.id('joy'), pg_temp.id(p_name));
  RETURN v_out;
END $fn$;
SELECT is(pg_temp.goes_with_joy('ike', 1), ARRAY['the same chat', 'mutual_like active', 'May I come?', 'open'],
  'a match that waited for a first message has one now, and its clock stops');
SELECT is(pg_temp.goes_with_joy('chi', 2), ARRAY['the same chat', 'mutual_like active', 'Hello Joy, May I come?', 'open'], 'a chat goes on');
SELECT is(pg_temp.goes_with_joy('bola', 3), ARRAY['the same chat', 'mutual_like expired, tag_along_accepted active', 'May I come?', 'open'],
  'one that had ended begins again, with nothing old in it');

-- ---------------------------------------------------------------------------
-- The two lists of what is mine: what is still to come first, and of that the nearest day.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.days(p_list text) RETURNS integer[] LANGUAGE sql AS $fn$
  SELECT array_agg((e ->> 'day')::date - (now() AT TIME ZONE 'Africa/Lagos')::date ORDER BY n)
  FROM jsonb_array_elements(public.meet_my_tag_alongs() -> p_list) WITH ORDINALITY x (e, n);
$fn$;
SELECT pg_temp.act('joy');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.days('mine'), ARRAY[7, 8, 9], 'my own');
RESET ROLE;
SELECT pg_temp.act('bola');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_ask_tag_along('c1820000-0000-4000-8000-000000000831', pg_temp.id('post'), NULL) ->> 'status', 'sent', 'whoever was not coming may ask again');
SELECT is(pg_temp.days('asked'), ARRAY[3, 9], 'what I asked for');
RESET ROLE;
SELECT pg_temp.act('ada');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_cancel_tag_along('c1820000-0000-4000-8000-000000000832', pg_temp.id('post')) ->> 'status', 'cancelled', 'the nearest one is called off');
RESET ROLE;
SELECT pg_temp.act('bola');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.days('asked'), ARRAY[9, 3], 'and stands behind what is still to come');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
