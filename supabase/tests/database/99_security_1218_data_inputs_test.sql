-- Security pass 2026-12-18, data brief items 5 and 9: what the server accepts.
--   * Coordinates are real places; NaN and infinities are refused.
--   * create_request: at most ten photos, each an uploaded object in the caller's own folder.
--   * A scheduled errand is at most about three months out.
--   * send_message ties an offer card to its request; set_job_status checks the position.
--   * Names people see, avatar paths, device fields and stored JSON are bounded, and a rule
--     checks a value when it is written, so an older row never blocks an unrelated update.
--   * Staff search matches a literal prefix.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(34);

INSERT INTO auth.users (id, phone) VALUES
  ('d9111111-1111-4111-8111-121812181218', '2348000121811'),   -- customer
  ('d9222222-2222-4222-8222-121812181218', '2348000121812'),   -- provider
  ('d9333333-3333-4333-8333-121812181218', '2348000121813');   -- someone else
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'd9111111-1111-4111-8111-121812181218';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'd9222222-2222-4222-8222-121812181218';
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id = 'd9333333-3333-4333-8333-121812181218';
INSERT INTO public.provider_profiles (user_id) VALUES ('d9222222-2222-4222-8222-121812181218');
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('request-media', 'd9111111-1111-4111-8111-121812181218/0a1b2c3d4e5f60718293a4b5c6d7e8f9.jpg'),
  ('request-media', 'd9333333-3333-4333-8333-121812181218/00112233445566778899aabbccddeeff.jpg');

CREATE TEMP TABLE inp (name text PRIMARY KEY, val text);
GRANT ALL ON inp TO authenticated;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT val::uuid FROM inp WHERE name = p_name;
$fn$;

-- ---------------------------------------------------------------------------
-- The coordinate rule itself.
-- ---------------------------------------------------------------------------
SELECT throws_ok($$SELECT private.assert_lat_lng(90.5, 3)$$, '22023', 'ERR_INVALID_ARGUMENT',
  'a latitude past a pole is refused');
SELECT throws_ok($$SELECT private.assert_lat_lng(6, -180.01)$$, '22023', 'ERR_INVALID_ARGUMENT',
  'so is a longitude past the date line');
SELECT throws_ok($$SELECT private.assert_lat_lng('NaN', 3)$$, '22023', 'ERR_INVALID_ARGUMENT',
  'and NaN');
SELECT throws_ok($$SELECT private.assert_lat_lng(6, 'Infinity')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'and infinity');
SELECT lives_ok($$SELECT private.assert_lat_lng(-90, 180)$$, 'the edges are real places');
SELECT lives_ok($$SELECT private.assert_lat_lng(NULL, 3)$$, 'and half a pair still means no point');

-- ---------------------------------------------------------------------------
-- create_request.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('d9111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.create_request('key-1218-in-create-bad-01', 'errands_delivery',
    'A parcel', '1 Marina', p_pickup_lat => 200, p_pickup_lng => 3.39)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a pickup off the map is refused rather than wrapped');
SELECT throws_ok($$SELECT public.create_request('key-1218-in-create-bad-02', 'errands_delivery',
    'A parcel', '1 Marina', p_destination_lat => 6.45, p_destination_lng => 'NaN')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'and so is a destination that is not a number');
SELECT throws_ok($$SELECT public.create_request('key-1218-in-create-bad-03', 'errands_delivery',
    'A parcel', '1 Marina', p_media_paths => array_fill(
      'd9111111-1111-4111-8111-121812181218/0a1b2c3d4e5f60718293a4b5c6d7e8f9.jpg'::text,
      ARRAY[11]))$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'eleven photos are too many');
