-- Meet v5 M1-PR6 (20261126120500): private 1:1 chat (design §2.6, §3.2.5, §4.2 Chat, §8.2,
-- §8.3; D2, D4, D24; OD-40; meet_match.json transition 3; fixtures/meet/blocked-message.json).
--
-- What has to hold: a blocked message is never stored and its strike survives (S.2); digits split
-- across messages are caught as the fixture's sequences say, through the real send pipeline; a
-- closed, expired, unmatched or blocked conversation refuses; the read marker only moves forward;
-- quiet hours and the notification coalescing hold; the `meet:{id}` topic admits the two members
-- and nobody else, while every topic that existed before answers as it did; the message
-- partitions exist and nobody can read them; and a reported message reaches a moderator with its
-- context and comes down when the case is upheld.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(192);

INSERT INTO auth.users (id, phone) VALUES
  ('b7811111-1111-4111-8111-787878787878', '2348000007801'),   -- A: Ada
  ('b7822222-2222-4222-8222-787878787878', '2348000007802'),   -- B: matches A through swipes
  ('b7833333-3333-4333-8333-787878787878', '2348000007803'),   -- C: in no conversation with A
  ('b7844444-4444-4444-8444-787878787878', '2348000007804'),   -- D: blocks A
  ('b7855555-5555-4555-8555-787878787878', '2348000007805'),   -- E: a match that runs out
  ('b7866666-6666-4666-8666-787878787878', '2348000007806'),   -- F: the sequences' sender a
  ('b7877777-7777-4777-8777-787878787878', '2348000007807'),   -- G: the sequences' sender b
  ('b7888888-8888-4888-8888-787878787878', '2348000007808'),   -- H: three strikes
  ('b7899999-9999-4999-8999-787878787878', '2348000007809'),   -- J: H's match
  ('b78aaaaa-aaaa-4aaa-8aaa-787878787878', '2348000007810'),   -- P: writes into quiet hours
  ('b78bbbbb-bbbb-4bbb-8bbb-787878787878', '2348000007811'),   -- Q: asleep
  ('b78ccccc-cccc-4ccc-8ccc-787878787878', '2348000007812'),   -- R: the rate, then unmatches
  ('b78ddddd-dddd-4ddd-8ddd-787878787878', '2348000007813'),   -- T: R's match
  ('b78eeeee-eeee-4eee-8eee-787878787878', '2348000007814'),   -- U: no new conversations left
  ('b78fffff-ffff-4fff-8fff-787878787878', '2348000007815'),   -- V: U's match
  ('b78a1111-1111-4111-8111-787878787878', '2348000007816'),   -- K: an errands customer
  ('b78a2222-2222-4222-8222-787878787878', '2348000007817'),   -- L: K's provider
  ('b78a3333-3333-4333-8333-787878787878', '2348000007818'),   -- M: a rival provider
  ('b78a4444-4444-4444-8444-787878787878', '2348000007819'),   -- S: super admin
  ('b78a5555-5555-4555-8555-787878787878', '2348000007820');   -- O: meet moderator, Nigeria
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'b78%-787878787878';
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'b78%-787878787878';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('b78a4444-4444-4444-8444-787878787878', ARRAY['super_admin']::public.admin_role[], NULL),
  ('b78a5555-5555-4555-8555-787878787878', ARRAY['meet_moderator']::public.admin_role[],
   ARRAY['NG']::char(2)[]);
-- Everybody here fits in one day's set, so A and B meet each other through it.
UPDATE public.remote_config SET value = '{"member": 40}'
WHERE key = 'meet.discovery.daily_size' AND country_code IS NULL;

