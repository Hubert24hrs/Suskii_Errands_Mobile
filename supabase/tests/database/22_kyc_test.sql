-- The KYC spine: sessions, steps, the officer queue, and the deny cases the RLS matrix names
-- (ERD §4; RLS matrix §4; PRD PR-02…PR-08, PR-14, AD-08).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(41);
-- The documents are uploaded first: submit_kyc_step checks they exist (20261218150400).
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('kyc-docs', '6b111111-1111-4111-8111-ffffffffffff/nin-front.jpg'),
  ('kyc-docs', '6b111111-1111-4111-8111-ffffffffffff/nin-front-2.jpg'),
  ('kyc-docs', '6b333333-3333-4333-8333-ffffffffffff/officer-id.jpg');

-- An admin session that entered its TOTP code just now: `aal2`, and the step-up the sensitive
-- verbs ask for (audit Z.11).
CREATE FUNCTION pg_temp.admin_claims(p_user text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
    'amr', jsonb_build_array(jsonb_build_object(
      'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text;
$fn$;


INSERT INTO auth.users (id, phone) VALUES
  ('6b111111-1111-4111-8111-ffffffffffff', '2348000000151'),   -- a provider applicant
  ('6b222222-2222-4222-8222-ffffffffffff', '2348000000152'),   -- someone with the same ID number
  ('6b333333-3333-4333-8333-ffffffffffff', '2348000000153'),   -- verification officer
  ('6b444444-4444-4444-8444-ffffffffffff', '2348000000154'),   -- support agent
  ('6b555555-5555-4555-8555-ffffffffffff', '2348000000155');   -- a second officer
UPDATE public.profiles SET country_code = 'NG', active_mode = 'provider'
WHERE user_id IN ('6b111111-1111-4111-8111-ffffffffffff',
                  '6b222222-2222-4222-8222-ffffffffffff');
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('6b333333-3333-4333-8333-ffffffffffff',
                  '6b444444-4444-4444-8444-ffffffffffff',
                  '6b555555-5555-4555-8555-ffffffffffff');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('6b333333-3333-4333-8333-ffffffffffff',
   ARRAY['verification_officer']::public.admin_role[]),
  ('6b444444-4444-4444-8444-ffffffffffff',
   ARRAY['support_agent']::public.admin_role[]),
  ('6b555555-5555-4555-8555-ffffffffffff',
   ARRAY['verification_officer']::public.admin_role[]);

-- The applicant has a provider profile, so the last assertion about `is_active_provider`
-- tests the verification rather than the absence of a row.
INSERT INTO public.provider_profiles (user_id) VALUES ('6b111111-1111-4111-8111-ffffffffffff');

CREATE TEMP TABLE ky (name text PRIMARY KEY, id uuid);
GRANT ALL ON ky TO authenticated, service_role;

-- This file exercises the vendor seam, so it asks for the face step itself. The default list has
-- had none since 20261220160000 and gets one back by configuration, which is what this is.
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('kyc_steps_provider', NULL,
        '["provider_facial", "government_id", "id_document_capture", "police_clearance"]', true)
ON CONFLICT (key, country_code) DO UPDATE SET value = excluded.value;

-- ---------------------------------------------------------------------------
-- Nothing starts without consent (SH-07).
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub": "6b111111-1111-4111-8111-ffffffffffff", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.start_verification_session('key-ky-sess-noconsent1',
  'provider_facial')$$,
  'P0001', 'ERR_CONSENT_REQUIRED', 'a facial check needs biometric consent first');
SELECT public.record_consent('biometric', true, 'key-ky-consent-bio-00001');
INSERT INTO ky VALUES ('sess', public.start_verification_session('key-ky-sess-facial001',
  'provider_facial'));
SELECT ok((SELECT id FROM ky WHERE name = 'sess') IS NOT NULL,
  'with consent recorded, a session starts');
SELECT is((SELECT count(*)::int FROM public.get_my_kyc_profile() WHERE required), 4,
  'a provider in Nigeria has four required steps');
SELECT is((SELECT status FROM public.get_my_kyc_profile() WHERE kind = 'provider_facial'),
  'not_started'::public.kyc_step_status, 'none of them started yet');
RESET ROLE;

-- The vendor's answer arrives through the seam, never from the app.
SELECT is(private.record_vendor_check((SELECT id FROM ky WHERE name = 'sess'),
            'smile_id', 'job-123', 'success'),
  'verified'::public.kyc_step_status, 'a successful check verifies the facial step');
SELECT is((SELECT provider_verification FROM public.profiles
           WHERE user_id = '6b111111-1111-4111-8111-ffffffffffff'),
  'pending'::public.verification_status,
  'and the standing moves to pending: one step done, three to go');

-- ---------------------------------------------------------------------------
-- One identity, one account.
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub": "6b111111-1111-4111-8111-ffffffffffff", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
SELECT ok(public.submit_identity_document('key-ky-id-a-0000000000001', 'nin',
            '12345678901') IS NOT NULL,
  'a provider submits their national ID');
RESET ROLE;
SELECT set_config('request.jwt.claims',
  '{"sub": "6b222222-2222-4222-8222-ffffffffffff", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.submit_identity_document('key-ky-id-b-0000000000001', 'nin',
      '123-4567-8901')$$,
  'P0001', 'ERR_IDENTITY_ALREADY_REGISTERED',
  'the same number cannot back a second account — matched on the blind index, read by nobody');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Submitting documents for review.
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub": "6b111111-1111-4111-8111-ffffffffffff", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
SELECT is(public.submit_kyc_step('key-ky-step-a-000000001', 'id_document_capture',
            ARRAY['6b111111-1111-4111-8111-ffffffffffff/nin-front.jpg']),
  'in_review'::public.kyc_step_status, 'an uploaded document goes to the queue');
