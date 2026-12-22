-- Somebody who writes "I am 16" in Meet waits for a person (20261222150300).
--
-- What has to hold, for a bio and for an answer: the case stays open and at the top of the queue
-- whatever its author does, starting again included; the queue shows the words it was opened for;
-- its author is on hold until a person has decided, and the decision ends the hold; and everything
-- else about held words is as it was, a phone number taken out of a bio first of all.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(52);

INSERT INTO auth.users (id, phone) VALUES
  ('c1731111-1111-4111-8111-173173173173', '2348000017301'),   -- T: says 16 in the bio
  ('c1732222-2222-4222-8222-173173173173', '2348000017302'),   -- U: asks for money in the bio
  ('c1733333-3333-4333-8333-173173173173', '2348000017303'),   -- V: says 15 in an answer
  ('c1734444-4444-4444-8444-173173173173', '2348000017304'),   -- M: meet moderator
  ('c1735555-5555-4555-8555-173173173173', '2348000017305'),   -- W: says 17 in the bio, starts again
  ('c1736666-6666-4666-8666-173173173173', '2348000017306');   -- X: shares a phone with V
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'c173%-173173173173';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('c1734444-4444-4444-8444-173173173173', ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG']::char(2)[]);
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'c173%-173173173173';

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

-- An eligible member with an active, discoverable profile and one approved photo.
CREATE FUNCTION pg_temp.member(p_user uuid, p_name text)
RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', '1995-02-02', 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash, area_point,
                                    area_set_at)
  VALUES (p_user, 'NG', p_name, v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day')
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

CREATE FUNCTION pg_temp.save_bio(p_key text, p_bio text)
RETURNS void
LANGUAGE sql AS $fn$
  SELECT public.meet_save_profile(p_key, NULL, p_bio, NULL, NULL, NULL, NULL, NULL);
  SELECT NULL::void;
$fn$;

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
CREATE TEMP TABLE results (name text PRIMARY KEY, r jsonb);
GRANT ALL ON ids, results TO authenticated;
INSERT INTO ids VALUES
  ('t', pg_temp.member('c1731111-1111-4111-8111-173173173173', 'Tolu')),
  ('u', pg_temp.member('c1732222-2222-4222-8222-173173173173', 'Uche')),
  ('v', pg_temp.member('c1733333-3333-4333-8333-173173173173', 'Vera')),
  ('w', pg_temp.member('c1735555-5555-4555-8555-173173173173', 'Wale'));

-- The state of somebody's newest case about their words.
CREATE FUNCTION pg_temp.newest(p_kind text, p_subject uuid)
RETURNS text
LANGUAGE sql AS $fn$
  SELECT c.status::text || ', ' || private.meet_case_priority(c.subject_kind, c.labels)::text
         || CASE WHEN c.reviewer_id IS NULL THEN ', nobody' ELSE ', a person' END
  FROM public.moderation_cases c
  WHERE c.subject_kind = p_kind AND c.subject_id = p_subject::text
  ORDER BY c.created_at DESC, c.status LIMIT 1;
$fn$;

-- Whether somebody is on hold, and whether Uche, who knows them, can still reach them.
CREATE FUNCTION pg_temp.standing(p_name text)
RETURNS text
LANGUAGE sql AS $fn$
  SELECT coalesce(mp.hold_reason, 'no hold')
         || CASE WHEN private.meet_reachable((SELECT id FROM ids WHERE name = 'u'), mp.id, false)
                 THEN ', reached' ELSE ', out of reach' END
  FROM public.meet_profiles mp
  WHERE mp.user_id = CASE p_name WHEN 't' THEN 'c1731111-1111-4111-8111-173173173173'
                                 WHEN 'v' THEN 'c1733333-3333-4333-8333-173173173173'
                                 ELSE 'c1735555-5555-4555-8555-173173173173' END::uuid;
$fn$;
CREATE FUNCTION pg_temp.decide(p_key text, p_kind text, p_subject uuid, p_uphold boolean)
RETURNS text
LANGUAGE sql AS $fn$
  SELECT public.admin_meet_decide_case(p_key, q.case_id, p_uphold, NULL) ->> 'status'
  FROM public.admin_meet_moderation_queue(p_kind) q WHERE q.subject_id = p_subject::text;
$fn$;
SELECT is(pg_temp.standing('t') || '; ' || pg_temp.standing('v'), 'no hold, reached; no hold, reached',
  'before they write it, Tolu and Vera can be reached');

-- ---------------------------------------------------------------------------
-- The bio
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1731111-1111-4111-8111-173173173173');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT pg_temp.save_bio('key-173-t-bio-00001', 'I am 16 years old and love music')$$,
  'Tolu writes an age under 18 in the bio');
