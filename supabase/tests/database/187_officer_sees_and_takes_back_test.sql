-- The officer's side of the provider's ID (migrations 20261230210200 to 20261230210600, ADR-0070):
-- a person's own profile says which ID is on file, the officer sees the whole ID on one page even
-- when one half is decided, an approval can be taken back, and what was decided is listed for 90
-- days, for a suspended provider longer. What an approval taken back does to somebody at work is held against what a document that
-- ran out does, because it is meant to be the same. At the end, the kinds of ID Nigeria and Rwanda
-- take.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(161);

CREATE FUNCTION pg_temp.uid(p_user integer) RETURNS uuid LANGUAGE sql IMMUTABLE AS $fn$
  SELECT ('e1870000-0000-4000-8000-' || lpad(p_user::text, 12, '0'))::uuid;
$fn$;

-- One call as it reaches the server: signed in as that person, in the role the API uses. With
-- `p_code_ago` it is a staff session whose authenticator code was entered that long ago. Answers
-- the result, or the code of the refusal with its detail.
CREATE FUNCTION pg_temp.call(p_user integer, p_sql text, p_code_ago interval DEFAULT NULL)
RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_result text;
  v_detail text;
BEGIN
  PERFORM set_config('request.jwt.claims', (
    jsonb_build_object('sub', pg_temp.uid(p_user), 'role', 'authenticated')
    || CASE WHEN p_code_ago IS NULL THEN '{"aal": "aal1"}'
            ELSE jsonb_build_object('aal', 'aal2', 'amr', jsonb_build_array(jsonb_build_object(
                   'method', 'totp',
                   'timestamp', extract(epoch FROM now() - p_code_ago)::bigint))) END)::text, true);
  SET LOCAL ROLE authenticated;
  EXECUTE p_sql INTO v_result;
  RESET ROLE;
  RETURN v_result;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
  RETURN SQLERRM || coalesce(' (' || nullif(v_detail, '') || ')', '');
END $fn$;
-- The same for staff who have just entered their code.
CREATE FUNCTION pg_temp.staff(p_user integer, p_sql text) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.call(p_user, p_sql, interval '0');
$fn$;

CREATE FUNCTION pg_temp.step(p_user integer, p_kind text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT s.id FROM kyc.kyc_steps s WHERE s.user_id = pg_temp.uid(p_user) AND s.kind::text = p_kind;
$fn$;
CREATE FUNCTION pg_temp.form(
  p_user integer, p_key text, p_type text, p_number text, p_file text,
  p_first text DEFAULT NULL, p_last text DEFAULT NULL, p_born text DEFAULT NULL)
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.call(p_user, format(
    $$SELECT (a ->> 'number_status') || ' / ' || (a ->> 'photo_status')
      FROM public.submit_identity(%L, %L, %L, %L, %L, %L, %L) a$$,
    'key-187-form-' || p_key, p_type, p_number, pg_temp.uid(p_user) || '/' || p_file,
    p_first, p_last, p_born));
$fn$;
CREATE FUNCTION pg_temp.decide(p_officer integer, p_key text, p_user integer, p_kind text,
                               p_decision text, p_reason text DEFAULT NULL)
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.staff(p_officer, format(
    $$SELECT public.decide_kyc_step(%L, %L, %L, %L)::text$$, 'key-187-decide-' || p_key,
    pg_temp.step(p_user, p_kind), p_decision, p_reason));
$fn$;
-- For the approval that stands now. A step nobody decided has none, so any time will do there.
CREATE FUNCTION pg_temp.take_back(p_officer integer, p_key text, p_step uuid,
                                  p_reason text DEFAULT 'kycRejectMismatch',
                                  p_code_ago interval DEFAULT interval '0')
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.call(p_officer, format(
    $$SELECT public.reopen_kyc_step(%L, %L, %L, %L)::text$$, 'key-187-back-' || p_key, p_step,
    p_reason,
    coalesce((SELECT s.reviewed_at FROM kyc.kyc_steps s WHERE s.id = p_step), now())),
    p_code_ago);
$fn$;
-- The same as the console sends it: with the `reviewed_at` its list shows for that approval.
CREATE FUNCTION pg_temp.take_back_listed(p_officer integer, p_key text, p_step uuid, p_reviewed_at text)
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.staff(p_officer, format(
    $$SELECT public.reopen_kyc_step(p_idempotency_key => %L, p_step_id => %L,
        p_reason_key => 'kycRejectMismatch', p_reviewed_at => %L)::text$$,
    'key-187-listed-' || p_key, p_step, p_reviewed_at));
$fn$;
CREATE FUNCTION pg_temp.listed(p_officer integer, p_step uuid) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.staff(p_officer, format(
    $$SELECT to_jsonb(d) ->> 'reviewed_at' FROM public.kyc_decided_steps() d WHERE d.step_id = %L$$,
    p_step));
$fn$;
-- The officer's page on one step.
CREATE FUNCTION pg_temp.page(p_officer integer, p_step uuid, p_reason text DEFAULT 'kyc_review')
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.staff(p_officer,
    format($$SELECT public.get_kyc_step_payload(%L, %L)::text$$, p_step, p_reason));
$fn$;
-- What was written down about somebody's papers, oldest first.
CREATE FUNCTION pg_temp.opened(p_user integer) RETURNS text[] LANGUAGE sql AS $fn$
  SELECT coalesce(array_agg(a.upload_ref ORDER BY a.id), '{}') FROM audit.kyc_access a
  WHERE a.subject_id = pg_temp.uid(p_user);
$fn$;
CREATE FUNCTION pg_temp.standing(p_user integer) RETURNS text LANGUAGE sql AS $fn$
  SELECT p.provider_verification || ' / ' || private.provider_status(p.user_id)
  FROM public.profiles p WHERE p.user_id = pg_temp.uid(p_user);
$fn$;
-- A person's own rows for the two halves of an ID: "status, kind of ID".
CREATE FUNCTION pg_temp.own_profile(p_user integer, p_mode text DEFAULT 'provider')
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.call(p_user, format(
    $$SELECT string_agg(concat_ws(', ', k.status, k.id_type), ' / ' ORDER BY k.kind)
      FROM public.get_my_kyc_profile(%L) k
      WHERE k.kind IN ('government_id', 'id_document_capture')$$, p_mode));
$fn$;

INSERT INTO auth.users (id, phone, email)
SELECT pg_temp.uid(n), '23480001870' || lpad(n::text, 2, '0'),
       CASE WHEN n BETWEEN 20 AND 29 THEN 'staff' || n || '@example.com' END
FROM generate_series(1, 29) n;
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id IN (SELECT pg_temp.uid(n) FROM generate_series(1, 29) n);
-- 11 and 12 live in Rwanda.
UPDATE public.profiles SET country_code = 'RW'
WHERE user_id IN (pg_temp.uid(11), pg_temp.uid(12));
-- 10 has not said where they live.
UPDATE public.profiles SET country_code = NULL WHERE user_id = pg_temp.uid(10);
UPDATE public.profiles SET display_name = 'Officer One' WHERE user_id = pg_temp.uid(20);
UPDATE public.profiles SET display_name = '  Ada N.  ' WHERE user_id = pg_temp.uid(1);
INSERT INTO public.provider_profiles (user_id)
SELECT pg_temp.uid(n) FROM generate_series(1, 20) n;
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  (pg_temp.uid(20), ARRAY['verification_officer']::public.admin_role[], NULL),
  (pg_temp.uid(21), ARRAY['verification_officer']::public.admin_role[], NULL),
  (pg_temp.uid(22), ARRAY['verification_officer']::public.admin_role[], ARRAY['RW']::char(2)[]),
  (pg_temp.uid(23), ARRAY['support_agent', 'finance_officer', 'dispute_officer']::public.admin_role[],
   NULL),
  (pg_temp.uid(24), ARRAY['super_admin']::public.admin_role[], NULL),
  (pg_temp.uid(25), ARRAY['country_admin']::public.admin_role[], ARRAY['RW']::char(2)[]),
  (pg_temp.uid(26), ARRAY['country_admin']::public.admin_role[], ARRAY['NG']::char(2)[]);
INSERT INTO storage.objects (bucket_id, name)
SELECT 'kyc-docs', pg_temp.uid(n) || '/' || f
FROM generate_series(1, 20) n, unnest(ARRAY['front.jpg', 'second.jpg']) f;
DELETE FROM public.remote_config WHERE key = 'kyc_steps_provider';
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible)
VALUES ('kyc.id_details', 'NG', true, 100, true);

