-- Security pass 2026-12-18, data brief items 6-8: who may read or change what.
--   6. A verified provider's vehicle type and business name are not changed by a direct write.
--   7. Blocked referrals, promo codes, SOS partner internals, favourites, moderation terms,
--      request photos in use and proof uploads outside the job.
--   8. Vehicles go to workers of the same business; nobody is invited as an owner.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(28);

INSERT INTO auth.users (id, phone) VALUES
  ('da111111-1111-4111-8111-121812181218', '2348000121821'),   -- customer
  ('da222222-2222-4222-8222-121812181218', '2348000121822'),   -- verified provider
  ('da333333-3333-4333-8333-121812181218', '2348000121823'),   -- provider still onboarding
  ('da444444-4444-4444-8444-121812181218', '2348000121824'),   -- business owner
  ('da555555-5555-4555-8555-121812181218', '2348000121825'),   -- somebody outside the business
  ('da666666-6666-4666-8666-121812181218', '2348000121826');   -- support agent
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id IN ('da111111-1111-4111-8111-121812181218', 'da555555-5555-4555-8555-121812181218',
                  'da666666-6666-4666-8666-121812181218');
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id IN ('da222222-2222-4222-8222-121812181218', 'da444444-4444-4444-8444-121812181218');
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id = 'da333333-3333-4333-8333-121812181218';
INSERT INTO public.provider_profiles (user_id, vehicle_type, business_name) VALUES
  ('da222222-2222-4222-8222-121812181218', 'motorcycle', 'Swift Riders'),
  ('da333333-3333-4333-8333-121812181218', NULL, NULL);
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('da666666-6666-4666-8666-121812181218', ARRAY['support_agent']::public.admin_role[], NULL);

CREATE TEMP TABLE rl (name text PRIMARY KEY, val text);
GRANT ALL ON rl TO authenticated;
CREATE FUNCTION pg_temp.act(p_user text, p_aal text DEFAULT 'aal1') RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal)::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT val::uuid FROM rl WHERE name = p_name;
$fn$;
-- Stands in for any SECURITY DEFINER function that writes the profile.
CREATE FUNCTION pg_temp.as_owner_set_vehicle(p_user uuid, p_type public.vehicle_type)
RETURNS void LANGUAGE sql SECURITY DEFINER AS $fn$
  UPDATE public.provider_profiles SET vehicle_type = p_type WHERE user_id = p_user;
$fn$;
GRANT EXECUTE ON FUNCTION pg_temp.as_owner_set_vehicle(uuid, public.vehicle_type) TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. The verified provider's identity.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('da222222-2222-4222-8222-121812181218');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$UPDATE public.provider_profiles SET vehicle_type = 'car'
                   WHERE user_id = 'da222222-2222-4222-8222-121812181218'$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a verified provider cannot declare a different vehicle');
SELECT throws_ok($$UPDATE public.provider_profiles SET vehicle_type = NULL
                   WHERE user_id = 'da222222-2222-4222-8222-121812181218'$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'or none at all');
SELECT throws_ok($$UPDATE public.provider_profiles SET business_name = 'Lagos Couriers'
                   WHERE user_id = 'da222222-2222-4222-8222-121812181218'$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'or rename the business customers see');
SELECT lives_ok($$UPDATE public.provider_profiles
                  SET vehicle_type = 'motorcycle', business_name = 'Swift Riders', bio = 'Fast.'
                  WHERE user_id = 'da222222-2222-4222-8222-121812181218'$$,
  'writing the same values back, and the bio, is fine');
SELECT lives_ok($$SELECT pg_temp.as_owner_set_vehicle('da222222-2222-4222-8222-121812181218', 'car')$$,
  'a SECURITY DEFINER path, such as registering a vehicle, still sets it');
RESET ROLE;
SELECT is((SELECT vehicle_type FROM public.provider_profiles
           WHERE user_id = 'da222222-2222-4222-8222-121812181218'),
  'car'::public.vehicle_type, 'and the change lands');
SELECT pg_temp.act('da333333-3333-4333-8333-121812181218');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$UPDATE public.provider_profiles
                  SET vehicle_type = 'bicycle', business_name = 'Bike Bros'
                  WHERE user_id = 'da333333-3333-4333-8333-121812181218'$$,
  'a provider still onboarding sets both, as both apps do');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 7. Rows and columns.
-- ---------------------------------------------------------------------------
INSERT INTO public.referrals (referrer_id, referee_id, code, country_code, blocked_at,
                              blocked_reason_key) VALUES
  ('da111111-1111-4111-8111-121812181218', 'da555555-5555-4555-8555-121812181218', 'ADA1218',
   'NG', now(), 'referral_shared_device'),
  ('da111111-1111-4111-8111-121812181218', 'da333333-3333-4333-8333-121812181218', 'ADA1218',
   'NG', NULL, NULL);
SELECT pg_temp.act('da111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.referrals), 1,
  'a referrer reads their referral, and not the one that was blocked');
RESET ROLE;
SELECT pg_temp.act('da555555-5555-4555-8555-121812181218');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.referrals), 0, 'nor does the person it was about');
SELECT throws_ok($$SELECT count(*) FROM public.promo_codes$$, '42501', NULL,
  'promo codes are not listed to customers');
RESET ROLE;

SELECT ok(has_column_privilege('authenticated', 'public.sos_partners', 'escalation_phone', 'SELECT')
          AND NOT has_column_privilege('authenticated', 'public.sos_partners', 'secret_ref', 'SELECT')
          AND NOT has_column_privilege('authenticated', 'public.sos_partners', 'integration', 'SELECT'),
  'support reads an SOS partner''s name and phone, not its integration');
