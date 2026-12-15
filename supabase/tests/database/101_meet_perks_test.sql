-- Meet tier perks (migration 20261206160000, ADR-0036, OD-64 answered "use safer version"):
-- every perk refuses without its tier; profile visitors honour browse-privately and blocks;
-- see-who-liked-you, rewind, the weekly boost and its spotlight, the VIP badge and chat themes
-- (both lapsing with the tier), read markers only with the perk, direct requests screened and
-- answered, the extra tabs and the city-level area map, and chats a day by tier.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(52);

INSERT INTO auth.users (id, phone) VALUES
  ('b1011111-1111-4111-8111-101010101010', '2348000010101'),   -- A: a woman, seeks men
  ('b1022222-2222-4222-8222-101010101010', '2348000010102'),   -- B
  ('b1033333-3333-4333-8333-101010101010', '2348000010103'),   -- C
  ('b1044444-4444-4444-8444-101010101010', '2348000010104'),   -- D
  ('b1055555-5555-4555-8555-101010101010', '2348000010105');   -- E
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b10%-101010101010';
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.discovery', 'meet.nearby', 'meet.chat') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b10%-101010101010';

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.member(p_user uuid, p_name text, p_lat double precision,
                               p_lng double precision, p_birth date, p_gender text)
RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', p_birth, 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash,
                                    area_point, area_set_at, area_city_code, last_active_on)
  VALUES (p_user, 'NG', p_name, p_gender, v_cell,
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
CREATE FUNCTION pg_temp.outcome(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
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
GRANT ALL ON ids TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.uid(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT mp.user_id FROM public.meet_profiles mp WHERE mp.id = (SELECT id FROM ids WHERE name = p_name);
$fn$;
-- A tier held through the store, as the webhook would write it; `false` lapses it.
CREATE FUNCTION pg_temp.tier(p_name text, p_ent text, p_on boolean) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.meet_subscriptions (user_id, entitlement, gives_access)
  VALUES (pg_temp.uid(p_name), p_ent, p_on)
  ON CONFLICT (user_id, entitlement) DO UPDATE SET gives_access = EXCLUDED.gives_access;
$fn$;
CREATE TEMP TABLE got (name text PRIMARY KEY, val jsonb);
GRANT ALL ON got TO authenticated;

INSERT INTO ids VALUES
  ('a', pg_temp.member('b1011111-1111-4111-8111-101010101010', 'Ada', 6.4300, 3.4200, '1995-02-02', 'woman')),
  ('b', pg_temp.member('b1022222-2222-4222-8222-101010101010', 'Bayo', 6.4281, 3.4219, '1994-01-15', 'man')),
  ('c', pg_temp.member('b1033333-3333-4333-8333-101010101010', 'Chidi', 6.4400, 3.4300, '1993-07-07', 'man')),
  ('d', pg_temp.member('b1044444-4444-4444-8444-101010101010', 'Dele', 6.4500, 3.4200, '1992-03-03', 'man')),
  ('e', pg_temp.member('b1055555-5555-4555-8555-101010101010', 'Emeka', 6.4350, 3.4250, '1996-06-06', 'man'));
INSERT INTO public.meet_discovery_prefs (user_id, seeking, age_min, age_max)
VALUES ('b1011111-1111-4111-8111-101010101010', 'men', 18, 40);

-- ---------------------------------------------------------------------------
-- Without a tier, every perk refuses with the one code the paywall opens on.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b1011111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is(
  ARRAY[pg_temp.outcome($$SELECT public.meet_rewind('b1010000-0000-4000-8000-000000000013')$$),
        pg_temp.outcome($$SELECT * FROM public.meet_likes_received()$$),
        pg_temp.outcome($$SELECT public.meet_boost('b1010000-0000-4000-8000-000000000003')$$),
        pg_temp.outcome($$SELECT * FROM public.meet_profile_visitors()$$),
        pg_temp.outcome($$SELECT * FROM public.meet_discover_tab('verified')$$),
        pg_temp.outcome($$SELECT * FROM public.meet_area_map()$$),
        pg_temp.outcome(format($$SELECT public.meet_send_reach_request('b1010000-0000-4000-8000-000000000007', %L, 'Hello')$$, pg_temp.id('b')))],
  array_fill('P0001 ERR_MEET_PERK_REQUIRED'::text, ARRAY[7]),
  'rewind, likes, boost, visitors, tabs, map and requests all need their tier');
SELECT throws_ok($$SELECT public.meet_set_member_prefs('{"chat_theme": "sunset"}')$$,
  'P0001', 'ERR_MEET_PERK_REQUIRED', 'a chat theme needs its tier');
SELECT is(public.meet_set_member_prefs('{"browse_privately": true}') -> 'browse_privately', 'true'::jsonb,
  'browsing privately is free (D6)');
SELECT throws_ok($$SELECT public.meet_set_member_prefs('{"stealth": true}')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'an unknown setting is refused');
SELECT throws_ok($$SELECT public.meet_set_member_prefs('{"chat_theme": "neon"}')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'and so is a theme the catalogue does not have');
SELECT is((public.meet_member_prefs() ->> 'effective_theme'), 'classic', 'everybody starts on the classic theme');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM information_schema.table_privileges
           WHERE grantee IN ('authenticated', 'anon') AND table_schema = 'public'
             AND table_name IN ('meet_member_prefs', 'meet_boosts', 'meet_profile_visits',
                                'meet_reach_requests')), 0,
  'no client role touches the perk tables except through a function');

-- ---------------------------------------------------------------------------
-- Profile visitors (Premium): B is recorded, C browses privately and is not.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b1033333-3333-4333-8333-101010101010');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_set_member_prefs('{"browse_privately": true}')$$, 'C browses privately');
SELECT lives_ok(format($$SELECT public.meet_get_profile(%L)$$, pg_temp.id('a')), 'C opens A');
RESET ROLE;
SELECT pg_temp.act('b1022222-2222-4222-8222-101010101010');
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.meet_get_profile(%L)$$, pg_temp.id('a')), 'B opens A');
RESET ROLE;
SELECT pg_temp.tier('a', 'premium', true);
SELECT pg_temp.act('b1011111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(v ->> 'profile_id') FROM public.meet_profile_visitors() v),
  ARRAY[pg_temp.id('b')::text], 'A with Premium sees B, never C who browsed privately');