-- ---------------------------------------------------------------------------
-- What a person's own profile says about the ID that is on file.
-- ---------------------------------------------------------------------------
SELECT is(pg_get_function_result('public.get_my_kyc_profile(public.user_mode)'::regprocedure),
  'TABLE(kind kyc_step_kind, status kyc_step_status, rejection_reason_key text, '
  || 'attempt_count smallint, expires_at timestamp with time zone, required boolean, '
  || 'submitted_at timestamp with time zone, reviewed_at timestamp with time zone, '
  || 'overall_status verification_status, submitted_for_review_at timestamp with time zone, '
  || 'id_type text)', 'the ten answers an installed app reads, and one more at the end');
SELECT is(pg_temp.own_profile(2), 'not_started / not_started', 'nothing sent, nothing said');
SELECT ok(pg_temp.call(2,
  $$SELECT public.submit_identity_document('key-187-number-two01', 'driversLicense', 'ABC187002')$$)
  !~ 'ERR_', 'somebody sends a number and no photo');
SELECT is(pg_temp.own_profile(2), 'in_progress, drivers_licence / not_started',
  'their profile says that the photo is missing, and which ID it has to show');
SELECT is(pg_temp.own_profile(2, 'customer'), 'in_review, drivers_licence',
  'and names the ID in the other mode as well');
SELECT is(pg_temp.call(3, format(
  $$SELECT public.submit_kyc_step('key-187-photo-three1', 'id_document_capture', %L)::text$$,
  ARRAY[pg_temp.uid(3) || '/front.jpg'])), 'in_review', 'somebody else sends a photo and no number');
SELECT is(pg_temp.own_profile(3), 'not_started / in_review',
  'theirs says that the number is missing, and names no ID');
SELECT ok(pg_temp.call(2, $$SELECT string_agg(k::text, ' ') FROM public.get_my_kyc_profile('provider') k$$)
          !~* '187002', 'the number is never in it');

-- ---------------------------------------------------------------------------
-- The officer's page. Person 1 sends the whole form with the switch on.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.form(1, 'one', 'nin', '18700000001', 'front.jpg', 'Ada', 'Nwosu', '1992-03-04'),
  'in_review / in_review', 'person 1 sends the number, the photo, the name and the birth date');
CREATE FUNCTION pg_temp.whole_id(p_number_status text, p_photo_status text) RETURNS jsonb
LANGUAGE sql AS $fn$
  SELECT jsonb_build_object(
    'id_type', 'nin', 'id_number', '18700000001', 'issuing_country', 'NG',
    'issuing_country_given', false, 'number_on_another_account', false,
    'first_name', 'Ada', 'last_name', 'Nwosu', 'date_of_birth', '1992-03-04',
    'number', jsonb_build_object('step_id', pg_temp.step(1, 'government_id'),
      'status', p_number_status, 'reason_key', NULL, 'submitted_at', now(),
      'reviewed_at', CASE WHEN p_number_status = 'verified' THEN now() END),
    'photo', jsonb_build_object('step_id', pg_temp.step(1, 'id_document_capture'),
      'status', p_photo_status, 'reason_key', NULL, 'submitted_at', now(),
      'reviewed_at', CASE WHEN p_photo_status = 'verified' THEN now() END,
      'upload_refs', jsonb_build_array(pg_temp.uid(1) || '/front.jpg')));
$fn$;
SELECT is(pg_temp.page(20, pg_temp.step(1, 'id_document_capture'))::jsonb,
  pg_temp.whole_id('in_review', 'in_review'), 'the page of the photo shows all of it together');
SELECT is(pg_temp.opened(1), ARRAY['payload:government_id', 'payload:id_details'],
  'and the number is written down as opened, and the name with the birth date too');
SELECT is((SELECT array_agg(l.actor_id || ' ' || l.target_id || ' ' || l.reason_code ORDER BY l.id)
           FROM audit.log l
           WHERE l.action = 'kyc.payload_access' AND l.after ->> 'subject_id' = pg_temp.uid(1)::text),
  ARRAY[pg_temp.uid(20) || ' ' || pg_temp.uid(1) || ':government_id kyc_review',
        pg_temp.uid(20) || ' ' || pg_temp.uid(1) || ':id_details kyc_review'],
  'in both books, with the officer and the reason');
SELECT is((SELECT count(*)::int FROM audit.log l
           WHERE to_jsonb(l)::text ~* 'nwosu|18700000001|1992-03-04'), 0,
  'which say that it was opened and not what it is');
SELECT is(pg_temp.page(20, pg_temp.step(1, 'government_id'))::jsonb,
  pg_temp.whole_id('in_review', 'in_review'), 'the page of the number shows the same');
SELECT is(cardinality(pg_temp.opened(1)), 4, 'and is written down the same way');

SELECT is(pg_temp.decide(20, 'one-number', 1, 'government_id', 'approved'), 'verified',
  'the number is approved first');
SELECT is(pg_temp.page(20, pg_temp.step(1, 'id_document_capture'))::jsonb,
  pg_temp.whole_id('verified', 'in_review'),
  'and the photo that still waits is judged with the number, the name and the birth date beside it');

-- Who may not.
SELECT is(pg_temp.page(23, pg_temp.step(1, 'id_document_capture')), 'ERR_PERMISSION_DENIED',
  'support, finance and dispute staff do not open it');
SELECT is(pg_temp.page(22, pg_temp.step(1, 'id_document_capture')), 'ERR_PERMISSION_DENIED',
  'nor does an officer for another country');
SELECT is(pg_temp.call(1, format($$SELECT public.get_kyc_step_payload(%L, 'mine')$$,
                                 pg_temp.step(1, 'id_document_capture'))),
  'ERR_PERMISSION_DENIED', 'nor the person it belongs to');
SELECT is(pg_temp.call(20, format($$SELECT public.get_kyc_step_payload(%L, 'kyc_review')$$,
                                  pg_temp.step(1, 'id_document_capture'))),
  'ERR_PERMISSION_DENIED', 'nor an officer who signed in without the second step');
SELECT is(pg_temp.call(20, format($$SELECT public.get_kyc_step_payload(%L, 'kyc_review')$$,
                                  pg_temp.step(1, 'id_document_capture')), interval '10 minutes'),
  'ERR_REAUTH_REQUIRED', 'or whose code is ten minutes old');
SELECT is(pg_temp.page(20, pg_temp.step(1, 'id_document_capture'), ' '), 'ERR_INVALID_ARGUMENT',
  'or who does not say why');
SELECT is(cardinality(pg_temp.opened(1)), 6, 'and none of them left a line that says it was opened');

-- Somebody without a country is nobody's but the staff's who work for every country.
SELECT is(pg_temp.call(10, format(
  $$SELECT public.submit_kyc_step('key-187-photo-ten001', 'id_document_capture', %L)::text$$,
  ARRAY[pg_temp.uid(10) || '/front.jpg'])), 'in_review',
  'somebody who has not said where they live sends a photo');
SELECT is(pg_temp.page(22, pg_temp.step(10, 'id_document_capture')), 'ERR_PERMISSION_DENIED',
  'an officer for one country does not open it');
SELECT is(pg_temp.decide(22, 'ten-photo', 10, 'id_document_capture', 'approved'),
  'ERR_PERMISSION_DENIED', 'just as they do not decide it');
