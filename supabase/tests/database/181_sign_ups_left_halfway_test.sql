-- Sign-ups left halfway (20261230120000). Somebody who left Meet's sign-up between the photo and the
-- area is sent back to it, and nobody else is. A provider's ID number waits for its photo before it
-- is staff's work, and before anybody can approve it.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(46);

CREATE FUNCTION pg_temp.who(p_n integer) RETURNS uuid LANGUAGE sql IMMUTABLE AS $fn$
  SELECT ('e1810000-0000-4000-8000-00000000000' || p_n)::uuid;
$fn$;
INSERT INTO auth.users (id, phone)
SELECT pg_temp.who(n), '234800018100' || n FROM generate_series(1, 8) n;
UPDATE public.profiles SET country_code = CASE WHEN user_id = pg_temp.who(2) THEN 'RW' ELSE 'NG' END
WHERE user_id::text LIKE 'e1810000-%';

SELECT ok(NOT has_function_privilege('authenticated', 'private.meet_signup_left(public.meet_profiles)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'private.id_number_lacks_photo(uuid)', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'private.meet_signup_left(public.meet_profiles)', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'private.id_number_lacks_photo(uuid)', 'EXECUTE'),
  'the two rules are nobody''s to call');

-- ---------------------------------------------------------------------------
-- 1. Meet. 1 signs up in Nigeria and 2 in Rwanda; 3 is a member who moves country; 4 met them.
-- ---------------------------------------------------------------------------
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
UPDATE public.countries SET status = 'beta' WHERE code IN ('NG', 'RW');
INSERT INTO private.meet_testers (user_id) SELECT pg_temp.who(n) FROM generate_series(1, 4) n;
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
SELECT pg_temp.who(n), 'eligible', '1995-05-05', private.meet_guidelines_version() FROM generate_series(1, 4) n;

CREATE FUNCTION pg_temp.act(p_n integer) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.who(p_n), 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
CREATE FUNCTION pg_temp.member(p_n integer) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT mp.id FROM public.meet_profiles mp WHERE mp.user_id = pg_temp.who(p_n);
$fn$;
-- What the app is told about somebody's profile, and what is stored.
CREATE FUNCTION pg_temp.told(p_n integer) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE v text;
BEGIN
  PERFORM pg_temp.act(p_n);
  SET LOCAL ROLE authenticated;
  SELECT public.meet_get_state() #>> '{profile,status}' INTO v;
  RESET ROLE;
  RETURN v;
END $fn$;
CREATE FUNCTION pg_temp.stored(p_n integer) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT mp.status || CASE WHEN mp.discoverable THEN ', shown' ELSE '' END
  FROM public.meet_profiles mp WHERE mp.user_id = pg_temp.who(p_n);
$fn$;
CREATE FUNCTION pg_temp.photo(p_n integer, p_status text) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width, height, mime, status)
  SELECT p, pg_temp.member(p_n), 0, pg_temp.member(p_n) || '/p/' || p || '.jpg',
         pg_temp.member(p_n) || '/pt/' || p || '.jpg', sha256(convert_to(p::text, 'UTF8')), 1080, 1350,
         'image/jpeg', p_status
  FROM (SELECT gen_random_uuid() AS p) x;
  SELECT private.meet_refresh_profile(pg_temp.member(p_n));
$fn$;
CREATE FUNCTION pg_temp.photo_sent(p_n integer, p_ago interval) RETURNS void LANGUAGE sql AS $fn$
  UPDATE public.meet_photos SET created_at = now() - p_ago WHERE profile_id = pg_temp.member(p_n);
$fn$;
-- The last pages of the sign-up, as the app does them.
CREATE FUNCTION pg_temp.area(p_n integer, p_lat double precision, p_lng double precision) RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE v text;
BEGIN
  PERFORM pg_temp.act(p_n);
  SET LOCAL ROLE authenticated;
  PERFORM public.record_consent('location', true, 'k181-consent-00000000' || p_n);
  SELECT public.meet_set_area('k181-area-00000000000' || p_n, p_lat, p_lng) ->> 'area_label' INTO v;
  RESET ROLE;
  RETURN v;
END $fn$;

INSERT INTO public.meet_profiles (user_id, country_code, first_name)
SELECT p.user_id, p.country_code, 'Person' FROM public.profiles p WHERE p.user_id = ANY (
  SELECT pg_temp.who(n) FROM generate_series(1, 4) n);

SELECT is(pg_temp.told(1), 'draft', 'a name and no photo is a sign-up under way');
SELECT pg_temp.photo(1, 'pending_review');
SELECT is(pg_temp.told(1), 'pending_review',
  'just after the photo they hear what they heard before: they are still on the sign-up''s pages');