SELECT ok((SELECT v ? 'visited_at' AND NOT v ? 'user_id' FROM public.meet_profile_visitors() v),
  'a visitor is a lite card and when, nothing else');
RESET ROLE;
INSERT INTO public.blocks (blocker_id, blocked_id, source)
VALUES (pg_temp.uid('b'), pg_temp.uid('a'), 'meet');
SELECT pg_temp.act('b1011111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.meet_profile_visitors()), 0,
  'once B blocks A, the visit is not shown');
RESET ROLE;
DELETE FROM public.blocks WHERE blocker_id = pg_temp.uid('b');

-- ---------------------------------------------------------------------------
-- See who liked you and rewind (Gold).
-- ---------------------------------------------------------------------------
INSERT INTO public.meet_swipes (from_profile_id, to_profile_id, action, like_kind, source) VALUES
  (pg_temp.id('b'), pg_temp.id('a'), 'like', 'like', 'set'),
  (pg_temp.id('d'), pg_temp.id('a'), 'like', 'super_interest', 'set');
-- Listing her visitors put B on today's Nearby list (20261206170000); start the day again, so the
-- like back below comes from the likes list alone.
DELETE FROM public.meet_daily_sets WHERE user_id = pg_temp.uid('a');
INSERT INTO public.meet_daily_sets (user_id, set_date, candidates)
VALUES (pg_temp.uid('a'), private.meet_local_today(pg_temp.uid('a')), ARRAY[pg_temp.id('c')]);
SELECT pg_temp.tier('a', 'gold', true);
SELECT pg_temp.act('b1011111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT set_eq($$SELECT l ->> 'profile_id' FROM public.meet_likes_received() l$$,
  ARRAY[pg_temp.id('b')::text, pg_temp.id('d')::text], 'A with Gold sees both people who liked her');
SELECT is((SELECT (l ->> 'super_interest')::boolean FROM public.meet_likes_received() l
           WHERE l ->> 'profile_id' = pg_temp.id('d')::text), true, 'and which one was a super interest');
SELECT is(public.meet_swipe('b1010000-0000-4000-8000-000000000016', pg_temp.id('b'), 'like') ->> 'matched', 'true',
  'a like back from that list is a match, though B was in neither her set nor Nearby');
SELECT is((SELECT count(*)::int FROM public.meet_likes_received()), 1, 'and B leaves the list');
SELECT lives_ok(format($$SELECT public.meet_swipe('b1010000-0000-4000-8000-000000000017', %L, 'pass')$$, pg_temp.id('c')), 'A passes C');
SELECT is(public.meet_rewind('b1010000-0000-4000-8000-000000000014') ->> 'profile_id', pg_temp.id('c')::text, 'rewind brings C back');
SELECT is(public.meet_rewind('b1010000-0000-4000-8000-000000000014') ->> 'profile_id', pg_temp.id('c')::text, 'a retry with the key replays');
SELECT is((SELECT array_agg(c ->> 'profile_id') FROM public.meet_daily_set() c),
  ARRAY[pg_temp.id('c')::text], 'C is in today''s set again');
