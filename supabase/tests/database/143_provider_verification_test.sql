-- A provider is verified by an officer, start to finish, with no vendor and no face step
-- (20261220160000, ADR-0062; audit 2026-12-20, R.15). Nothing here writes to `kyc` directly: the
-- walk is the published functions an applicant and an officer call, which is the point of it.
-- Since 20261221110000 (ADR-0063) the default list has no police clearance. This walk asks for one
-- by configuration, as a country still may, so that step stays covered; 144 walks the default.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(49);

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
-- An admin session, with the authenticator code entered `p_ago` ago.
CREATE FUNCTION pg_temp.act_admin(p_user text, p_ago interval DEFAULT interval '0')
RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now() - p_ago)::bigint)))::text, true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('e3111111-1111-4111-8111-000000000143', '2348000014301'),   -- the applicant
  ('e3222222-2222-4222-8222-000000000143', '2348000014302'),   -- somebody else
  ('e3333333-3333-4333-8333-000000000143', '2348000014303'),   -- verification officer
  ('e3444444-4444-4444-8444-000000000143', '2348000014304'),   -- support agent
  ('e3555555-5555-4555-8555-000000000143', '2507800014305');   -- an applicant in Rwanda
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('e3111111-1111-4111-8111-000000000143', 'e3222222-2222-4222-8222-000000000143',
                  'e3333333-3333-4333-8333-000000000143', 'e3444444-4444-4444-8444-000000000143');
UPDATE public.profiles SET country_code = 'RW'
WHERE user_id = 'e3555555-5555-4555-8555-000000000143';
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('e3333333-3333-4333-8333-000000000143', ARRAY['verification_officer']::public.admin_role[]),
  ('e3444444-4444-4444-8444-000000000143', ARRAY['support_agent']::public.admin_role[]);
INSERT INTO public.provider_profiles (user_id) VALUES ('e3111111-1111-4111-8111-000000000143');
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('kyc-docs', 'e3111111-1111-4111-8111-000000000143/id-front.jpg'),
  ('kyc-docs', 'e3111111-1111-4111-8111-000000000143/id-front-2.jpg'),
  ('kyc-docs', 'e3111111-1111-4111-8111-000000000143/police.pdf');

CREATE TEMP TABLE pv (name text PRIMARY KEY, id uuid);
GRANT ALL ON pv TO authenticated;

-- ---------------------------------------------------------------------------
-- The list. Production is built from the migrations with no seed, so the case that matters is
-- the one with no configuration at all.
-- ---------------------------------------------------------------------------
SELECT ok(NOT EXISTS (SELECT 1 FROM public.remote_config rc
                      WHERE rc.key = 'kyc_steps_provider'
                        AND rc.value @> '["provider_facial"]'::jsonb),
  'no configured list asks a provider for a face check');
DELETE FROM public.remote_config WHERE key = 'kyc_steps_provider';
SELECT is(private.required_kyc_steps('NG', 'provider'),
  ARRAY['government_id', 'id_document_capture']::public.kyc_step_kind[],
  'with no configuration, as in production, a provider has two steps and each can be completed');
SELECT is(private.required_kyc_steps('RW', 'provider'),
  private.required_kyc_steps('NG', 'provider'), 'in Rwanda as in Nigeria');
-- From here on the list is configured with the police clearance in it (ADR-0063).
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('kyc_steps_provider', NULL,
        '["government_id", "id_document_capture", "police_clearance"]', true);

-- ---------------------------------------------------------------------------
-- The applicant.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e3111111-1111-4111-8111-000000000143');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(kind::text ORDER BY kind::text)
           FROM public.get_my_kyc_profile('provider') WHERE required),
  ARRAY['government_id', 'id_document_capture', 'police_clearance'],
  'the applicant is shown those three');
SELECT throws_ok($$SELECT public.submit_kyc_for_review('key-pv-review-000000001')$$,
  'P0001', 'ERR_KYC_INCOMPLETE', 'and cannot ask for a review with nothing sent');