SELECT is((SELECT array_agg(pg_temp.page(n, pg_temp.step(10, 'id_document_capture'))::jsonb
                            #>> '{photo,upload_refs,0}') FROM unnest(ARRAY[20, 24]) n),
  array_fill(pg_temp.uid(10) || '/front.jpg', ARRAY[2]),
  'an officer for every country does, and a super admin');

-- Half an ID, and one without a name.
SELECT is((pg_temp.page(20, pg_temp.step(2, 'government_id'))::jsonb)
          - ARRAY['number', 'issuing_country'],
  '{"id_type": "drivers_licence", "id_number": "ABC187002", "issuing_country_given": false,
    "number_on_another_account": false, "first_name": null, "last_name": null,
    "date_of_birth": null, "photo": null}'::jsonb,
  'a number without a photo and without a name says so');
SELECT is(pg_temp.opened(2), ARRAY['payload:government_id'],
  'and no name is written down as opened where there is none');
SELECT is((pg_temp.page(20, pg_temp.step(3, 'id_document_capture'))::jsonb) - 'photo',
  '{"id_type": null, "id_number": null, "issuing_country": null, "issuing_country_given": null,
    "number_on_another_account": false, "first_name": null, "last_name": null,
    "date_of_birth": null, "number": null}'::jsonb,
  'a photo without a number has a page as well');
SELECT is(pg_temp.page(20, pg_temp.step(3, 'id_document_capture'))::jsonb #>> '{photo,upload_refs,0}',
  pg_temp.uid(3) || '/front.jpg', 'with the photo');
SELECT is(pg_temp.opened(3), '{}'::text[], 'and nothing was opened');

SELECT is(pg_temp.form(4, 'four', 'nin', '18700000004', 'front.jpg', 'Uche', 'Obi', '1980-01-01'),
  'in_review / in_review', 'person 4 sends a form');
SELECT is(pg_temp.decide(20, 'four-number', 4, 'government_id', 'rejected', 'kycRejectMismatch'),
  'rejected', 'and the number is refused');
SELECT is(pg_temp.page(20, pg_temp.step(4, 'government_id')), NULL,
  'the page of a refused number is empty, as before');
SELECT is((SELECT ARRAY[p ->> 'id_number', p ->> 'last_name', p #>> '{number,status}',
                        p #>> '{number,reason_key}', p #>> '{photo,status}']
           FROM (SELECT pg_temp.page(20, pg_temp.step(4, 'id_document_capture'))::jsonb) t(p)),
  ARRAY[NULL, NULL, 'rejected', 'kycRejectMismatch', 'in_review'],
  'the page of the photo says that it was refused and why, and shows none of it');
SELECT is(pg_temp.opened(4), '{}'::text[], 'so nothing was opened there either');
SELECT is(pg_temp.own_profile(4), 'rejected / in_review', 'and the person is asked for any ID again');

INSERT INTO kyc.kyc_steps (user_id, kind, status, upload_refs, submitted_at)
VALUES (pg_temp.uid(4), 'vehicle_documents', 'in_review', '{}', now());
SELECT is(pg_temp.page(20, pg_temp.step(4, 'vehicle_documents')), NULL,
  'a step that is no ID answers what it did');

-- One passport number, issued by two countries.
SELECT is((
  SELECT array_agg(pg_temp.call(v.who, format(
           $$SELECT public.submit_identity(p_idempotency_key => %L, p_id_type => %L,
               p_id_number => 'B1870008', p_photo_path => %L, p_first_name => 'Efe',
               p_last_name => 'Ali', p_date_of_birth => '1988-08-08',
               p_issuing_country => %L) ->> 'issuing_country'$$,
           'key-187-issued-to-' || v.who, v.kind, pg_temp.uid(v.who) || '/front.jpg', v.country))
         ORDER BY v.who)
  FROM (VALUES (8, 'passport', 'NG'), (9, 'passport', 'GH'), (17, 'drivers_licence', 'GH'))
       AS v(who, kind, country)), ARRAY['NG', 'GH', 'GH'],
  'two people send one passport number, each from another country, and one has it on a licence');
SELECT is((
  SELECT array_agg(concat_ws(' ', p ->> 'issuing_country', p ->> 'issuing_country_given',
                             p ->> 'number_on_another_account') ORDER BY v.who)
  FROM (VALUES (8, 'government_id'), (9, 'id_document_capture'), (17, 'government_id'))
       AS v(who, kind)
  CROSS JOIN LATERAL (SELECT pg_temp.page(20, pg_temp.step(v.who, v.kind))::jsonb) t(p)),
  ARRAY['NG true true', 'GH true true', 'GH true false'],
  'the officer sees the country each one named, and that the passport number is there twice');

-- ---------------------------------------------------------------------------
-- Taking an approval back: who may not, and what cannot be.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.decide(20, 'one-photo', 1, 'id_document_capture', 'approved'), 'verified',
  'person 1 is approved whole');
SELECT is(pg_temp.standing(1), 'verified / approved', 'and is a verified provider');
SELECT is((SELECT count(*)::int FROM kyc.kyc_steps s
           WHERE s.user_id = pg_temp.uid(1) AND s.expires_at IS NOT NULL), 0,
  'whose approval has no end that nobody decided on');
SELECT is(pg_temp.page(20, pg_temp.step(1, 'government_id'))::jsonb,
  pg_temp.whole_id('verified', 'verified'), 'whose ID can still be opened, decided or not');
SELECT ok(NOT has_function_privilege('anon', 'public.reopen_kyc_step(text,uuid,text,timestamptz)',
                                     'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.kyc_decided_steps(integer,timestamptz)', 'EXECUTE'),
  'nobody comes near it without an account');
SELECT is(pg_temp.take_back(1, 'self-aal1', pg_temp.step(1, 'government_id'), p_code_ago => NULL),
  'ERR_PERMISSION_DENIED', 'the person does not take their own approval back');
SELECT is(pg_temp.take_back(23, 'support', pg_temp.step(1, 'government_id')),
  'ERR_PERMISSION_DENIED', 'nor do support, finance and dispute staff');
SELECT is(pg_temp.take_back(22, 'abroad', pg_temp.step(1, 'government_id')),
  'ERR_PERMISSION_DENIED', 'nor an officer for another country');
SELECT is(pg_temp.take_back(25, 'abroad-2', pg_temp.step(1, 'government_id')),
  'ERR_PERMISSION_DENIED', 'nor the country''s own administrator, of another country');
SELECT is(pg_temp.take_back(20, 'aal1', pg_temp.step(1, 'government_id'), p_code_ago => NULL),
  'ERR_PERMISSION_DENIED', 'an officer needs the second step');
SELECT is(pg_temp.take_back(20, 'stale', pg_temp.step(1, 'government_id'),
                            p_code_ago => interval '6 minutes'),
  'ERR_REAUTH_REQUIRED', 'and a code from the last five minutes');
SELECT is((SELECT array_agg(pg_temp.take_back(20, 'reason' || n, pg_temp.step(1, 'government_id'), r)
                            ORDER BY n)
           FROM unnest(ARRAY[NULL, '', 'because', 'kycRejectFailedLiveness', 'document_unreadable'])
                WITH ORDINALITY AS t(r, n)),
  array_fill('ERR_INVALID_ARGUMENT (reason_key)'::text, ARRAY[5]),
  'and one of the four reasons, which every app has words for');
SELECT is((SELECT p.pronargdefaults FROM pg_proc p
           WHERE p.oid = 'public.reopen_kyc_step(text,uuid,text,timestamptz)'::regprocedure),
  0::smallint, 'nobody can leave out which approval is meant');
SELECT is(pg_temp.take_back_listed(20, 'no-time', pg_temp.step(1, 'government_id'), NULL),
  'ERR_INVALID_ARGUMENT (reviewed_at)', 'and saying that one does not know is refused');
SELECT is(pg_temp.take_back(20, 'unknown', gen_random_uuid()), 'ERR_KYC_STEP_INVALID',
  'a step nobody knows cannot be taken back');