SELECT throws_ok(
  $$SELECT public.submit_kyc_step('key-ky-step-a-000000002', 'id_document_capture',
      ARRAY['6b222222-2222-4222-8222-ffffffffffff/someone-else.jpg'])$$,
  '22023', 'ERR_INVALID_ARGUMENT',
  'and it has to be in your own folder, not somebody else''s');
SELECT throws_ok(
  $$SELECT public.submit_police_clearance('key-ky-pc-a-0000000001', 'PC-1',
      (now() - interval '2 years')::date,
      (now() + interval '1 year')::date)$$,
  'P0001', 'ERR_CONSENT_REQUIRED', 'a police clearance needs its own consent');
SELECT public.record_consent('criminal_record_check', true,
  'key-ky-consent-crc-00001');
SELECT throws_ok(
  $$SELECT public.submit_police_clearance('key-ky-pc-a-0000000002', 'PC-1',
      (now() - interval '2 years')::date,
      (now() + interval '1 year')::date)$$,
  'P0001', 'ERR_KYC_STEP_INVALID',
  'a certificate issued two years ago is not evidence of anything current (OD-09)');
SELECT is(public.submit_police_clearance('key-ky-pc-a-0000000003', 'PC-1',
            (now() - interval '1 month')::date,
            (now() + interval '2 months')::date, '6b111111-1111-4111-8111-ffffffffffff/pc.pdf'),
  'in_review'::public.kyc_step_status, 'a recent one is accepted for review');
SELECT is((SELECT status FROM public.get_my_kyc_profile() WHERE kind = 'police_clearance'),
  'in_review'::public.kyc_step_status, 'and the applicant can see where it is');
SELECT is((SELECT count(*)::int FROM public.get_my_kyc_profile()
           WHERE rejection_reason_key IS NOT NULL), 0, 'with nothing rejected yet');
RESET ROLE;

-- The applicant cannot reach the tables, or the queue.
SELECT set_config('request.jwt.claims',
  '{"sub": "6b111111-1111-4111-8111-ffffffffffff", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT count(*) FROM kyc.kyc_steps$$,
  '42501', NULL, 'no role has table privileges on kyc: not even your own rows');