CREATE FUNCTION pg_temp.act(p_user text, p_aal text DEFAULT 'aal1')
RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    (jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal)
     || CASE WHEN p_aal = 'aal2' THEN jsonb_build_object('amr', jsonb_build_array(
          jsonb_build_object('method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))
        ELSE '{}'::jsonb END)::text, true);
  SELECT NULL::void;
$fn$;

-- An eligible member with an active, discoverable profile, one approved photo, and activity today.
CREATE FUNCTION pg_temp.member(p_user uuid, p_name text, p_lat double precision,
                               p_lng double precision, p_birth date)
RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', p_birth, 1);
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
CREATE TEMP TABLE mids (name text PRIMARY KEY, id bigint);
GRANT ALL ON ids, mids TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.mid(p_name text) RETURNS bigint LANGUAGE sql AS $fn$
  SELECT id FROM mids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.uid(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT mp.user_id::text FROM public.meet_profiles mp WHERE mp.id = (SELECT id FROM ids WHERE name = p_name);
$fn$;
-- A live match between two members and the conversation it opens, as `meet_swipe` makes them.
CREATE FUNCTION pg_temp.pair(p_x text, p_y text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_match uuid;
BEGIN
  INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
  VALUES (least(pg_temp.id(p_x), pg_temp.id(p_y)), greatest(pg_temp.id(p_x), pg_temp.id(p_y)),
          'mutual_like', now() + interval '24 hours')
  RETURNING id INTO v_match;
  RETURN private.meet_open_conversation(v_match);
END $fn$;
-- Sends as a person and answers `status reason`, or the error.
CREATE FUNCTION pg_temp.send(p_who text, p_conv text, p_key text, p_body text)
RETURNS jsonb LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(pg_temp.uid(p_who));
  RETURN public.meet_send_message(p_key, pg_temp.id(p_conv), p_body, 'text');
END $fn$;
CREATE FUNCTION pg_temp.verdict(p_result jsonb) RETURNS text LANGUAGE sql AS $fn$
  SELECT (p_result ->> 'status') || ' ' || coalesce(p_result ->> 'reason', 'null');
$fn$;

INSERT INTO ids VALUES
  ('a', pg_temp.member('b7811111-1111-4111-8111-787878787878', 'Ada', 6.4300, 3.4200, '1995-02-02')),
  ('b', pg_temp.member('b7822222-2222-4222-8222-787878787878', 'Bayo', 6.4281, 3.4219, '1994-01-15')),
  ('c', pg_temp.member('b7833333-3333-4333-8333-787878787878', 'Chidi', 6.4400, 3.4300, '1993-07-07')),
  ('d', pg_temp.member('b7844444-4444-4444-8444-787878787878', 'Dele', 6.4500, 3.4200, '1992-03-03')),
  ('e', pg_temp.member('b7855555-5555-4555-8555-787878787878', 'Ese', 6.4350, 3.4250, '1996-06-06')),
  ('f', pg_temp.member('b7866666-6666-4666-8666-787878787878', 'Femi', 6.4320, 3.4220, '1990-05-05')),
  ('g', pg_temp.member('b7877777-7777-4777-8777-787878787878', 'Gbenga', 6.4330, 3.4230, '1996-08-08')),
  ('h', pg_temp.member('b7888888-8888-4888-8888-787878787878', 'Hauwa', 6.4340, 3.4240, '1991-09-09')),
  ('j', pg_temp.member('b7899999-9999-4999-8999-787878787878', 'Jide', 6.4310, 3.4210, '1990-10-10')),
  ('p', pg_temp.member('b78aaaaa-aaaa-4aaa-8aaa-787878787878', 'Peju', 6.4360, 3.4260, '1992-12-12')),
  ('q', pg_temp.member('b78bbbbb-bbbb-4bbb-8bbb-787878787878', 'Qudus', 6.4290, 3.4210, '1993-03-03')),
  ('r', pg_temp.member('b78ccccc-cccc-4ccc-8ccc-787878787878', 'Remi', 6.4295, 3.4215, '1994-06-06')),
  ('t', pg_temp.member('b78ddddd-dddd-4ddd-8ddd-787878787878', 'Tayo', 6.4315, 3.4215, '1993-05-05')),
  ('u', pg_temp.member('b78eeeee-eeee-4eee-8eee-787878787878', 'Uche', 6.4305, 3.4205, '1992-02-02')),
  ('v', pg_temp.member('b78fffff-ffff-4fff-8fff-787878787878', 'Vera', 6.4325, 3.4225, '1995-07-07'));

-- ---------------------------------------------------------------------------
-- Structure.
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT coalesce(array_agg(t || ':' || r || ':' || p ORDER BY t || ':' || r || ':' || p), '{}')
   FROM unnest(ARRAY['meet_conversations', 'meet_conversation_members', 'meet_messages',
                     'meet_message_reactions']) t,
        unnest(ARRAY['anon', 'authenticated', 'service_role']) r,
        unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p
   WHERE has_table_privilege(r, 'public.' || t, p)),
  '{}'::text[], 'no client role, and not the service role, holds any privilege on a chat table');
SELECT is(
  (SELECT count(*)::int FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relrowsecurity AND c.relforcerowsecurity
     AND c.relname IN ('meet_conversations', 'meet_conversation_members', 'meet_messages',
                       'meet_message_reactions')), 4,
  'all four force row level security');
SELECT ok(
  (SELECT count(*) FROM pg_inherits WHERE inhparent = 'public.meet_messages'::regclass) >= 4,
  'the message partitions exist: this month and three ahead');
SELECT ok(
  (SELECT h.months_ahead FROM private.partition_health() h WHERE h.parent = 'public.meet_messages') >= 2,
  'and partition_health sees them, months ahead');
SELECT is(
  (SELECT coalesce(array_agg(c.relname || ':' || r ORDER BY c.relname || ':' || r), '{}')
   FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid,
        unnest(ARRAY['anon', 'authenticated', 'service_role']) r
   WHERE i.inhparent = 'public.meet_messages'::regclass
     AND has_table_privilege(r, c.oid, 'SELECT')),
  '{}'::text[], 'no partition is readable with any client key or the service key');
SELECT is(
  (SELECT count(*)::int FROM pg_index x
   WHERE x.indrelid = 'public.meet_messages'::regclass AND x.indisunique
     AND NOT EXISTS (SELECT 1 FROM unnest(x.indkey) k
                     JOIN pg_attribute a ON a.attrelid = x.indrelid AND a.attnum = k
                     WHERE a.attname = 'created_at')), 0,
  'every unique key on the partitioned messages carries the partition key');
SELECT is(
  (SELECT coalesce(array_agg(a.attname::text ORDER BY a.attname::text), '{}') FROM pg_attribute a
   WHERE a.attrelid = 'public.meet_messages'::regclass AND a.attnum > 0 AND NOT a.attisdropped
     AND a.attname ~ '(path|media|url|attachment|image|audio)'),
  '{}'::text[], 'no media in Meet chat (D4): no column could hold a file');
SELECT is(
  (SELECT coalesce(array_agg(p.proname::text ORDER BY p.proname::text), '{}') FROM pg_proc p
   JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.prosrc ~ 'meet_not_built'
     AND p.proname IN ('meet_conversations', 'meet_messages', 'meet_send_message',
                       'meet_mark_read', 'meet_react_to_message')),
  '{}'::text[], 'the five chat functions are built');

-- ---------------------------------------------------------------------------
-- A match opens a conversation.
-- ---------------------------------------------------------------------------
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.discovery' AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('a'));
SELECT count(*) FROM public.meet_daily_set();
SELECT pg_temp.act(pg_temp.uid('b'));
SELECT count(*) FROM public.meet_daily_set();
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT is(public.meet_swipe('key-78-swipe-a-b-000001', pg_temp.id('b'), 'like') ->> 'matched',
          'false', 'A likes B');
SELECT throws_ok($$SELECT * FROM public.meet_conversations()$$, 'P0001', 'ERR_FEATURE_UNAVAILABLE',
  'with meet.chat off, there is no chat');
RESET ROLE;
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.chat' AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('b'));
SET LOCAL ROLE authenticated;
CREATE TEMP TABLE swipe AS
SELECT public.meet_swipe('key-78-swipe-b-a-000001', pg_temp.id('a'), 'like') AS r;
RESET ROLE;
INSERT INTO ids SELECT 'ab', (r ->> 'conversation_id')::uuid FROM swipe;
INSERT INTO ids SELECT 'ab_match', (r ->> 'match_id')::uuid FROM swipe;
SELECT ok((SELECT (r ->> 'matched')::boolean AND r ->> 'conversation_id' IS NOT NULL FROM swipe),
  'the mutual like makes a match and its conversation_id is no longer null');
SELECT is((SELECT c.match_id FROM public.meet_conversations c WHERE c.id = pg_temp.id('ab')),
          pg_temp.id('ab_match'), 'the conversation belongs to that match');
SELECT is((SELECT array_agg(cm.user_id::text ORDER BY cm.user_id) FROM public.meet_conversation_members cm
           WHERE cm.conversation_id = pg_temp.id('ab')),
          ARRAY[pg_temp.uid('a'), pg_temp.uid('b')], 'with its two members, and nobody else');
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT is((SELECT m.conversation_id FROM public.meet_matches() m WHERE m.match_id = pg_temp.id('ab_match')),
          pg_temp.id('ab'), 'meet_matches() names the conversation');
SELECT results_eq(
  $$SELECT c.conversation_id, c.status, c.origin, c.unread, c.last_message IS NULL,
           c.match_expires_at IS NOT NULL, c.profile ->> 'first_name'
    FROM public.meet_conversations() c$$,
  $$VALUES (pg_temp.id('ab'), 'open'::text, 'match'::text, 0, true, true, 'Bayo'::text)$$,
  'A''s chat list: one open conversation, nothing in it yet, the match''s timer and B''s small card');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Sending, reading and reacting.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
CREATE TEMP TABLE sent AS
SELECT public.meet_send_message('key-78-send-a-000000001', pg_temp.id('ab'), '  Hi Bayo  ') AS r;
RESET ROLE;
INSERT INTO mids SELECT 'a1', (r ->> 'message_id')::bigint FROM sent;
SELECT is((SELECT r - 'message_id' FROM sent),
          '{"status": "sent", "reason": null, "restricted_until": null}'::jsonb,
          'a clean message is sent');
SELECT is((SELECT m.body FROM public.meet_messages m WHERE m.id = pg_temp.mid('a1')), 'Hi Bayo',
  'stored trimmed');
SELECT is((SELECT m.status || ':' || (m.engaged_at IS NOT NULL) FROM public.meet_matches m
           WHERE m.id = pg_temp.id('ab_match')), 'active:true',
  'the first delivered message engages the match and stops its timer (transition 3)');
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT is(public.meet_send_message('key-78-send-a-000000001', pg_temp.id('ab'), '  Hi Bayo  '),
          (SELECT r FROM sent), 'a replay returns the same answer and sends nothing more');
SELECT throws_ok(
  format($$SELECT public.meet_send_message('key-78-send-a-000000001', %L, 'Something else')$$,
         pg_temp.id('ab')),
  'P0001', 'ERR_IDEMPOTENCY_KEY_REUSED', 'and the key cannot carry another message');
INSERT INTO mids SELECT 'a2', (public.meet_send_message('key-78-send-a-000000002', pg_temp.id('ab'),
                                                          'How was your day?') ->> 'message_id')::bigint;
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.meet_messages m WHERE m.conversation_id = pg_temp.id('ab')),
          2, 'two messages in the conversation');