SELECT pg_temp.photo_sent(1, interval '5 hours');
SELECT is(pg_temp.told(1), 'pending_review', 'for the rest of that visit too');
SELECT pg_temp.photo_sent(1, interval '7 hours');
SELECT is(pg_temp.told(1), 'draft',
  'left there, the app is told to go back to the sign-up, although the profile was stamped today');
SAVEPOINT plans;
CREATE FUNCTION pg_temp.meetup(p_host integer) RETURNS uuid LANGUAGE sql AS $fn$
  INSERT INTO public.meetups (host_id, country_code, title, venue_name, venue_point, starts_at, ends_at, capacity)
  VALUES (pg_temp.who(p_host), 'NG', 'A walk', 'Freedom Park',
          extensions.ST_SetSRID(extensions.ST_MakePoint(3.3958, 6.4478), 4326)::extensions.geography,
          now() + interval '1 day', now() + interval '26 hours', 10)
  RETURNING id;
$fn$;
SELECT pg_temp.meetup(1);
SELECT is(pg_temp.told(1), 'pending_review', 'whoever hosts a meet-up tomorrow still gets to it, to call it off');
UPDATE public.meetups SET starts_at = now() - interval '3 hours', ends_at = now() - interval '1 hour'
WHERE host_id = pg_temp.who(1);
SELECT is(pg_temp.told(1), 'draft', 'until it is over');
INSERT INTO public.meetup_attendees (meetup_id, user_id) VALUES (pg_temp.meetup(4), pg_temp.who(1));
SELECT is(pg_temp.told(1), 'pending_review', 'and so does whoever has a seat at one');
UPDATE public.meetups SET status = 'cancelled', cancelled_at = now() WHERE host_id = pg_temp.who(4);
SELECT is(pg_temp.told(1), 'draft', 'until it is called off');
ROLLBACK TO plans;
SELECT is(pg_temp.stored(1), 'pending_review', 'and nothing stored has moved: the photo still waits for staff');
SELECT isnt(pg_temp.area(1, 6.5095, 3.3711), NULL, 'they come back and set their area');
SELECT is(pg_temp.told(1), 'pending_review', 'with everything done, "in review" is the truth about their photo');
UPDATE public.meet_photos SET status = 'approved' WHERE profile_id = pg_temp.member(1);
SELECT private.meet_refresh_profile(pg_temp.member(1));
SELECT is(pg_temp.told(1) || ' / ' || pg_temp.stored(1), 'active / active, shown', 'and once it passes they are in');

SELECT pg_temp.photo(2, 'approved');
SELECT pg_temp.photo_sent(2, interval '1 day');
SELECT is(pg_temp.told(2), 'draft', 'in Rwanda, with a photo approved yesterday and no area, the same');
SELECT matches(pg_temp.area(2, -1.9441, 30.0619), 'Kigali', 'an area in Kigali is found');
SELECT is(pg_temp.told(2) || ' / ' || pg_temp.stored(2), 'active / active, shown', 'and they are in at once');

-- A member who moves loses the area too, and keeps everybody they have met.
SELECT pg_temp.photo(3, 'approved');
SELECT pg_temp.photo_sent(3, interval '30 days');
SELECT pg_temp.area(3, 6.5095, 3.3711);
SELECT is(pg_temp.told(3), 'active', 'a member of a month');
CREATE FUNCTION pg_temp.move(p_n integer, p_to text) RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_n);
  SET LOCAL ROLE authenticated;
  PERFORM public.change_my_country('k181-move-000000-' || p_to, p_to);
  RESET ROLE;
END $fn$;
SELECT pg_temp.move(3, 'RW');
SELECT is(pg_temp.told(3) || ' / ' || pg_temp.stored(3), 'draft / pending_review',
  'moved to Rwanda and met by nobody, they are led to set the area there');
SAVEPOINT met;
INSERT INTO public.meet_swipes (from_profile_id, to_profile_id, action, like_kind, source)
VALUES (pg_temp.member(4), pg_temp.member(3), 'like', 'like', 'set');
SELECT is(pg_temp.told(3), 'pending_review', 'liked by somebody, they are not sent through the sign-up again');
ROLLBACK TO met;
INSERT INTO public.meet_signals (from_profile_id, to_profile_id, kind, created_on)
VALUES (pg_temp.member(4), pg_temp.member(3), 'wink', current_date);
SELECT is(pg_temp.told(3), 'pending_review', 'nor with a wink');
ROLLBACK TO met;
INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
VALUES (least(pg_temp.member(3), pg_temp.member(4)), greatest(pg_temp.member(3), pg_temp.member(4)),
        'mutual_like', now() + interval '7 days');