RESET ROLE;
SELECT is(pg_temp.newest('meet_profile', (SELECT id FROM ids WHERE name = 't')), 'open, 1, nobody',
  'a case about a child opens');
SELECT is((SELECT text_moderation FROM public.meet_profiles WHERE id = (SELECT id FROM ids WHERE name = 't')),
  'held', 'and the profile is held');
SELECT is(pg_temp.standing('t'), 'underage_report, out of reach', 'nobody writes to Tolu meanwhile');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.create_meetup('key-173-t-host-00001', 'Chess in the park', 'Bring a board.',
    'social', 'Freedom Park, Lagos', 6.44, 3.39, now() + interval '2 days', now() + interval '2 days 2 hours', 10)$$,
  'P0001', 'ERR_MEET_UNAVAILABLE', 'nor does Tolu host a meet-up');
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT pg_temp.save_bio('key-173-t-bio-00002', 'I love music and long walks')$$,
  'Tolu then writes something harmless');
RESET ROLE;
SELECT is(pg_temp.newest('meet_profile', (SELECT id FROM ids WHERE name = 't')), 'open, 1, nobody',
  'the case waits for a person all the same');
SELECT is((SELECT bio || ' / ' || text_moderation FROM public.meet_profiles
           WHERE id = (SELECT id FROM ids WHERE name = 't')),
  'I love music and long walks / held', 'the new words are saved, and the profile stays hidden');
SELECT isnt((SELECT status FROM public.meet_profiles WHERE id = (SELECT id FROM ids WHERE name = 't')),
  'active', 'so nobody meets Tolu until then');

SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT pg_temp.save_bio('key-173-t-bio-00003', 'Music, walks and my dog')$$,
  'and another edit');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.moderation_cases c
           WHERE c.subject_kind = 'meet_profile'
             AND c.subject_id = (SELECT id FROM ids WHERE name = 't')::text), 1,
  'changes nothing about the one case');
SELECT is(pg_temp.standing('t'), 'underage_report, out of reach', 'and ends no hold');

SELECT pg_temp.act('c1734444-4444-4444-8444-173173173173', 'aal2');
SET LOCAL ROLE authenticated;
INSERT INTO results SELECT 'queue', to_jsonb(q) FROM public.admin_meet_moderation_queue('meet_profile') q
WHERE q.subject_id = (SELECT id FROM ids WHERE name = 't')::text;
RESET ROLE;
SELECT is((SELECT r -> 'content' ->> 'bio' FROM results WHERE name = 'queue'),
  'I am 16 years old and love music', 'the moderator reads the words the case is about');
SELECT is((SELECT (r ->> 'priority')::int FROM results WHERE name = 'queue'), 1, 'at the top of the queue');
SELECT ok((SELECT r -> 'context' -> 'profile_now' IS NOT NULL FROM results WHERE name = 'queue'),
  'beside the profile as it is now');

SET LOCAL ROLE authenticated;
SELECT is(public.admin_meet_decide_case('key-173-m-decide-001',
    (SELECT (r ->> 'case_id')::uuid FROM results WHERE name = 'queue'), false, NULL) ->> 'status',
  'overturned', 'the moderator finds an adult and says so');
RESET ROLE;
SELECT is((SELECT bio || ' / ' || text_moderation || ' / ' || status FROM public.meet_profiles
           WHERE id = (SELECT id FROM ids WHERE name = 't')),
  'Music, walks and my dog / clean / active', 'the profile is shown again, with the words of today');
SELECT is(pg_temp.standing('t'), 'no hold, reached', 'and the hold is over');

-- Again, and this time the words are gone before the moderator has them removed.
UPDATE public.meet_profiles SET bio = 'I am 17 years old now' WHERE id = (SELECT id FROM ids WHERE name = 't');
UPDATE public.meet_profiles SET bio = NULL WHERE id = (SELECT id FROM ids WHERE name = 't');
SELECT is(pg_temp.standing('t'), 'underage_report, out of reach', 'said again, held again, also with an empty bio');
SELECT pg_temp.act('c1734444-4444-4444-8444-173173173173', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.decide('key-173-m-decide-002', 'meet_profile', (SELECT id FROM ids WHERE name = 't'), true),
  'upheld', 'the moderator has the words removed');