SELECT is((SELECT count(*)::int FROM public.notifications n
           WHERE n.user_id = pg_temp.uid('b')::uuid AND n.kind = 'meet_message'), 1,
  'B is told once: messages coalesce per conversation for ten minutes');
SELECT is((SELECT n.params FROM public.notifications n
           WHERE n.user_id = pg_temp.uid('b')::uuid AND n.kind = 'meet_message'),
          jsonb_build_object('conversation_id', pg_temp.id('ab'), 'coalesce', 'message:' || pg_temp.id('ab')),
          'by ids only: no name, no text');
SELECT ok((SELECT o.payload -> 'channels' ? 'push' FROM private.outbox o
           WHERE o.event_type = 'notification.created' AND o.aggregate_id = pg_temp.uid('b')
             AND o.payload ->> 'kind' = 'meet_message'),
  'outside quiet hours the message notification pushes');
SELECT is((SELECT array_agg(m.event || ' ' || (m.payload ->> 'message_id') ORDER BY (m.payload ->> 'message_id')::bigint)
           FROM realtime.messages m WHERE m.topic = 'meet:' || pg_temp.id('ab')),
          ARRAY['meet.message ' || pg_temp.mid('a1'), 'meet.message ' || pg_temp.mid('a2')],
  'each delivered message is broadcast on the conversation''s topic');
SELECT is((SELECT array_agg(DISTINCT k ORDER BY k) FROM realtime.messages m,
                LATERAL jsonb_object_keys(m.payload - 'id') k
           WHERE m.topic = 'meet:' || pg_temp.id('ab')),
          ARRAY['conversation_id', 'message_id'], 'and the broadcast carries ids only, never the text');

-- Seeing the other person's read marker is the `read_receipts` perk (20261206160000; tested
-- without it in 101): both hold VIP here, so what follows is the receipts themselves.
RESET ROLE;
INSERT INTO public.meet_subscriptions (user_id, entitlement, gives_access)
VALUES (pg_temp.uid('a')::uuid, 'vip', true), (pg_temp.uid('b')::uuid, 'vip', true);
SELECT pg_temp.act(pg_temp.uid('b'));
SET LOCAL ROLE authenticated;
SELECT is((SELECT c.unread FROM public.meet_conversations() c), 2, 'B has two unread');
SELECT is(public.meet_get_state() #>> '{unread,chats}', '1', 'and one chat on the badge');
SELECT results_eq(
  $$SELECT m.id, m.from_me, m.kind, m.body, m.removed, m.peer_last_read_id
    FROM public.meet_messages(pg_temp.id('ab')) m$$,
  $$VALUES (pg_temp.mid('a2'), false, 'text'::text, 'How was your day?'::text, false, pg_temp.mid('a2')),
           (pg_temp.mid('a1'), false, 'text'::text, 'Hi Bayo'::text, false, pg_temp.mid('a2'))$$,
  'B reads newest first; A has read up to their own last message, and shares receipts');
SELECT is((SELECT count(*)::int FROM public.meet_messages(pg_temp.id('ab'), pg_temp.mid('a2'), 10)), 1,
  'paged by the oldest id seen');
SELECT lives_ok(format($$SELECT public.meet_mark_read(%L, %s)$$, pg_temp.id('ab'), pg_temp.mid('a2')),
  'B marks the conversation read');
SELECT is((SELECT c.unread FROM public.meet_conversations() c), 0, 'nothing unread');
SELECT is(public.meet_get_state() #>> '{unread,chats}', '0', 'and the badge clears');
SELECT lives_ok(format($$SELECT public.meet_mark_read(%L, %s)$$, pg_temp.id('ab'), pg_temp.mid('a1')),
  'marking an older message read is accepted');
RESET ROLE;
SELECT is((SELECT cm.last_read_message_id FROM public.meet_conversation_members cm
           WHERE cm.conversation_id = pg_temp.id('ab') AND cm.profile_id = pg_temp.id('b')),
          pg_temp.mid('a2'), 'but the marker only ever moves forward');
SELECT is((SELECT count(*)::int FROM realtime.messages m
           WHERE m.topic = 'meet:' || pg_temp.id('ab') AND m.event = 'meet.read'), 1,
  'and only the forward move is broadcast');
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.meet_mark_read(%L, 9000000000000)$$, pg_temp.id('ab')),
  'A marks a made-up future id read');
RESET ROLE;
SELECT is((SELECT cm.last_read_message_id FROM public.meet_conversation_members cm
           WHERE cm.conversation_id = pg_temp.id('ab') AND cm.profile_id = pg_temp.id('a')),
          pg_temp.mid('a2'), 'which is clamped to the conversation''s last message');

UPDATE public.meet_profiles SET read_receipts = false WHERE id = pg_temp.id('a');
SELECT pg_temp.act(pg_temp.uid('b'));
SET LOCAL ROLE authenticated;
SELECT is((SELECT max(m.peer_last_read_id) FROM public.meet_messages(pg_temp.id('ab')) m), NULL,
  'with A''s read receipts off, B no longer sees how far A has read');
SELECT lives_ok(format($$SELECT public.meet_react_to_message('key-78-react-b-0000001', %L, %s, %L)$$,
                       pg_temp.id('ab'), pg_temp.mid('a1'), U&'\2764'),
  'B hearts A''s first message (the heart without its variation selector is the same heart)');
SELECT lives_ok(format($$SELECT public.meet_react_to_message('key-78-react-b-0000002', %L, %s, %L)$$,
                       pg_temp.id('ab'), pg_temp.mid('a1'), U&'\+01F525'),
  'and changes it to fire');
SELECT throws_ok(format($$SELECT public.meet_react_to_message('key-78-react-b-0000003', %L, %s, 'gift')$$,
                        pg_temp.id('ab'), pg_temp.mid('a1')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a reaction is one of six free emoji, never anything else');
RESET ROLE;
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT is((SELECT m.reactions FROM public.meet_messages(pg_temp.id('ab')) m WHERE m.id = pg_temp.mid('a1')),
          jsonb_build_array(jsonb_build_object('emoji', U&'\+01F525', 'from_me', false)),
          'A sees one reaction from B: a new one replaces the old');
RESET ROLE;
SELECT pg_temp.act(pg_temp.uid('b'));
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.meet_react_to_message('key-78-react-b-0000004', %L, %s, NULL)$$,
                       pg_temp.id('ab'), pg_temp.mid('a1')),
  'B takes the reaction back');
SELECT is((SELECT m.reactions FROM public.meet_messages(pg_temp.id('ab')) m WHERE m.id = pg_temp.mid('a1')),
          '[]'::jsonb, 'and it is gone');
-- Arguments: only text and lone emoji are a client's to send (D4: no media, ever, in M1-M3).
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-bad-b-000000001', %L, 'hi', 'system')$$, pg_temp.id('ab')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a client cannot send a system message');
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-bad-b-000000002', %L, '   ')$$, pg_temp.id('ab')),
  '22023', 'ERR_INVALID_ARGUMENT', 'nor an empty one');
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-bad-b-000000003', %L, %L)$$, pg_temp.id('ab'), repeat('a', 1001)),
  '22023', 'ERR_INVALID_ARGUMENT', 'nor one over 1,000 characters');
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-bad-b-000000004', %L, 'hello', 'emoji')$$, pg_temp.id('ab')),
  '22023', 'ERR_INVALID_ARGUMENT', 'and an emoji message holds no letters or digits');