SELECT throws_ok($$SELECT public.meet_rewind('b1010000-0000-4000-8000-000000000015')$$, 'P0001', 'ERR_MEET_NOTHING_TO_REWIND',
  'and there is nothing left to undo');
RESET ROLE;
SELECT is(private.meet_allowance('meet.limits.new_conversations_per_day', 'member', 20), 100,
  'Gold starts the most chats a day');
SELECT pg_temp.act('b1022222-2222-4222-8222-101010101010');
SELECT is(private.meet_allowance('meet.limits.new_conversations_per_day', 'member', 20), 20,
  'a member the fewest');

-- ---------------------------------------------------------------------------
-- The weekly boost and its spotlight (Gold).
-- ---------------------------------------------------------------------------
SELECT pg_temp.tier('e', 'gold', true);
SELECT pg_temp.act('b1055555-5555-4555-8555-101010101010');
SET LOCAL ROLE authenticated;
SELECT ok((public.meet_boost('b1010000-0000-4000-8000-000000000004') ->> 'ends_at')::timestamptz > now(), 'E boosts for half an hour');
SELECT throws_ok($$SELECT public.meet_boost('b1010000-0000-4000-8000-000000000005')$$, 'P0001', 'ERR_MEET_BOOST_UNAVAILABLE',
  'and cannot boost again this week');
SELECT ok(public.meet_boost_status() ->> 'active_until' IS NOT NULL
          AND public.meet_boost_status() ->> 'next_free_at' IS NOT NULL,
  'the status says until when, and when the next free one comes');
RESET ROLE;
SELECT pg_temp.act('b1033333-3333-4333-8333-101010101010');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'c_set', jsonb_agg(c) FROM public.meet_daily_set() c;
RESET ROLE;
SELECT is((SELECT val -> 0 ->> 'profile_id' FROM got WHERE name = 'c_set'), pg_temp.id('e')::text,
  'E is first in C''s set');
SELECT is((SELECT val -> 0 ->> 'spotlight' FROM got WHERE name = 'c_set'), 'true', 'marked as the spotlight');
SELECT is((SELECT cardinality(spotlight) FROM public.meet_daily_sets WHERE user_id = pg_temp.uid('c')), 1,
  'and counted against C''s two a day');

-- ---------------------------------------------------------------------------
-- The VIP badge and chat themes lapse with the tier.
-- ---------------------------------------------------------------------------
SELECT pg_temp.tier('b', 'vip', true);
SELECT pg_temp.act('b1011111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_profile(pg_temp.id('b')) -> 'vip', 'true'::jsonb, 'A sees B''s VIP badge');
RESET ROLE;
SELECT pg_temp.act('b1022222-2222-4222-8222-101010101010');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_set_member_prefs('{"show_vip_badge": false, "chat_theme": "ocean"}') ->> 'effective_theme',
  'ocean', 'B hides the badge and picks a theme');
RESET ROLE;
SELECT pg_temp.act('b1011111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_profile(pg_temp.id('b')) -> 'vip', 'false'::jsonb, 'and the badge is gone');
RESET ROLE;
SELECT pg_temp.tier('b', 'vip', false);
SELECT pg_temp.act('b1022222-2222-4222-8222-101010101010');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_member_prefs() ->> 'effective_theme', 'classic',
  'when VIP lapses the theme falls back to classic, the choice kept for when it returns');