SELECT throws_ok($$SELECT public.kyc_review_queue()$$,
  '42501', 'ERR_PERMISSION_DENIED', 'and an applicant is not a reviewer');
SELECT throws_ok(
  $$SELECT public.request_document_access(
      '6b111111-1111-4111-8111-ffffffffffff/nin-front.jpg', 'review')$$,
  '42501', 'ERR_PERMISSION_DENIED',
  'a user cannot read back their own upload: the bucket is write-only for clients');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The officer. Admin roles need MFA on the session, which is why these claims say aal2.
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  pg_temp.admin_claims('6b333333-3333-4333-8333-ffffffffffff'), true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.kyc_review_queue()), 3,
  'the officer sees the three submitted steps, the typed ID number among them');
INSERT INTO ky VALUES ('step', (SELECT step_id FROM public.kyc_review_queue()
                                WHERE kind = 'id_document_capture'));
SELECT throws_ok(
  format($$SELECT public.decide_kyc_step('key-ky-dec-o-000000001', %L, 'rejected')$$,
    (SELECT id FROM ky WHERE name = 'step')),
  '22023', 'ERR_INVALID_ARGUMENT',
  'a rejection without a reason key is refused: the applicant could not act on it');
SELECT is(public.decide_kyc_step('key-ky-dec-o-000000002',
            (SELECT id FROM ky WHERE name = 'step'), 'rejected', 'document_blurry'),
  'rejected'::public.kyc_step_status, 'a reasoned rejection is recorded');
SELECT is(public.request_document_access(
            '6b111111-1111-4111-8111-ffffffffffff/nin-front.jpg', 'kyc_review'),
  '6b111111-1111-4111-8111-ffffffffffff/nin-front.jpg',
  'the officer may ask for a document');
RESET ROLE;

SELECT is((SELECT count(*)::int FROM audit.kyc_access
           WHERE officer_id = '6b333333-3333-4333-8333-ffffffffffff'), 1,
  'and asking is logged before any URL exists');
SELECT is((SELECT count(*)::int FROM audit.log WHERE action = 'kyc.decide_step'), 1,
  'the decision is in the hash-chained log');
SELECT throws_ok(
  $$UPDATE audit.kyc_access SET reason_code = 'rewritten'$$,
  '42501', 'ERR_AUDIT_APPEND_ONLY', 'and the access log cannot be rewritten');

-- The applicant is told, and can act on it.
SELECT set_config('request.jwt.claims',
  '{"sub": "6b111111-1111-4111-8111-ffffffffffff", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT rejection_reason_key FROM public.get_my_kyc_profile()
           WHERE kind = 'id_document_capture'), 'document_blurry',
  'the applicant sees the reason key, which is all a screen needs');
SELECT is((SELECT count(*)::int FROM public.notifications WHERE kind = 'system'), 1,
  'and was told');
SELECT is(public.submit_kyc_step('key-ky-step-a-000000003', 'id_document_capture',
            ARRAY['6b111111-1111-4111-8111-ffffffffffff/nin-front-2.jpg']),
  'in_review'::public.kyc_step_status, 'resubmitting puts it back in the queue');
SELECT is((SELECT attempt_count FROM public.get_my_kyc_profile()
           WHERE kind = 'id_document_capture'), 2::smallint, 'and counts the attempt');
RESET ROLE;

-- Nobody reviews themselves (a named deny case in the RLS matrix). Nothing below reads `kyc`
-- directly, because nothing can: the schema is unreachable even to the role running this file,
-- which is the property it exists for. Everything goes through the published functions.
SELECT set_config('request.jwt.claims',
  pg_temp.admin_claims('6b333333-3333-4333-8333-ffffffffffff'), true);
SET LOCAL ROLE authenticated;
SELECT public.submit_kyc_step('key-ky-step-o-000000001', 'id_document_capture',
  ARRAY['6b333333-3333-4333-8333-ffffffffffff/officer-id.jpg']);
