-- A provider is verified with an identity document alone (the owner, 2026-12-21; 20261221110000,
-- ADR-0063): the ID number they type and a photo of the ID, and no police clearance unless a
-- country asks for one by configuration. And Rwanda accepts a driver's licence, so that any valid
-- identification card will do there as it does in Nigeria. Like 143, nothing here writes to `kyc`
-- directly: every step is a published function an applicant or an officer calls.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(29);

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
  ('e4111111-1111-4111-8111-000000000144', '2348000014401'),   -- an applicant in Nigeria
  ('e4222222-2222-4222-8222-000000000144', '2507800014402'),   -- an applicant in Rwanda
  ('e4333333-3333-4333-8333-000000000144', '2348000014403'),   -- verification officer
  ('e4444444-4444-4444-8444-000000000144', '2507800014404');   -- somebody else in Rwanda
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('e4111111-1111-4111-8111-000000000144', 'e4333333-3333-4333-8333-000000000144');
UPDATE public.profiles SET country_code = 'RW'
WHERE user_id IN ('e4222222-2222-4222-8222-000000000144', 'e4444444-4444-4444-8444-000000000144');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('e4333333-3333-4333-8333-000000000144', ARRAY['verification_officer']::public.admin_role[]);
INSERT INTO public.provider_profiles (user_id) VALUES
  ('e4111111-1111-4111-8111-000000000144'), ('e4222222-2222-4222-8222-000000000144');
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('kyc-docs', 'e4111111-1111-4111-8111-000000000144/id-front.jpg'),
  ('kyc-docs', 'e4222222-2222-4222-8222-000000000144/licence.jpg');

-- ---------------------------------------------------------------------------
-- The list. The migrations ship no `kyc_steps_provider` row and the seed's is the default, so the
-- case that matters is the one with no configuration at all.
-- ---------------------------------------------------------------------------
SELECT ok(NOT EXISTS (SELECT 1 FROM public.remote_config rc
                      WHERE rc.key = 'kyc_steps_provider'
                        AND rc.value @> '["police_clearance"]'::jsonb),
  'no configured list asks a provider for a police clearance');
DELETE FROM public.remote_config WHERE key = 'kyc_steps_provider';
SELECT is(private.required_kyc_steps('NG', 'provider'),
  ARRAY['government_id', 'id_document_capture']::public.kyc_step_kind[],
  'with no configuration a provider is asked for the ID number and a photo of the ID, nothing more');
SELECT is(private.required_kyc_steps('RW', 'provider'),
  ARRAY['government_id', 'id_document_capture']::public.kyc_step_kind[], 'in Rwanda as in Nigeria');

-- A configured list still wins: a country may ask for the police clearance again.
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('kyc_steps_provider', 'RW',
        '["government_id", "id_document_capture", "police_clearance"]', true);
SELECT is(private.required_kyc_steps('RW', 'provider'),
  ARRAY['government_id', 'id_document_capture', 'police_clearance']::public.kyc_step_kind[],
  'a country that configures a police clearance asks for one');
SELECT is(private.required_kyc_steps('NG', 'provider'),
  ARRAY['government_id', 'id_document_capture']::public.kyc_step_kind[],
  'and only that country does');

-- ---------------------------------------------------------------------------
-- An applicant in Nigeria, on the default list.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e4111111-1111-4111-8111-000000000144');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(kind::text ORDER BY kind::text)
           FROM public.get_my_kyc_profile('provider') WHERE required),
  ARRAY['government_id', 'id_document_capture'], 'the applicant is shown two steps');
SELECT ok(NOT EXISTS (SELECT 1 FROM public.get_my_kyc_profile('provider')
                      WHERE kind = 'police_clearance'),
  'and no police clearance at all');
SELECT throws_ok($$SELECT public.submit_kyc_for_review('key-po-review-000000001')$$,
  'P0001', 'ERR_KYC_INCOMPLETE', 'with nothing sent there is nothing to review');
SELECT ok(public.submit_identity_document('key-po-id-a-00000000001', 'nin', '12345678144')
          IS NOT NULL, 'the applicant types an ID number');
SELECT is(public.submit_kyc_step('key-po-capture-00000001', 'id_document_capture',
            ARRAY['e4111111-1111-4111-8111-000000000144/id-front.jpg']),
  'in_review'::public.kyc_step_status, 'and sends a photo of the ID');
SELECT is(public.submit_kyc_for_review('key-po-review-000000002'),
  'in_review'::public.verification_status,
  'which is everything: the profile goes to review with no police step');
RESET ROLE;

SELECT pg_temp.act_admin('e4333333-3333-4333-8333-000000000144');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(kind::text ORDER BY kind::text) FROM public.kyc_review_queue()
           WHERE user_id = 'e4111111-1111-4111-8111-000000000144'),
  ARRAY['government_id', 'id_document_capture'], 'the officer''s queue holds the two steps');