SELECT is(public.meet_send_message('key-78-emoji-b-0000001', pg_temp.id('ab'), U&'\+01F602', 'emoji') ->> 'status',
          'sent', 'a lone emoji is sent');
RESET ROLE;

-- Somebody who is not in it: the same not-found every way in.
SELECT pg_temp.act(pg_temp.uid('c'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT * FROM public.meet_messages(%L)$$, pg_temp.id('ab')),
  'P0001', 'ERR_MEET_CONVERSATION_NOT_FOUND', 'C cannot read A and B''s conversation');
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-c-send-00000001', %L, 'hey')$$, pg_temp.id('ab')),
  'P0001', 'ERR_MEET_CONVERSATION_NOT_FOUND', 'nor write into it');
SELECT throws_ok(format($$SELECT public.meet_mark_read(%L, 1)$$, pg_temp.id('ab')),
  'P0001', 'ERR_MEET_CONVERSATION_NOT_FOUND', 'nor move its read marker');
SELECT throws_ok(format($$SELECT public.meet_react_to_message('key-78-c-react-0000001', %L, %s, %L)$$,
                        pg_temp.id('ab'), pg_temp.mid('a1'), U&'\+01F44D'),
  'P0001', 'ERR_MEET_CONVERSATION_NOT_FOUND', 'nor react in it');
SELECT is((SELECT count(*)::int FROM public.meet_conversations()), 0, 'and it is not in C''s list');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The contact filter in the send pipeline (§8.2, D24): a blocked message is not stored, the
-- strike survives, the third restricts, and a restriction refuses before anything is recorded.
-- ---------------------------------------------------------------------------
INSERT INTO ids VALUES ('hj', pg_temp.pair('h', 'j'));
SELECT is(pg_temp.send('h', 'hj', 'key-78-strike-h-000001', 'my number is 0803 123 4567'),
          '{"status": "blocked", "message_id": null, "reason": "contact", "restricted_until": null}'::jsonb,
          'a phone number is blocked, as fixtures/meet/blocked-message.json says');
SELECT is((SELECT count(*)::int FROM public.meet_messages m WHERE m.conversation_id = pg_temp.id('hj')), 0,
  'the blocked message is not stored');
SELECT is((SELECT count(*)::int FROM public.meet_safety_events e
           WHERE e.user_id = pg_temp.uid('h')::uuid AND e.kind = 'contact_blocked'), 1,
  'but the strike persists: the refusal was answered, not raised (S.2)');
SELECT is((SELECT m.status FROM public.meet_matches m
           WHERE m.profile_low = least(pg_temp.id('h'), pg_temp.id('j'))
             AND m.profile_high = greatest(pg_temp.id('h'), pg_temp.id('j'))), 'pending',
  'and a blocked message does not engage the match');
SELECT is((SELECT count(*)::int FROM public.notifications n WHERE n.user_id = pg_temp.uid('j')::uuid), 0,
  'and the other person hears nothing');
SELECT is(pg_temp.verdict(pg_temp.send('h', 'hj', 'key-78-strike-h-000002', 'I don''t use WhatsApp')),
          'sent platform', 'a platform named on its own is delivered with a tip and no strike');
SELECT is(pg_temp.verdict(pg_temp.send('h', 'hj', 'key-78-strike-h-000003', 'send me money first')),
          'blocked solicitation', 'asking for money is blocked as solicitation: the second strike');
SELECT ok((SELECT pg_temp.send('h', 'hj', 'key-78-strike-h-000004', 'my ig is @hauwa_x') ->> 'restricted_until')
            IS NOT NULL,
  'the third strike in a day says when the restriction ends');
SELECT is((SELECT array_agg(r.scope ORDER BY r.scope) FROM public.meet_restrictions r
           WHERE r.user_id = pg_temp.uid('h')::uuid AND r.lifted_at IS NULL),
          ARRAY['messages', 'new_conversations'], 'two rows, messages and new conversations, and they survived');
SELECT pg_temp.act(pg_temp.uid('h'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-strike-h-000005', %L, 'sorry')$$, pg_temp.id('hj')),
  'P0001', 'ERR_MEET_RESTRICTED', 'while restricted, even a clean message is refused');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.meet_safety_events e
           WHERE e.user_id = pg_temp.uid('h')::uuid AND e.kind IN ('contact_blocked', 'solicitation_blocked')), 3,
  'and the refusal raised before recording anything: still three strikes');
SELECT is((SELECT count(*)::int FROM public.meet_messages m WHERE m.conversation_id = pg_temp.id('hj')), 1,
  'only the delivered message is in the conversation');

-- A hold delivers; in chat it opens a case only for sexual and underage (§8.2). No seeded rule
-- holds on the message surface, so the test adds one, as an operator could.
INSERT INTO public.meet_text_rules (country_code, key, category, match_kind, match_terms, action, surfaces)
VALUES (NULL, 'test_78_hold', 'sexual', 'term', ARRAY['velvetfox'], 'hold', ARRAY['message']);
INSERT INTO ids VALUES ('pq', pg_temp.pair('p', 'q'));
SELECT is(pg_temp.verdict(pg_temp.send('j', 'hj', 'key-78-hold-j-0000001', 'velvetfox tonight?')),
          'sent null', 'a held message is delivered, and the sender is not told it was held');
INSERT INTO mids SELECT 'held', max(m.id) FROM public.meet_messages m WHERE m.conversation_id = pg_temp.id('hj');
SELECT ok((SELECT m.hold FROM public.meet_messages m WHERE m.id = pg_temp.mid('held')), 'it is marked held');
SELECT is((SELECT c.labels -> 0 ->> 'review' || ' ' || (c.labels -> 0 ->> 'category') || ' ' || c.author_id::text
           FROM public.moderation_cases c
           WHERE c.subject_kind = 'meet_message' AND c.subject_id = pg_temp.mid('held')::text),
          'hold sexual ' || pg_temp.uid('j'), 'and a case is opened for a moderator, priority by category');
SELECT is((SELECT c.labels -> 0 -> 'snapshot' ->> 'text' FROM public.moderation_cases c
           WHERE c.subject_kind = 'meet_message' AND c.subject_id = pg_temp.mid('held')::text),
          'velvetfox tonight?', 'the case keeps its own copy of the held text');

-- ---------------------------------------------------------------------------
-- Split digits, through the real pipeline: every sequence in
-- contracts/v1/fixtures/meet/contact_filter_cases.json (version 1), copied by id. F is sender
-- "a", G sender "b"; each sequence starts clean (no tail, no strikes, no counters), and the
-- clock moves by ageing the tail, as pgTAP 75 does. `send` answers `sent`/`blocked`; the
-- fixture says `allow`/`block`.
-- ---------------------------------------------------------------------------
INSERT INTO ids VALUES ('fg', pg_temp.pair('f', 'g'));
CREATE TEMP TABLE seq (id text, step integer, sender text, after_minutes integer, body text,
                       expect text, PRIMARY KEY (id, step));
