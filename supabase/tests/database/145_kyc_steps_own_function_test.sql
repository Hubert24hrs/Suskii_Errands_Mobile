-- A step that has its own function is sent only through it, and an officer approves only what is
-- on file (review of 2026-12-21; 20261221110000 sections 4 and 5). With the police clearance gone
-- (ADR-0063) the typed ID number is what a verified provider stands on, and `submit_kyc_step`,
-- which took any kind, was a way round each rule that guards it: a verified provider could reopen
-- and swap their approved number, an applicant could be approved with no number on file, and a
-- police clearance went in without its consent.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(23);

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
-- An admin session, with the authenticator code entered just now.
CREATE FUNCTION pg_temp.act_admin(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('e5111111-1111-4111-8111-000000000145', '2348000014501'),   -- becomes a verified provider
  ('e5222222-2222-4222-8222-000000000145', '2348000014502'),   -- would like that number
  ('e5333333-3333-4333-8333-000000000145', '2348000014503'),   -- verification officer
  ('e5444444-4444-4444-8444-000000000145', '2348000014504'),   -- never types a number
  ('e5555555-5555-4555-8555-000000000145', '2507800014505'),   -- in Rwanda, no consent recorded
  ('e5666666-6666-4666-8666-000000000145', '2348000014506');   -- holds steps sent the old way
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('e5111111-1111-4111-8111-000000000145', 'e5222222-2222-4222-8222-000000000145',
                  'e5333333-3333-4333-8333-000000000145', 'e5444444-4444-4444-8444-000000000145',
                  'e5666666-6666-4666-8666-000000000145');
UPDATE public.profiles SET country_code = 'RW'
WHERE user_id = 'e5555555-5555-4555-8555-000000000145';
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('e5333333-3333-4333-8333-000000000145', ARRAY['verification_officer']::public.admin_role[]);
INSERT INTO public.provider_profiles (user_id) VALUES ('e5111111-1111-4111-8111-000000000145');
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('kyc-docs', 'e5111111-1111-4111-8111-000000000145/id-front.jpg'),
  ('kyc-docs', 'e5444444-4444-4444-8444-000000000145/id-front.jpg'),
  ('kyc-docs', 'e5444444-4444-4444-8444-000000000145/selfie.jpg'),
  ('kyc-docs', 'e5555555-5555-4555-8555-000000000145/police.jpg');
-- The default list, which is what every environment the migrations build asks for.
DELETE FROM public.remote_config WHERE key = 'kyc_steps_provider';

-- ---------------------------------------------------------------------------
-- A verified provider cannot reopen their approved number, so it cannot be swapped or freed.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e5111111-1111-4111-8111-000000000145');
SET LOCAL ROLE authenticated;
SELECT ok(public.submit_identity_document('key-od-id-p-00000000001', 'nin', '12345678145')
          IS NOT NULL, 'the applicant types an ID number');
SELECT is(public.submit_kyc_step('key-od-capture-p-000001', 'id_document_capture',
            ARRAY['e5111111-1111-4111-8111-000000000145/id-front.jpg']),
  'in_review'::public.kyc_step_status, 'and sends a photo of the ID');
RESET ROLE;
SELECT pg_temp.act_admin('e5333333-3333-4333-8333-000000000145');
SET LOCAL ROLE authenticated;
SELECT is(public.decide_kyc_step('key-od-dec-p-00000000001',
            (SELECT step_id FROM public.kyc_review_queue()
             WHERE user_id = 'e5111111-1111-4111-8111-000000000145' AND kind = 'government_id'),
            'approved'),
  'verified'::public.kyc_step_status, 'an officer approves the number, which is on file');
SELECT is(public.decide_kyc_step('key-od-dec-p-00000000002',
            (SELECT step_id FROM public.kyc_review_queue()
             WHERE user_id = 'e5111111-1111-4111-8111-000000000145'
               AND kind = 'id_document_capture'),
            'approved'),
  'verified'::public.kyc_step_status, 'and the photograph');
RESET ROLE;
SELECT is((SELECT provider_verification FROM public.profiles
           WHERE user_id = 'e5111111-1111-4111-8111-000000000145'),
  'verified'::public.verification_status, 'so the provider is verified');

SELECT pg_temp.act('e5111111-1111-4111-8111-000000000145');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.submit_kyc_step('key-od-reopen-p-0000001', 'government_id')$$,
  '22023', 'ERR_INVALID_ARGUMENT',
  'the ID number cannot be sent through submit_kyc_step, which would reopen the approved step');
SELECT is((SELECT status FROM public.get_my_kyc_profile('provider') WHERE kind = 'government_id'),
  'verified'::public.kyc_step_status, 'so the approved step stays approved');
SELECT throws_ok(
  $$SELECT public.submit_identity_document('key-od-id-p-00000000002', 'nin', '98765432145')$$,
  'P0001', 'ERR_KYC_STEP_INVALID', 'and the approved number still cannot be swapped for another');