SELECT is((SELECT count(*)::int FROM public.kyc_review_queue()
           WHERE user_id = '6b333333-3333-4333-8333-ffffffffffff'), 0,
  'an officer''s own step never appears in their own queue');
RESET ROLE;

-- A second officer can see it, which is how it gets reviewed at all — and how this test gets
-- an id to try the forbidden thing with.
SELECT set_config('request.jwt.claims',
  pg_temp.admin_claims('6b555555-5555-4555-8555-ffffffffffff'), true);
SET LOCAL ROLE authenticated;
INSERT INTO ky VALUES ('own_step', (SELECT step_id FROM public.kyc_review_queue()
                                    WHERE user_id = '6b333333-3333-4333-8333-ffffffffffff'));
SELECT ok((SELECT id FROM ky WHERE name = 'own_step') IS NOT NULL,
  'another officer does see it, so it is reviewable by somebody');
RESET ROLE;

SELECT set_config('request.jwt.claims',
  pg_temp.admin_claims('6b333333-3333-4333-8333-ffffffffffff'), true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.decide_kyc_step('key-ky-dec-self-00000001', %L, 'approved')$$,
    (SELECT id FROM ky WHERE name = 'own_step')),
  '42501', 'ERR_PERMISSION_DENIED', 'and cannot decide it by id either');
RESET ROLE;

-- Support sees status, never documents (RLS matrix §4).
SELECT set_config('request.jwt.claims',
  pg_temp.admin_claims('6b444444-4444-4444-8444-ffffffffffff'), true);
SET LOCAL ROLE authenticated;
SELECT ok((SELECT count(*) FROM public.verification_summary(
            '6b111111-1111-4111-8111-ffffffffffff')) >= 3,
  'support can read verification status');
SELECT throws_ok(
  $$SELECT public.request_document_access(
      '6b111111-1111-4111-8111-ffffffffffff/nin-front.jpg', 'curiosity')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'but never a document');
SELECT throws_ok($$SELECT public.kyc_review_queue()$$,
  '42501', 'ERR_PERMISSION_DENIED', 'and does not work the verification queue');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- PR-14: a document that has run out, and the standing that lapses with it.
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub": "6b111111-1111-4111-8111-ffffffffffff", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
-- Issued last month, already out of date: the certificate is real, its validity is not.
SELECT is(public.submit_police_clearance('key-ky-pc-a-0000000004', 'PC-2',
            (now() - interval '1 month')::date,
            (now() - interval '1 day')::date, '6b111111-1111-4111-8111-ffffffffffff/pc2.pdf'),
  'in_review'::public.kyc_step_status, 'a replacement certificate is submitted');
RESET ROLE;

SELECT set_config('request.jwt.claims',
  pg_temp.admin_claims('6b333333-3333-4333-8333-ffffffffffff'), true);
SET LOCAL ROLE authenticated;
SELECT is(public.decide_kyc_step('key-ky-dec-pc-000000001',
            (SELECT step_id FROM public.kyc_review_queue() WHERE kind = 'police_clearance'),
            'approved'),
  'verified'::public.kyc_step_status, 'and approved on its face');
RESET ROLE;

SELECT is(private.expire_kyc_documents(), 1,
  'the expiry job then catches that its validity has already passed');
SELECT set_config('request.jwt.claims',
  '{"sub": "6b111111-1111-4111-8111-ffffffffffff", "role": "authenticated", "aal": "aal1"}', true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT status FROM public.get_my_kyc_profile() WHERE kind = 'police_clearance'),
  'expired'::public.kyc_step_status, 'the applicant sees the step expired');
SELECT is((SELECT provider_verification FROM public.profiles
           WHERE user_id = '6b111111-1111-4111-8111-ffffffffffff'),
  'expired'::public.verification_status,
  'and their standing with it — which is what stops them taking new work');
RESET ROLE;
SELECT ok(NOT (SELECT private.is_active_provider('6b111111-1111-4111-8111-ffffffffffff')),
  'is_active_provider agrees, so offers and dispatch refuse them');

SELECT * FROM finish();
ROLLBACK;