SELECT is(pg_temp.told(3), 'pending_review', 'nor with a match, whose chat the sign-up would hide');
ROLLBACK TO met;
UPDATE public.meet_profiles SET newcomer_until = now() - interval '29 days' WHERE id = pg_temp.member(3);
SELECT is(pg_temp.told(3), 'pending_review', 'nor somebody who had hidden their profile before they moved');

-- ---------------------------------------------------------------------------
-- 2. A provider's ID. 5 applies, 6 has the same number, 7 is the officer, 8 applies where no photo
--    is asked for.
-- ---------------------------------------------------------------------------
INSERT INTO public.admin_users (user_id, roles) VALUES
  (pg_temp.who(7), ARRAY['verification_officer']::public.admin_role[]);
INSERT INTO public.provider_profiles (user_id) VALUES (pg_temp.who(5)), (pg_temp.who(6)), (pg_temp.who(8));
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('kyc-docs', pg_temp.who(5) || '/one.jpg'), ('kyc-docs', pg_temp.who(5) || '/two.jpg');
DELETE FROM public.remote_config WHERE key IN ('kyc_steps_provider', 'ops.queue_alarm_hours');

CREATE FUNCTION pg_temp.act_officer() RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.who(7), 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;
-- What the person reads about the number and the photo.
CREATE FUNCTION pg_temp.reads(p_n integer, p_mode public.user_mode DEFAULT 'provider') RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE v text;
BEGIN
  PERFORM pg_temp.act(p_n);
  SET LOCAL ROLE authenticated;
  SELECT string_agg(k.kind || ' ' || k.status, ', ' ORDER BY k.kind::text) INTO v
  FROM public.get_my_kyc_profile(p_mode) k WHERE k.kind IN ('government_id', 'id_document_capture');
  RESET ROLE;
  RETURN v;
END $fn$;
-- How much of theirs waits for staff, and for how many hours the oldest has.
CREATE FUNCTION pg_temp.work(p_n integer) RETURNS text LANGUAGE sql AS $fn$
  SELECT count(*) || coalesce(', ' || floor(extract(epoch FROM now() - min(i.waiting_since)) / 3600) || ' h', '')
  FROM private.staff_queue_items() i WHERE i.queue = 'id_checks' AND i.about_user = pg_temp.who(p_n);
$fn$;
CREATE FUNCTION pg_temp.number(p_n integer, p_key text) RETURNS boolean LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_n);
  SET LOCAL ROLE authenticated;
  PERFORM public.submit_identity_document(p_key, 'nin', '18100000005');
  RESET ROLE;
  RETURN true;
END $fn$;
CREATE FUNCTION pg_temp.id_photo(p_n integer, p_key text, p_file text) RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_n);
  SET LOCAL ROLE authenticated;
  PERFORM public.submit_kyc_step(p_key, 'id_document_capture', ARRAY[pg_temp.who(p_n) || '/' || p_file]);
  RESET ROLE;
END $fn$;
CREATE FUNCTION pg_temp.decide(p_n integer, p_kind text, p_decision public.kyc_decision, p_key text)
RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE v text;
BEGIN
  PERFORM pg_temp.act_officer();
  SET LOCAL ROLE authenticated;
  SELECT public.decide_kyc_step(p_key,
    (SELECT q.step_id FROM public.kyc_review_queue() q
     WHERE q.user_id = pg_temp.who(p_n) AND q.kind::text = p_kind),
    p_decision, CASE WHEN p_decision = 'rejected' THEN 'document_unreadable' END)::text INTO v;
  RESET ROLE;
  RETURN v;
END $fn$;
-- Whether the app still asks them to finish: `pending` and `rejected` do, `in_review` does not.
CREATE FUNCTION pg_temp.standing(p_n integer) RETURNS text LANGUAGE sql AS $fn$
  SELECT p.provider_verification::text FROM public.profiles p WHERE p.user_id = pg_temp.who(p_n);
$fn$;
CREATE FUNCTION pg_temp.hours_pass(p_n integer, p_hours integer) RETURNS void LANGUAGE sql AS $fn$
  UPDATE kyc.kyc_steps SET submitted_at = submitted_at - make_interval(hours => p_hours)
  WHERE user_id = pg_temp.who(p_n);
$fn$;

SELECT pg_temp.number(5, 'k181-number-000000001');
SELECT is(pg_temp.reads(5), 'government_id in_progress, id_document_capture not_started',
  'with the number alone, nothing of theirs is in review');
SELECT pg_temp.hours_pass(5, 30);
SELECT is(pg_temp.work(5), '0', 'and after thirty hours it is still not work for staff');
SELECT is(public.get_queue_alarm() #>> '{checks,id_checks,status}', 'ok', 'so the alarm does not ring about it');
SELECT pg_temp.act_officer();
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.kyc_review_queue() q WHERE q.user_id = pg_temp.who(5)), 1,
  'the officer''s page still lists it');