INSERT INTO seq VALUES
  ('seq-001', 1, 'a', 0, '0803', 'allow null'),
  ('seq-001', 2, 'a', 1, '123', 'block contact'),
  ('seq-002', 1, 'a', 0, '080', 'allow null'),
  ('seq-002', 2, 'a', 1, '31', 'allow null'),
  ('seq-002', 3, 'a', 1, '234567', 'block contact'),
  ('seq-003', 1, 'a', 0, '0803', 'allow null'),
  ('seq-003', 2, 'a', 11, '123', 'allow null'),
  ('seq-003', 3, 'a', 1, '456', 'allow null'),
  ('seq-004', 1, 'a', 0, 'See you at 7:30', 'allow null'),
  ('seq-004', 2, 'a', 1, 'or 8?', 'allow null'),
  ('seq-004', 3, 'a', 1, 'I''m 25 btw', 'allow null'),
  ('seq-005', 1, 'a', 0, 'zero eight', 'allow null'),
  ('seq-005', 2, 'a', 1, 'zero three one', 'allow null'),
  ('seq-005', 3, 'a', 1, 'two three four five six seven', 'block contact'),
  ('seq-006', 1, 'a', 0, '0803', 'allow null'),
  ('seq-006', 2, 'b', 1, '12', 'allow null'),
  ('seq-006', 3, 'a', 1, '4567', 'block contact'),
  ('seq-007', 1, 'a', 0, '0803 is my area code lol', 'allow null'),
  ('seq-007', 2, 'a', 1, '1234', 'allow null'),
  ('seq-008', 1, 'a', 0, '0803', 'allow null'),
  ('seq-008', 2, 'a', 1, 'my number is 08031234567', 'block contact'),
  ('seq-008', 3, 'a', 1, '123', 'allow null'),
  ('seq-009', 1, 'a', 0, '0803', 'allow null'),
  ('seq-009', 2, 'a', 1, 'and 123', 'block contact'),
  ('seq-009', 3, 'a', 1, 'and 4567', 'allow null'),
  ('seq-010', 1, 'a', 0, '080', 'allow null'),
  ('seq-010', 2, 'a', 1, 'and 312', 'allow null'),
  ('seq-010', 3, 'a', 1, 'and 4567', 'block contact'),
  ('seq-011', 1, 'a', 0, U&'\20A620,000', 'allow null'),
  ('seq-011', 2, 'a', 1, 'or 15k', 'allow null'),
  ('seq-012', 1, 'a', 0, U&'\20A6080 312', 'allow null'),
  ('seq-012', 2, 'a', 1, 'and 34567', 'block contact'),
  ('seq-013', 1, 'a', 0, '080', 'allow null'),
  ('seq-013', 2, 'a', 1, '!!', 'allow null'),
  ('seq-013', 3, 'a', 1, '3123', 'block contact');
CREATE TEMP TABLE seq_got (id text, step integer, got text);
DO $$
DECLARE
  s      record;
  v_prev text;
  r      jsonb;
BEGIN
  FOR s IN SELECT * FROM seq ORDER BY id, step LOOP
    IF s.id IS DISTINCT FROM v_prev THEN
      v_prev := s.id;
      DELETE FROM private.meet_digit_tails t WHERE t.conversation_id = pg_temp.id('fg');
      DELETE FROM public.meet_safety_events e WHERE e.user_id IN (pg_temp.uid('f')::uuid, pg_temp.uid('g')::uuid);
      DELETE FROM public.meet_restrictions x WHERE x.user_id IN (pg_temp.uid('f')::uuid, pg_temp.uid('g')::uuid);
      DELETE FROM public.meet_daily_counters c WHERE c.user_id IN (pg_temp.uid('f')::uuid, pg_temp.uid('g')::uuid);
    END IF;
    UPDATE private.meet_digit_tails t
    SET updated_at = t.updated_at - make_interval(mins => s.after_minutes)
    WHERE t.conversation_id = pg_temp.id('fg');
    r := pg_temp.send(CASE s.sender WHEN 'a' THEN 'f' ELSE 'g' END, 'fg',
                      'key-78-' || s.id || '-step-' || s.step, s.body);
    INSERT INTO seq_got VALUES (s.id, s.step,
      CASE r ->> 'status' WHEN 'sent' THEN 'allow' ELSE 'block' END || ' '
      || coalesce(CASE WHEN r ->> 'status' = 'blocked' THEN r ->> 'reason' END, 'null'));
  END LOOP;
END $$;
SELECT is(g.got, s.expect, s.id || ' step ' || s.step || ' through meet_send_message')
FROM seq s JOIN seq_got g USING (id, step)
ORDER BY s.id, s.step;
SELECT is((SELECT count(*)::int FROM public.meet_messages m WHERE m.conversation_id = pg_temp.id('fg')),
          (SELECT count(*)::int FROM seq WHERE expect LIKE 'allow%'),
  'exactly the delivered steps were stored: no message that completed a number was kept');

-- ---------------------------------------------------------------------------
-- Quiet hours and mute (§2.8): a Meet message is never urgent.
-- ---------------------------------------------------------------------------
INSERT INTO public.notification_preferences (user_id, channel, category, enabled, quiet_start, quiet_end)
VALUES (pg_temp.uid('q')::uuid, 'push', 'transactional', true,
        ((now() AT TIME ZONE private.user_timezone(pg_temp.uid('q')::uuid))::time - interval '1 hour')::time,
        ((now() AT TIME ZONE private.user_timezone(pg_temp.uid('q')::uuid))::time + interval '1 hour')::time);
SELECT is(pg_temp.send('p', 'pq', 'key-78-quiet-p-000001', 'Good night') ->> 'status', 'sent',
  'P writes while Q is asleep');
SELECT is((SELECT count(*)::int FROM public.notifications n
           WHERE n.user_id = pg_temp.uid('q')::uuid AND n.kind = 'meet_message'), 1,
  'Q''s inbox has it');
SELECT is((SELECT o.payload -> 'channels' FROM private.outbox o
           WHERE o.event_type = 'notification.created' AND o.aggregate_id = pg_temp.uid('q')
             AND o.payload ->> 'kind' = 'meet_message'),
          '[]'::jsonb, 'but nothing is pushed inside Q''s quiet hours');
UPDATE public.meet_conversation_members SET muted = true
WHERE conversation_id = pg_temp.id('pq') AND profile_id = pg_temp.id('p');
SELECT is(pg_temp.send('q', 'pq', 'key-78-quiet-q-000001', 'Sleep well') ->> 'status', 'sent',
  'Q answers');
SELECT is((SELECT count(*)::int FROM public.notifications n
           WHERE n.user_id = pg_temp.uid('p')::uuid AND n.kind = 'meet_message'), 0,
  'and P, who muted the conversation, is not notified');

-- ---------------------------------------------------------------------------
-- Rate and the new-conversation allowance: refused before anything is recorded.
-- ---------------------------------------------------------------------------
INSERT INTO ids VALUES ('rt', pg_temp.pair('r', 't'));
UPDATE public.remote_config SET value = '2' WHERE key = 'meet.limits.messages_per_minute' AND country_code IS NULL;
SELECT is(pg_temp.send('r', 'rt', 'key-78-rate-r-0000001', 'one') ->> 'status', 'sent', 'one');
SELECT is(pg_temp.send('r', 'rt', 'key-78-rate-r-0000002', 'two') ->> 'status', 'sent', 'two');
SELECT pg_temp.act(pg_temp.uid('r'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-rate-r-0000003', %L, 'three')$$, pg_temp.id('rt')),
  'P0001', 'ERR_MEET_RATE_LIMITED', 'the third in a minute is over meet.limits.messages_per_minute');
RESET ROLE;
UPDATE public.remote_config SET value = '20' WHERE key = 'meet.limits.messages_per_minute' AND country_code IS NULL;
INSERT INTO ids VALUES ('uv', pg_temp.pair('u', 'v'));
UPDATE public.remote_config SET value = '0' WHERE key = 'meet.limits.new_conversations_per_day' AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('u'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-newc-u-0000001', %L, 'Hello Vera')$$, pg_temp.id('uv')),
  'P0001', 'ERR_MEET_DAILY_LIMIT', 'a first message is a new conversation, and today''s are used up');
RESET ROLE;
SELECT is(pg_temp.send('r', 'rt', 'key-78-newc-r-0000001', 'still here') ->> 'status', 'sent',
  'an existing conversation is not a new one');
UPDATE public.remote_config SET value = '20' WHERE key = 'meet.limits.new_conversations_per_day' AND country_code IS NULL;

-- ---------------------------------------------------------------------------
-- Closed conversations refuse: expiry, a block, an unmatch.
-- ---------------------------------------------------------------------------
INSERT INTO ids VALUES ('ae', pg_temp.pair('a', 'e'));
UPDATE public.meet_matches SET expires_at = now() - interval '1 minute', matched_at = now() - interval '25 hours'
WHERE profile_low = least(pg_temp.id('a'), pg_temp.id('e')) AND profile_high = greatest(pg_temp.id('a'), pg_temp.id('e'));
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-late-a-0000001', %L, 'Hello?')$$, pg_temp.id('ae')),
  'P0001', 'ERR_MEET_CONVERSATION_CLOSED', 'a match that ran out refuses before the sweep reaches it');