SELECT throws_ok($$SELECT public.create_request('key-1218-in-create-bad-04', 'errands_delivery',
    'A parcel', '1 Marina', p_media_paths => ARRAY[
      'd9333333-3333-4333-8333-121812181218/00112233445566778899aabbccddeeff.jpg'])$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a photo in somebody else''s folder is refused, though it exists');
SELECT throws_ok($$SELECT public.create_request('key-1218-in-create-bad-05', 'errands_delivery',
    'A parcel', '1 Marina', p_media_paths => ARRAY[
      'd9111111-1111-4111-8111-121812181218/x/../0a1b2c3d4e5f60718293a4b5c6d7e8f9.jpg'])$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a path that is not a plain name in the folder is refused');
SELECT throws_ok($$SELECT public.create_request('key-1218-in-create-bad-06', 'errands_delivery',
    'A parcel', '1 Marina', p_media_paths => ARRAY[
      'd9111111-1111-4111-8111-121812181218/ffffffffffffffffffffffffffffffff.jpg'])$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a photo that was never uploaded is refused');
INSERT INTO inp VALUES ('r', public.create_request('key-1218-in-create-good-1', 'errands_delivery',
  'A parcel', '1 Marina', p_pickup_lat => 6.45, p_pickup_lng => 3.39,
  p_media_paths => ARRAY[
    'd9111111-1111-4111-8111-121812181218/0a1b2c3d4e5f60718293a4b5c6d7e8f9.jpg'])::text);
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.request_media WHERE request_id = pg_temp.v('r')), 1,
  'the caller''s own uploaded photo is attached');

SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.create_request('key-1218-in-create-bad-07', 'errands_delivery',
    'A parcel', '1 Marina', p_scheduled_at => now() + interval '200 days')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'an errand scheduled more than three months out is refused');
SELECT lives_ok($$SELECT public.create_request('key-1218-in-create-good-2', 'errands_delivery',
    'A parcel', '1 Marina', p_scheduled_at => now() + interval '30 days')$$,
  'a month out is fine');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- A funded job, for the chat and status checks.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('d9111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
INSERT INTO inp VALUES ('r2', public.create_request('key-1218-in-create-r2-001', 'errands_delivery',
  'Another parcel', '2 Marina', p_pickup_lat => 6.45, p_pickup_lng => 3.39)::text);
SELECT public.publish_request(pg_temp.v('r'), 'key-1218-in-publish-r-001');
SELECT public.publish_request(pg_temp.v('r2'), 'key-1218-in-publish-r2-01');
RESET ROLE;
SELECT pg_temp.act('d9222222-2222-4222-8222-121812181218');
SET LOCAL ROLE authenticated;
INSERT INTO inp VALUES ('o', public.create_offer('key-1218-in-offer-o-0001', pg_temp.v('r'),
  500000, NULL)::text);
INSERT INTO inp VALUES ('o2', public.create_offer('key-1218-in-offer-o2-001', pg_temp.v('r2'),
  400000, NULL)::text);
RESET ROLE;
SELECT pg_temp.act('d9111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-1218-in-accept-o-001', pg_temp.v('o'));
RESET ROLE;
SELECT is(private.mark_paid_held(pg_temp.v('r')), 'assigned'::public.job_status,
  'the job is funded and assigned');

SELECT pg_temp.act('d9111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.send_message('key-1218-in-msg-card-0001',
    (SELECT val::uuid FROM inp WHERE name = 'r'), NULL, 'offer_card', NULL,
    (SELECT val::uuid FROM inp WHERE name = 'o2'))$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'an offer card must name an offer on this request');
SELECT lives_ok($$SELECT public.send_message('key-1218-in-msg-card-0002',
    (SELECT val::uuid FROM inp WHERE name = 'r'), NULL, 'offer_card', NULL,
    (SELECT val::uuid FROM inp WHERE name = 'o'))$$,
  'and its own offer is fine');
