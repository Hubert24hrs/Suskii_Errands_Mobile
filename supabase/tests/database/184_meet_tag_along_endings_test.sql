-- Tag along (migration 20261231180300, ADR-0071): how one ends when somebody has not said so
-- themselves. A suspension, a refusal, a deleted profile or account, another country, the end of a
-- match, a hold nobody is told of, a start or an end that has passed while a page was open, and the
-- clean-up weeks later. Each time: whoever was counting on it is told, also at night when it is hours
-- away, nobody is told why, and the place is gone. What somebody can put right themselves ends nothing.
-- And how often somebody may move to another country.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(119);

INSERT INTO auth.users (id, phone)
SELECT ('c84' || to_char(n, 'FM00000') || '-0000-4000-8000-184184184184')::uuid, '23480001840' || to_char(n, 'FM00')
FROM generate_series(1, 21) n;
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id::text LIKE 'c84%-184184184184';
-- What is prepared here is not written down in the audit log, so that its lock shows who took it.
ALTER TABLE public.feature_flags DISABLE TRIGGER feature_flags_audit;
ALTER TABLE public.remote_config DISABLE TRIGGER remote_config_audit;
ALTER TABLE public.admin_users DISABLE TRIGGER admin_users_audit;
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.discovery', 'meet.nearby', 'meet.chat', 'meet.photo_verification', 'meet.tag_along')
  AND country_code IS NULL;
-- The checklist of the paid plans is not what this file tests.
ALTER TABLE public.feature_flags DISABLE TRIGGER feature_flags_meet_readiness;
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible, payload)
VALUES ('meet.vip', NULL, true, 100, true, '{}')
ON CONFLICT (key, country_code) DO UPDATE SET enabled = true, rollout_pct = 100, payload = '{}';
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'c84%-184184184184';
-- And the daily numbers are 182's.
UPDATE public.remote_config SET value = value || '{"per_day": 50, "max_open": 20, "asks_per_day": 100}'
WHERE key = 'meet.tag_along' AND country_code IS NULL;

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid, user_id uuid);
CREATE TEMP TABLE got (name text PRIMARY KEY, val jsonb);
CREATE TEMP SEQUENCE keys;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.uid(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT user_id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.member(p_name text, p_n integer) RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_user    uuid := ('c84' || to_char(p_n, 'FM00000') || '-0000-4000-8000-184184184184')::uuid;
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (v_user, 'eligible', '1994-02-02', 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash, area_point,
                                    area_set_at, area_city_code, last_active_on, photo_verified_at)
  VALUES (v_user, 'NG', initcap(p_name), 'woman', v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day', 'lagos', private.meet_local_today(v_user), now())
  RETURNING id INTO v_profile;
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                  height, mime, status)
  VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg',
          v_profile || '/pt/' || v_photo || '.jpg', sha256(convert_to(p_name, 'UTF8')), 1080, 1350,
          'image/jpeg', 'approved');
  PERFORM private.meet_refresh_profile(v_profile);
  INSERT INTO public.meet_subscriptions (user_id, entitlement, gives_access) VALUES (v_user, 'premium', true);
  INSERT INTO ids VALUES (p_name, v_profile, v_user);