SELECT is((SELECT count(*)::int FROM public.meet_conversations() c WHERE c.conversation_id = pg_temp.id('ae')), 0,
  'and is not in the chat list');
RESET ROLE;
SELECT ok(private.meet_expire_matches() >= 1, 'the sweep expires it');
SELECT is((SELECT c.status || ' ' || c.closed_reason || ' ' || (c.purge_after > now())
           FROM public.meet_conversations c WHERE c.id = pg_temp.id('ae')),
          'closed expired true', 'and closes its conversation, to be purged later');
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-late-a-0000002', %L, 'Hello?')$$, pg_temp.id('ae')),
  'P0001', 'ERR_MEET_CONVERSATION_CLOSED', 'after the sweep it still refuses (expired_or_closed)');
RESET ROLE;

INSERT INTO ids VALUES ('ad', pg_temp.pair('a', 'd'));
SELECT is(pg_temp.send('a', 'ad', 'key-78-block-a-000001', 'Hi Dele') ->> 'status', 'sent', 'A writes to D');
SELECT pg_temp.act(pg_temp.uid('d'));
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.meet_block('key-78-block-d-000001', %L)$$, pg_temp.id('a')),
  'D blocks A');
RESET ROLE;
SELECT is((SELECT c.status || ' ' || c.closed_reason FROM public.meet_conversations c WHERE c.id = pg_temp.id('ad')),
          'closed blocked', 'the block closes the conversation (transition 6)');
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-block-a-000002', %L, 'Hello?')$$, pg_temp.id('ad')),
  'P0001', 'ERR_MEET_CONVERSATION_CLOSED', 'A cannot write into it, and is not told why');
SELECT throws_ok(format($$SELECT * FROM public.meet_messages(%L)$$, pg_temp.id('ad')),
  'P0001', 'ERR_MEET_CONVERSATION_NOT_FOUND', 'nor read it: D is hidden from A');
RESET ROLE;
SELECT pg_temp.act(pg_temp.uid('d'));
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.meet_unblock('key-78-block-d-000002', %L)$$, pg_temp.id('a')),
  'D unblocks A');
RESET ROLE;
SELECT is((SELECT c.status FROM public.meet_conversations c WHERE c.id = pg_temp.id('ad')), 'closed',
  'and nothing comes back: the conversation stays closed');

INSERT INTO ids SELECT 'rt_match', c.match_id FROM public.meet_conversations c WHERE c.id = pg_temp.id('rt');
SELECT pg_temp.act(pg_temp.uid('t'));
SET LOCAL ROLE authenticated;
SELECT lives_ok(format($$SELECT public.meet_unmatch('key-78-unmatch-t-00001', %L)$$, pg_temp.id('rt_match')),
  'T unmatches R');
RESET ROLE;
SELECT is((SELECT c.status || ' ' || c.closed_reason FROM public.meet_conversations c WHERE c.id = pg_temp.id('rt')),
          'closed unmatched', 'the unmatch closes the conversation');
SELECT pg_temp.act(pg_temp.uid('r'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-unmatch-r-00001', %L, 'Why?')$$, pg_temp.id('rt')),
  'P0001', 'ERR_MEET_CONVERSATION_CLOSED', 'and refuses');
RESET ROLE;
SELECT ok((SELECT count(*) FROM realtime.messages m
           WHERE m.topic IN ('meet:' || pg_temp.id('ad'), 'meet:' || pg_temp.id('rt'), 'meet:' || pg_temp.id('ae'))
             AND m.event = 'meet.closed' AND (m.payload - 'id') = '{}'::jsonb) = 3,
  'each closing is broadcast as an empty meet.closed: no reason reaches the other member');

-- ---------------------------------------------------------------------------
-- Realtime: who may join `meet:{id}`, and every topic that existed before still answering as it
-- did (§2.6; 20260918120600).
-- ---------------------------------------------------------------------------
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT ok((SELECT private.may_join_topic('meet:' || pg_temp.id('ab'))), 'A joins the conversation''s topic');
SELECT ok(NOT (SELECT private.may_join_topic('meet:' || pg_temp.id('ad'))), 'but not a closed one''s');
SELECT ok(NOT (SELECT private.may_join_topic('meet:' || pg_temp.id('fg'))), 'nor somebody else''s');
SELECT ok(NOT (SELECT private.may_join_topic('meet:' || pg_temp.id('ab') || ':x')),
  'a suffix rides on nothing');
SELECT ok(NOT (SELECT private.may_join_topic('meet:not-a-uuid')), 'a malformed topic is refused, not raised');
RESET ROLE;
SELECT pg_temp.act(pg_temp.uid('b'));
SET LOCAL ROLE authenticated;
SELECT ok((SELECT private.may_join_topic('meet:' || pg_temp.id('ab'))), 'B joins it too');
RESET ROLE;
SELECT pg_temp.act(pg_temp.uid('c'));
SET LOCAL ROLE authenticated;
SELECT ok(NOT (SELECT private.may_join_topic('meet:' || pg_temp.id('ab'))), 'C does not');
RESET ROLE;
UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.chat' AND country_code IS NULL;
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT ok(NOT (SELECT private.may_join_topic('meet:' || pg_temp.id('ab'))),
  'with meet.chat off, the kill switch reaches the channel');
RESET ROLE;
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.chat' AND country_code IS NULL;
-- Through the policy itself, where the stack has realtime.messages.
SELECT pg_temp.act(pg_temp.uid('c'));
SELECT set_config('realtime.topic', 'meet:' || pg_temp.id('ab'), true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM realtime.messages), 0,
  'the realtime policy shows C nothing on A and B''s topic');
RESET ROLE;
SELECT pg_temp.act(pg_temp.uid('b'));
SET LOCAL ROLE authenticated;
SELECT ok((SELECT count(*) FROM realtime.messages) > 0, 'and shows B what was broadcast there');
RESET ROLE;
SELECT set_config('realtime.topic', '', true);

-- The five branches of 20260918120600, re-proved here (pgTAP 17 proves them too).
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'b78a1111-1111-4111-8111-787878787878';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id IN ('b78a2222-2222-4222-8222-787878787878', 'b78a3333-3333-4333-8333-787878787878');
INSERT INTO public.provider_profiles (user_id) VALUES
  ('b78a2222-2222-4222-8222-787878787878'), ('b78a3333-3333-4333-8333-787878787878');
SELECT pg_temp.act('b78a1111-1111-4111-8111-787878787878');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('req', public.create_request(
  'key-78-errand-req-000001', 'personal_assistance', 'Queue at the bank for me',
  'GTBank Admiralty', 'standard', false, NULL, NULL, 6.4459, 3.4750));