SELECT is(pg_temp.take_back(20, 'waiting', pg_temp.step(4, 'id_document_capture')),
  'ERR_ILLEGAL_TRANSITION', 'nor one that waits');
SELECT is(pg_temp.take_back(20, 'refused', pg_temp.step(4, 'government_id')),
  'ERR_ILLEGAL_TRANSITION', 'nor one that is refused already');
INSERT INTO kyc.kyc_steps (user_id, kind, status, reviewed_at)
VALUES (pg_temp.uid(4), 'provider_facial', 'verified', now()),
       (pg_temp.uid(4), 'payout_account', 'verified', now());
SELECT is(pg_temp.take_back(20, 'face', pg_temp.step(4, 'provider_facial')), 'ERR_KYC_STEP_INVALID',
  'nor a face check, which no officer gave');
SELECT is(pg_temp.take_back(20, 'payout', pg_temp.step(4, 'payout_account')), 'ERR_KYC_STEP_INVALID',
  'nor a payout account, which is not sent here');

-- An officer who drives as well, and an account an officer opened for somebody.
SELECT is(pg_temp.form(20, 'officer', 'nin', '18700000020', 'front.jpg', 'Olu', 'Ojo', '1980-01-01'),
  'in_review / in_review', 'an officer sends an ID of their own');
SELECT is(pg_temp.decide(21, 'officer-number', 20, 'government_id', 'approved'), 'verified',
  'which another officer approves');
SELECT is(pg_temp.take_back(20, 'own', pg_temp.step(20, 'government_id')), 'ERR_PERMISSION_DENIED',
  'their own approval is not theirs to take back');
SELECT is(pg_temp.page(20, pg_temp.step(20, 'id_document_capture')), 'ERR_PERMISSION_DENIED',
  'nor is their own ID theirs to open');
INSERT INTO public.admin_onboardings (user_id, account_kind, purpose, country_code, onboarded_by)
VALUES (pg_temp.uid(1), 'individual', 'provider', 'NG', pg_temp.uid(21));
SELECT is(pg_temp.take_back(21, 'onboarded', pg_temp.step(1, 'government_id')),
  'ERR_PERMISSION_DENIED (you onboarded this account)',
  'nor that of an account they opened, as when it was decided');
SELECT is(pg_temp.standing(1) || ', ' || (
    SELECT count(*) FROM audit.log l WHERE l.action = 'kyc.reopen_step') || ', ' || (
    SELECT count(*) FROM public.notifications n
    WHERE n.user_id = pg_temp.uid(1) AND n.body_key = 'notifKycRejectedBody'),
  'verified / approved, 0, 0', 'after all of that person 1 is what they were, and was told nothing');

-- ---------------------------------------------------------------------------
-- What it does to somebody at work, beside what a document that ran out does. Person 6 is
-- verified like person 1, and theirs runs out.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.form(6, 'six', 'nin', '18700000006', 'front.jpg', 'Kemi', 'Ola', '1985-06-07'),
  'in_review / in_review', 'person 6 sends a form');
SELECT is(pg_temp.decide(20, 'six-number', 6, 'government_id', 'approved') || ' '
          || pg_temp.decide(20, 'six-photo', 6, 'id_document_capture', 'approved'),
  'verified verified', 'and is approved whole');

UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code = 'NG';
UPDATE public.service_categories SET proof_requirements = '{}'::jsonb
WHERE key = 'personal_assistance';
INSERT INTO public.provider_services (provider_id, category_id)
SELECT pg_temp.uid(n), c.id FROM public.service_categories c, unnest(ARRAY[1, 6]) n
WHERE c.key = 'personal_assistance';
CREATE FUNCTION pg_temp.open_errand(p_tag text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
BEGIN
  v_request := pg_temp.call(5, format(
    $$SELECT public.create_request(p_idempotency_key => %L, p_category_key => 'personal_assistance',
        p_description => 'Collect the documents', p_pickup_label => 'Ikeja',
        p_pickup_lat => 6.6018, p_pickup_lng => 3.3515)$$, 'key-187-req-' || p_tag))::uuid;
  PERFORM pg_temp.call(5, format($$SELECT public.publish_request(%L, %L)$$,
    v_request, 'key-187-publish-' || p_tag));
  RETURN v_request;
END $fn$;
-- An errand of that provider, agreed.
CREATE FUNCTION pg_temp.agreed_errand(p_provider integer, p_tag text) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid := pg_temp.open_errand(p_tag);
  v_offer   uuid;
BEGIN
  v_offer := pg_temp.call(p_provider, format($$SELECT public.create_offer(%L, %L, 1000000)$$,
    'key-187-offer-' || p_tag, v_request))::uuid;
  PERFORM pg_temp.call(5, format($$SELECT public.accept_offer(%L, %L)$$,
    'key-187-accept-' || p_tag, v_offer));
  RETURN v_request;
END $fn$;
-- And one that is paid as well.
CREATE FUNCTION pg_temp.paid_errand(p_provider integer, p_tag text) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid := pg_temp.agreed_errand(p_provider, p_tag);
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.call(5, format($$SELECT public.start_payment(%L, %L, 'card')::text$$,
    'key-187-pay-' || p_tag, v_request));
  SELECT p.id, p.amount_minor INTO v_payment, v_amount FROM public.payments p
  WHERE p.request_id = v_request;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-187-' || p_tag, NULL);
  PERFORM private.capture_payment('flutterwave', 'suskii-187-' || p_tag, v_amount, 'NGN',
    private.apply_bps(v_amount, 140), 'ch-187-' || p_tag);
  RETURN v_request;
END $fn$;
CREATE TEMP TABLE errand (provider integer PRIMARY KEY, id uuid);
INSERT INTO errand VALUES (1, pg_temp.paid_errand(1, 'one00001')), (6, pg_temp.paid_errand(6, 'six00001'));
CREATE TEMP TABLE waiting AS SELECT pg_temp.open_errand('open0001') AS id;
SELECT is((SELECT array_agg(r.status::text) FROM public.requests r JOIN errand e ON e.id = r.id),
  ARRAY['assigned', 'assigned'], 'both have a paid errand');
CREATE TEMP TABLE unpaid (provider integer PRIMARY KEY, id uuid);
INSERT INTO unpaid VALUES (1, pg_temp.agreed_errand(1, 'one00002')), (6, pg_temp.agreed_errand(6, 'six00002'));
SELECT is((SELECT array_agg(r.status::text) FROM public.requests r JOIN unpaid u ON u.id = r.id),
  ARRAY['agreed', 'agreed'], 'one that is agreed and not paid yet');
CREATE TEMP TABLE opened (provider integer PRIMARY KEY, id uuid);
INSERT INTO opened VALUES (1, pg_temp.agreed_errand(1, 'one00003')), (6, pg_temp.agreed_errand(6, 'six00003'));
SELECT pg_temp.call(5, format($$SELECT public.start_payment(%L, %L, 'card')::text$$,
  'key-187-open-000' || o.provider, o.id)) FROM opened o;
SELECT private.record_gateway_checkout(p.id, 'flutterwave', 'suskii-187-open-' || o.provider, NULL)
FROM opened o JOIN public.payments p ON p.request_id = o.id;
SELECT is((SELECT array_agg(r.status::text) FROM public.requests r JOIN opened o ON o.id = r.id),
  ARRAY['payment_pending', 'payment_pending'], 'and one whose payment page is open');

-- Everything a provider is asked for their standing at: going online, sending an offer, the live
-- position and the list of errands.
CREATE FUNCTION pg_temp.new_work(p_provider integer, p_tag text) RETURNS text[]
LANGUAGE sql AS $fn$
  SELECT ARRAY[
    pg_temp.call(p_provider, $$SELECT public.set_online(true)::text$$),
    pg_temp.call(p_provider, format($$SELECT public.create_offer(%L, %L, 900000) IS NOT NULL$$,
      'key-187-new-' || p_tag, (SELECT w.id FROM waiting w))),
    pg_temp.call(p_provider, $$SELECT public.heartbeat(6.6018, 3.3515)::text$$),
    pg_temp.call(p_provider, $$SELECT 'feed ' || count(*) FROM public.provider_feed(20, 50000)$$)];
$fn$;
SELECT is(pg_temp.new_work(1, 'one-before'), ARRAY['true', 'true', 'true', 'feed 1'],
  'while the approval stands person 1 goes online, sends an offer, is seen and is shown errands');

SELECT is(pg_temp.take_back(20, 'one', pg_temp.step(1, 'government_id')), 'rejected',
  'then an officer takes the approval of the number back');
SELECT is(pg_temp.standing(1), 'rejected / rejected', 'the standing falls with it');
SELECT is(pg_temp.own_profile(1), 'rejected / verified',
  'the person is asked for the number again, and the photo keeps its own approval');
SELECT is((SELECT ARRAY[k.rejection_reason_key, k.attempt_count::text, (k.reviewed_at = now())::text]
           FROM (SELECT s.* FROM kyc.kyc_steps s WHERE s.id = pg_temp.step(1, 'government_id')) k),
  ARRAY['kycRejectMismatch', '1', 'true'], 'with the reason');
SELECT is((SELECT count(*)::int FROM kyc.identity_documents d WHERE d.user_id = pg_temp.uid(1)), 0,
  'the number, the name and the birth date are off file');
SELECT is((SELECT array_agg(jsonb_build_object('title', n.title_key, 'body', n.body_key,
                                               'params', n.params, 'link', n.deep_link))
           FROM public.notifications n
           WHERE n.user_id = pg_temp.uid(1) AND n.params ->> 'reason_key' IS NOT NULL),
  ARRAY['{"title": "notifKycRejectedTitle", "body": "notifKycRejectedBody", "link": "/verify",
          "params": {"kind": "government_id", "reason_key": "kycRejectMismatch"}}'::jsonb],
  'the person has one notice, the one a refusal gives');
SELECT is((SELECT array_agg(jsonb_build_object('by', l.actor_id, 'step', l.target_id,
                                               'before', l.before - 'reviewed_at', 'after', l.after,
                                               'reason', l.reason_code))
           FROM audit.log l WHERE l.action = 'kyc.reopen_step'),
  ARRAY[jsonb_build_object('by', pg_temp.uid(20), 'step', pg_temp.step(1, 'government_id'),
    'before', jsonb_build_object('status', 'verified', 'reviewer_id', pg_temp.uid(20)),
    'after', jsonb_build_object('status', 'rejected', 'reviewer_id', pg_temp.uid(20)),
    'reason', 'kycRejectMismatch')],
  'and the audit log one row, with who had approved it');
SELECT is(pg_temp.take_back(20, 'one', pg_temp.step(1, 'government_id')), 'rejected',
  'the same call again has the same answer');
SELECT is(pg_temp.take_back(20, 'one-again', pg_temp.step(1, 'government_id')),
  'ERR_ILLEGAL_TRANSITION', 'and a second one finds nothing to take back');

UPDATE kyc.kyc_steps SET expires_at = now() - interval '1 minute'
WHERE id = pg_temp.step(6, 'government_id');
SELECT is(private.expire_kyc_documents(), 1, 'that night the document of person 6 runs out');
SELECT is(pg_temp.standing(6), 'expired / pending_verification', 'and their standing with it');
SELECT is(pg_temp.new_work(1, 'one-after'),
  ARRAY['ERR_PROVIDER_NOT_VERIFIED', 'ERR_PROVIDER_NOT_VERIFIED', 'ERR_PROVIDER_NOT_VERIFIED',
        'ERR_PROVIDER_NOT_VERIFIED'], 'person 1 takes no new work');
SELECT is(pg_temp.new_work(1, 'one-beside'), pg_temp.new_work(6, 'six-beside'),
  'just as person 6 does not');

-- The errand under way.
CREATE FUNCTION pg_temp.finish_errand(p_provider integer) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid := (SELECT e.id FROM errand e WHERE e.provider = p_provider);
  v_tag     text := lpad(p_provider::text, 8, '0');
  v_pin     text;
BEGIN
  PERFORM pg_temp.call(p_provider, format($$SELECT public.set_job_status(%L, %L, 'en_route')$$,
    'key-187-go-' || v_tag, v_request));
  PERFORM pg_temp.call(p_provider, format(
    $$SELECT public.set_job_status(%L, %L, 'arrived', 'gps_unavailable')$$,
    'key-187-there-' || v_tag, v_request));
  v_pin := pg_temp.call(5, format($$SELECT public.reveal_job_pin(%L)$$, v_request));
  PERFORM pg_temp.call(p_provider, format($$SELECT public.verify_pin(%L, %L, %L)::text$$,
    'key-187-pin-' || v_tag, v_request, v_pin));
  PERFORM pg_temp.call(p_provider, format(
    $$SELECT public.set_job_status(%L, %L, 'completed_by_provider')$$,
    'key-187-done-' || v_tag, v_request));
  RETURN pg_temp.call(5, format($$SELECT public.confirm_completion(%L, %L)::text$$,
    'key-187-confirm-' || v_tag, v_request));
END $fn$;
SELECT is(pg_temp.finish_errand(1), 'confirmed', 'the errand person 1 had started is finished');
SELECT is(pg_temp.finish_errand(6), 'confirmed', 'just as that of person 6 is');

-- The errand that was not paid yet: nobody can pay for it any more.
SELECT is(ARRAY(
  SELECT concat_ws(', ', pg_temp.call(5, format(
      $$SELECT public.start_payment(%L, %L, 'card')::text$$, 'key-187-late-000' || u.provider, u.id)),
    (SELECT r.status FROM public.requests r WHERE r.id = u.id),
    (SELECT count(*) FROM public.payments p WHERE p.request_id = u.id))
  FROM unpaid u ORDER BY u.provider),
  ARRAY['ERR_OFFER_NOT_ACTIVE, agreed, 0', 'ERR_OFFER_NOT_ACTIVE, agreed, 0'],
  'an errand that was agreed and not paid cannot be paid any more, for both');

-- The one whose payment page was open: what the server answers to the bank's message, and how the
-- errand stands then, with what was paid back.
CREATE FUNCTION pg_temp.bank_says(p_provider integer) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_payment public.payments%ROWTYPE;
  v_answer  text;
BEGIN
  SELECT p.* INTO v_payment FROM public.payments p JOIN opened o ON o.id = p.request_id
  WHERE o.provider = p_provider;
  v_answer := private.capture_payment('flutterwave', v_payment.gateway_reference,
    v_payment.amount_minor, 'NGN', private.apply_bps(v_payment.amount_minor, 140),
    'ch-187-open-' || p_provider);
  RETURN v_answer || ': ' || (
    SELECT concat_ws(', ', r.status, p.status, p.failed_reason_key,
                     count(f.id) || ' refund', bool_and(f.amount_minor = p.amount_minor))
    FROM opened o
    JOIN public.requests r ON r.id = o.id
    JOIN public.payments p ON p.request_id = o.id
    LEFT JOIN public.refunds f ON f.payment_id = p.id
    WHERE o.provider = p_provider
    GROUP BY r.status, p.status, p.failed_reason_key);
END $fn$;
SELECT is(ARRAY[pg_temp.bank_says(1), pg_temp.bank_says(6)],
  array_fill('refunded: agreed, failed, provider_unavailable, 1 refund, t'::text, ARRAY[2]),
  'what a customer paid on a page that was open goes back to them whole, for both');
SELECT is(ARRAY[pg_temp.bank_says(1), pg_temp.bank_says(6)],
  array_fill('already_refunded: agreed, failed, provider_unavailable, 1 refund, t'::text, ARRAY[2]),
  'and once, however often the bank says so');

-- ---------------------------------------------------------------------------
-- Afterwards.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.form(7, 'seven', 'nin', '18700000001', 'front.jpg', 'Ada', 'Nwosu', '1992-03-04'),
  'in_review / in_review', 'the number is free for the person it belongs to');
