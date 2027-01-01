-- Fix round 2026-12-22, checking a provider's ID. The ID number and the photo of the ID are two
-- steps, and the number is checked against the photo: the officer's row for the number carries that
-- photo, whether or not the photo is still waiting (B5, V13). And a step sent again after a refusal
-- takes the person's standing out of "rejected" at once, not when somebody next decides (V16). And
-- a Nigerian NIN or BVN has eleven digits or is refused (P3).
-- As in 143 and 144, every step here is a published function an applicant or an officer calls.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(42);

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
  ('e1480000-0000-4000-8000-000000000001', '2348000148001'),   -- an applicant
  ('e1480000-0000-4000-8000-000000000002', '2348000148002'),   -- another, who starts with the number
  ('e1480000-0000-4000-8000-000000000003', '2348000148003'),   -- verification officer
  ('e1480000-0000-4000-8000-000000000004', '2507800148004'),   -- verification officer, Rwanda only
  ('e1480000-0000-4000-8000-000000000005', '2348000148005'),   -- somebody typing ID numbers
  ('e1480000-0000-4000-8000-000000000006', '2507800148006');   -- and in Rwanda
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id::text LIKE 'e1480000-0000-4000-8000-00000000000%';
UPDATE public.profiles SET country_code = 'RW'
WHERE user_id = 'e1480000-0000-4000-8000-000000000006';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e1480000-0000-4000-8000-000000000003', ARRAY['verification_officer']::public.admin_role[], NULL),
  ('e1480000-0000-4000-8000-000000000004', ARRAY['verification_officer']::public.admin_role[],
   ARRAY['RW']::char(2)[]);
INSERT INTO public.provider_profiles (user_id) VALUES
  ('e1480000-0000-4000-8000-000000000001'), ('e1480000-0000-4000-8000-000000000002');
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('kyc-docs', 'e1480000-0000-4000-8000-000000000001/one.jpg'),
  ('kyc-docs', 'e1480000-0000-4000-8000-000000000001/two.jpg'),
  ('kyc-docs', 'e1480000-0000-4000-8000-000000000001/three.jpg'),
  ('kyc-docs', 'e1480000-0000-4000-8000-000000000002/other.jpg');
DELETE FROM public.remote_config WHERE key = 'kyc_steps_provider';

CREATE FUNCTION pg_temp.standing(p_user text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT p.provider_verification::text FROM public.profiles p WHERE p.user_id = p_user::uuid;
$fn$;
-- The files on somebody's row in the officer's queue, without the folder; NULL when no such row.
CREATE FUNCTION pg_temp.queued(p_user text, p_kind text) RETURNS text LANGUAGE sql AS $fn$
  SELECT '{' || array_to_string(ARRAY(SELECT split_part(u, '/', 2) FROM unnest(q.upload_refs) u), ',')
             || '}'
  FROM public.kyc_review_queue() q WHERE q.user_id = p_user::uuid AND q.kind::text = p_kind;
$fn$;
-- The officer's decision on somebody's waiting step.
CREATE FUNCTION pg_temp.decide(p_key text, p_user text, p_kind text, p_decision public.kyc_decision)
RETURNS text LANGUAGE sql AS $fn$
  SELECT public.decide_kyc_step(p_key,
    (SELECT q.step_id FROM public.kyc_review_queue() q
     WHERE q.user_id = p_user::uuid AND q.kind::text = p_kind), p_decision,
    CASE WHEN p_decision = 'rejected' THEN 'document_unreadable' END)::text;
$fn$;

-- ---------------------------------------------------------------------------
-- The first time. Nothing moves before the person says they are ready.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT ok(public.submit_identity_document('key-148-b-number-00001', 'nin', '14800000002') IS NOT NULL,
  'somebody starts with the ID number alone');
RESET ROLE;
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000002'), 'unverified',
  'which does not make them somebody in review: the photo is still to come');

SELECT pg_temp.act('e1480000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT public.submit_identity_document('key-148-a-number-00001', 'nin', '14800000001');
SELECT public.submit_kyc_step('key-148-a-photo-000001', 'id_document_capture',
  ARRAY['e1480000-0000-4000-8000-000000000001/one.jpg']);
SELECT is(public.submit_kyc_for_review('key-148-a-review-00001')::text, 'in_review',
  'somebody else sends the number and the photo, and asks for review');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- B5, V13. The officer's row for the number.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act_admin('e1480000-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.queued('e1480000-0000-4000-8000-000000000001', 'government_id'), '{one.jpg}',
  'the row for the number carries the photo it is checked against');
SELECT is(pg_temp.queued('e1480000-0000-4000-8000-000000000001', 'id_document_capture'), '{one.jpg}',
  'the row for the photo carries it as before');