SELECT throws_ok($$SELECT public.send_message('key-1218-in-msg-loc-00001',
    (SELECT val::uuid FROM inp WHERE name = 'r'), NULL, 'location', NULL, NULL, 95, 3.39)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a shared location must be a real place');
RESET ROLE;
SELECT pg_temp.act('d9222222-2222-4222-8222-121812181218');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.set_job_status('key-1218-in-status-00001',
    (SELECT val::uuid FROM inp WHERE name = 'r'), 'en_route', NULL, 6.45, 300)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a status change reporting an impossible position is refused');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Names, avatars, devices.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('d9333333-3333-4333-8333-121812181218');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$UPDATE public.profiles SET display_name = E'Ada ‮gnirts'
                   WHERE user_id = 'd9333333-3333-4333-8333-121812181218'$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a name with a direction override is refused');
SELECT throws_ok($$UPDATE public.profiles SET display_name = '   '
                   WHERE user_id = 'd9333333-3333-4333-8333-121812181218'$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'and a blank one');
SELECT lives_ok($$UPDATE public.profiles SET display_name = 'Adaeze Okafor'
                  WHERE user_id = 'd9333333-3333-4333-8333-121812181218'$$,
  'an ordinary name is fine');
SELECT throws_ok($$UPDATE public.profiles
                   SET avatar_path = 'd9111111-1111-4111-8111-121812181218/0a1b2c3d4e5f6071.jpg'
                   WHERE user_id = 'd9333333-3333-4333-8333-121812181218'$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'an avatar is in the owner''s own folder');
SELECT lives_ok($$UPDATE public.profiles
                  SET avatar_path = 'd9333333-3333-4333-8333-121812181218/0a1b2c3d4e5f6071.webp'
                  WHERE user_id = 'd9333333-3333-4333-8333-121812181218'$$,
  'and their own is fine');
RESET ROLE;

-- An older row that breaks the new rule does not block an unrelated update.
ALTER TABLE public.profiles DISABLE TRIGGER profiles_input_guard;
UPDATE public.profiles SET display_name = '   '
WHERE user_id = 'd9222222-2222-4222-8222-121812181218';
ALTER TABLE public.profiles ENABLE TRIGGER profiles_input_guard;
SELECT pg_temp.act('d9222222-2222-4222-8222-121812181218');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$UPDATE public.profiles SET timezone = 'Africa/Lagos'
                  WHERE user_id = 'd9222222-2222-4222-8222-121812181218'$$,
  'an old blank name does not stop the owner changing their time zone');
SELECT throws_ok($$SELECT public.register_device('android', 'fingerprint-1218-device-0001',
                     '1.5.0 (release build)')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'an app version is exactly a version');
SELECT throws_ok($$SELECT public.register_device('android', 'fingerprint-1218-device-0002',
                     '1.5.0', repeat('t', 5000))$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a push token has a sane length');
SELECT lives_ok($$SELECT public.register_device('android', 'fingerprint-1218-device-0003',
                    '1.5.0', 'fcm-token')$$, 'and what the app sends is fine');
RESET ROLE;

SELECT throws_ok($$INSERT INTO public.provider_profiles (user_id, business_name)
                   VALUES ('d9333333-3333-4333-8333-121812181218', E'Swift\tLogistics')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a business name with a control character is refused');

-- A device registered by an older build, before the rule, keeps working: clearing its dead token
-- is what the push sender does.
ALTER TABLE public.user_devices DISABLE TRIGGER user_devices_input_guard;
SELECT public.register_device('android', 'fingerprint-1218-device-0004', '1.4.0 (30)', 'fcm-old');
ALTER TABLE public.user_devices ENABLE TRIGGER user_devices_input_guard;
SELECT lives_ok($$UPDATE public.user_devices SET push_token = NULL
                  WHERE app_version = '1.4.0 (30)'$$,
  'an older device row does not stop its dead token being cleared');

SELECT ok(EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'calls_quality_bounded')
          AND EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'dispute_evidence_reference_bounded')
          AND EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'organizations_contact_email_length'),
  'stored call quality, dispute references and contact emails are bounded');

-- ---------------------------------------------------------------------------
-- Staff search is a literal prefix.
-- ---------------------------------------------------------------------------
SELECT ok(position('ILIKE' IN (SELECT prosrc FROM pg_proc
                                WHERE oid = 'public.admin_user_search(text, integer)'::regprocedure)) = 0
          AND position('starts_with' IN (SELECT prosrc FROM pg_proc
                                WHERE oid = 'public.admin_user_search(text, integer)'::regprocedure)) > 0,
  'user search compares names by prefix, never as a pattern');
SELECT ok(position('starts_with(l.action' IN (SELECT string_agg(prosrc, '') FROM pg_proc
                                               WHERE proname = 'audit_search')) > 0,
  'audit search compares the action by prefix');

SELECT * FROM finish();
ROLLBACK;