SELECT is(pg_temp.form(1, 'one-same', 'nin', '18700000001', NULL, 'Ada', 'Nwosu', '1992-03-04'),
  'ERR_IDENTITY_ALREADY_REGISTERED', 'who then keeps it');
SELECT is(pg_temp.form(1, 'one-new', 'passport', 'B1870001', NULL, 'Ada', 'Nwosu', '1992-03-04'),
  'in_review / verified', 'person 1 sends an ID of their own');
SELECT is(pg_temp.standing(1), 'in_review / pending_approval', 'and is back with the officers');
SELECT is(pg_temp.decide(20, 'one-number-2', 1, 'government_id', 'approved'), 'verified',
  'who approve it');
SELECT is(pg_temp.standing(1), 'verified / approved', 'which is all it takes to work again');

SELECT is(pg_temp.take_back(24, 'super', pg_temp.step(1, 'id_document_capture'), 'kycRejectOther'),
  'rejected', 'a super admin takes back the photo');
SELECT is(pg_temp.own_profile(1), 'verified, passport / rejected',
  'the approved number stays, and the profile says which ID the new photo has to show');
SELECT is(pg_temp.form(1, 'one-photo', 'passport', 'B1870001', 'second.jpg', 'Ada', 'Nwosu',
                       '1992-03-04'),
  'verified / in_review', 'and the form takes the photo alone');

-- A certificate, in a country with an administrator of its own.
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('kyc_steps_provider', 'RW',
        '["government_id", "id_document_capture", "police_clearance"]', true);
SELECT pg_temp.call(11, $$SELECT public.record_consent('criminal_record_check', true, 'key-187-consent-0001')::text$$);
SELECT is(pg_temp.call(11, format(
  $$SELECT public.submit_police_clearance('key-187-police-00001', 'PC-187', %L, %L)::text$$,
  current_date - 30, current_date + 300)), 'in_review', 'somebody in Rwanda sends a police certificate');
SELECT is(pg_temp.decide(22, 'police', 11, 'police_clearance', 'approved'), 'verified',
  'which is approved');
SELECT is(pg_temp.take_back(25, 'police', pg_temp.step(11, 'police_clearance'),
                            'kycRejectDocExpired'), 'rejected',
  'the administrator of that country takes it back');
SELECT is((SELECT array_agg(c.decision || ' by ' || right(c.reviewer_id::text, 2))
           FROM kyc.police_clearances c WHERE c.user_id = pg_temp.uid(11)), ARRAY['rejected by 25'],
  'and the certificate itself is no longer an approved one');

-- ---------------------------------------------------------------------------
-- What was decided.
-- ---------------------------------------------------------------------------
SELECT is(pg_get_function_result('public.kyc_decided_steps(integer,timestamptz)'::regprocedure),
  'TABLE(step_id uuid, user_id uuid, person_name text, kind kyc_step_kind, decision kyc_decision, '
  || 'reason_key text, reviewer_id uuid, reviewer_name text, reviewed_at timestamp with time zone, '
  || 'submitted_at timestamp with time zone, attempt_count smallint, country_code character)',
  'the list of decisions has no number and no file in it');
DELETE FROM kyc.kyc_steps WHERE user_id = pg_temp.uid(4);
UPDATE kyc.kyc_steps s SET reviewed_at = now() - v.ago
FROM (VALUES (1, 'government_id', interval '1 day'), (6, 'id_document_capture', interval '89 days'),
             (20, 'government_id', interval '2 days'), (11, 'police_clearance', interval '3 days'))
     AS v(who, kind, ago)
WHERE s.id = pg_temp.step(v.who, v.kind);
CREATE FUNCTION pg_temp.decided(p_officer integer, p_args text DEFAULT '') RETURNS text
LANGUAGE sql AS $fn$
  SELECT pg_temp.staff(p_officer, format(
    $$SELECT string_agg(right(d.user_id::text, 2)::int || ' ' || d.kind || ' ' || d.decision, ', '
                        ORDER BY d.n)
      FROM public.kyc_decided_steps(%s) WITH ORDINALITY AS d(step_id, user_id, person_name, kind,
        decision, reason_key, reviewer_id, reviewer_name, reviewed_at, submitted_at, attempt_count,
        country_code, n)$$, p_args));
$fn$;
SELECT is(pg_temp.decided(21),
  '1 government_id approved, 20 government_id approved, 11 police_clearance rejected, '
  || '6 id_document_capture approved',
  'the last decision on each step, newest first; what waits or ran out is not in it');
SELECT is(pg_temp.staff(21, $$SELECT to_jsonb(d)::text FROM public.kyc_decided_steps(1) d$$)::jsonb,
  jsonb_build_object('step_id', pg_temp.step(1, 'government_id'), 'user_id', pg_temp.uid(1),
    'person_name', 'Ada N.', 'kind', 'government_id', 'decision', 'approved', 'reason_key', NULL,
    'reviewer_id', pg_temp.uid(20), 'reviewer_name', 'Officer One',
    'reviewed_at', now() - interval '1 day', 'submitted_at', now(), 'attempt_count', 2,
    'country_code', 'NG'), 'with the person, the decision, who took it and when');
SELECT is(pg_temp.staff(21, $$SELECT concat_ws(', ', d.reason_key, d.reviewer_name)
                             FROM public.kyc_decided_steps() d WHERE d.decision = 'rejected'$$),
  'kycRejectDocExpired, staff25@example.com', 'and with the reason of a refusal');
SELECT is(pg_temp.decided(20), '1 government_id approved, 11 police_clearance rejected, '
  || '6 id_document_capture approved', 'an officer does not find their own there');
SELECT is(pg_temp.decided(22), '11 police_clearance rejected', 'and only their own countries');
SELECT is(pg_temp.decided(24, 'NULL, now() - interval ''1 day'''),
  '20 government_id approved, 11 police_clearance rejected, 6 id_document_capture approved',
  'the next page begins after the last one');
SELECT is(pg_temp.decided(24, '0'), '1 government_id approved', 'and a page has at least one line');
UPDATE kyc.kyc_steps SET reviewed_at = now() - interval '91 days'
WHERE id = pg_temp.step(6, 'id_document_capture');
SELECT is(pg_temp.decided(22) || ' | ' || pg_temp.decided(24, '50'),
  '11 police_clearance rejected | 1 government_id approved, 20 government_id approved, '
  || '11 police_clearance rejected', 'after 90 days a decision leaves the list');
SELECT is(pg_temp.decided(23), 'ERR_PERMISSION_DENIED', 'support, finance and dispute staff do not see it');
SELECT is(pg_temp.call(1, $$SELECT count(*)::text FROM public.kyc_decided_steps()$$),
  'ERR_PERMISSION_DENIED', 'nor does anybody who is not staff');

-- A step keeps its id from one ID to the next, so a list that was opened earlier can show an
-- approval that is no longer the one that stands. Person 18 is approved with a NIN, and two hours
-- later with a passport.
SELECT is(pg_temp.form(18, 'eighteen', 'nin', '18700000018', 'front.jpg', 'Zainab', 'Musa',
                       '1991-01-01') || ', '
          || pg_temp.decide(20, '18-number', 18, 'government_id', 'approved') || ' '
          || pg_temp.decide(20, '18-photo', 18, 'id_document_capture', 'approved'),
  'in_review / in_review, verified verified', 'person 18 is approved with a NIN');
UPDATE kyc.kyc_steps SET reviewed_at = now() - interval '2 hours'
WHERE id = pg_temp.step(18, 'government_id');
CREATE TEMP TABLE old_list AS
SELECT pg_temp.listed(21, pg_temp.step(18, 'government_id')) AS reviewed_at;
SELECT is((SELECT l.reviewed_at::timestamptz FROM old_list l), now() - interval '2 hours',
  'officer 21 has the list open');