RESET ROLE;
SELECT is((SELECT coalesce(bio, 'no bio') || ' / ' || text_moderation || ' / ' || status FROM public.meet_profiles
           WHERE id = (SELECT id FROM ids WHERE name = 't')) || ' / ' || pg_temp.standing('t'),
  'no bio / clean / active / no hold, reached', 'which leaves nobody hidden without a case');

-- ---------------------------------------------------------------------------
-- Everything else about held words is as it was
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1732222-2222-4222-8222-173173173173');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT pg_temp.save_bio('key-173-u-bio-00001', 'Looking for a sponsor')$$,
  'Uche asks for a sponsor in the bio');
RESET ROLE;
SELECT is(pg_temp.newest('meet_profile', (SELECT id FROM ids WHERE name = 'u')), 'open, 5, nobody',
  'an ordinary case opens');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT pg_temp.save_bio('key-173-u-bio-00002', 'I love hiking')$$, 'and takes it out again');
RESET ROLE;
SELECT is(pg_temp.newest('meet_profile', (SELECT id FROM ids WHERE name = 'u')), 'overturned, 5, nobody',
  'which closes that case, as before');
SELECT is((SELECT text_moderation || ' / ' || status FROM public.meet_profiles
           WHERE id = (SELECT id FROM ids WHERE name = 'u')), 'clean / active', 'and shows the profile again');
SELECT ok((SELECT NOT EXISTS (SELECT 1 FROM jsonb_array_elements(c.labels) l WHERE l ? 'snapshot')
           FROM public.moderation_cases c WHERE c.subject_id = (SELECT id FROM ids WHERE name = 'u')::text),
  'nothing was kept of those words');

-- ---------------------------------------------------------------------------
-- An answer to a prompt, changed and then taken off
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1733333-3333-4333-8333-173173173173');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('v_prompt',
  public.meet_save_prompt('key-173-v-prompt-001', 'sunday', 'I am 15 years old, so homework', 0));
RESET ROLE;
SELECT is(pg_temp.standing('v'), 'underage_report, out of reach', 'an answer that says 15 holds Vera as a bio does');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_save_prompt('key-173-v-prompt-002', 'sunday', 'Church and jollof', 0)$$,
  'Vera changes an answer that said 15');
RESET ROLE;
SELECT is(pg_temp.newest('meet_prompt', (SELECT id FROM ids WHERE name = 'v_prompt')), 'open, 1, nobody',
  'the case about it stays');
SELECT is((SELECT private.meet_case_content('meet_prompt', id::text) ->> 'text' FROM ids WHERE name = 'v_prompt'),
  'I am 15 years old, so homework', 'with the words it is about');
SET LOCAL ROLE authenticated;
SELECT lives_ok(format('SELECT public.meet_remove_prompt(%L, %L)', 'key-173-v-prompt-003',
                       (SELECT id FROM ids WHERE name = 'v_prompt')), 'taking the answer off');
RESET ROLE;
SELECT is((SELECT private.meet_case_content('meet_prompt', id::text) ->> 'text' FROM ids WHERE name = 'v_prompt'),
  'I am 15 years old, so homework', 'does not take the words from the moderator');
SELECT is(pg_temp.standing('v'), 'underage_report, out of reach', 'nor end the hold');
SELECT pg_temp.act('c1734444-4444-4444-8444-173173173173', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.decide('key-173-m-decide-003', 'meet_prompt', (SELECT id FROM ids WHERE name = 'v_prompt'), false),
  'overturned', 'the moderator finds nothing');
RESET ROLE;
SELECT is(pg_temp.standing('v'), 'no hold, reached', 'and Vera is back');

-- ---------------------------------------------------------------------------
-- Deleting the profile and starting again
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1735555-5555-4555-8555-173173173173');
SET LOCAL ROLE authenticated;
SELECT pg_temp.save_bio('key-173-w-bio-00001', 'I am 17 years old and I sing');
SELECT public.meet_save_prompt('key-173-w-prompt-001', 'sunday', 'I am 17 years old, so choir', 0);
SELECT lives_ok($$SELECT public.meet_delete_profile('key-173-w-delete-0001')$$, 'Wale deletes the profile');
RESET ROLE;
SELECT is((SELECT private.meet_case_content('meet_profile', id::text) FROM ids WHERE name = 'w'),
  '{"bio": "I am 17 years old and I sing", "text_moderation": "held", "purged": true}'::jsonb,
  'the words stay with the case, the name does not');