SELECT is(public.decide_kyc_step('key-po-dec-00000000001',
            (SELECT step_id FROM public.kyc_review_queue()
             WHERE user_id = 'e4111111-1111-4111-8111-000000000144' AND kind = 'government_id'),
            'approved'),
  'verified'::public.kyc_step_status, 'the officer approves the number');
RESET ROLE;
SELECT is((SELECT provider_verification FROM public.profiles
           WHERE user_id = 'e4111111-1111-4111-8111-000000000144'),
  'in_review'::public.verification_status, 'one approval of two is not a verified provider');
SELECT pg_temp.act_admin('e4333333-3333-4333-8333-000000000144');
SET LOCAL ROLE authenticated;
SELECT is(public.decide_kyc_step('key-po-dec-00000000002',
            (SELECT step_id FROM public.kyc_review_queue()
             WHERE user_id = 'e4111111-1111-4111-8111-000000000144'
               AND kind = 'id_document_capture'),
            'approved'),
  'verified'::public.kyc_step_status, 'then the photograph');
RESET ROLE;
SELECT is((SELECT provider_verification FROM public.profiles
           WHERE user_id = 'e4111111-1111-4111-8111-000000000144'),
  'verified'::public.verification_status,
  'the ID and its photograph make a verified provider, with no police clearance');
SELECT ok(private.is_active_provider('e4111111-1111-4111-8111-000000000144'),
  'who may now send offers and take work');

-- ---------------------------------------------------------------------------
-- Any valid identification card: Rwanda accepts a driver's licence, as Nigeria does.
-- ---------------------------------------------------------------------------
SELECT is((SELECT count(*)::int
           FROM public.countries c,
                jsonb_array_elements_text(c.config #> '{client,accepted_id_types}') AS t(kind)
           WHERE c.code = 'RW' AND t.kind = 'drivers_licence'), 1,
  'Rwanda''s pack names the driver''s licence, once');
SELECT is(private.canonical_id_type('RW', 'drivers_licence'), 'drivers_licence',
  'under the pack''s own name');
SELECT is(private.canonical_id_type('RW', 'driversLicense'), 'drivers_licence',
  'whatever the client calls it');
SELECT is(private.canonical_id_type('RW', 'bvn'), NULL, 'and a Rwandan still has no BVN');

SELECT pg_temp.act('e4222222-2222-4222-8222-000000000144');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.submit_identity_document('key-po-id-r-00000000001', 'bvn', '22233344455')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a Rwandan sending a BVN is still refused');
SELECT ok(public.submit_identity_document('key-po-id-r-00000000002', 'drivers_licence',
            'RW-0144-5678') IS NOT NULL, 'and a driver''s licence goes in');
RESET ROLE;
SELECT pg_temp.act('e4444444-4444-4444-8444-000000000144');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.submit_identity_document('key-po-id-s-00000000001', 'driversLicence',
      'RW 0144 5678')$$,
  'P0001', 'ERR_IDENTITY_ALREADY_REGISTERED',
  'one identity, one account: nobody else may use the same licence');
RESET ROLE;

SELECT pg_temp.act('e4222222-2222-4222-8222-000000000144');
SET LOCAL ROLE authenticated;
SELECT is(public.submit_kyc_step('key-po-capture-00000002', 'id_document_capture',
            ARRAY['e4222222-2222-4222-8222-000000000144/licence.jpg']),
  'in_review'::public.kyc_step_status, 'the applicant sends a photo of the licence');
SELECT throws_ok($$SELECT public.submit_kyc_for_review('key-po-review-r-0000001')$$,
  'P0001', 'ERR_KYC_INCOMPLETE',
  'while Rwanda is configured to ask for a police clearance, the profile is incomplete without one');
SELECT throws_ok(
  $$SELECT public.submit_police_clearance('key-po-police-r-000001', 'RW-PC-144',
      (now() - interval '1 month')::date, (now() + interval '2 months')::date,
      'e4222222-2222-4222-8222-000000000144/licence.jpg')$$,
  'P0001', 'ERR_CONSENT_REQUIRED',
  'and one cannot be sent without the criminal-record consent, which no client records yet');
RESET ROLE;
DELETE FROM public.remote_config WHERE key = 'kyc_steps_provider' AND country_code = 'RW';
SELECT pg_temp.act('e4222222-2222-4222-8222-000000000144');
SET LOCAL ROLE authenticated;
SELECT is(public.submit_kyc_for_review('key-po-review-r-0000002'),
  'in_review'::public.verification_status,
  'without that configuration the licence and its photo are enough');
RESET ROLE;
SELECT pg_temp.act_admin('e4333333-3333-4333-8333-000000000144');
SET LOCAL ROLE authenticated;
SELECT is(public.get_kyc_step_payload(
            (SELECT step_id FROM public.kyc_review_queue()
             WHERE user_id = 'e4222222-2222-4222-8222-000000000144' AND kind = 'government_id'),
            'kyc_review') ->> 'id_type', 'drivers_licence',
  'which the officer reads as the driver''s licence it is');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