SELECT ok(has_column_privilege('authenticated', 'public.prohibited_items', 'key', 'SELECT')
          AND NOT has_column_privilege('authenticated', 'public.prohibited_items', 'match_terms', 'SELECT'),
  'which moderation rules exist is readable, the terms they match are not');

INSERT INTO public.favorites (customer_id, provider_id)
VALUES ('da111111-1111-4111-8111-121812181218', 'da222222-2222-4222-8222-121812181218');
SELECT pg_temp.act('da111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.favorites), 1, 'a customer reads their favourites');
RESET ROLE;
SELECT pg_temp.act('da666666-6666-4666-8666-121812181218', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.favorites), 0, 'support does not');
RESET ROLE;

-- Request photos: one attached, one not.
SELECT pg_temp.act('da111111-1111-4111-8111-121812181218');
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('request-media', 'da111111-1111-4111-8111-121812181218/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.jpg'),
  ('request-media', 'da111111-1111-4111-8111-121812181218/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.jpg');
SET LOCAL ROLE authenticated;
INSERT INTO rl VALUES ('r', public.create_request('key-1218-rl-create-r-001', 'errands_delivery',
  'A parcel', '1 Marina', p_pickup_lat => 6.45, p_pickup_lng => 3.39,
  p_media_paths => ARRAY[
    'da111111-1111-4111-8111-121812181218/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.jpg'])::text);
SELECT ok(private.request_media_in_use(
  'da111111-1111-4111-8111-121812181218/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.jpg'),
  'a photo attached to a request is in use');
SELECT ok(NOT private.request_media_in_use(
  'da111111-1111-4111-8111-121812181218/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.jpg'),
  'one that is not, is not');
RESET ROLE;
SELECT ok((SELECT qual FROM pg_policies WHERE schemaname = 'storage' AND tablename = 'objects'
             AND policyname = 'request_media_own_folder_delete') LIKE '%request_media_in_use%',
  'and the owner''s delete leaves a photo in use alone');

-- Proof uploads follow the job.
SELECT pg_temp.act('da111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
SELECT public.publish_request(pg_temp.v('r'), 'key-1218-rl-publish-r-01');
RESET ROLE;
SELECT pg_temp.act('da222222-2222-4222-8222-121812181218');
SET LOCAL ROLE authenticated;
INSERT INTO rl VALUES ('o', public.create_offer('key-1218-rl-offer-o-0001', pg_temp.v('r'),
  500000, NULL)::text);
SELECT ok(NOT private.may_upload_job_proof(pg_temp.v('r')::text || '/proof.jpg'),
  'a bidding provider cannot put a proof in the job''s folder');
RESET ROLE;
SELECT pg_temp.act('da111111-1111-4111-8111-121812181218');
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-1218-rl-accept-o-001', pg_temp.v('o'));
RESET ROLE;
SELECT is(private.mark_paid_held(pg_temp.v('r')), 'assigned'::public.job_status,
  'the job is funded and assigned');
SELECT pg_temp.act('da222222-2222-4222-8222-121812181218');
SET LOCAL ROLE authenticated;
SELECT ok(NOT private.may_upload_job_proof(pg_temp.v('r')::text || '/proof.jpg'),
  'nor can the assigned provider before the work starts');
RESET ROLE;
UPDATE public.requests SET status = 'in_progress' WHERE id = pg_temp.v('r');
SELECT pg_temp.act('da222222-2222-4222-8222-121812181218');
SET LOCAL ROLE authenticated;
SELECT ok(private.may_upload_job_proof(pg_temp.v('r')::text || '/proof.jpg'),
  'while working, they can');
RESET ROLE;
SELECT pg_temp.act('da555555-5555-4555-8555-121812181218');
SET LOCAL ROLE authenticated;
SELECT ok(NOT private.may_upload_job_proof(pg_temp.v('r')::text || '/proof.jpg'),
  'and nobody else can');
RESET ROLE;
SELECT ok((SELECT with_check FROM pg_policies WHERE schemaname = 'storage'
             AND tablename = 'objects' AND policyname = 'job_proofs_provider_insert')
            LIKE '%may_upload_job_proof%',
  'the bucket policy is that rule');

-- ---------------------------------------------------------------------------
-- 8. A business's vehicles and members.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('da444444-4444-4444-8444-121812181218');
SET LOCAL ROLE authenticated;
INSERT INTO rl VALUES ('org', public.register_organization('key-1218-rl-org-00000001',
  'Marina Movers Ltd', 'RC1218001')::text);
SELECT throws_ok(format($$SELECT public.register_vehicle('key-1218-rl-veh-00000001', 'van',
    'LAG-1218-AA', %L, 'da555555-5555-4555-8555-121812181218')$$, pg_temp.v('org')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a vehicle cannot be handed to somebody outside the business');
SELECT throws_ok($$SELECT public.register_vehicle('key-1218-rl-veh-00000002', 'van',
    'LAG-1218-AB', NULL, 'da555555-5555-4555-8555-121812181218')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'nor, without a business, to anybody');
SELECT lives_ok(format($$SELECT public.register_vehicle('key-1218-rl-veh-00000003', 'van',
    'LAG-1218-AC', %L)$$, pg_temp.v('org')), 'an unassigned business vehicle is fine');
SELECT throws_ok(format($$SELECT public.invite_member('key-1218-rl-invite-0001', %L,
    'da555555-5555-4555-8555-121812181218', 'owner')$$, pg_temp.v('org')),
  '22023', 'ERR_INVALID_ARGUMENT', 'nobody is invited as an owner');
SELECT lives_ok(format($$SELECT public.invite_member('key-1218-rl-invite-0002', %L,
    'da555555-5555-4555-8555-121812181218', 'worker')$$, pg_temp.v('org')),
  'a worker is invited as before');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