SELECT is(pg_temp.queued('e1480000-0000-4000-8000-000000000002', 'government_id'), '{}',
  'and somebody who has sent no photo has none: not missing, and not anybody else''s');
SELECT is(pg_temp.decide('key-148-dec-a-photo-01', 'e1480000-0000-4000-8000-000000000001',
            'id_document_capture', 'approved'), 'verified', 'the officer approves the photo first');
SELECT is(pg_temp.queued('e1480000-0000-4000-8000-000000000001', 'id_document_capture'), NULL,
  'so it leaves the queue');
SELECT is(pg_temp.queued('e1480000-0000-4000-8000-000000000001', 'government_id'), '{one.jpg}',
  'and the row for the number still carries it');
SELECT is(public.request_document_access(
            (SELECT q.upload_refs[1] FROM public.kyc_review_queue() q
             WHERE q.user_id = 'e1480000-0000-4000-8000-000000000001'
               AND q.kind = 'government_id'), 'kyc_review'),
  'e1480000-0000-4000-8000-000000000001/one.jpg', 'the officer can open it from there');
SELECT is(pg_temp.decide('key-148-dec-a-numb-01', 'e1480000-0000-4000-8000-000000000001',
            'government_id', 'rejected'), 'rejected', 'and refuses the number, which is not the one on it');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM audit.kyc_access k
           WHERE k.officer_id = 'e1480000-0000-4000-8000-000000000003'
             AND k.subject_id = 'e1480000-0000-4000-8000-000000000001'), 1,
  'opening it was written down');
SELECT pg_temp.act_admin('e1480000-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.kyc_review_queue()), 0,
  'an officer for another country sees no row, and so no photo');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- V16. Sent again.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000001'), 'rejected',
  'the person is told they were refused');
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT public.submit_identity_document('key-148-a-number-00002', 'nin', '14800000011');
RESET ROLE;
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000001'), 'in_review',
  'and in review again as soon as they send the right number');
SELECT pg_temp.act_admin('e1480000-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.queued('e1480000-0000-4000-8000-000000000001', 'government_id'), '{one.jpg}',
  'the officer sees the photo approved earlier beside the new number');
SELECT pg_temp.decide('key-148-dec-a-numb-02', 'e1480000-0000-4000-8000-000000000001',
  'government_id', 'approved');
RESET ROLE;
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000001'), 'verified',
  'both approved, they are verified');

-- ADR-0062: somebody verified who sends an approved step again keeps their standing meanwhile.
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT public.submit_kyc_step('key-148-a-photo-000002', 'id_document_capture',
  ARRAY['e1480000-0000-4000-8000-000000000001/two.jpg']);
RESET ROLE;
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000001'), 'verified',
  'a newer photo from somebody verified does not take that away while it waits');
SELECT pg_temp.act_admin('e1480000-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT pg_temp.decide('key-148-dec-a-photo-02', 'e1480000-0000-4000-8000-000000000001',
  'id_document_capture', 'rejected');
RESET ROLE;
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT public.submit_identity_document('key-148-a-number-00003', 'nin', '14800000011');
RESET ROLE;
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000001'), 'rejected',
  'the approved number sent again does not answer for a refused photo');
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT public.submit_kyc_step('key-148-a-photo-000003', 'id_document_capture',
  ARRAY['e1480000-0000-4000-8000-000000000001/three.jpg']);
RESET ROLE;
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000001'), 'in_review',
  'a new photo does');

-- Both refused: one of them sent again is half an answer.
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT public.submit_kyc_step('key-148-b-photo-000001', 'id_document_capture',
  ARRAY['e1480000-0000-4000-8000-000000000002/other.jpg']);
RESET ROLE;
SELECT pg_temp.act_admin('e1480000-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT pg_temp.decide('key-148-dec-b-photo-01', 'e1480000-0000-4000-8000-000000000002',
  'id_document_capture', 'rejected');
SELECT pg_temp.decide('key-148-dec-b-numb-01', 'e1480000-0000-4000-8000-000000000002',
  'government_id', 'rejected');
RESET ROLE;
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT public.submit_identity_document('key-148-b-number-00002', 'nin', '14800000022');
RESET ROLE;
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000002'), 'rejected',
  'with both refused, a new number alone leaves them refused: the photo is still to be sent');
SELECT pg_temp.act_admin('e1480000-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.queued('e1480000-0000-4000-8000-000000000002', 'government_id'), '{other.jpg}',
  'the officer still sees the photo on file, refused as it was');
RESET ROLE;
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT public.submit_kyc_step('key-148-b-photo-000002', 'id_document_capture',
  ARRAY['e1480000-0000-4000-8000-000000000002/other.jpg']);