SELECT public.publish_request(pg_temp.id('req'), 'key-78-errand-pub-000001');
RESET ROLE;
SELECT pg_temp.act('b78a2222-2222-4222-8222-787878787878');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('offer', public.create_offer('key-78-errand-offer-0001', pg_temp.id('req'), 500000, NULL));
RESET ROLE;
SELECT pg_temp.act('b78a3333-3333-4333-8333-787878787878');
SET LOCAL ROLE authenticated;
SELECT public.create_offer('key-78-errand-offer-0002', pg_temp.id('req'), 600000, NULL);
RESET ROLE;
SELECT pg_temp.act('b78a1111-1111-4111-8111-787878787878');
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-78-errand-accept-01', pg_temp.id('offer'));
RESET ROLE;
SELECT private.mark_paid_held(pg_temp.id('req'));
SELECT pg_temp.act('b78a1111-1111-4111-8111-787878787878');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT private.may_join_topic('user:b78a1111-1111-4111-8111-787878787878')), 'user: their own channel');
SELECT ok(NOT (SELECT private.may_join_topic('user:b78a2222-2222-4222-8222-787878787878')), 'user: not another''s');
SELECT ok((SELECT private.may_join_topic('request:' || pg_temp.id('req') || ':customer')),
  'request customer: the customer joins');
SELECT ok((SELECT private.may_join_topic('job:' || pg_temp.id('req'))), 'job: a participant joins');
SELECT ok(NOT (SELECT private.may_join_topic('ops:sos')), 'ops:sos: not a customer');
RESET ROLE;
SELECT pg_temp.act('b78a2222-2222-4222-8222-787878787878');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT private.may_join_topic('request:' || pg_temp.id('req') || ':provider:b78a2222-2222-4222-8222-787878787878')),
  'request provider: the provider joins their own thread');
SELECT ok(NOT (SELECT private.may_join_topic('request:' || pg_temp.id('req') || ':customer')),
  'request customer: a provider does not');
RESET ROLE;
SELECT pg_temp.act('b78a3333-3333-4333-8333-787878787878');
SET LOCAL ROLE authenticated;
SELECT ok(NOT (SELECT private.may_join_topic('request:' || pg_temp.id('req') || ':provider:b78a2222-2222-4222-8222-787878787878')),
  'request provider: a rival does not join another provider''s thread');
SELECT ok(NOT (SELECT private.may_join_topic('job:' || pg_temp.id('req'))), 'job: nor the job');
RESET ROLE;
SELECT pg_temp.act('b78a4444-4444-4444-8444-787878787878', 'aal2');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT private.may_join_topic('ops:sos')), 'ops:sos: a super admin joins');
SELECT ok(NOT (SELECT private.may_join_topic('meet:' || pg_temp.id('ab'))),
  'and a super admin is no member of anybody''s Meet conversation');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Reports and moderation (§8.3): `meet_message` is its own subject kind.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act(pg_temp.uid('c'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_report('key-78-report-c-000001', 'meet_message', %L, 'harassment', NULL, false)$$,
                        pg_temp.mid('a2')::text),
  'P0001', 'ERR_MEET_PROFILE_NOT_FOUND', 'only a member can report a message: to anybody else it does not exist');
RESET ROLE;
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_report('key-78-report-a-000001', 'meet_message', %L, 'harassment', NULL, false)$$,
                        pg_temp.mid('a2')::text),
  '22023', 'ERR_INVALID_ARGUMENT', 'and not one''s own');
RESET ROLE;
SELECT pg_temp.act(pg_temp.uid('b'));
SET LOCAL ROLE authenticated;
INSERT INTO ids SELECT 'report', (public.meet_report('key-78-report-b-000001', 'meet_message',
  pg_temp.mid('a2')::text, 'harassment', NULL, false) ->> 'report_id')::uuid;
RESET ROLE;
SELECT is((SELECT ev.snapshot ->> 'kind' || ' ' || (ev.snapshot ->> 'body') || ' '
                  || jsonb_array_length(ev.snapshot -> 'context') || ' '
                  || (ev.snapshot -> 'context' -> 0 ->> 'from')
           FROM public.meet_report_evidence ev WHERE ev.report_id = pg_temp.id('report')),
          'message How was your day? 1 subject',
          'B reports A''s message: the evidence holds it and what came before it');
SELECT is((SELECT r.subject_profile_id FROM public.meet_reports r WHERE r.id = pg_temp.id('report')),
          pg_temp.id('a'), 'the subject is the message''s author');
SELECT is((SELECT c.status::text || ' ' || c.author_id::text FROM public.moderation_cases c
           JOIN public.meet_reports r ON r.case_id = c.id WHERE r.id = pg_temp.id('report')),
          'open ' || pg_temp.uid('a'), 'and a meet_message case is open for a moderator');
SELECT is(private.meet_case_content('meet_message', pg_temp.mid('a2')::text) ->> 'text', 'How was your day?',
  'the queue shows the moderator the message');
SELECT is(private.meet_case_content('meet_message', 'not-a-number'), NULL,
  'and a subject id that is not a message id is nothing, not an error');
INSERT INTO ids SELECT 'report_case', r.case_id FROM public.meet_reports r WHERE r.id = pg_temp.id('report');
INSERT INTO ids SELECT 'held_case', c.id FROM public.moderation_cases c
WHERE c.subject_kind = 'meet_message' AND c.subject_id = pg_temp.mid('held')::text;
SELECT pg_temp.act('b78a5555-5555-4555-8555-787878787878', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is((SELECT q.content ->> 'text' FROM public.admin_meet_moderation_queue('meet_message') q
           WHERE q.subject_id = pg_temp.mid('a2')::text), 'How was your day?',
  'a meet moderator in Nigeria sees the case in the queue');
SELECT is(public.admin_meet_decide_case('key-78-decide-o-000001',
            pg_temp.id('report_case'), true, NULL) ->> 'status',
          'upheld', 'and upholds it');
RESET ROLE;
SELECT ok((SELECT m.removed_at IS NOT NULL AND m.body = 'How was your day?' FROM public.meet_messages m
           WHERE m.id = pg_temp.mid('a2')),
  'the message is taken down; the body stays, unserved, for the evidence purge');
SELECT pg_temp.act(pg_temp.uid('b'));
SET LOCAL ROLE authenticated;
SELECT is((SELECT m.removed::text || ' ' || coalesce(m.body, 'null') FROM public.meet_messages(pg_temp.id('ab')) m
           WHERE m.id = pg_temp.mid('a2')), 'true null', 'B sees a removed message and no text');
RESET ROLE;
SELECT pg_temp.act('b78a5555-5555-4555-8555-787878787878', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_decide_case('key-78-decide-o-000002',
            pg_temp.id('held_case'), false, NULL) ->> 'status',
          'overturned', 'the held message''s case is overturned');
RESET ROLE;
SELECT ok(NOT (SELECT m.hold FROM public.meet_messages m WHERE m.id = pg_temp.mid('held')),
  'which lifts its hold');
SELECT is((SELECT count(*)::int FROM public.notifications n
           WHERE n.user_id = pg_temp.uid('j')::uuid AND n.kind = 'meet_account'), 0,
  'and its author is never told a message of theirs was held');

-- ---------------------------------------------------------------------------
-- A hold on the sender, not only on the recipient: reachability is checked both ways (OD-49).
-- ---------------------------------------------------------------------------
INSERT INTO ids VALUES ('ce', pg_temp.pair('c', 'e'));
INSERT INTO mids SELECT 'e1', (pg_temp.send('e', 'ce', 'key-78-held-e-0000001', 'Hi Chidi') ->> 'message_id')::bigint;
UPDATE public.meet_profiles SET hold_reason = 'underage_report', hold_at = now() WHERE id = pg_temp.id('c');
SELECT throws_ok(format($$SELECT pg_temp.send('c', 'ce', 'key-78-held-c-0000001', 'Hi Ese')$$),
  'P0001', 'ERR_MEET_CONVERSATION_CLOSED', 'a sender on a discovery hold cannot write to a match');
SELECT is((SELECT count(*)::int FROM public.notifications n
           WHERE n.user_id = pg_temp.uid('e')::uuid AND n.kind = 'meet_message'
             AND n.params ->> 'conversation_id' = pg_temp.id('ce')::text), 0,
  'so the match is never pushed a message from a conversation they cannot open');
SELECT pg_temp.act(pg_temp.uid('c'));
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.meet_react_to_message('key-78-held-c-0000002', %L, %s, %L)$$,
                        pg_temp.id('ce'), pg_temp.mid('e1'), U&'\+01F44D'),
  'P0001', 'ERR_MEET_CONVERSATION_CLOSED', 'nor react');