-- ---------------------------------------------------------------------------
-- Read markers: the toggle is free, seeing the other person's needs `read_receipts`.
-- ---------------------------------------------------------------------------
INSERT INTO got SELECT 'ab', to_jsonb(c.conversation_id) FROM public.meet_conversations() c;
SELECT is(public.meet_send_message('b1010000-0000-4000-8000-000000000006', (SELECT (val #>> '{}')::uuid FROM got WHERE name = 'ab'), 'Hi Ada')
          ->> 'status', 'sent', 'B writes to A');
RESET ROLE;
SELECT pg_temp.act('b1011111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is((SELECT m.peer_last_read_id FROM public.meet_messages((SELECT (val #>> '{}')::uuid FROM got WHERE name = 'ab')) m
           LIMIT 1), NULL::bigint, 'A without VIP does not see how far B has read');
RESET ROLE;
SELECT pg_temp.tier('a', 'vip', true);
SELECT pg_temp.act('b1011111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT m.peer_last_read_id FROM public.meet_messages((SELECT (val #>> '{}')::uuid FROM got WHERE name = 'ab')) m
           LIMIT 1) IS NOT NULL, 'with VIP she does');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Direct requests (Premium).
-- ---------------------------------------------------------------------------
SELECT pg_temp.tier('c', 'premium', true);
SELECT pg_temp.act('b1033333-3333-4333-8333-101010101010');
SET LOCAL ROLE authenticated;
INSERT INTO got SELECT 'q1', public.meet_send_reach_request('b1010000-0000-4000-8000-000000000008', pg_temp.id('d'), 'Hello there');
SELECT is((SELECT val ->> 'status' FROM got WHERE name = 'q1'), 'sent', 'C sends D a request');
SELECT throws_ok(format($$SELECT public.meet_send_reach_request('b1010000-0000-4000-8000-000000000009', %L, 'Again')$$, pg_temp.id('d')),
  'P0001', 'ERR_MEET_PROFILE_NOT_FOUND', 'one pending at a time, refused like anybody unreachable');
SELECT is(public.meet_send_reach_request('b1010000-0000-4000-8000-000000000010', pg_temp.id('e'), 'call me on 08031234567') ->> 'status',
  'blocked', 'a phone number in the note is screened out');
SELECT is(public.meet_send_reach_request('b1010000-0000-4000-8000-000000000011', pg_temp.id('e'), 'Hi Emeka') ->> 'status', 'sent',
  'a clean note to E goes');
RESET ROLE;
SELECT pg_temp.act('b1044444-4444-4444-8444-101010101010');
SET LOCAL ROLE authenticated;
SELECT is((SELECT r ->> 'message' FROM public.meet_reach_requests('inbox') r), 'Hello there', 'D sees it');
INSERT INTO got SELECT 'cd', public.meet_respond_reach_request('b1010000-0000-4000-8000-000000000001',
  (SELECT (val ->> 'request_id')::uuid FROM got WHERE name = 'q1'), true);
SELECT is((SELECT m.body FROM public.meet_messages((SELECT (val ->> 'conversation_id')::uuid FROM got WHERE name = 'cd')) m),
  'Hello there', 'accepting opens a chat whose first message is the note');
RESET ROLE;
SELECT pg_temp.act('b1055555-5555-4555-8555-101010101010');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_respond_reach_request('b1010000-0000-4000-8000-000000000002',
  (SELECT (r ->> 'request_id')::uuid FROM public.meet_reach_requests('inbox') r), false)$$, 'E declines');
RESET ROLE;
SELECT pg_temp.act('b1033333-3333-4333-8333-101010101010');
SET LOCAL ROLE authenticated;
SELECT set_eq($$SELECT r ->> 'status' FROM public.meet_reach_requests('sent') r$$,
  ARRAY['accepted', 'not_accepted'], 'C learns accepted or not accepted, never declined');
SELECT throws_ok(format($$SELECT public.meet_send_reach_request('b1010000-0000-4000-8000-000000000012', %L, 'Please?')$$, pg_temp.id('e')),
  'P0001', 'ERR_MEET_PROFILE_NOT_FOUND', 'and cannot ask E again for a while');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The extra tabs and the area map (Gold).
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b1011111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.meet_discover_tab('verified')), 0, 'nobody is photo-verified yet');
INSERT INTO got SELECT 'tab', jsonb_agg(c) FROM public.meet_discover_tab('active_today') c;
SELECT ok((SELECT jsonb_array_length(val) >= 1 FROM got WHERE name = 'tab'), 'Active today has people');
RESET ROLE;
SELECT ok((SELECT nearby @> ARRAY(SELECT (x ->> 'profile_id')::uuid
                                   FROM got, jsonb_array_elements(val) x WHERE name = 'tab')
           FROM public.meet_daily_sets WHERE user_id = pg_temp.uid('a')),
  'and whoever it showed may be swiped like anybody in Nearby');
SELECT pg_temp.act('b1011111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(k ORDER BY k) FROM public.meet_area_map() m, jsonb_object_keys(m) k),
  ARRAY['area_label', 'city_code', 'count', 'lat', 'lng'], 'the map is a city, a count and the city''s centre');
SELECT is((SELECT m ->> 'city_code' FROM public.meet_area_map() m), 'lagos', 'Lagos, with enough people to show');
RESET ROLE;
UPDATE public.remote_config SET value = '{"min_count": 50}' WHERE key = 'meet.map' AND country_code IS NULL;
SELECT pg_temp.act('b1011111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.meet_area_map()), 0, 'a city below the threshold is not shown');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