RESET ROLE;
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000002'), 'in_review',
  'and both sent, they are in review');

-- Somebody left on "rejected" by the version before this one, with everything already waiting.
UPDATE public.profiles SET provider_verification = 'rejected'
WHERE user_id = 'e1480000-0000-4000-8000-000000000002';
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT public.submit_identity_document('key-148-b-number-00003', 'nin', '14800000022');
RESET ROLE;
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000002'), 'in_review',
  'sending the same number again puts right a standing left behind earlier');

-- A document that ran out. Only a police clearance has an end date, where a country asks for one.
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('kyc_steps_provider', 'NG', '["government_id", "police_clearance"]', true);
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT public.record_consent('criminal_record_check', true, 'key-148-a-consent-0001');
SELECT public.submit_police_clearance('key-148-a-police-00001', 'PC-148-1',
  (now() - interval '1 month')::date, (now() - interval '1 day')::date);
RESET ROLE;
SELECT pg_temp.act_admin('e1480000-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT pg_temp.decide('key-148-dec-a-police-1', 'e1480000-0000-4000-8000-000000000001',
  'police_clearance', 'approved');
RESET ROLE;
SELECT is(private.expire_kyc_documents(), 1, 'a police clearance runs out');
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000001'), 'expired',
  'and the standing with it');
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT public.submit_police_clearance('key-148-a-police-00002', 'PC-148-2',
  (now() - interval '1 month')::date, (now() + interval '2 months')::date);
RESET ROLE;
SELECT is(pg_temp.standing('e1480000-0000-4000-8000-000000000001'), 'in_review',
  'a new one puts them back in review');

-- ---------------------------------------------------------------------------
-- P3. Where the shape of a number is certain, a number of another shape is refused. The BVN and the
-- voter's card left Nigeria's list (20261230210500), so theirs is asked of the rule itself.
-- ---------------------------------------------------------------------------
SELECT ok(NOT private.identity_number_fits('NG', 'bvn', '2230000148'), 'a BVN of ten digits is none');
SELECT ok(private.identity_number_fits('NG', 'bvn', '22300000148'), 'eleven digits are a BVN');
SELECT ok(private.identity_number_fits('NG', 'voters_card', '90F5B148'),
  'a voter''s card has letters and all');
CREATE FUNCTION pg_temp.send(p_key text, p_kind text, p_number text) RETURNS text
LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM public.submit_identity_document(p_key, p_kind, p_number);
  RETURN 'taken';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || ' ' || SQLERRM;
END $fn$;
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.send('key-148-c-refused-000' || v.n, v.kind, v.number),
          '22023 ERR_INVALID_ARGUMENT', v.why)
FROM (VALUES
  (1, 'nin', '12345', 'a NIN of five digits is refused'),
  (2, 'nin', '1480000003', 'so is one of ten'),
  (3, 'nin', '148000000033', 'one of twelve'),
  (4, 'nin', '1480000000A', 'one with a letter in it'),
  (5, 'national_id', '12345', 'and one the app calls by another name')) v (n, kind, number, why)
ORDER BY v.n;
RESET ROLE;
SELECT is((SELECT count(*)::int FROM kyc.identity_documents d
           WHERE d.user_id = 'e1480000-0000-4000-8000-000000000005')
          + (SELECT count(*)::int FROM kyc.kyc_steps s
             WHERE s.user_id = 'e1480000-0000-4000-8000-000000000005'), 0,
  'and nothing goes on file or to an officer');
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.send('key-148-c-taken-00000' || v.n, v.kind, v.number), 'taken', v.why)
FROM (VALUES
  (1, 'passport', 'A1480000', 'a passport is taken as it was, letters and all'),
  (2, 'drivers_licence', 'ABC148', 'and a driver''s licence'),
  (3, 'nin', '1480-0000 003', 'eleven digits are a NIN, however they are spaced'))
  v (n, kind, number, why)
ORDER BY v.n;
SELECT is(pg_temp.send('key-148-c-refused-0007', 'nin', '14800'), '22023 ERR_INVALID_ARGUMENT',
  'a wrong one sent later is refused');
RESET ROLE;
SELECT is((SELECT d.id_type || ' ' || private.open('identity_number', d.id_number_ciphertext,
                                                   'identity_document:' || d.id)
           FROM kyc.identity_documents d
           WHERE d.user_id = 'e1480000-0000-4000-8000-000000000005'), 'nin 14800000003',
  'and leaves the good one on file');
SELECT pg_temp.act('e1480000-0000-4000-8000-000000000006');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.send('key-148-d-taken-000001', 'nin', '119988001234'), 'taken',
  'Rwanda''s ID number is not held to a length: the format of its new ID is not published');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