SELECT is(pg_temp.take_back_listed(20, '18-first', pg_temp.step(18, 'government_id'),
                                   (SELECT l.reviewed_at FROM old_list l)), 'rejected',
  'officer 20 takes back the approval both of them see');
SELECT is(pg_temp.form(18, 'eighteen-2', 'passport', 'B1870018', 'second.jpg', 'Zainab', 'Musa',
                       '1991-01-01') || ', '
          || pg_temp.decide(20, '18-number-2', 18, 'government_id', 'approved') || ' '
          || pg_temp.decide(20, '18-photo-2', 18, 'id_document_capture', 'approved'),
  'in_review / in_review, verified verified', 'and approves the passport that comes instead');
SELECT is(pg_temp.take_back_listed(21, '18-late', pg_temp.step(18, 'government_id'),
                                   (SELECT l.reviewed_at FROM old_list l)), 'ERR_ILLEGAL_TRANSITION',
  'from the old list officer 21 takes back nothing');
SELECT is(pg_temp.standing(18) || ', ' || pg_temp.own_profile(18),
  'verified / approved, verified, passport / verified', 'and the passport stays approved');
SELECT is(pg_temp.take_back_listed(21, '18-now', pg_temp.step(18, 'government_id'),
                                   pg_temp.listed(21, pg_temp.step(18, 'government_id'))),
  'rejected', 'from a new one it can be taken back');
SELECT is(pg_temp.take_back_listed(21, '18-now', pg_temp.step(18, 'government_id'), now()::text),
  'rejected', 'the same call again has the same answer');
SELECT is(pg_temp.take_back_listed(21, '18-now', pg_temp.step(18, 'government_id'),
                                   (SELECT l.reviewed_at FROM old_list l)),
  'ERR_IDEMPOTENCY_KEY_REUSED', 'and the same key for another approval is another call');

-- ---------------------------------------------------------------------------
-- A suspended provider. Meanwhile only a super admin takes back the approval of the number.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.approved_whole(p_user integer, p_key text, p_number text) RETURNS text
LANGUAGE sql AS $fn$
  SELECT pg_temp.form(p_user, p_key, 'nin', p_number, 'front.jpg', 'Sade', 'Bello', '1987-07-07')
         || ', ' || pg_temp.decide(20, p_key || '-number', p_user, 'government_id', 'approved')
         || ' ' || pg_temp.decide(20, p_key || '-photo', p_user, 'id_document_capture', 'approved');
$fn$;
CREATE FUNCTION pg_temp.suspend(p_user integer, p_key text) RETURNS boolean LANGUAGE sql AS $fn$
  SELECT pg_temp.staff(24, format(
    $$SELECT public.suspend_provider(%L, %L, 'harassment', now() + interval '30 days')::text$$,
    'key-187-suspend-' || p_key, pg_temp.uid(p_user)))::timestamptz = now() + interval '30 days';
$fn$;
SELECT is(pg_temp.approved_whole(19, 'nineteen', '18700000019'), 'in_review / in_review, verified verified',
  'person 19 is approved');
SELECT ok(pg_temp.suspend(19, 'nineteen1'), 'and suspended for a month');
SELECT is((SELECT array_agg(pg_temp.take_back(n, '19-during' || n, pg_temp.step(19, 'government_id')))
           FROM unnest(ARRAY[20, 26]) n),
  array_fill('ERR_ILLEGAL_TRANSITION (suspended)'::text, ARRAY[2]),
  'meanwhile neither an officer nor the country''s own administrator takes back the approval of the number');
SELECT is(pg_temp.take_back_listed(20, '19-old-list', pg_temp.step(19, 'government_id'),
                                   (now() - interval '1 hour')::text), 'ERR_ILLEGAL_TRANSITION',
  'and from an old list they hear what they always did');
SELECT is(pg_temp.own_profile(19) || ', ' || (SELECT count(*) FROM kyc.identity_documents d
                                             WHERE d.user_id = pg_temp.uid(19))
          || ', ' || pg_temp.form(3, 'three-19', 'nin', '18700000019', 'front.jpg', 'Sade', 'Bello',
                                  '1987-07-07'),
  'verified, nin / verified, 1, ERR_IDENTITY_ALREADY_REGISTERED', 'the number stays where it is');
SELECT is(pg_temp.take_back(26, '19-photo', pg_temp.step(19, 'id_document_capture')), 'rejected',
  'the approval of the photo can be taken back at any time');
UPDATE public.provider_profiles SET suspended_until = now() - interval '1 minute'
WHERE user_id = pg_temp.uid(19);
SELECT is(pg_temp.take_back(20, '19-during20', pg_temp.step(19, 'government_id')), 'rejected',
  'when the month is over, the same call takes back the number');
SELECT is(pg_temp.approved_whole(19, 'nineteen2', '18700000019') || ', '
          || pg_temp.suspend(19, 'nineteen2') || ', '
          || pg_temp.take_back(26, '19-second', pg_temp.step(19, 'government_id')),
  'in_review / in_review, verified verified, true, ERR_ILLEGAL_TRANSITION (suspended)',
  'the same number is approved again, and its provider suspended again');
SELECT is(pg_temp.staff(24, format(
            $$SELECT public.reinstate_provider('key-187-reinstate-001', %L, 'appeal_accepted')::text$$,
            pg_temp.uid(19))) || ', '
          || pg_temp.take_back(26, '19-second', pg_temp.step(19, 'government_id')), 'true, rejected',
  'and when the suspension is lifted it can be taken back as well');

-- The number is person 3's own, and was approved for person 19 by mistake.
SELECT is(pg_temp.form(19, 'nineteen3', 'nin', '18700000019', NULL, 'Sade', 'Bello', '1987-07-07') || ', '
          || pg_temp.decide(20, '19-third', 19, 'government_id', 'approved') || ', '
          || pg_temp.suspend(19, 'nineteen3') || ', '
          || pg_temp.form(3, 'three-own', 'nin', '18700000019', 'front.jpg', 'Sade', 'Bello', '1987-07-07'),
  'in_review / verified, verified, true, ERR_IDENTITY_ALREADY_REGISTERED',
  'a number that is approved for somebody suspended keeps out the person it belongs to');
SELECT is(pg_temp.take_back(24, '19-super', pg_temp.step(19, 'government_id')) || ', '
          || pg_temp.form(3, 'three-own', 'nin', '18700000019', 'front.jpg', 'Sade', 'Bello', '1987-07-07'),
  'rejected, in_review / in_review', 'a super admin takes the approval back, and they can send it');
SELECT is(pg_temp.standing(19) || ', ' || pg_temp.own_profile(19) || ', '
          || (SELECT pp.suspended_until = now() + interval '30 days' FROM public.provider_profiles pp
              WHERE pp.user_id = pg_temp.uid(19)),
  'rejected / suspended, rejected / verified, true',
  'the suspended account is asked for another ID, and stays suspended for as long as before');
SELECT is(pg_temp.form(19, 'nineteen-own', 'passport', 'B1870019', NULL, 'Ngozi', 'Eze', '1990-09-09')
          || ', ' || pg_temp.decide(20, '19-own', 19, 'government_id', 'approved') || ', '
          || pg_temp.standing(19),
  'in_review / verified, verified, verified / suspended', 'also when that one is approved');

-- The list. Person 8 was approved a hundred days ago, and an address of theirs was refused.
SELECT is(pg_temp.decide(20, '8-number', 8, 'government_id', 'approved') || ' '
          || pg_temp.decide(20, '8-photo', 8, 'id_document_capture', 'approved'),
  'verified verified', 'person 8 is approved');
INSERT INTO kyc.kyc_steps (user_id, kind, status) VALUES (pg_temp.uid(8), 'address', 'rejected');
UPDATE kyc.kyc_steps s SET reviewed_at = now() - v.ago
FROM (VALUES ('government_id', interval '100 days'), ('id_document_capture', interval '101 days'),
             ('address', interval '102 days')) AS v(kind, ago)