END $fn$;
-- What a call answers when p_name makes it, without the app: its result, or the error and its detail.
CREATE FUNCTION pg_temp.says(p_name text, p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_sql text := replace(p_sql, '$key', quote_literal('key-184-' || lpad(nextval('keys')::text, 12, '0')));
  v_state text; v_msg text; v_detail text; v_out text;
BEGIN
  PERFORM set_config('request.jwt.claims', jsonb_build_object(
    'sub', pg_temp.uid(p_name), 'role', 'authenticated', 'aal', 'aal2', 'amr', jsonb_build_array(
      jsonb_build_object('method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
  PERFORM set_config('role', 'authenticated', true);
  BEGIN
    EXECUTE v_sql INTO v_out;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
    v_out := btrim(v_state || ' ' || v_msg || ' ' || coalesce(v_detail, ''));
  END;
  PERFORM set_config('role', 'none', true);
  RETURN coalesce(nullif(v_out, ''), 'nothing');
END $fn$;
-- Half past six in the evening in Lagos, so many days from now.
CREATE FUNCTION pg_temp.evening(p_days integer) RETURNS timestamptz LANGUAGE sql AS $fn$
  SELECT (date_trunc('day', now() AT TIME ZONE 'Africa/Lagos') + make_interval(days => p_days)
          + interval '18 hours 30 minutes') AT TIME ZONE 'Africa/Lagos';
$fn$;
CREATE FUNCTION pg_temp.create_post(p_author text, p_note text, p_place text DEFAULT 'Freedom Park, Hospital Road')
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.says(p_author, format('SELECT public.meet_create_tag_along($key, %L, %L, 6.4487, 3.3963, %L, %L, %L)',
    'cinema', p_place, pg_temp.evening(3), pg_temp.evening(3) + interval '3 hours', p_note));
$fn$;
-- A post, and somebody who asks to come along, by name.
CREATE FUNCTION pg_temp.post(p_name text, p_author text, p_note text DEFAULT 'Live music in the park.')
RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO ids SELECT p_name, (pg_temp.create_post(p_author, p_note)::jsonb ->> 'tag_along_id')::uuid;
$fn$;
CREATE FUNCTION pg_temp.ask(p_name text, p_post text, p_note text DEFAULT NULL) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.says(p_name, format('SELECT public.meet_ask_tag_along($key, %L, %L)', pg_temp.id(p_post), p_note));
$fn$;
CREATE FUNCTION pg_temp.asks(p_name text, p_post text, p_note text DEFAULT NULL) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO ids SELECT p_name || ' ' || p_post, (pg_temp.ask(p_name, p_post, p_note)::jsonb ->> 'request_id')::uuid;
$fn$;
CREATE FUNCTION pg_temp.answers(p_author text, p_request text, p_yes boolean) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.says(p_author, format('SELECT public.meet_respond_tag_along_request($key, %L, %L)', pg_temp.id(p_request), p_yes));
$fn$;
CREATE FUNCTION pg_temp.reads(p_name text, p_post text) RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT CASE WHEN x.a LIKE '{%' THEN x.a::jsonb ELSE to_jsonb(x.a) END
  FROM (SELECT pg_temp.says(p_name, format('SELECT public.meet_get_tag_along(%L)', pg_temp.id(p_post))) AS a) x;
$fn$;
CREATE FUNCTION pg_temp.listed(p_name text) RETURNS text[] LANGUAGE sql AS $fn$
  SELECT array_agg(i.name ORDER BY i.name) FROM ids i WHERE i.id::text IN (
    SELECT l ->> 'tag_along_id' FROM jsonb_array_elements(coalesce(nullif(pg_temp.says(p_name,
      'SELECT jsonb_agg(l) FROM public.meet_tag_alongs(50) l'), 'nothing'), '[]')::jsonb) l);
$fn$;
CREATE FUNCTION pg_temp.notices(p_name text) RETURNS text[] LANGUAGE sql AS $fn$
  SELECT array_agg(replace(replace(n.title_key || CASE WHEN n.title_key LIKE '%review%' THEN ' ' || split_part(n.body_key, '.', 4) ELSE '' END,
                           'notification.meet.', ''), '.title', '') ORDER BY n.id)
  FROM public.notifications n WHERE n.user_id = pg_temp.uid(p_name);
$fn$;

SELECT pg_temp.member(m.name, m.n::integer)
FROM unnest(ARRAY['ada', 'bola', 'chi', 'dayo', 'efe', 'femi', 'gozi', 'hassan', 'ike', 'joy', 'kemi', 'lara', 'musa', 'ngozi', 'gone',
                  'obi', 'peju', 'rita', 'sade'])
     WITH ORDINALITY m (name, n);
INSERT INTO ids VALUES ('staff', NULL, 'c8400021-0000-4000-8000-184184184184');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  (pg_temp.uid('staff'), ARRAY['super_admin']::public.admin_role[], NULL);

-- What somebody reads of a post: their part in it, its state, their request, the place, the person.
CREATE FUNCTION pg_temp.page(p_name text, p_post text) RETURNS text[] LANGUAGE sql AS $fn$
  SELECT CASE WHEN jsonb_typeof(v) = 'string' THEN ARRAY[v #>> '{}']
              ELSE ARRAY[v ->> 'role', v ->> 'status', v #>> '{my_request,status}', v #>> '{place,name}', v #>> '{person,first_name}'] END
  FROM pg_temp.reads(p_name, p_post) v;
$fn$;
CREATE FUNCTION pg_temp.states(p_post text) RETURNS text[] LANGUAGE sql AS $fn$
  SELECT ARRAY[(SELECT p.status FROM public.meet_tag_alongs p WHERE p.id = pg_temp.id(p_post))]
      || (SELECT array_agg(split_part(i.name, ' ', 1) || ' ' || r.status ORDER BY i.name)
          FROM public.meet_tag_along_requests r JOIN ids i ON i.id = r.id WHERE r.tag_along_id = pg_temp.id(p_post));
$fn$;
-- Two posts of one person, one of them with somebody coming, and the two they wanted to go to
-- themselves: every ending below meets all four.
CREATE FUNCTION pg_temp.plans(p_who text, p_of text, p_a text, p_b text) RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  DELETE FROM public.notifications;
  PERFORM pg_temp.post(p_who || ' open', p_who), pg_temp.post(p_who || ' filled', p_who),
          pg_temp.post(p_of || ' asked', p_of), pg_temp.post(p_of || ' going', p_of);
  PERFORM pg_temp.asks(p_a, p_who || ' open'), pg_temp.asks(p_b, p_who || ' filled'),
          pg_temp.asks(p_who, p_of || ' asked'), pg_temp.asks(p_who, p_of || ' going');
  PERFORM pg_temp.answers(p_who, p_b || ' ' || p_who || ' filled', true), pg_temp.answers(p_of, p_who || ' ' || p_of || ' going', true);
END $fn$;
-- What somebody has been told about plans that are off, about one post or all of them.
CREATE FUNCTION pg_temp.news(p_name text, p_post text DEFAULT NULL) RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg(replace(replace(n.title_key, 'notification.meet.', ''), '.title', ''), ' ' ORDER BY n.id)
  FROM public.notifications n
  WHERE n.user_id = pg_temp.uid(p_name)
    AND n.title_key IN ('notification.meet.tag_along.left.title', 'notification.meet.tag_along.called_off.title')
    AND (p_post IS NULL OR n.deep_link = '/meet/tag-along/' || pg_temp.id(p_post));
$fn$;

-- ---------------------------------------------------------------------------
-- As long as it is switched off, none of this is in the way of what Meet did before.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.holds(p_name text) RETURNS text[] LANGUAGE sql AS $fn$
  SELECT ARRAY(SELECT x.lock FROM (VALUES ('log', 'audit.log'),
                                          ('person', 'meet_tag_along:' || pg_temp.uid(p_name)::text)) x (lock, key)
               WHERE EXISTS (SELECT 1 FROM pg_locks l
                             WHERE l.pid = pg_backend_pid() AND l.locktype = 'advisory' AND l.objsubid = 1
                               AND (l.classid::bigint << 32) | l.objid::bigint = hashtextextended(x.key, 0))
               ORDER BY x.lock);
$fn$;
SELECT pg_temp.post('last', 'gone');
UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.tag_along';
SELECT is(ARRAY[pg_temp.says('gone', 'SELECT public.meet_delete_profile($key)')] || pg_temp.holds('ada'), ARRAY['nothing'],
  'whoever deletes their profile does not wait for the audit log, which has nothing about it');
SELECT private.meet_end_tag_alongs_of(pg_temp.id('ada'));
SELECT is(pg_temp.holds('ada'), '{}'::text[], 'switched off, whoever leaves waits for nothing new');
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.tag_along';
SELECT private.meet_end_tag_alongs_of(pg_temp.id('ada'));
SELECT is(pg_temp.holds('ada'), ARRAY['log', 'person'],
  'switched on, for the staff who may be deciding about a post, and for what they are writing at that moment');

-- ---------------------------------------------------------------------------
-- A suspension.
-- ---------------------------------------------------------------------------
SELECT pg_temp.plans('ada', 'bola', 'chi', 'dayo');
SELECT is(ARRAY[pg_temp.states('ada open'), pg_temp.states('ada filled'), pg_temp.states('bola asked'), pg_temp.states('bola going')]::text,
  ARRAY[ARRAY['open', 'chi pending'], ARRAY['filled', 'dayo accepted'], ARRAY['open', 'ada pending'], ARRAY['filled', 'ada accepted']]::text,
  'four plans: two of their own, two of somebody else');
SELECT is(pg_temp.page('dayo', 'ada filled'), ARRAY['companion', 'filled', 'accepted', 'Freedom Park, Hospital Road', 'Ada'], 'somebody is on the way');
SELECT matches(pg_temp.says('staff', format($$SELECT public.admin_meet_suspend($key, %L, now() + interval '7 days', 'harassment', NULL)$$, pg_temp.uid('ada'))),
  'suspension_id', 'staff suspend the person');
SELECT is(ARRAY[pg_temp.states('ada open'), pg_temp.states('ada filled'), pg_temp.states('bola asked'), pg_temp.states('bola going')]::text,
  ARRAY[ARRAY['cancelled', 'chi called_off'], ARRAY['cancelled', 'dayo called_off'], ARRAY['open', 'ada withdrawn'], ARRAY['open', 'ada withdrawn']]::text,
  'their posts are called off, and they go nowhere themselves');
SELECT is(ARRAY[pg_temp.news('chi'), pg_temp.news('dayo'), pg_temp.news('bola')], ARRAY['tag_along.called_off', 'tag_along.called_off', 'tag_along.left'],
  'whoever asked or was counting on them is told once');
SELECT is(pg_temp.page('dayo', 'ada filled'), ARRAY['asked', 'closed', 'called_off', NULL, NULL], 'the place is gone, and so is the person');
SELECT is(ARRAY[pg_temp.page('bola', 'bola going')::text, pg_temp.listed('chi')::text],
  ARRAY['{author,open,NULL,"Freedom Park, Hospital Road",NULL}', '{"bola asked","bola going"}'], 'the posts of others are open again');
SELECT is((SELECT ARRAY[c.status, c.closed_reason] FROM public.meet_conversations c JOIN public.meet_tag_along_requests r ON r.conversation_id = c.id
           WHERE r.id = pg_temp.id('dayo ada filled')), ARRAY['closed', 'moderation'], 'the chat ends as it always did');
UPDATE public.meet_suspensions SET ends_at = ends_at + interval '7 days' WHERE user_id = pg_temp.uid('ada');
SELECT is(ARRAY[pg_temp.news('chi'), pg_temp.news('dayo'), pg_temp.news('bola')], ARRAY['tag_along.called_off', 'tag_along.called_off', 'tag_along.left'],
  'a longer suspension tells nobody again');
SELECT is(ARRAY[pg_temp.says('ada', format('SELECT public.meet_cancel_tag_along($key, %L)', pg_temp.id('ada open'))),
                pg_temp.says('ada', format('SELECT public.meet_withdraw_tag_along_request($key, %L)', pg_temp.id('ada bola going')))],
  ARRAY[jsonb_build_object('status', 'cancelled', 'tag_along_id', pg_temp.id('ada open'))::text,
        jsonb_build_object('status', 'withdrawn', 'request_id', pg_temp.id('ada bola going'))::text], 'what they had is over for them too');

-- ---------------------------------------------------------------------------
-- A birth date that turns out to be under 18.
-- ---------------------------------------------------------------------------
SELECT pg_temp.plans('chi', 'dayo', 'efe', 'femi');
-- And it has been switched off again in the meantime.
UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.tag_along';
SELECT matches(pg_temp.says('staff', format($$SELECT public.admin_meet_correct_birth_date($key, %L, %L, 'A document')$$, pg_temp.uid('chi'), current_date - 6000)),
  'refused_minor', 'staff correct a birth date');
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.tag_along';
SELECT is(ARRAY[pg_temp.states('chi open'), pg_temp.states('chi filled'), pg_temp.states('dayo asked'), pg_temp.states('dayo going')]::text,
  ARRAY[ARRAY['cancelled', 'efe called_off'], ARRAY['cancelled', 'femi called_off'], ARRAY['open', 'chi withdrawn'], ARRAY['open', 'chi withdrawn']]::text,
  'all four plans end');
SELECT is(ARRAY[pg_temp.news('efe'), pg_temp.news('femi'), pg_temp.news('dayo')], ARRAY['tag_along.called_off', 'tag_along.called_off', 'tag_along.left'],
  'and the others are told');
SELECT is(pg_temp.page('femi', 'chi filled'), ARRAY['asked', 'closed', 'called_off', NULL, NULL], 'the place is gone');

-- ---------------------------------------------------------------------------
-- A Meet profile that is deleted: people are told first, then everything about it is erased.
-- ---------------------------------------------------------------------------
SELECT pg_temp.plans('efe', 'femi', 'gozi', 'hassan');
SELECT is(pg_temp.says('efe', 'SELECT public.meet_delete_profile($key)'), 'nothing', 'somebody deletes their profile');
SELECT is(ARRAY[(SELECT count(*) FROM public.meet_tag_alongs p WHERE p.id IN (pg_temp.id('efe open'), pg_temp.id('efe filled'))),
                (SELECT count(*) FROM public.meet_tag_along_requests r WHERE r.id IN (pg_temp.id('gozi efe open'), pg_temp.id('hassan efe filled'),
                   pg_temp.id('efe femi asked'), pg_temp.id('efe femi going')))], ARRAY[0, 0]::bigint[], 'nothing is left of their posts and requests');
SELECT is(ARRAY[pg_temp.news('gozi'), pg_temp.news('hassan'), pg_temp.news('femi')], ARRAY['tag_along.called_off', 'tag_along.called_off', 'tag_along.left'],
  'and the others were told');
SELECT is(ARRAY[pg_temp.page('hassan', 'efe filled')::text, pg_temp.states('femi going')::text, pg_temp.states('femi asked')::text],
  ARRAY['{"P0001 ERR_MEET_TAG_ALONG_NOT_FOUND"}', '{open}', '{open}'], 'the notice leads to a page that says it is gone, and a place is free again');
SELECT is(pg_temp.page('femi', 'femi going'), ARRAY['author', 'open', NULL, 'Freedom Park, Hospital Road', NULL], 'whoever was left alone keeps their post');

-- ---------------------------------------------------------------------------
-- An account that is to be deleted: on the day they ask, not a month later.
-- ---------------------------------------------------------------------------
SELECT pg_temp.plans('gozi', 'hassan', 'ike', 'joy');
SELECT matches(pg_temp.says('gozi', 'SELECT public.request_account_deletion($key)'), '^2', 'somebody asks for their account to be deleted');
SELECT is(ARRAY[pg_temp.states('gozi open'), pg_temp.states('gozi filled'), pg_temp.states('hassan asked'), pg_temp.states('hassan going')]::text,
  ARRAY[ARRAY['cancelled', 'ike called_off'], ARRAY['cancelled', 'joy called_off'], ARRAY['open', 'gozi withdrawn'], ARRAY['open', 'gozi withdrawn']]::text,
  'all four plans end on that day');
SELECT is(ARRAY[pg_temp.news('ike'), pg_temp.news('joy'), pg_temp.news('hassan')], ARRAY['tag_along.called_off', 'tag_along.called_off', 'tag_along.left'],
  'and the others are told');
DELETE FROM public.notifications;
SELECT lives_ok(format('SELECT private.meet_erase_account(%L)', pg_temp.uid('gozi')), 'and when the month is over');
SELECT is(ARRAY[(SELECT count(*) FROM public.meet_tag_alongs p WHERE p.id IN (pg_temp.id('gozi open'), pg_temp.id('gozi filled'))),
                (SELECT count(*) FROM public.notifications)], ARRAY[0, 0]::bigint[], 'the rest is erased, without another notice');

-- ---------------------------------------------------------------------------
-- Another country.
-- ---------------------------------------------------------------------------
UPDATE public.countries SET status = 'live' WHERE code IN ('NG', 'GH');
SELECT pg_temp.plans('hassan', 'ike', 'joy', 'kemi');
SELECT is(pg_temp.says('hassan', $$SELECT public.change_my_country($key, 'NG')$$), '{"changed": false, "country_code": "NG"}', 'the country they are in');
SELECT is(pg_temp.states('hassan filled'), ARRAY['filled', 'kemi accepted'], 'ends nothing');
SELECT is(pg_temp.says('hassan', $$SELECT public.change_my_country($key, 'GH')$$), '{"changed": true, "country_code": "GH"}', 'another one');
SELECT is(ARRAY[pg_temp.states('hassan open'), pg_temp.states('hassan filled'), pg_temp.states('ike asked'), pg_temp.states('ike going')]::text,
  ARRAY[ARRAY['cancelled', 'joy called_off'], ARRAY['cancelled', 'kemi called_off'], ARRAY['open', 'hassan withdrawn'], ARRAY['open', 'hassan withdrawn']]::text,
  'ends all four');
SELECT is(ARRAY[pg_temp.news('joy'), pg_temp.news('kemi'), pg_temp.news('ike')], ARRAY['tag_along.called_off', 'tag_along.called_off', 'tag_along.left'],
  'and the others are told');

-- Three times in a day, and choosing the country one has, or sending the same call twice, is none.
SELECT is(ARRAY(SELECT pg_temp.says('sade', format('SELECT public.change_my_country(%s, %L)', k, c)) FROM (VALUES
    (1, '$key', 'GH'), (2, '$key', 'GH'), (3, $k$'key-184-sent-twice-1'$k$, 'NG'), (4, $k$'key-184-sent-twice-1'$k$, 'NG'),
    (5, '$key', 'GH'), (6, '$key', 'NG'), (7, '$key', 'GH')) v (n, k, c) ORDER BY n),
  ARRAY['{"changed": true, "country_code": "GH"}', '{"changed": false, "country_code": "GH"}', '{"changed": true, "country_code": "NG"}',
        '{"changed": true, "country_code": "NG"}', '{"changed": true, "country_code": "GH"}', 'P0001 ERR_RATE_LIMITED',
        '{"changed": false, "country_code": "GH"}'], 'three changes are possible, and a fourth is not');
UPDATE private.rate_limit_counters SET window_start = window_start - interval '1 day' WHERE subject = pg_temp.uid('sade') AND action = 'change_country';
SELECT is(pg_temp.says('sade', $$SELECT public.change_my_country($key, 'NG')$$), '{"changed": true, "country_code": "NG"}', 'the next day it is');

-- The six hours between two areas of Meet go on through all of it.
CREATE FUNCTION pg_temp.sets_area(p_name text, p_lat numeric, p_lng numeric) RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce(substring(x.a FROM '"city_code": "([a-z]+)"'), x.a)
  FROM (SELECT pg_temp.says(p_name, format('SELECT public.meet_set_area($key, %s, %s)', p_lat, p_lng)) AS a) x;
$fn$;
CREATE FUNCTION pg_temp.moves(p_name text, p_country text) RETURNS text LANGUAGE sql AS $fn$
  SELECT p_country || CASE WHEN pg_temp.says(p_name, format('SELECT public.change_my_country($key, %L)', p_country))::jsonb ->> 'changed' = 'true' THEN ', ' ELSE ' already, ' END
      || CASE p_country WHEN 'GH' THEN pg_temp.sets_area(p_name, 5.6037, -0.1870) ELSE pg_temp.sets_area(p_name, 6.4541, 3.3947) END;
$fn$;
SELECT pg_temp.says(n, $$SELECT public.record_consent('location', true, $key)$$) FROM unnest(ARRAY['obi', 'rita', 'sade']) n;
UPDATE public.meet_profiles SET area_set_at = now() - interval '5 hours 59 minutes' WHERE id = pg_temp.id('sade');
SELECT is(pg_temp.moves('rita', 'GH'), 'GH, accra', 'whoever set theirs a day ago sets the next one at once');
SELECT is(ARRAY[pg_temp.moves('rita', 'NG'), pg_temp.moves('sade', 'GH'), pg_temp.moves('sade', 'NG')],
  ARRAY['NG, P0001 ERR_MEET_RATE_LIMITED', 'GH, P0001 ERR_MEET_RATE_LIMITED', 'NG, P0001 ERR_MEET_RATE_LIMITED'],
  'whoever did so within six hours waits, in the other country and back in the first');
SELECT is((SELECT ARRAY[(mp.area_set_at = now() - interval '5 hours 59 minutes')::text, (mp.area_point IS NULL)::text, mp.status]
           FROM public.meet_profiles mp WHERE mp.id = pg_temp.id('sade')), ARRAY['true', 'true', 'pending_review'], 'the area is gone, the time of it is not');
UPDATE public.meet_profiles SET area_set_at = now() - interval '6 hours 1 minute' WHERE id IN (pg_temp.id('rita'), pg_temp.id('sade'));
SELECT is(ARRAY[pg_temp.sets_area('rita', 6.4541, 3.3947), pg_temp.sets_area('sade', 6.4541, 3.3947)], ARRAY['lagos', 'lagos'], 'then it is open again');
SELECT is((SELECT array_agg(DISTINCT mp.status) FROM public.meet_profiles mp WHERE mp.id IN (pg_temp.id('rita'), pg_temp.id('sade'))), ARRAY['active'], 'and they are back');
-- A profile that nobody has seen yet has nothing to wait for.
UPDATE public.meet_profiles SET status = 'draft', discoverable = false, newcomer_until = NULL, area_set_at = now() WHERE id = pg_temp.id('obi');
SELECT is(pg_temp.moves('obi', 'GH'), 'GH, accra', 'a profile that was never shown sets its area freely');
UPDATE public.meet_profiles SET area_set_at = now() - interval '6 hours 1 minute' WHERE id = pg_temp.id('obi');
SELECT is(pg_temp.moves('obi', 'NG'), 'NG, lagos', 'and comes back');

-- ---------------------------------------------------------------------------
-- The end of the match that a yes made, by either of the two.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.unmatches(p_who text, p_other text) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.says(p_who, format('SELECT public.meet_unmatch($key, %L)', (SELECT m.id FROM public.meet_matches m
    WHERE m.profile_low = least(pg_temp.id(p_who), pg_temp.id(p_other)) AND m.profile_high = greatest(pg_temp.id(p_who), pg_temp.id(p_other))
    ORDER BY m.matched_at DESC, m.id LIMIT 1)));
$fn$;
SELECT pg_temp.plans('ike', 'joy', 'kemi', 'lara');
SELECT is(pg_temp.unmatches('ike', 'lara'), 'nothing', 'an author ends the match with the person who was coming');
SELECT is(ARRAY[pg_temp.states('ike filled')::text, pg_temp.news('lara'), pg_temp.page('lara', 'ike filled')::text],
  ARRAY['{open,"lara called_off"}', 'tag_along.called_off', '{asked,closed,called_off,NULL,NULL}'], 'who is told that it is off, and loses the place');
SELECT is(pg_temp.unmatches('ike', 'joy'), 'nothing', 'and the match with the person they were going with');
SELECT is(ARRAY[pg_temp.states('joy going')::text, pg_temp.news('joy'), pg_temp.page('ike', 'joy going')::text],
  ARRAY['{open,"ike withdrawn"}', 'tag_along.left', '{asked,closed,withdrawn,NULL,NULL}'], 'who is told that they are not coming');
SELECT is(pg_temp.states('joy asked'), ARRAY['open', 'ike withdrawn'], 'a request that was waiting between the two goes with it');
SELECT is(ARRAY[pg_temp.states('ike open')::text, coalesce(pg_temp.news('kemi'), 'no news')], ARRAY['{open,"kemi pending"}', 'no news'], 'other people''s requests do not');
SELECT is(ARRAY[coalesce(pg_temp.listed('lara') && ARRAY['ike open', 'ike filled'], false), coalesce(pg_temp.listed('ike') && ARRAY['joy asked', 'joy going'], false)],
  ARRAY[false, false], 'they do not meet each other here again');
SELECT is(pg_temp.unmatches('ike', 'lara'), 'P0001 ERR_MEET_MATCH_NOT_FOUND', 'a match ends once');

-- ---------------------------------------------------------------------------
-- A profile that is taken out of Meet and kept.
-- ---------------------------------------------------------------------------
SELECT pg_temp.plans('joy', 'kemi', 'lara', 'musa');
UPDATE public.meet_profiles SET status = 'removed' WHERE id = pg_temp.id('joy');
SELECT is(ARRAY[pg_temp.states('joy open'), pg_temp.states('joy filled'), pg_temp.states('kemi asked'), pg_temp.states('kemi going')]::text,
  ARRAY[ARRAY['cancelled', 'lara called_off'], ARRAY['cancelled', 'musa called_off'], ARRAY['open', 'joy withdrawn'], ARRAY['open', 'joy withdrawn']]::text,
  'a removed profile ends all four plans');

-- ---------------------------------------------------------------------------
-- What somebody can put right themselves: a pause, a tick that is taken back, a plan that runs out, a
-- new version of the guidelines. It hides their open posts and their requests until it is over, and no
-- agreed outing falls with it, for neither of the two.
-- ---------------------------------------------------------------------------
SELECT pg_temp.plans('kemi', 'lara', 'musa', 'ngozi');
CREATE FUNCTION pg_temp.around() RETURNS text[] LANGUAGE sql AS $fn$
  SELECT ARRAY[CASE WHEN 'kemi open' = ANY (pg_temp.listed('ngozi')) THEN 'listed' ELSE 'not listed' END,
               'musa ' || (pg_temp.page('musa', 'kemi open'))[2] || ' ' || coalesce((pg_temp.page('musa', 'kemi open'))[5], 'nobody'),
               'ngozi ' || (pg_temp.page('ngozi', 'kemi filled'))[3] || ' ' || coalesce((pg_temp.page('ngozi', 'kemi filled'))[4], 'no place'),
               'lara ' || jsonb_array_length(pg_temp.reads('lara', 'lara asked') -> 'requests') || ' '
                       || coalesce(pg_temp.reads('lara', 'lara going') #>> '{companion,person,first_name}', 'nobody'),
               (SELECT CASE WHEN jsonb_typeof(v) = 'string' THEN v #>> '{}' ELSE coalesce(v ->> 'hidden_because', 'shown') END
                FROM pg_temp.reads('kemi', 'kemi open') v)];
$fn$;
INSERT INTO got SELECT 'around', to_jsonb(ARRAY['listed', 'musa open Kemi', 'ngozi accepted Freedom Park, Hospital Road', 'lara 1 Kemi', 'shown']);
SELECT is(to_jsonb(pg_temp.around()), (SELECT val FROM got WHERE name = 'around'), 'as long as they take part');
UPDATE public.meet_profiles SET paused_at = now() WHERE id = pg_temp.id('kemi');
SELECT is(pg_temp.around(), ARRAY['not listed', 'musa open nobody', 'ngozi accepted Freedom Park, Hospital Road', 'lara 0 Kemi', 'paused'], 'paused');
UPDATE public.meet_profiles SET paused_at = NULL, photo_verified_at = NULL WHERE id = pg_temp.id('kemi');
SELECT is(pg_temp.around(), ARRAY['not listed', 'musa open nobody', 'ngozi accepted Freedom Park, Hospital Road', 'lara 0 Kemi', 'verification'], 'without the tick');
UPDATE public.meet_profiles SET photo_verified_at = now() WHERE id = pg_temp.id('kemi');
UPDATE public.meet_subscriptions SET gives_access = false WHERE user_id = pg_temp.uid('kemi');
SELECT is(pg_temp.around(), ARRAY['not listed', 'musa open nobody', 'ngozi accepted Freedom Park, Hospital Road', 'lara 0 Kemi', 'plan'], 'without a plan');
SELECT is(pg_temp.reads('kemi', 'lara going') #>> '{place,name}', 'Freedom Park, Hospital Road', 'where they are expected they still are');
UPDATE public.meet_subscriptions SET gives_access = true WHERE user_id = pg_temp.uid('kemi');
-- A new version of the guidelines, which everybody has accepted but one.
UPDATE public.remote_config SET value = '2' WHERE key = 'meet.guidelines_version';
UPDATE public.meet_eligibility SET guidelines_version = 2 WHERE user_id <> pg_temp.uid('kemi');
SELECT is(pg_temp.around(), ARRAY['not listed', 'musa open nobody', 'ngozi accepted Freedom Park, Hospital Road', 'lara 0 Kemi', 'P0001 ERR_MEET_GUIDELINES_OUTDATED'],
  'with new guidelines still to accept');
CREATE FUNCTION pg_temp.sees_photo(p_name text, p_other text) RETURNS boolean LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', pg_temp.uid(p_name), 'role', 'authenticated')::text, true);
  RETURN (SELECT private.meet_media_visible_to(ph.thumb_path, pg_temp.uid(p_name)) FROM public.meet_photos ph WHERE ph.profile_id = pg_temp.id(p_other));
END $fn$;
SELECT is(ARRAY[pg_temp.sees_photo('lara', 'kemi'), pg_temp.sees_photo('ngozi', 'kemi'), pg_temp.sees_photo('musa', 'kemi')], ARRAY[true, true, false],
  'the two who go with them still see who it is, and somebody who has only asked does not');
UPDATE public.meet_eligibility SET guidelines_version = 2 WHERE user_id = pg_temp.uid('kemi');
SELECT is(to_jsonb(pg_temp.around()), (SELECT val FROM got WHERE name = 'around'), 'and all of it comes back by itself');
SELECT private.meet_sweeps();
SELECT is(ARRAY[pg_temp.news('musa'), pg_temp.news('ngozi'), pg_temp.news('lara')], ARRAY[NULL, NULL, NULL]::text[], 'without a notice to anybody');
-- A yes that cannot be done at that moment says so, and ends the request.
UPDATE public.meet_profiles SET photo_verified_at = NULL WHERE id = pg_temp.id('kemi');
SELECT is(ARRAY[pg_temp.answers('lara', 'kemi lara asked', true), pg_temp.answers('kemi', 'musa kemi open', true)],
  ARRAY[jsonb_build_object('status', 'closed', 'request_id', pg_temp.id('kemi lara asked'), 'conversation_id', NULL)::text, 'P0001 ERR_MEET_VERIFICATION_REQUIRED'],
  'nobody accepts them meanwhile, and they accept nobody');
UPDATE public.meet_profiles SET photo_verified_at = now() WHERE id = pg_temp.id('kemi');
SELECT is(ARRAY[pg_temp.states('lara asked')::text, pg_temp.states('kemi open')::text], ARRAY['{open,"kemi expired"}', '{open,"musa pending"}'],
  'one request is over, the other still waits');

-- ---------------------------------------------------------------------------
-- What Meet decides about one of the two without telling them: a hold after reports, or a phone that
-- belongs to somebody who was turned away. Both read at once that it is off, and the next sweep tells
-- them both, so that nobody waits where nobody comes. Neither learns why, or whom it is about.
-- ---------------------------------------------------------------------------
SELECT pg_temp.post('walk', 'musa');
SELECT pg_temp.asks('ngozi', 'walk', 'I like to walk');
SELECT pg_temp.answers('musa', 'ngozi walk', true);
-- What the author and the companion read, in one line.
CREATE FUNCTION pg_temp.both(p_author text, p_companion text, p_post text) RETURNS text LANGUAGE sql AS $fn$
  SELECT CASE WHEN jsonb_typeof(a) = 'string' THEN a #>> '{}'
              ELSE concat_ws(' ', a ->> 'status', 'with', coalesce(a #>> '{companion,person,first_name}', CASE WHEN a ->> 'companion' IS NULL THEN 'nobody' ELSE 'a person without a name' END)) END
      || ' | ' ||
         CASE WHEN jsonb_typeof(c) = 'string' THEN c #>> '{}'
              ELSE concat_ws(' ', c #>> '{my_request,status}', coalesce(c #>> '{person,first_name}', 'nobody'), coalesce(c #>> '{place,name}', 'nowhere')) END
  FROM pg_temp.reads(p_author, p_post) a, pg_temp.reads(p_companion, p_post) c;
$fn$;
-- The same after a change that is undone again: at once, after the sweep, and what each of them is told.
CREATE FUNCTION pg_temp.if_so(p_who text, p_change text) RETURNS text[] LANGUAGE plpgsql AS $fn$
DECLARE
  v_out text[];
BEGIN
  DELETE FROM public.notifications;
  EXECUTE replace(p_change, '$me', quote_literal(pg_temp.uid(p_who)));
  v_out := ARRAY[pg_temp.both('musa', 'ngozi', 'walk')];
  PERFORM private.meet_sweeps();
  v_out := v_out || pg_temp.both('musa', 'ngozi', 'walk') || coalesce(pg_temp.news('musa', 'walk'), 'no news') || coalesce(pg_temp.news('ngozi', 'walk'), 'no news');
  RAISE EXCEPTION 'undo' USING ERRCODE = 'UNDO1';
EXCEPTION WHEN SQLSTATE 'UNDO1' THEN
  RETURN v_out;
END $fn$;
SELECT is((SELECT array_agg(DISTINCT pg_temp.if_so(w, c)) FROM unnest(ARRAY['musa', 'ngozi']) w, unnest(ARRAY[
    $$SELECT 1$$,
    $$UPDATE public.meet_profiles SET paused_at = now() WHERE user_id = $me$$,
    $$UPDATE public.meet_profiles SET photo_verified_at = NULL WHERE user_id = $me$$,
    $$UPDATE public.meet_profiles SET status = 'pending_review' WHERE user_id = $me$$,
    $$UPDATE public.meet_subscriptions SET gives_access = false WHERE user_id = $me$$,
    $$INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash) VALUES ($me, 'android', '\x0184');
      INSERT INTO public.meet_age_refusal_devices (device_fingerprint_hash, refused_at, expires_at) VALUES ('\x0184', now() - interval '31 days', now() - interval '1 day')$$]) c),
  ARRAY[ARRAY['filled with Ngozi | accepted Musa Freedom Park, Hospital Road', 'filled with Ngozi | accepted Musa Freedom Park, Hospital Road', 'no news', 'no news']],
  'what either of them can put right, and a refusal that is long over, change nothing for the two');
SELECT is((SELECT array_agg(DISTINCT pg_temp.if_so(w, format('UPDATE public.meet_profiles SET hold_reason = %L, hold_at = now() WHERE user_id = $me', h)))
           FROM unnest(ARRAY['musa', 'ngozi']) w, unnest(ARRAY['child_safety_report', 'underage_report', 'report_threshold', 'moderation']) h),
  ARRAY[ARRAY['open with nobody | called_off nobody nowhere', 'open with nobody | called_off nobody nowhere', 'tag_along.left', 'tag_along.called_off']],
  'a hold on either of them ends it for both, at once and with a notice, and looks the same from every side');
-- A selfie that is refused. That the face is not the one in the photos is nothing somebody can put right
-- before they meet, so it ends like a selfie of somebody who looks under 18.
INSERT INTO public.consents (user_id, kind, granted) SELECT pg_temp.uid(n), 'biometric', true FROM unnest(ARRAY['musa', 'ngozi']) n;
CREATE FUNCTION pg_temp.selfie_refused(p_who text, p_reason text) RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_id     uuid := gen_random_uuid();
  v_answer text;
BEGIN
  INSERT INTO public.meet_verifications (id, user_id, pose_key, pose_expires_at, selfie_path, consent_id, status, submitted_at)
  SELECT v_id, c.user_id, 'thumb_up', now(), c.user_id || '/' || v_id || '.jpg', c.id, 'submitted', now()
  FROM public.consents c WHERE c.user_id = pg_temp.uid(p_who) AND c.kind = 'biometric';
  v_answer := pg_temp.says('staff', format('SELECT public.admin_meet_decide_verification($key, %L, false, %L)', v_id, p_reason));
  IF v_answer NOT LIKE '%"rejected"%' THEN
    RAISE EXCEPTION 'the selfie was not refused: %', v_answer;
  END IF;
END $fn$;
SELECT is((SELECT array_agg(DISTINCT pg_temp.if_so(w, format('SELECT pg_temp.selfie_refused(%L, %L)', w, r)))
           FROM unnest(ARRAY['musa', 'ngozi']) w, unnest(ARRAY['not_same_person', 'underage_appearance']) r),
  ARRAY[ARRAY['open with nobody | called_off nobody nowhere', 'open with nobody | called_off nobody nowhere', 'tag_along.left', 'tag_along.called_off']],
  'so does a selfie of somebody else, whichever of the two sent it, as one of somebody who looks under 18 does');
SELECT is((SELECT array_agg(DISTINCT pg_temp.if_so(w, format('SELECT pg_temp.selfie_refused(%L, %L)', w, r)))
           FROM unnest(ARRAY['musa', 'ngozi']) w, unnest(ARRAY['pose_mismatch', 'not_clear', 'no_face', 'other']) r),
  ARRAY[ARRAY['filled with Ngozi | accepted Musa Freedom Park, Hospital Road', 'filled with Ngozi | accepted Musa Freedom Park, Hospital Road', 'no news', 'no news']],
  'a picture that is not good enough ends nothing');
SELECT is((pg_temp.if_so('ngozi', $$UPDATE public.meet_tag_alongs SET starts_at = now() - interval '5 minutes' WHERE id = pg_temp.id('walk');
                                    SELECT pg_temp.selfie_refused('ngozi', 'not_same_person')$$))[1],
  'ended with nobody | called_off nobody nowhere', 'and one that has begun is over');
-- The phone of somebody who was refused as under 18, and the phone of somebody who is suspended.
SELECT is((SELECT array_agg(pg_temp.if_so(w, $$INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash) VALUES ($me, 'android', '\x0184'); $$ || c) ORDER BY w, n)
           FROM unnest(ARRAY['musa', 'ngozi']) w, unnest(ARRAY[
             $$INSERT INTO public.meet_age_refusal_devices (device_fingerprint_hash, expires_at) VALUES ('\x0184', now() + interval '1 day')$$,
             $$INSERT INTO public.meet_banned_devices (device_fingerprint_hash, suspension_id) SELECT '\x0184', s.id FROM public.meet_suspensions s WHERE s.user_id = pg_temp.uid('ada')$$]) WITH ORDINALITY u (c, n)),
  ARRAY[ARRAY['P0001 ERR_MEET_UNAVAILABLE | called_off nobody nowhere', 'P0001 ERR_MEET_UNAVAILABLE | called_off nobody nowhere', 'tag_along.left', 'tag_along.called_off'],
        ARRAY['P0001 ERR_MEET_UNAVAILABLE | called_off nobody nowhere', 'P0001 ERR_MEET_UNAVAILABLE | called_off nobody nowhere', 'tag_along.left', 'tag_along.called_off'],
        ARRAY['open with nobody | P0001 ERR_MEET_UNAVAILABLE', 'open with nobody | P0001 ERR_MEET_UNAVAILABLE', 'tag_along.left', 'tag_along.called_off'],
        ARRAY['open with nobody | P0001 ERR_MEET_UNAVAILABLE', 'open with nobody | P0001 ERR_MEET_UNAVAILABLE', 'tag_along.left', 'tag_along.called_off']],
  'so does a phone that Meet refuses, which nothing else reports');
SELECT is((pg_temp.if_so('musa', $$UPDATE public.meet_tag_alongs p SET starts_at = now() - interval '5 minutes' FROM public.meet_profiles mp WHERE mp.id = p.profile_id AND mp.user_id = $me;
                                   UPDATE public.meet_profiles SET hold_reason = 'underage_report', hold_at = now() WHERE user_id = $me$$))[1:2],
  ARRAY['ended with nobody | called_off nobody nowhere', 'ended with nobody | called_off nobody nowhere'], 'one that has begun is over');
-- The companion may come first and take it back. What is off already stays off, and both are told.
CREATE FUNCTION pg_temp.takes_back_if(p_change text) RETURNS text[] LANGUAGE plpgsql AS $fn$
DECLARE
  v_out text[];
BEGIN
  DELETE FROM public.notifications;
  EXECUTE p_change;
  v_out := ARRAY[pg_temp.says('ngozi', format('SELECT public.meet_withdraw_tag_along_request($key, %L)', pg_temp.id('ngozi walk')))::jsonb ->> 'status'];
  v_out := v_out || pg_temp.states('walk')::text || coalesce(pg_temp.news('musa', 'walk'), 'no news') || coalesce(pg_temp.news('ngozi', 'walk'), 'no news');
  RAISE EXCEPTION 'undo' USING ERRCODE = 'UNDO1';
EXCEPTION WHEN SQLSTATE 'UNDO1' THEN
  RETURN v_out;
END $fn$;
SELECT is(ARRAY[pg_temp.takes_back_if($$SELECT 1$$),
                pg_temp.takes_back_if($$UPDATE public.meet_profiles SET hold_reason = 'report_threshold', hold_at = now() WHERE id = pg_temp.id('musa')$$)],
  ARRAY[ARRAY['withdrawn', '{open,"ngozi withdrawn"}', 'tag_along.left', 'no news'], ARRAY['called_off', '{open,"ngozi called_off"}', 'tag_along.left', 'tag_along.called_off']],
  'whoever takes back what Meet has ended reads that it is off, and both are told as by the sweep');
-- What a sweep does to it, after a change that is undone again. One that is over is only closed.
CREATE FUNCTION pg_temp.swept_if(p_change text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_out text;
BEGIN
  EXECUTE p_change;
  SELECT (s ->> 'parted_tag_alongs') || ' parted, ' || (s ->> 'ended_tag_alongs') || ' over' INTO v_out FROM private.meet_sweeps() s;
  RAISE EXCEPTION 'undo' USING ERRCODE = 'UNDO1';
EXCEPTION WHEN SQLSTATE 'UNDO1' THEN
  RETURN v_out;
END $fn$;
SELECT pg_temp.post('stroll', 'musa');
SELECT pg_temp.asks('peju', 'stroll');
SELECT pg_temp.answers('musa', 'peju stroll', true);
SELECT is(ARRAY[
    pg_temp.swept_if($$SELECT 1$$),
    pg_temp.swept_if($$UPDATE public.meet_profiles SET hold_reason = 'report_threshold', hold_at = now() WHERE id = pg_temp.id('peju')$$),
    pg_temp.swept_if($$UPDATE public.meet_profiles SET hold_reason = 'report_threshold', hold_at = now() WHERE id = pg_temp.id('peju');
                       UPDATE public.meet_tag_alongs SET starts_at = now() - interval '4 hours', ends_at = now() - interval '1 minute' WHERE id = pg_temp.id('stroll')$$)],
  ARRAY['0 parted, 0 over', '1 parted, 0 over', '0 parted, 1 over'], 'what is over is closed and not called off');
DELETE FROM public.meet_tag_alongs WHERE id = pg_temp.id('stroll');
DELETE FROM public.notifications;
UPDATE public.meet_profiles SET hold_reason = 'report_threshold', hold_at = now() WHERE id = pg_temp.id('musa');
INSERT INTO got SELECT 'walk ' || n, pg_temp.reads(n, 'walk') - 'unseen' FROM unnest(ARRAY['musa', 'ngozi']) n;
SELECT is((private.meet_sweeps() ->> 'parted_tag_alongs')::integer, 1, 'the sweep ends one outing');
SELECT is(ARRAY[pg_temp.states('walk')::text, pg_temp.reads('musa', 'walk') ->> 'unseen', pg_temp.reads('ngozi', 'walk') ->> 'unseen'],
  ARRAY['{open,"ngozi called_off"}', 'true', 'true'], 'which is written down, and is news to both');
SELECT is(ARRAY[pg_temp.reads('musa', 'walk') - 'unseen', pg_temp.reads('ngozi', 'walk') - 'unseen'],
  ARRAY[(SELECT val FROM got WHERE name = 'walk musa'), (SELECT val FROM got WHERE name = 'walk ngozi')], 'their pages read as they did before it');
SELECT is((private.meet_sweeps() ->> 'parted_tag_alongs')::integer, 0, 'a second sweep finds nothing');
UPDATE public.meet_profiles SET hold_reason = NULL, hold_at = NULL WHERE id = pg_temp.id('musa');
SELECT is(ARRAY[pg_temp.states('walk')::text, pg_temp.ask('ngozi', 'walk')::jsonb ->> 'status'], ARRAY['{open,"ngozi called_off"}', 'sent'],
  'when the hold is lifted nothing comes back by itself, and they may ask again');
DELETE FROM public.meet_tag_alongs WHERE id = pg_temp.id('walk');
-- Written down at the decision and not by the next sweep, and only what was agreed.
DELETE FROM public.meet_tag_alongs WHERE profile_id IN (pg_temp.id('kemi'), pg_temp.id('lara'));
SELECT pg_temp.plans('ngozi', 'peju', 'lara', 'kemi');
-- And somebody else is going to one that they are only just asking about.
SELECT pg_temp.post('peju taken', 'peju');
SELECT pg_temp.asks('lara', 'peju taken');
SELECT pg_temp.answers('peju', 'lara peju taken', true);
INSERT INTO ids VALUES ('ngozi peju taken', gen_random_uuid());
INSERT INTO public.meet_tag_along_requests (id, tag_along_id, from_profile_id)
VALUES (pg_temp.id('ngozi peju taken'), pg_temp.id('peju taken'), pg_temp.id('ngozi'));
SELECT pg_temp.selfie_refused('ngozi', 'not_same_person');
SELECT is(ARRAY[pg_temp.states('ngozi open'), pg_temp.states('ngozi filled'), pg_temp.states('peju asked'), pg_temp.states('peju going')]::text,
  ARRAY[ARRAY['open', 'lara pending'], ARRAY['open', 'kemi called_off'], ARRAY['open', 'ngozi pending'], ARRAY['open', 'ngozi called_off']]::text,
  'what nobody has said yes to waits for the next selfie');
SELECT is(pg_temp.states('peju taken'), ARRAY['filled', 'lara accepted', 'ngozi pending'], 'and what two others agreed is not theirs to lose');
SELECT is(ARRAY[pg_temp.news('kemi'), pg_temp.news('ngozi', 'ngozi filled'), pg_temp.news('ngozi', 'peju going'), pg_temp.news('peju'), coalesce(pg_temp.news('lara'), 'no news')],
  ARRAY['tag_along.called_off', 'tag_along.left', 'tag_along.called_off', 'tag_along.left', 'no news'], 'the two of each pair are told at once, and nobody else');
SELECT private.meet_sweeps();
SELECT is((SELECT count(*)::integer FROM public.notifications n WHERE n.title_key IN ('notification.meet.tag_along.left.title', 'notification.meet.tag_along.called_off.title')),
  4, 'and nobody a second time');
UPDATE public.meet_profiles SET photo_verified_at = now() WHERE id = pg_temp.id('ngozi');
SELECT is(pg_temp.page('lara', 'ngozi open'), ARRAY['asked', 'open', 'waiting', NULL, 'Ngozi'], 'with a new tick the open post is there again');
DELETE FROM public.meet_tag_alongs WHERE profile_id IN (pg_temp.id('ngozi'), pg_temp.id('peju'));

-- ---------------------------------------------------------------------------
-- A start or an end that has passed while somebody had the page open.
-- ---------------------------------------------------------------------------
SELECT pg_temp.plans('musa', 'ngozi', 'lara', 'kemi');
UPDATE public.meet_tag_alongs SET starts_at = now() - interval '1 minute' WHERE profile_id IN (pg_temp.id('musa'), pg_temp.id('ngozi'));
SELECT ok(NOT coalesce(pg_temp.listed('lara') || pg_temp.listed('kemi') && ARRAY['musa open', 'ngozi asked'], false), 'what has begun is not in the list');
SELECT is(ARRAY[pg_temp.ask('kemi', 'musa open'), pg_temp.answers('ngozi', 'musa ngozi asked', true), pg_temp.answers('musa', 'lara musa open', false)],
  ARRAY['P0001 ERR_MEET_TAG_ALONG_CLOSED',
        jsonb_build_object('status', 'closed', 'request_id', pg_temp.id('musa ngozi asked'), 'conversation_id', NULL)::text,
        jsonb_build_object('status', 'declined', 'request_id', pg_temp.id('lara musa open'), 'conversation_id', NULL)::text],
  'a tap that comes too late asks nobody and accepts nobody, and a no is always taken');
SELECT is(ARRAY[pg_temp.page('musa', 'musa open')::text, pg_temp.page('lara', 'musa open')::text, pg_temp.page('kemi', 'musa filled')::text],
  ARRAY['{author,ended,NULL,"Freedom Park, Hospital Road",NULL}', '{asked,closed,closed,NULL,NULL}', '{companion,filled,accepted,"Freedom Park, Hospital Road",Musa}'],
  'one that nobody joined is over, and the other is happening');
SELECT is(pg_temp.says('musa', format('SELECT public.meet_cancel_tag_along($key, %L)', pg_temp.id('musa open')))::jsonb ->> 'status', 'ended', 'there is nothing to call off');
SELECT is(pg_temp.says('kemi', format('SELECT public.meet_withdraw_tag_along_request($key, %L)', pg_temp.id('kemi musa filled')))::jsonb ->> 'status', 'withdrawn',
  'whoever is coming can still say that they are not');
SELECT is(ARRAY[pg_temp.states('musa filled')::text, pg_temp.news('musa')], ARRAY['{ended,"kemi withdrawn"}', 'tag_along.left'], 'then it is over, and the author knows');

SELECT pg_temp.plans('dayo', 'musa', 'lara', 'kemi');
DELETE FROM public.notifications;
UPDATE public.meet_tag_alongs SET starts_at = now() - interval '4 hours', ends_at = now() - interval '1 minute' WHERE id IN (pg_temp.id('dayo filled'), pg_temp.id('musa asked'));
UPDATE public.meet_tag_alongs SET starts_at = now() - interval '1 minute' WHERE id = pg_temp.id('dayo open');
SELECT is((private.meet_sweeps() ->> 'ended_tag_alongs')::integer, 4, 'the sweep closes these three and one from above');
SELECT is(ARRAY[pg_temp.states('dayo open'), pg_temp.states('dayo filled'), pg_temp.states('musa asked'), pg_temp.states('ngozi going')]::text,
  ARRAY[ARRAY['ended', 'lara expired'], ARRAY['ended', 'kemi accepted'], ARRAY['ended', 'dayo expired'], ARRAY['filled', 'musa accepted']]::text,
  'requests nobody answered end with it, and an evening that goes on is left alone');
SELECT is(ARRAY[pg_temp.page('kemi', 'dayo filled')::text, (SELECT count(*)::text FROM public.notifications)],
  ARRAY['{companion,ended,accepted,"Freedom Park, Hospital Road",Dayo}', '0'], 'the two who went keep the page, and nobody gets a notice');
SELECT is((SELECT jsonb_build_array(v -> 'status', v #> '{companion,person,first_name}', v #> '{companion,request_id}') FROM pg_temp.reads('dayo', 'dayo filled') v),
  jsonb_build_array('ended', 'Kemi', pg_temp.id('kemi dayo filled')), 'so its author can still say something about who came');
UPDATE public.meet_profiles SET hold_reason = 'underage_report', hold_at = now() WHERE id = pg_temp.id('kemi');
SELECT is(ARRAY[pg_temp.page('kemi', 'dayo filled')::text, coalesce(pg_temp.reads('dayo', 'dayo filled') #>> '{companion,person,first_name}', 'nobody')],
  ARRAY['{companion,ended,accepted,"Freedom Park, Hospital Road",Dayo}', 'nobody'],
  'whoever Meet holds afterwards reads nothing new, and the other one does not see them any more');
SELECT private.meet_sweeps();
SELECT is(pg_temp.states('dayo filled'), ARRAY['ended', 'kemi accepted'], 'the sweep ends nothing that is over');
SELECT is(ARRAY[pg_temp.news('dayo'), pg_temp.news('kemi', 'dayo filled')], ARRAY[NULL, NULL]::text[], 'and there is nothing to tell');
UPDATE public.meet_profiles SET hold_reason = NULL, hold_at = NULL WHERE id = pg_temp.id('kemi');
SELECT is((private.meet_sweeps() ->> 'ended_tag_alongs')::integer, 0, 'a second sweep finds nothing');
-- What the two read about it after something has come between them, each time undone again.
CREATE FUNCTION pg_temp.afterwards(p_change text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_out text;
BEGIN
  EXECUTE p_change;
  v_out := pg_temp.both('dayo', 'kemi', 'dayo filled');
  RAISE EXCEPTION 'undo' USING ERRCODE = 'UNDO1';
EXCEPTION WHEN SQLSTATE 'UNDO1' THEN
  RETURN v_out;
END $fn$;
SELECT is(ARRAY[
    pg_temp.afterwards($$SELECT 1$$),
    pg_temp.afterwards($$UPDATE public.meet_profiles SET hold_reason = 'moderation', hold_at = now() WHERE id = pg_temp.id('dayo')$$),
    pg_temp.afterwards($$INSERT INTO public.meet_suspensions (user_id, reason_code, ends_at, decided_by)
                         VALUES (pg_temp.uid('dayo'), 'other', now() + interval '1 day', pg_temp.uid('staff'))$$),
    pg_temp.afterwards($$SELECT pg_temp.unmatches('dayo', 'kemi')$$),
    pg_temp.afterwards($$SELECT pg_temp.says('kemi', format('SELECT public.meet_block($key, %L)', pg_temp.id('dayo')))$$)],
  ARRAY['ended with Kemi | accepted Dayo Freedom Park, Hospital Road',
        'ended with Kemi | closed nobody nowhere',
        'P0001 ERR_MEET_SUSPENDED | closed nobody nowhere',
        'ended with nobody | closed nobody nowhere',
        'ended with nobody | closed nobody nowhere'],
  'a hold, a suspension, the end of the match and a block take the person and the place away, and call nothing off that is over');

-- ---------------------------------------------------------------------------
-- What must arrive. Whoever is on their way to somebody who is not coming has to know it now, at night
-- too. Every other notice of Meet waits for the end of their quiet hours, as it always did.
-- ---------------------------------------------------------------------------
INSERT INTO public.notification_preferences (user_id, channel, category, enabled, quiet_start, quiet_end)
SELECT pg_temp.uid(n), 'push', 'transactional', true, '00:00', '24:00' FROM unnest(ARRAY['obi', 'peju', 'rita', 'sade']) n;
-- Three plans of one person: somebody comes to the one that begins within twelve hours, somebody to
-- the one that begins a little later, and somebody has asked about the third.
CREATE FUNCTION pg_temp.evenings(p_round text) RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  DELETE FROM private.outbox;
  PERFORM pg_temp.post(p_round || ' soon', 'obi'), pg_temp.post(p_round || ' later', 'obi'), pg_temp.post(p_round || ' asked', 'obi');
  PERFORM pg_temp.asks('peju', p_round || ' soon'), pg_temp.asks('rita', p_round || ' later'), pg_temp.asks('sade', p_round || ' asked');
  UPDATE public.meet_tag_alongs SET ends_at = now() + interval '15 hours',
    starts_at = now() + CASE id WHEN pg_temp.id(p_round || ' later') THEN interval '12 hours 1 minute' ELSE interval '12 hours' END
  WHERE id IN (pg_temp.id(p_round || ' soon'), pg_temp.id(p_round || ' later'), pg_temp.id(p_round || ' asked'));
  PERFORM pg_temp.answers('obi', 'peju ' || p_round || ' soon', true), pg_temp.answers('obi', 'rita ' || p_round || ' later', true);
END $fn$;
-- How the notices to somebody went out since then: what they say, by which way, and whether at once.
CREATE FUNCTION pg_temp.went(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg(concat_ws(' ', split_part(o.payload ->> 'title_key', '.', 4), o.payload ->> 'channels',
                              CASE WHEN (o.payload ->> 'urgent')::boolean THEN 'at once' END), ', ' ORDER BY o.id)
  FROM private.outbox o
  WHERE o.aggregate = 'user' AND o.aggregate_id = pg_temp.uid(p_name)::text AND o.event_type = 'notification.created';
$fn$;
SELECT pg_temp.evenings('first');
SELECT is(ARRAY[pg_temp.went('obi'), pg_temp.went('peju'), pg_temp.went('rita'), pg_temp.went('sade')],
  ARRAY['request [], request [], request []', 'accepted []', 'accepted []', NULL], 'a request and a yes are read in the morning');
DELETE FROM private.outbox;
SELECT is(ARRAY(SELECT pg_temp.says(split_part(r, ' ', 1), format('SELECT public.meet_withdraw_tag_along_request($key, %L)', pg_temp.id(r)))::jsonb ->> 'status'
                FROM unnest(ARRAY['peju first soon', 'rita first later', 'sade first asked']) r), array_fill('withdrawn'::text, ARRAY[3]), 'nobody is coming');
SELECT is(pg_temp.went('obi'), 'left ["push"] at once, left []', 'the author hears at once of the one that is hours away');
SELECT pg_temp.evenings('second');
DELETE FROM private.outbox;
SELECT is(ARRAY(SELECT pg_temp.says('obi', format('SELECT public.meet_cancel_tag_along($key, %L)', pg_temp.id(p)))::jsonb ->> 'status'
                FROM unnest(ARRAY['second soon', 'second later', 'second asked']) p), array_fill('cancelled'::text, ARRAY[3]), 'the author calls all three off');
SELECT is(ARRAY[pg_temp.went('peju'), pg_temp.went('rita'), pg_temp.went('sade')], ARRAY['called_off ["push"] at once', 'called_off []', 'called_off []'],
  'so does the one who was going soon, and nobody who had only asked');
SELECT is((SELECT ARRAY[n.kind::text, n.title_key, n.body_key, n.deep_link, n.params::text] FROM public.notifications n WHERE n.user_id = pg_temp.uid('peju') ORDER BY n.id DESC LIMIT 1),
  (SELECT ARRAY[n.kind::text, n.title_key, n.body_key, '/meet/tag-along/' || pg_temp.id('second soon'), replace(n.params::text, pg_temp.id('second later')::text, pg_temp.id('second soon')::text)]
   FROM public.notifications n WHERE n.user_id = pg_temp.uid('rita') ORDER BY n.id DESC LIMIT 1), 'in the app both read the same');
-- One that has begun, and one that ends because staff suspend its author; whoever wants no push gets none.
SELECT pg_temp.evenings('third');
DELETE FROM private.outbox;
UPDATE public.meet_tag_alongs SET starts_at = now() - interval '5 minutes' WHERE id = pg_temp.id('third soon');
UPDATE public.meet_tag_alongs SET starts_at = now() + interval '3 hours' WHERE id = pg_temp.id('third later');
SELECT is(pg_temp.says('peju', format('SELECT public.meet_withdraw_tag_along_request($key, %L)', pg_temp.id('peju third soon')))::jsonb ->> 'status', 'withdrawn', 'somebody does not come to one that has begun');
UPDATE public.notification_preferences SET enabled = false WHERE user_id = pg_temp.uid('rita') AND channel = 'push';
SELECT matches(pg_temp.says('staff', format($$SELECT public.admin_meet_suspend($key, %L, now() + interval '7 days', 'harassment', NULL)$$, pg_temp.uid('obi'))),
  'suspension_id', 'and staff suspend the author');
SELECT is(ARRAY[pg_temp.went('obi') ~ '^left \["push"\] at once', pg_temp.went('rita') = 'called_off [] at once'], ARRAY[true, true],
  'the author heard of it at once, and the setting of whoever wants no push is kept');
DELETE FROM public.meet_tag_alongs WHERE profile_id = pg_temp.id('obi');

-- Somebody leaves, and the post is open again. That is never refused, also when its author then has
-- more open posts than they may write; only another one is.
UPDATE public.remote_config SET value = value || '{"max_open": 2}' WHERE key = 'meet.tag_along' AND country_code IS NULL;
SELECT pg_temp.post('rita one', 'rita'), pg_temp.post('rita two', 'rita');
SELECT pg_temp.asks('peju', 'rita one'), pg_temp.asks('sade', 'rita two');
SELECT pg_temp.answers('rita', 'peju rita one', true), pg_temp.answers('rita', 'sade rita two', true);
SELECT pg_temp.post('rita three', 'rita'), pg_temp.post('rita four', 'rita');
SELECT is(ARRAY(SELECT pg_temp.says(split_part(r, ' ', 1), format('SELECT public.meet_withdraw_tag_along_request($key, %L)', pg_temp.id(r)))::jsonb ->> 'status'
                FROM unnest(ARRAY['peju rita one', 'sade rita two']) r), ARRAY['withdrawn', 'withdrawn'], 'both are not coming after all');
SELECT is(ARRAY[(SELECT count(*)::text FROM public.meet_tag_alongs p WHERE p.profile_id = pg_temp.id('rita') AND p.status = 'open'),
                pg_temp.create_post('rita', 'Live music in the park.')],
  ARRAY['4', 'P0001 ERR_MEET_TAG_ALONG_LIMIT'], 'four are open where two may be written, and a fifth is not');
UPDATE public.remote_config SET value = value || '{"max_open": 20}' WHERE key = 'meet.tag_along' AND country_code IS NULL;
DELETE FROM public.meet_tag_alongs WHERE profile_id = pg_temp.id('rita');

-- ---------------------------------------------------------------------------
-- Weeks later.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.left_over() RETURNS text[] LANGUAGE sql AS $fn$
  SELECT array_agg(i.name ORDER BY i.name) FROM ids i JOIN public.meet_tag_alongs p ON p.id = i.id WHERE i.name IN ('dayo open', 'dayo filled', 'musa asked', 'musa going');
$fn$;
UPDATE public.meet_tag_alongs SET starts_at = now() - interval '29 days 5 hours', ends_at = now() - interval '29 days' WHERE id IN (pg_temp.id('dayo open'), pg_temp.id('dayo filled'), pg_temp.id('musa asked'));
SELECT private.meet_daily_maintenance();
SELECT is(pg_temp.left_over(), ARRAY['dayo filled', 'dayo open', 'musa asked', 'musa going'], 'four weeks later it is all there');
SELECT matches(pg_temp.says('lara', format($$SELECT public.meet_report($key, 'meet_tag_along', %L, 'offline_safety', 'He was drunk', false)$$, pg_temp.id('dayo open'))), 'report_id', 'somebody reports a post');
SELECT matches(pg_temp.says('dayo', format($$SELECT public.meet_report($key, 'meet_tag_along', %L, 'harassment', NULL, false)$$, pg_temp.id('kemi dayo filled'))), 'report_id', 'and somebody a request');
UPDATE public.meet_tag_alongs SET starts_at = now() - interval '31 days 5 hours', ends_at = now() - interval '31 days' WHERE id IN (pg_temp.id('dayo open'), pg_temp.id('dayo filled'), pg_temp.id('musa asked'));
SELECT is((private.meet_daily_maintenance() ->> 'tag_alongs')::integer, 1, 'after a month the daily job deletes one');
SELECT is(pg_temp.left_over(), ARRAY['dayo filled', 'dayo open', 'musa going'], 'and keeps the two a person has still to look at, and what is to come');
SELECT is((SELECT count(*)::integer FROM public.meet_tag_along_requests r WHERE r.id = pg_temp.id('dayo musa asked')), 0, 'a request goes with its post');
SELECT is((SELECT array_agg(pg_temp.says('staff', format('SELECT public.admin_meet_decide_case($key, %L, false, NULL)', c.id))::jsonb ->> 'status')
           FROM public.moderation_cases c WHERE c.subject_kind = 'meet_tag_along' AND c.status = 'open'), ARRAY['overturned', 'overturned'], 'once both are decided');
SELECT is((private.meet_daily_maintenance() ->> 'tag_alongs')::integer, 2, 'they go too');
UPDATE public.remote_config SET value = value || '{"tag_along_days": 7}' WHERE key = 'meet.retention' AND country_code IS NULL;
SELECT is(pg_temp.says('musa', format('SELECT public.meet_cancel_tag_along($key, %L)', pg_temp.id('musa going')))::jsonb ->> 'status', 'cancelled', 'one that is called off');
UPDATE public.meet_tag_alongs SET cancelled_at = now() - interval '8 days' WHERE id = pg_temp.id('musa going');
SELECT private.meet_daily_maintenance();
SELECT is(pg_temp.left_over(), NULL, 'counts from the day it was, and the setting says how long');

-- The words kept with a case go when the evidence does.
SELECT is(pg_temp.create_post('lara', 'I am in ss2 and I love music')::jsonb ->> 'status', 'posted', 'somebody writes that they are at school');
INSERT INTO ids SELECT 'school', c.id FROM public.moderation_cases c WHERE c.subject_kind = 'meet_tag_along' AND c.status = 'open';
SELECT is(pg_temp.says('staff', format('SELECT public.admin_meet_decide_case($key, %L, false, NULL)', pg_temp.id('school')))::jsonb ->> 'status', 'overturned', 'and is a grown-up');
UPDATE public.moderation_cases SET reviewed_at = now() - interval '91 days' WHERE id = pg_temp.id('school');
SELECT private.meet_daily_maintenance();
SELECT ok(NOT (SELECT c.labels::text LIKE '%I love music%' FROM public.moderation_cases c WHERE c.id = pg_temp.id('school')), 'three months later the case has no words any more');
SELECT * FROM finish();
ROLLBACK;