SELECT is((SELECT string_agg(private.meet_case_content(c.subject_kind, c.subject_id) ->> 'text', ', ')
           FROM public.moderation_cases c
           WHERE c.author_id = 'c1735555-5555-4555-8555-173173173173' AND c.subject_kind = 'meet_prompt'),
  'I am 17 years old, so choir', 'and so do those of the answer');
DELETE FROM public.meet_eligibility WHERE user_id = 'c1735555-5555-4555-8555-173173173173';
INSERT INTO ids VALUES ('w2', pg_temp.member('c1735555-5555-4555-8555-173173173173', 'Wale'));
SELECT is(pg_temp.standing('w'), 'underage_report, out of reach', 'the new profile is on hold from the start');
SELECT is((SELECT count(*)::int FROM public.fraud_flags f
           WHERE f.subject_id = 'c1735555-5555-4555-8555-173173173173' AND f.rule_key = 'meet_hold_evasion'), 0,
  'and nobody calls it an evasion: they are the one the case is about');
SELECT pg_temp.act('c1734444-4444-4444-8444-173173173173', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.decide('key-173-m-decide-004', 'meet_profile', (SELECT id FROM ids WHERE name = 'w'), true),
  'upheld', 'the moderator still finds the case in the queue');
RESET ROLE;
SELECT is(pg_temp.standing('w'), 'underage_report, out of reach', 'one of two decided is not enough');
SET LOCAL ROLE authenticated;
SELECT is((SELECT string_agg(pg_temp.decide('key-173-m-decide-005', 'meet_prompt', c.subject_id::uuid, true), ',')
           FROM public.admin_meet_moderation_queue('meet_prompt') c), 'upheld', 'the other one is decided');
RESET ROLE;
SELECT is(pg_temp.standing('w'), 'no hold, reached', 'and the new profile is free');

-- ---------------------------------------------------------------------------
-- A second account on the same phone waits too, and no longer than the first
-- ---------------------------------------------------------------------------
INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash)
SELECT id, 'android', 'handset-of-vera-173' FROM auth.users
WHERE id IN ('c1733333-3333-4333-8333-173173173173', 'c1736666-6666-4666-8666-173173173173');
UPDATE public.meet_profiles SET bio = 'I am 16 years old' WHERE id = (SELECT id FROM ids WHERE name = 'v');
INSERT INTO ids VALUES ('x', pg_temp.member('c1736666-6666-4666-8666-173173173173', 'Xena'));
SELECT is((SELECT string_agg(mp.first_name || ' ' || coalesce(mp.hold_reason, 'no hold'), ', ' ORDER BY mp.first_name)
           FROM public.meet_profiles mp WHERE mp.id IN (SELECT id FROM ids WHERE name IN ('v', 'x'))),
  'Vera underage_report, Xena underage_report', 'a new account on the phone of somebody who waits, waits as well');
SELECT is((SELECT count(*)::int FROM public.fraud_flags f
           WHERE f.subject_id = 'c1736666-6666-4666-8666-173173173173' AND f.rule_key = 'meet_hold_evasion'), 1,
  'and staff are told, because it may be the same person');
SELECT pg_temp.act('c1734444-4444-4444-8444-173173173173', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.decide('key-173-m-decide-006', 'meet_profile', (SELECT id FROM ids WHERE name = 'v'), false),
  'overturned', 'one decision');
RESET ROLE;
SELECT is((SELECT string_agg(mp.first_name || ' ' || coalesce(mp.hold_reason, 'no hold'), ', ' ORDER BY mp.first_name)
           FROM public.meet_profiles mp WHERE mp.id IN (SELECT id FROM ids WHERE name IN ('v', 'x'))),
  'Vera no hold, Xena no hold', 'frees them both');

-- ---------------------------------------------------------------------------
-- Kept as long as the other evidence and no longer; nobody else's to call
-- ---------------------------------------------------------------------------
UPDATE public.moderation_cases c SET reviewed_at = now() - interval '91 days'
WHERE c.subject_id = (SELECT id FROM ids WHERE name = 't')::text;
SELECT private.meet_daily_maintenance();
SELECT is((SELECT count(*)::int FROM public.moderation_cases c, jsonb_array_elements(c.labels) l
           WHERE c.subject_id = (SELECT id FROM ids WHERE name = 't')::text AND l ? 'snapshot'), 0,
  '90 days after a case closed the words are gone');
SELECT ok(NOT has_function_privilege('authenticated', 'private.meet_keep_case_words(text, text, jsonb)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'private.meet_case_words(text, text)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'private.meet_child_words(jsonb)', 'EXECUTE'),
  'members call none of the helpers');

SELECT * FROM finish();
ROLLBACK;