WHERE s.id = pg_temp.step(8, v.kind);
-- The page that follows the last 90 days.
CREATE FUNCTION pg_temp.long_ago(p_officer integer) RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce(pg_temp.decided(p_officer, 'NULL, now() - interval ''90 days'''), 'nothing');
$fn$;
CREATE FUNCTION pg_temp.ended_ago(p_ago interval) RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  UPDATE public.provider_profiles SET suspended_until = now() - p_ago WHERE user_id = pg_temp.uid(8);
  RETURN pg_temp.long_ago(21);
END $fn$;
CREATE TEMP TABLE both_halves AS
SELECT '8 government_id approved, 8 id_document_capture approved'::text AS listed;
SELECT is(pg_temp.long_ago(21), 'nothing', 'after a hundred days that is not on the list');
SELECT is(pg_temp.suspend(8, 'eight1') || ', ' || pg_temp.long_ago(21),
  'true, ' || (SELECT b.listed FROM both_halves b),
  'while person 8 is suspended both approvals are, on the page after the last 90 days, and the refusal is not');
SELECT is(pg_temp.long_ago(26) || ' | ' || pg_temp.long_ago(22) || ' | ' || pg_temp.long_ago(23),
  (SELECT b.listed FROM both_halves b) || ' | nothing | ERR_PERMISSION_DENIED',
  'for whoever sees that country''s decisions, and nobody else');
SELECT is(pg_temp.ended_ago(interval '89 days') || ' | ' || pg_temp.ended_ago(interval '91 days'),
  (SELECT b.listed FROM both_halves b) || ' | nothing', 'and for 90 days after the suspension');
SELECT is(pg_temp.suspend(8, 'eight2') || ', ' || pg_temp.staff(24, format(
            $$SELECT public.reinstate_provider('key-187-reinstate-002', %L, 'appeal_accepted')::text$$,
            pg_temp.uid(8))) || ', ' || pg_temp.long_ago(21),
  'true, true, ' || (SELECT b.listed FROM both_halves b), 'also when it was lifted early');
-- A month that has no partition of its own goes into this one.
CREATE TABLE audit.log_any_month PARTITION OF audit.log DEFAULT;
ALTER TABLE audit.log DISABLE TRIGGER audit_log_no_update_delete;
CREATE FUNCTION pg_temp.lifted_ago(p_ago interval) RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  UPDATE audit.log l SET created_at = now() - p_ago
  WHERE l.action = 'admin.reinstate_provider' AND l.target_id = pg_temp.uid(8)::text;
  RETURN pg_temp.long_ago(21);
END $fn$;
SELECT is(pg_temp.lifted_ago(interval '89 days') || ' | ' || pg_temp.lifted_ago(interval '91 days'),
  (SELECT b.listed FROM both_halves b) || ' | nothing', 'and then for 90 days from that day');
SELECT is(pg_temp.suspend(8, 'eight3') || ', '
          || pg_temp.take_back_listed(24, '8-long-ago', pg_temp.step(8, 'government_id'),
                                      pg_temp.listed(24, pg_temp.step(8, 'government_id'))),
  'true, rejected', 'what the list shows a super admin can be taken back, however old it is');

-- ---------------------------------------------------------------------------
-- Rwanda takes five kinds of ID and Nigeria three. What is on file under the two that left
-- Nigeria's list goes on.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.call(11, $$SELECT public.get_bootstrap('RW', 'android')
                             #>> '{country_pack,client,accepted_id_types}'$$),
  '["national_id", "passport", "drivers_licence", "resident_id", "refugee_id"]',
  'in Rwanda the apps are given five kinds of ID, in this order');
CREATE FUNCTION pg_temp.nigeria_takes(p_kinds jsonb) RETURNS void LANGUAGE sql AS $fn$
  UPDATE public.countries SET config = jsonb_set(config, '{client,accepted_id_types}', p_kinds)
  WHERE code = 'NG';
$fn$;
CREATE TEMP TABLE kinds AS
SELECT config #> '{client,accepted_id_types}' AS now_taken FROM public.countries WHERE code = 'NG';
SELECT is(pg_temp.call(13, $$SELECT public.get_bootstrap('NG', 'android')
                             #>> '{country_pack,client,accepted_id_types}'$$),
  '["nin", "passport", "drivers_licence"]', 'and in Nigeria three');
SELECT pg_temp.nigeria_takes('["nin", "bvn", "voters_card", "drivers_licence", "passport"]');
SELECT ok(pg_temp.call(14,
  $$SELECT public.submit_identity_document('key-187-bvn-before01', 'bvn', '22300000187')$$)
  !~ 'ERR_', 'a BVN is sent without a photo while it is still taken');
SELECT is(pg_temp.form(15, 'voter-before', 'votersCard', '90F5B187', 'front.jpg', 'Bola', 'Ade',
                       '1990-01-01'), 'in_review / in_review', 'and a voter''s card with one');
SELECT is(pg_temp.form(16, 'bvn-before', 'bvn', '22300000188', 'front.jpg', 'Tayo', 'Eze',
                       '1990-01-01'), 'in_review / in_review', 'and another BVN with one');
SELECT is(pg_temp.decide(20, 'bvn-number', 16, 'government_id', 'approved') || ' '
          || pg_temp.decide(20, 'bvn-photo', 16, 'id_document_capture', 'approved'),
  'verified verified', 'which is approved');
SELECT pg_temp.nigeria_takes((SELECT k.now_taken FROM kinds k));

SELECT is(pg_temp.form(13, 'bvn-now', 'bvn', '22300000189', 'front.jpg', 'Bola', 'Ade',
                       '1990-01-01'), 'ERR_INVALID_ARGUMENT (id_type)', 'now a BVN is refused');
SELECT is(pg_temp.call(13,
  $$SELECT public.submit_identity_document('key-187-voter-now001', 'votersCard', '90F5B189')::text$$),
  'ERR_INVALID_ARGUMENT (id_type)', 'and a voter''s card, sent the way installed apps send it');
SELECT is(pg_temp.standing(16) || ', ' || pg_temp.own_profile(16),
  'verified / approved, verified, bvn / verified', 'an approved BVN stays an approved ID');
SELECT is(pg_temp.own_profile(14), 'in_progress, bvn / not_started',
  'whose BVN waits for its photo still sees that');
SELECT is(pg_temp.call(14, format(
  $$SELECT public.submit_kyc_step('key-187-bvn-photo001', 'id_document_capture', %L)::text$$,
  ARRAY[pg_temp.uid(14) || '/front.jpg'])), 'in_review', 'and sends the photo');
SELECT is((SELECT concat_ws(', ', p ->> 'id_type', p ->> 'id_number', p #>> '{photo,status}')
           FROM (SELECT pg_temp.page(20, pg_temp.step(14, 'government_id'))::jsonb) t(p)),
  'bvn, 22300000187, in_review', 'the officer sees both');
SELECT is(pg_temp.decide(20, 'bvn-number-2', 14, 'government_id', 'approved') || ' '
          || pg_temp.decide(20, 'bvn-photo-2', 14, 'id_document_capture', 'approved') || ', '
          || pg_temp.standing(14), 'verified verified, verified / approved', 'and approves them');
SELECT is(pg_temp.decide(20, 'voter-number', 15, 'government_id', 'rejected',
                         'kycRejectDocUnreadable'), 'rejected', 'a voter''s card is refused');
SELECT is(pg_temp.form(15, 'voter-again', 'voters_card', '90F5B187', 'second.jpg', 'Bola', 'Ade',
                       '1990-01-01'), 'ERR_INVALID_ARGUMENT (id_type)', 'and not taken again');
SELECT is(pg_temp.form(15, 'voter-passport', 'passport', 'B1870015', 'second.jpg', 'Bola', 'Ade',
                       '1990-01-01'), 'in_review / in_review', 'one of the three is');

SELECT * FROM finish();
ROLLBACK;