RESET ROLE;
SELECT throws_ok($$SELECT pg_temp.decide(5, 'government_id', 'approved', 'k181-decide-000000001')$$,
  'P0001', 'ERR_KYC_INCOMPLETE', 'and it cannot be approved with no photo to check it against');
RESET ROLE;
SELECT throws_ok($$SELECT pg_temp.number(6, 'k181-number-000000002')$$, 'P0001', 'ERR_IDENTITY_ALREADY_REGISTERED',
  'the number keeps somebody else out');
RESET ROLE;
SAVEPOINT refused;
SELECT is(pg_temp.decide(5, 'government_id', 'rejected', 'k181-decide-000000002'), 'rejected',
  'so an officer can refuse it as it is');
SELECT ok(pg_temp.number(6, 'k181-number-000000003'), 'which lets the number go');
ROLLBACK TO refused;
SELECT pg_temp.decide(5, 'government_id', 'rejected', 'k181-decide-000000007');
SELECT is(pg_temp.standing(5), 'rejected', 'refused, they are told');
SELECT pg_temp.number(5, 'k181-number-000000006');
SELECT is(pg_temp.standing(5), 'pending', 'sent again, the number alone does not put them in review');

SELECT pg_temp.id_photo(5, 'k181-photo-0000000001', 'one.jpg');
SELECT is(pg_temp.reads(5), 'government_id in_review, id_document_capture in_review',
  'the photo comes, and both are in review');
SELECT is(pg_temp.work(5), '2, 0 h', 'both are work for staff, and they have waited since the photo came');
SELECT pg_temp.act(5);
SET LOCAL ROLE authenticated;
SELECT is(public.submit_kyc_for_review('k181-review-000000001')::text, 'in_review', 'and so are they, once they ask');
RESET ROLE;
SELECT pg_temp.hours_pass(5, 25);
SELECT is(pg_temp.work(5) || ', ' || (public.get_queue_alarm() #>> '{checks,id_checks,status}'), '2, 25 h, fail',
  'a day later the alarm rings');

SELECT is(pg_temp.decide(5, 'id_document_capture', 'rejected', 'k181-decide-000000003'), 'rejected',
  'the photo is refused');
SELECT is(pg_temp.reads(5), 'government_id in_progress, id_document_capture rejected',
  'and the number waits for the next one with it');
SELECT is(pg_temp.work(5), '0', 'which is again nobody''s work but theirs');
SELECT pg_temp.id_photo(5, 'k181-photo-0000000002', 'two.jpg');
SELECT is(pg_temp.decide(5, 'id_document_capture', 'approved', 'k181-decide-000000004'), 'verified',
  'the next one is approved first');
SELECT is(pg_temp.reads(5) || ' / ' || pg_temp.work(5), 'government_id in_review, id_document_capture verified / 1, 0 h',
  'and the number is still in review, against the approved photo');
SELECT is(pg_temp.decide(5, 'government_id', 'approved', 'k181-decide-000000005'), 'verified', 'and is approved');
SELECT is(pg_temp.standing(5), 'verified', 'which makes them a provider');

-- Where the list asks for no photo, the number is checked as it is.
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('kyc_steps_provider', 'NG', '["government_id"]', true);
SELECT pg_temp.act(8);
SET LOCAL ROLE authenticated;
SELECT public.submit_identity_document('k181-number-000000004', 'nin', '18100000008');
RESET ROLE;
SELECT is(pg_temp.reads(8) || ' / ' || pg_temp.work(8), 'government_id in_review / 1, 0 h',
  'in a country that asks for no photo the number alone is in review, and staff''s work');
SELECT is(pg_temp.decide(8, 'government_id', 'approved', 'k181-decide-000000006'), 'verified', 'and can be approved');

-- A customer is asked for no ID photo, whatever a provider is.
DELETE FROM public.remote_config WHERE key = 'kyc_steps_provider';
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('kyc_steps_customer', 'NG', '["government_id"]', true)
ON CONFLICT (key, country_code) DO UPDATE SET value = EXCLUDED.value;
SELECT pg_temp.act(6);
SET LOCAL ROLE authenticated;
SELECT public.submit_identity_document('k181-number-000000005', 'nin', '18100000006');
RESET ROLE;
SELECT is(pg_temp.reads(6, 'customer') || ' / ' || pg_temp.reads(6),
  'government_id in_review / government_id in_progress, id_document_capture not_started',
  'the same number is sent as a customer, and not done as a provider');

SELECT * FROM finish();
ROLLBACK;