SELECT throws_ok(
  $$SELECT public.submit_identity_document('key-pv-id-a-00000000000', 'library_card', '12345')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a kind of document nobody offers is refused');
SELECT ok(public.submit_identity_document('key-pv-id-a-00000000001', 'driversLicense', '12345678901')
          IS NOT NULL, 'the applicant types an ID number, as the app names the document');
RESET ROLE;
SELECT is((SELECT s.status FROM kyc.kyc_steps s
           WHERE s.user_id = 'e3111111-1111-4111-8111-000000000143' AND s.kind = 'government_id'),
  'in_review'::public.kyc_step_status,
  'and the step goes to an officer, where it used to wait for a vendor nobody had contracted');
SET LOCAL ROLE authenticated;
SELECT ok(public.submit_identity_document('key-pv-id-a-00000000002', 'drivers_licence',
            '123-4567-8901') IS NOT NULL,
  'the same number typed with dashes, as the website names the document');
SELECT is((SELECT attempt_count FROM public.get_my_kyc_profile('provider')
           WHERE kind = 'government_id'), 1::smallint,
  'is the same document: nothing already waiting is disturbed');
RESET ROLE;

SELECT pg_temp.act('e3222222-2222-4222-8222-000000000143');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.submit_identity_document('key-pv-id-b-00000000001', 'drivers_licence',
      '12345678901')$$,
  'P0001', 'ERR_IDENTITY_ALREADY_REGISTERED',
  'one identity, one account: nobody else may use it, however their client spells the document');
SELECT ok(public.submit_identity_document('key-pv-id-b-00000000000', 'nin', '12345678901')
          IS NOT NULL, 'the same digits on another kind of document are another document');
RESET ROLE;

-- One account, one identity: a different number replaces the first and lets it go.
SELECT pg_temp.act('e3111111-1111-4111-8111-000000000143');
SET LOCAL ROLE authenticated;
SELECT ok(public.submit_identity_document('key-pv-id-a-00000000003', 'nin', '99988877766')
          IS NOT NULL, 'the applicant corrects the number');
SELECT is((SELECT attempt_count FROM public.get_my_kyc_profile('provider')
           WHERE kind = 'government_id'), 2::smallint, 'which is a new submission');
RESET ROLE;
SELECT pg_temp.act('e3222222-2222-4222-8222-000000000143');
SET LOCAL ROLE authenticated;
SELECT ok(public.submit_identity_document('key-pv-id-b-00000000002', 'driversLicense', '12345678901')
          IS NOT NULL, 'and the document it replaced no longer keeps its owner out');
RESET ROLE;

SELECT pg_temp.act('e3111111-1111-4111-8111-000000000143');
SET LOCAL ROLE authenticated;
SELECT is(public.submit_kyc_step('key-pv-capture-00000001', 'id_document_capture',
            ARRAY['e3111111-1111-4111-8111-000000000143/id-front.jpg']),
  'in_review'::public.kyc_step_status, 'the photograph of the ID goes in');
SELECT public.record_consent('criminal_record_check', true, 'key-pv-consent-0000001');
SELECT is(public.submit_police_clearance('key-pv-police-000000001', 'PC-143',
            (now() - interval '1 month')::date, (now() + interval '5 months')::date,
            'e3111111-1111-4111-8111-000000000143/police.pdf'),
  'in_review'::public.kyc_step_status, 'and the police certificate');
SELECT is(public.submit_kyc_for_review('key-pv-review-000000002'),
  'in_review'::public.verification_status,
  'with the three steps in, the profile is submitted: no step is left that cannot be sent');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The officer, and who may read the number.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act_admin('e3333333-3333-4333-8333-000000000143');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(kind::text ORDER BY kind::text) FROM public.kyc_review_queue()
           WHERE user_id = 'e3111111-1111-4111-8111-000000000143'),
  ARRAY['government_id', 'id_document_capture', 'police_clearance'],
  'the officer''s queue holds the applicant''s three steps');