RESET ROLE;
SELECT ok((SELECT provider_verification = 'verified' FROM public.profiles
           WHERE user_id = 'e5111111-1111-4111-8111-000000000145')
          AND private.is_active_provider('e5111111-1111-4111-8111-000000000145'),
  'the provider is verified and active on the number that was approved, and no other');
SELECT pg_temp.act('e5222222-2222-4222-8222-000000000145');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.submit_identity_document('key-od-id-q-00000000001', 'nin', '123-4567-8145')$$,
  'P0001', 'ERR_IDENTITY_ALREADY_REGISTERED', 'which nobody else can register');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- No ID step without its number.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e5444444-4444-4444-8444-000000000145');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.submit_kyc_step('key-od-id-y-00000000001', 'government_id',
      ARRAY['e5444444-4444-4444-8444-000000000145/id-front.jpg'])$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'an ID step with a photo and no number is refused');
SELECT is(public.submit_kyc_step('key-od-capture-y-000001', 'id_document_capture',
            ARRAY['e5444444-4444-4444-8444-000000000145/id-front.jpg']),
  'in_review'::public.kyc_step_status, 'the photo goes in as the photo it is');
SELECT is((SELECT status FROM public.get_my_kyc_profile('provider') WHERE kind = 'government_id'),
  'not_started'::public.kyc_step_status, 'and the ID number is still not sent');
SELECT throws_ok($$SELECT public.submit_kyc_for_review('key-od-review-y-0000001')$$,
  'P0001', 'ERR_KYC_INCOMPLETE', 'so there is no profile to review without it');

-- The face checks are the vendor's verdict, and the payout account waits on the gateway's name
-- check: none of them is an upload for an officer.
SELECT throws_ok(
  $$SELECT public.submit_kyc_step('key-od-face-y-000000001', 'provider_facial',
      ARRAY['e5444444-4444-4444-8444-000000000145/selfie.jpg'])$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a selfie is not a provider face check');
SELECT throws_ok(
  $$SELECT public.submit_kyc_step('key-od-face-y-000000002', 'customer_facial',
      ARRAY['e5444444-4444-4444-8444-000000000145/selfie.jpg'])$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'nor a customer one');
SELECT throws_ok(
  $$SELECT public.submit_kyc_step('key-od-payout-y-0000001', 'payout_account',
      ARRAY['e5444444-4444-4444-8444-000000000145/id-front.jpg'])$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'and a payout account is not a document');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- A police clearance keeps its consent, in a country that asks for one.
-- ---------------------------------------------------------------------------
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('kyc_steps_provider', 'RW',
        '["government_id", "id_document_capture", "police_clearance"]', true);
SELECT pg_temp.act('e5555555-5555-4555-8555-000000000145');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.submit_kyc_step('key-od-police-r-0000001', 'police_clearance',
      ARRAY['e5555555-5555-4555-8555-000000000145/police.jpg'])$$,
  '22023', 'ERR_INVALID_ARGUMENT',
  'a police clearance cannot be sent through submit_kyc_step, past the consent it needs');
SELECT is((SELECT status FROM public.get_my_kyc_profile('provider')
           WHERE kind = 'police_clearance'),
  'not_started'::public.kyc_step_status, 'so nothing is waiting for an officer');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Steps sent the old way. Until 20261221110000, `submit_kyc_step` could leave an ID number or a
-- police clearance in review with nothing on file. No published function writes that any more, so
-- these rows are written directly, as an older database may hold them.
-- ---------------------------------------------------------------------------
INSERT INTO kyc.kyc_steps (id, user_id, kind, status, attempt_count, submitted_at) VALUES
  ('e5777777-7777-4777-8777-000000000145', 'e5666666-6666-4666-8666-000000000145',
   'government_id', 'in_review', 1, now()),
  ('e5888888-8888-4888-8888-000000000145', 'e5666666-6666-4666-8666-000000000145',
   'police_clearance', 'in_review', 1, now());
SELECT pg_temp.act_admin('e5333333-3333-4333-8333-000000000145');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.decide_kyc_step('key-od-dec-l-00000000001',
      'e5777777-7777-4777-8777-000000000145', 'approved')$$,
  'P0001', 'ERR_KYC_STEP_INVALID', 'an ID number with no number on file cannot be approved');
SELECT throws_ok(
  $$SELECT public.decide_kyc_step('key-od-dec-l-00000000002',
      'e5888888-8888-4888-8888-000000000145', 'approved')$$,
  'P0001', 'ERR_KYC_STEP_INVALID', 'nor a police clearance with no certificate');
SELECT is(public.decide_kyc_step('key-od-dec-l-00000000003',
            'e5777777-7777-4777-8777-000000000145', 'rejected', 'kycRejectOther'),
  'rejected'::public.kyc_step_status,
  'it can be rejected, which asks the person to send the number properly');
RESET ROLE;
SELECT is((SELECT provider_verification FROM public.profiles
           WHERE user_id = 'e5666666-6666-4666-8666-000000000145'),
  'rejected'::public.verification_status, 'and nobody was verified on nothing');

SELECT * FROM finish();
ROLLBACK;