SELECT ok(NOT (SELECT private.may_join_topic('meet:' || pg_temp.id('ce'))), 'nor join the topic');
RESET ROLE;
SELECT pg_temp.act(pg_temp.uid('e'));
SET LOCAL ROLE authenticated;
SELECT ok(NOT (SELECT private.may_join_topic('meet:' || pg_temp.id('ce'))),
  'and the other member is off the topic too');
SELECT throws_ok(format($$SELECT public.meet_mark_read(%L, %s)$$, pg_temp.id('ce'), pg_temp.mid('e1')),
  'P0001', 'ERR_MEET_CONVERSATION_NOT_FOUND', 'mark_read answers as meet_messages does for a hidden member');
RESET ROLE;
UPDATE public.meet_profiles SET hold_reason = NULL, hold_at = NULL WHERE id = pg_temp.id('c');
SELECT is(pg_temp.send('c', 'ce', 'key-78-held-c-0000003', 'Hi Ese') ->> 'status', 'sent',
  'once the hold comes off, the conversation works again');

-- ---------------------------------------------------------------------------
-- Retention and a rematch.
-- ---------------------------------------------------------------------------
UPDATE public.meet_conversations SET purge_after = now() - interval '1 second' WHERE id = pg_temp.id('ad');
SELECT ok((private.meet_daily_maintenance() ->> 'messages')::int >= 1, 'the daily job purges a closed conversation''s messages');
SELECT is((SELECT count(*)::int FROM public.meet_messages m WHERE m.conversation_id = pg_temp.id('ad')), 0,
  'none are left');
SELECT is((SELECT c.purge_after FROM public.meet_conversations c WHERE c.id = pg_temp.id('ad')), NULL,
  'and the conversation is marked purged');
SELECT is((SELECT count(*)::int FROM public.meet_messages m WHERE m.conversation_id = pg_temp.id('ab')), 3,
  'an open conversation is untouched');
SELECT is(pg_temp.pair('a', 'e'), pg_temp.id('ae'), 'a new match between A and E reopens their conversation');
SELECT is((SELECT c.status || ' ' || coalesce(c.closed_reason, 'none') FROM public.meet_conversations c WHERE c.id = pg_temp.id('ae')),
          'open none', 'open again, with no reason left on it');


-- Deleting a Meet profile closes its conversations as `erased` for both members; it does not take
-- them with it. The member left behind can still read and report what they were sent until the
-- purge (M1-PR8 adds the export and the evidence rules).
INSERT INTO public.meet_message_reactions (conversation_id, message_id, message_created_at, profile_id, emoji)
SELECT m.conversation_id, m.id, m.created_at, pg_temp.id('a'), U&'\+01F44D'
FROM public.meet_messages m WHERE m.conversation_id = pg_temp.id('ab') AND m.removed_at IS NULL
ORDER BY m.id DESC LIMIT 1;
INSERT INTO mids SELECT 'b1', (pg_temp.send('b', 'ab', 'key-78-erase-b-0000001', 'You will be sorry') ->> 'message_id')::bigint;
SELECT lives_ok(format($$SELECT private.meet_erase_profile(%L)$$, pg_temp.uid('b')),
  'B deletes their Meet profile');
SELECT is((SELECT c.status || ' ' || c.closed_reason FROM public.meet_conversations c WHERE c.id = pg_temp.id('ab')),
          'closed erased', 'the conversation is closed as erased, not deleted');
SELECT ok((SELECT count(*) FROM realtime.messages m
           WHERE m.topic = 'meet:' || pg_temp.id('ab') AND m.event = 'meet.closed') = 1,
  'and A is told on the channel');
SELECT pg_temp.act(pg_temp.uid('a'));
SET LOCAL ROLE authenticated;
SELECT is((SELECT m.body FROM public.meet_messages(pg_temp.id('ab')) m WHERE m.id = pg_temp.mid('b1')),
          'You will be sorry', 'A can still read what B sent');
SELECT lives_ok(format($$SELECT public.meet_mark_read(%L, %s)$$, pg_temp.id('ab'), pg_temp.mid('b1')),
  'and mark it read');
SELECT throws_ok(format($$SELECT public.meet_send_message('key-78-erase-a-0000001', %L, 'Hello?')$$, pg_temp.id('ab')),
  'P0001', 'ERR_MEET_CONVERSATION_CLOSED', 'but not write into it');
INSERT INTO ids SELECT 'erased_report', (public.meet_report('key-78-erase-a-0000002', 'meet_message',
  pg_temp.mid('b1')::text, 'threat_or_violence', NULL, false) ->> 'report_id')::uuid;
RESET ROLE;
SELECT is((SELECT r.subject_user_id::text || ' ' || r.subject_profile_id::text FROM public.meet_reports r
           WHERE r.id = pg_temp.id('erased_report')),
          'b7822222-2222-4222-8222-787878787878 ' || pg_temp.id('b'),
  'and report it: the subject is B''s account, though B''s profile is gone');
UPDATE public.meet_conversations SET purge_after = now() - interval '1 second' WHERE id = pg_temp.id('ab');
SELECT ok((private.meet_daily_maintenance() ->> 'messages')::int >= 1, 'the purge comes later');
SELECT is((SELECT count(*)::int FROM public.meet_conversations c WHERE c.id = pg_temp.id('ab'))
          + (SELECT count(*)::int FROM public.meet_conversation_members cm WHERE cm.conversation_id = pg_temp.id('ab'))
          + (SELECT count(*)::int FROM public.meet_messages m WHERE m.conversation_id = pg_temp.id('ab'))
          + (SELECT count(*)::int FROM public.meet_message_reactions r WHERE r.conversation_id = pg_temp.id('ab')), 0,
  'and then the conversation goes, members, messages and reactions with it');
SELECT is(private.meet_case_content('meet_message', pg_temp.mid('b1')::text) ->> 'text', 'You will be sorry',
  'the reported message''s case still shows its text, from the report''s evidence');
DELETE FROM public.meet_messages m WHERE m.id = pg_temp.mid('held');
SELECT is(private.meet_case_content('meet_message', pg_temp.mid('held')::text)
            ->> 'text' || ' ' || (private.meet_case_content('meet_message', pg_temp.mid('held')::text) ->> 'purged'),
          'velvetfox tonight? true', 'and a held message''s case answers from its own copy once the message is gone');

SELECT * FROM finish();
ROLLBACK;