INSERT INTO pv
SELECT kind::text, step_id FROM public.kyc_review_queue()
WHERE user_id = 'e3111111-1111-4111-8111-000000000143';
-- The three answers an installed console reads. Those beside them came with 20261230210400, for the
-- page that shows the whole ID, and are held to their exact shape in 187.
SELECT is(public.get_kyc_step_payload((SELECT id FROM pv WHERE name = 'government_id'),
            'kyc_review')
          - ARRAY['issuing_country_given', 'number_on_another_account', 'first_name', 'last_name',
                  'date_of_birth', 'number', 'photo'],
  jsonb_build_object('id_type', 'nin', 'id_number', '99988877766', 'issuing_country', 'NG'),
  'the officer reads the type and the number last sent, to hold against the photograph');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM audit.kyc_access
           WHERE subject_id = 'e3111111-1111-4111-8111-000000000143'
             AND officer_id = 'e3333333-3333-4333-8333-000000000143'
             AND upload_ref = 'payload:government_id'), 1,
  'and the read is written down');

SELECT pg_temp.act_admin('e3333333-3333-4333-8333-000000000143', interval '10 minutes');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.get_kyc_step_payload(%L, 'kyc_review')$$,
    (SELECT id FROM pv WHERE name = 'government_id')),
  'P0001', 'ERR_REAUTH_REQUIRED', 'not without a second factor in the last five minutes');
RESET ROLE;
SELECT pg_temp.act_admin('e3444444-4444-4444-8444-000000000143');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.get_kyc_step_payload(%L, 'curiosity')$$,
    (SELECT id FROM pv WHERE name = 'government_id')),
  '42501', 'ERR_PERMISSION_DENIED', 'support never reads an identity number');
RESET ROLE;
SELECT pg_temp.act('e3111111-1111-4111-8111-000000000143');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.get_kyc_step_payload(%L, 'mine')$$,
    (SELECT id FROM pv WHERE name = 'government_id')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor does the person it belongs to, through this door');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Rejections. The photograph first: that keeps the number. Then the number: that lets it go.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act_admin('e3333333-3333-4333-8333-000000000143');
SET LOCAL ROLE authenticated;
SELECT is(public.decide_kyc_step('key-pv-dec-00000000001',
            (SELECT id FROM pv WHERE name = 'id_document_capture'), 'rejected',
            'kycRejectDocUnreadable'),
  'rejected'::public.kyc_step_status, 'the officer cannot read the photograph');
SELECT ok(public.get_kyc_step_payload((SELECT id FROM pv WHERE name = 'government_id'),
            'kyc_review') IS NOT NULL, 'which leaves the number where it was');
SELECT is(public.decide_kyc_step('key-pv-dec-00000000002',
            (SELECT id FROM pv WHERE name = 'government_id'), 'rejected', 'kycRejectMismatch'),
  'rejected'::public.kyc_step_status, 'the number does not match the document');
SELECT is(public.get_kyc_step_payload((SELECT id FROM pv WHERE name = 'government_id'),
            'kyc_review'), NULL, 'a rejected number is not kept');
RESET ROLE;
SELECT pg_temp.act('e3222222-2222-4222-8222-000000000143');
SET LOCAL ROLE authenticated;
SELECT ok(public.submit_identity_document('key-pv-id-b-00000000003', 'nin', '99988877766')
          IS NOT NULL, 'so it stops keeping anybody else out');
RESET ROLE;

SELECT pg_temp.act('e3111111-1111-4111-8111-000000000143');
SET LOCAL ROLE authenticated;
SELECT is((SELECT rejection_reason_key FROM public.get_my_kyc_profile('provider')
           WHERE kind = 'government_id'), 'kycRejectMismatch', 'the applicant is told why');
SELECT ok(public.submit_identity_document('key-pv-id-a-00000000004', 'nin', '55544433322')
          IS NOT NULL, 'sends the right number');
SELECT is(public.submit_kyc_step('key-pv-capture-00000002', 'id_document_capture',
            ARRAY['e3111111-1111-4111-8111-000000000143/id-front-2.jpg']),
  'in_review'::public.kyc_step_status, 'and a photograph that can be read');
SELECT is((SELECT array_agg(status::text ORDER BY kind::text)
           FROM public.get_my_kyc_profile('provider') WHERE required),
  ARRAY['in_review', 'in_review', 'in_review'], 'and all three are back with the officer');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Approval.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act_admin('e3333333-3333-4333-8333-000000000143');
SET LOCAL ROLE authenticated;
SELECT is(public.get_kyc_step_payload((SELECT id FROM pv WHERE name = 'government_id'),
            'kyc_review') ->> 'id_number', '55544433322',
  'the officer reads the corrected number');
SELECT is(public.decide_kyc_step('key-pv-dec-00000000003',
            (SELECT id FROM pv WHERE name = 'government_id'), 'approved'),
  'verified'::public.kyc_step_status, 'and approves it');
SELECT is(public.decide_kyc_step('key-pv-dec-00000000004',
            (SELECT id FROM pv WHERE name = 'id_document_capture'), 'approved'),
  'verified'::public.kyc_step_status, 'then the photograph');
RESET ROLE;
SELECT is((SELECT provider_verification FROM public.profiles
           WHERE user_id = 'e3111111-1111-4111-8111-000000000143'),
  'in_review'::public.verification_status, 'two approvals of three are not a verified provider');
SELECT pg_temp.act_admin('e3333333-3333-4333-8333-000000000143');
SET LOCAL ROLE authenticated;
SELECT is(public.decide_kyc_step('key-pv-dec-00000000005',
            (SELECT id FROM pv WHERE name = 'police_clearance'), 'approved'),
  'verified'::public.kyc_step_status, 'then the police certificate');
RESET ROLE;
SELECT is((SELECT provider_verification FROM public.profiles
           WHERE user_id = 'e3111111-1111-4111-8111-000000000143'),
  'verified'::public.verification_status,
  'the third makes a verified provider, with no vendor and no face check');
SELECT ok(private.is_active_provider('e3111111-1111-4111-8111-000000000143'),
  'who may now send offers and take work');

SELECT pg_temp.act('e3111111-1111-4111-8111-000000000143');
SET LOCAL ROLE authenticated;
SELECT public.submit_identity_document('key-pv-id-a-00000000005', 'nin', '55544433322');
SELECT is((SELECT status FROM public.get_my_kyc_profile('provider') WHERE kind = 'government_id'),
  'verified'::public.kyc_step_status,
  'and the approved number, sent again, does not undo the approval');
SELECT throws_ok(
  $$SELECT public.submit_identity_document('key-pv-id-a-00000000006', 'nin', '11122233344')$$,
  'P0001', 'ERR_KYC_STEP_INVALID',
  'nor can its holder swap it for another, which would free it for a second account');
RESET ROLE;
SELECT pg_temp.act('e3222222-2222-4222-8222-000000000143');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.submit_identity_document('key-pv-id-b-00000000004', 'nin', '555-444-333-22')$$,
  'P0001', 'ERR_IDENTITY_ALREADY_REGISTERED', 'so the approved number keeps everybody else out');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The kinds of document are the country's own (config.client.accepted_id_types).
-- ---------------------------------------------------------------------------
SELECT is(private.canonical_id_type('RW', 'nin'), 'national_id',
  'in Rwanda the national identity number is the pack''s national_id, whatever the app calls it');
SELECT is(private.canonical_id_type('RW', 'bvn'), NULL, 'and a Rwandan has no BVN');
SELECT is(private.canonical_id_type('NG', 'drivers_license'), 'drivers_licence',
  'the American spelling is the same licence');

SELECT pg_temp.act('e3555555-5555-4555-8555-000000000143');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.submit_identity_document('key-pv-id-r-00000000001', 'bvn', '22233344455')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a Rwandan sending a BVN is refused');
SELECT ok(public.submit_identity_document('key-pv-id-r-00000000002', 'nin', '1199880012345678')
          IS NOT NULL, 'and the national ID goes in under the name the app gives it');
RESET ROLE;
SELECT pg_temp.act_admin('e3333333-3333-4333-8333-000000000143');
SET LOCAL ROLE authenticated;
SELECT is(public.get_kyc_step_payload(
            (SELECT step_id FROM public.kyc_review_queue()
             WHERE user_id = 'e3555555-5555-4555-8555-000000000143' AND kind = 'government_id'),
            'kyc_review') ->> 'id_type', 'national_id',
  'which the officer reads as the Rwandan national ID it is');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
