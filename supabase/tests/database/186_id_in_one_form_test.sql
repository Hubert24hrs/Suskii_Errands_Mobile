-- The provider's ID in one form (migrations 20261230210000 to 20261230210100, ADR-0070): the
-- number and the photo in one call, the legal name and the birth date behind a switch, at most ten
-- a day, and when two IDs are one. What must be refused is asked for the way somebody does who
-- calls the server without the app. What an app already installed sends is in 143, 144, 145 and
-- 148 and is not changed.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(154);

CREATE FUNCTION pg_temp.uid(p_user integer) RETURNS uuid LANGUAGE sql IMMUTABLE AS $fn$
  SELECT ('e1860000-0000-4000-8000-' || lpad(p_user::text, 12, '0'))::uuid;
$fn$;

-- One call as an app makes it: signed in as that person, in the role the API uses. Answers the
-- result, or the code of the refusal with its detail.
CREATE FUNCTION pg_temp.call(p_user integer, p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_result text;
  v_detail text;
BEGIN
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.uid(p_user), 'role', 'authenticated', 'aal', 'aal1')::text,
    true);
  SET LOCAL ROLE authenticated;
  EXECUTE p_sql INTO v_result;
  RESET ROLE;
  RETURN v_result;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
  RETURN SQLERRM || coalesce(' (' || nullif(v_detail, '') || ')', '');
END $fn$;

-- The whole form. Answers how the two halves stand: "number / photo".
CREATE FUNCTION pg_temp.form(
  p_user integer, p_key text, p_type text, p_number text, p_file text,
  p_first text DEFAULT NULL, p_last text DEFAULT NULL, p_born text DEFAULT NULL)
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.call(p_user, format(
    $$SELECT (a ->> 'number_status') || ' / ' || (a ->> 'photo_status')
      FROM public.submit_identity(%L, %L, %L, %L, %L, %L, %L) a$$,
    'key-186-form-' || p_key, p_type, p_number, pg_temp.uid(p_user) || '/' || p_file,
    p_first, p_last, p_born));
$fn$;
-- The two calls of an app that is already installed.
CREATE FUNCTION pg_temp.old_number(p_user integer, p_key text, p_type text, p_number text)
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.call(p_user, format(
    $$SELECT CASE WHEN public.submit_identity_document(%L, %L, %L) IS NOT NULL THEN 'taken' END$$,
    'key-186-number-' || p_key, p_type, p_number));
$fn$;
CREATE FUNCTION pg_temp.old_photo(p_user integer, p_key text, p_file text)
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.call(p_user, format(
    $$SELECT public.submit_kyc_step(%L, 'id_document_capture', %L::text[])::text$$,
    'key-186-photo-' || p_key, ARRAY[pg_temp.uid(p_user) || '/' || p_file]));
$fn$;

-- Officer 9's decision on one half of somebody's ID.
CREATE FUNCTION pg_temp.decide(p_user integer, p_key text, p_half text, p_decision text)
RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.uid(9), 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
  RETURN public.decide_kyc_step('key-186-decide-' || p_key,
    (SELECT s.id FROM kyc.kyc_steps s
     WHERE s.user_id = pg_temp.uid(p_user)
       AND s.kind = CASE p_half WHEN 'number' THEN 'government_id'
                                ELSE 'id_document_capture' END::public.kyc_step_kind),
    p_decision::public.kyc_decision,
    CASE WHEN p_decision = 'rejected' THEN 'kycRejectMismatch' END);
END $fn$;

-- What is on file about somebody's ID, read past every door: the kind and the number, each half
-- with how often it was sent, the photo, and the name with the birth date where there is one.
CREATE FUNCTION pg_temp.on_file(p_user integer) RETURNS text LANGUAGE sql AS $fn$
  SELECT concat_ws('; ',
    coalesce((
      SELECT string_agg(d.id_type || ' ' || private.open('identity_number', d.id_number_ciphertext,
                                                         'identity_document:' || d.id), ' + ')
      FROM kyc.identity_documents d WHERE d.user_id = pg_temp.uid(p_user)), 'no number'),
    (SELECT string_agg(concat_ws(' ',
              CASE s.kind WHEN 'government_id' THEN 'number' ELSE 'photo' END, s.status,
              'x' || s.attempt_count,
              (SELECT string_agg(split_part(r, '/', 2), ',') FROM unnest(s.upload_refs) r)),
            '; ' ORDER BY s.kind)
     FROM kyc.kyc_steps s WHERE s.user_id = pg_temp.uid(p_user)),
    (SELECT concat_ws(' ',
              private.open('identity_details', d.first_name_ciphertext,
                           'identity_document:' || d.id || ':first_name'),
              private.open('identity_details', d.last_name_ciphertext,
                           'identity_document:' || d.id || ':last_name'),
              private.open('identity_details', d.date_of_birth_ciphertext,
                           'identity_document:' || d.id || ':date_of_birth'))
     FROM kyc.identity_documents d
     WHERE d.user_id = pg_temp.uid(p_user) AND d.first_name_ciphertext IS NOT NULL));
$fn$;
-- What a refused call could leave behind in a table no app reads.
CREATE FUNCTION pg_temp.traces(p_user integer) RETURNS integer LANGUAGE sql AS $fn$
  SELECT ((SELECT count(*) FROM private.outbox o
           WHERE o.aggregate = 'kyc' AND o.aggregate_id = pg_temp.uid(p_user)::text)
        + (SELECT count(*) FROM private.rate_limit_counters c
           WHERE c.subject = pg_temp.uid(p_user) AND c.action = 'id_submission')
        + (SELECT count(*) FROM private.idempotency_keys k
           WHERE k.user_id = pg_temp.uid(p_user)))::integer;
$fn$;
CREATE FUNCTION pg_temp.standing(p_user integer) RETURNS text LANGUAGE sql AS $fn$
  SELECT p.provider_verification::text FROM public.profiles p
  WHERE p.user_id = pg_temp.uid(p_user);
$fn$;

INSERT INTO auth.users (id, phone)
SELECT pg_temp.uid(n), '23480001860' || lpad(n::text, 2, '0') FROM generate_series(1, 26) n;
-- 8 and 17 to 25 live in Rwanda, the others in Nigeria.
UPDATE public.profiles p
SET country_code = CASE WHEN n = 8 OR n BETWEEN 17 AND 25 THEN 'RW' ELSE 'NG' END
FROM generate_series(1, 26) n WHERE p.user_id = pg_temp.uid(n);
INSERT INTO public.admin_users (user_id, roles) VALUES
  (pg_temp.uid(9), ARRAY['verification_officer']::public.admin_role[]);
INSERT INTO public.provider_profiles (user_id)
SELECT pg_temp.uid(n) FROM generate_series(1, 26) n WHERE n <> 9;
INSERT INTO storage.objects (bucket_id, name)
SELECT 'kyc-docs', pg_temp.uid(n) || '/' || f
FROM generate_series(1, 26) n, unnest(ARRAY['front.jpg', 'second.jpg']) f;
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('avatars', pg_temp.uid(2) || '/face.jpg');
DELETE FROM public.remote_config WHERE key = 'kyc_steps_provider';

-- ---------------------------------------------------------------------------
-- The doors.
-- ---------------------------------------------------------------------------
SELECT ok(has_function_privilege('authenticated',
  'public.submit_identity(text,text,text,text,text,text,date,text)', 'EXECUTE')
  AND NOT has_function_privilege('anon',
  'public.submit_identity(text,text,text,text,text,text,date,text)', 'EXECUTE'),
  'the form is for somebody who is signed in');
SELECT is((
  SELECT count(*)::int
  FROM pg_proc p
  CROSS JOIN unnest(ARRAY['anon', 'authenticated', 'service_role']) r
  WHERE p.pronamespace = 'private'::regnamespace
    AND p.proname IN ('id_details_asked', 'legal_name', 'check_id_details', 'check_id_number',
                      'check_kyc_files', 'count_id_submission', 'lock_id_steps', 'store_id_number',
                      'store_kyc_files', 'iso_country_code', 'id_register')
    AND has_function_privilege(r, p.oid, 'EXECUTE')), 0,
  'and the rules behind it cannot be called around it');
SELECT is((SELECT count(*)::int FROM pg_proc p
           WHERE p.pronamespace = 'private'::regnamespace
             AND p.proname IN ('id_details_asked', 'legal_name', 'check_id_details',
                               'check_id_number', 'check_kyc_files', 'count_id_submission',
                               'lock_id_steps', 'store_id_number', 'store_kyc_files',
                               'iso_country_code', 'id_register')), 11,
  'which is said about all eleven of them');
SELECT set_config('request.jwt.claims', '{}', true);
SELECT throws_ok(
  $$SELECT public.submit_identity('key-186-nobody-00001', 'nin', '18600000001', 'x/front.jpg')$$,
  '28000', 'ERR_UNAUTHENTICATED', 'nobody sends an ID without an account');
SELECT is(pg_temp.form(99, 'stranger', 'nin', '18600000001', 'front.jpg'),
  'ERR_PROFILE_NOT_FOUND', 'or without a profile');

-- ---------------------------------------------------------------------------
-- Both halves in one call. The switch is off, as it is shipped.
-- ---------------------------------------------------------------------------
SELECT is((SELECT f.enabled FROM public.feature_flags f
           WHERE f.key = 'kyc.id_details' AND f.country_code IS NULL), false,
  'the switch for the name and the birth date is shipped off');
SELECT is(pg_temp.call(1, $$SELECT public.get_bootstrap() #>> '{feature_flags,kyc.id_details}'$$),
  'false', 'which the apps can read');
CREATE TEMP TABLE told (name text PRIMARY KEY, answer jsonb);
INSERT INTO told VALUES ('first', pg_temp.call(1, format(
  $$SELECT public.submit_identity('key-186-form-first', 'nin', '186 0000-0001', %L,
      'Ngozi', 'Eze', '1990-05-04')$$, pg_temp.uid(1) || '/front.jpg'))::jsonb);
SELECT is((SELECT answer - 'document_id' FROM told WHERE name = 'first'),
  '{"id_type": "nin", "issuing_country": "NG", "number_status": "in_review",
    "photo_status": "in_review"}'::jsonb,
  'one call takes the number and the photo');
SELECT is((SELECT answer ->> 'document_id' FROM told WHERE name = 'first'),
  (SELECT d.id::text FROM kyc.identity_documents d WHERE d.user_id = pg_temp.uid(1)),
  'and says which document it became');
SELECT is(pg_temp.on_file(1), 'nin 18600000001; number in_review x1; photo in_review x1 front.jpg',
  'both are on file, and nothing of the name and the birth date nobody was asked for');
SELECT is((SELECT array_agg(o.payload ->> 'kind' ORDER BY o.id) FROM private.outbox o
           WHERE o.event_type = 'kyc.step_submitted'
             AND o.aggregate_id = pg_temp.uid(1)::text),
  ARRAY['government_id', 'id_document_capture'], 'with the two events the two calls had');
SELECT is(pg_temp.standing(1), 'unverified', 'and the standing the two calls left');
SELECT is(pg_temp.call(1, $$SELECT public.submit_kyc_for_review('key-186-review-00001')::text$$),
  'in_review', 'then the person says they are ready, as before');

-- A retry.
SELECT is(pg_temp.call(1, format(
  $$SELECT public.submit_identity('key-186-form-first', 'nin', '18600000001', %L,
      'Ngozi', 'Eze', '1990-05-04')$$, pg_temp.uid(1) || '/front.jpg'))::jsonb,
  (SELECT answer FROM told WHERE name = 'first'), 'the same call again has the same answer');
SELECT is(pg_temp.on_file(1), 'nin 18600000001; number in_review x1; photo in_review x1 front.jpg',
  'and changes nothing');
SELECT is(pg_temp.form(1, 'first', 'nin', '18600000001', 'front.jpg', 'Ngozi', 'Bello', '1990-05-04'),
  'ERR_IDEMPOTENCY_KEY_REUSED', 'the same key with another name is another call');
SELECT is(pg_temp.form(1, 'first', 'nin', '18600000001', 'second.jpg', 'Ngozi', 'Eze', '1990-05-04'),
  'ERR_IDEMPOTENCY_KEY_REUSED', 'or with another photo');
SELECT is(pg_temp.call(1, format(
  $$SELECT public.submit_identity('too-short', 'nin', '18600000001', %L)$$,
  pg_temp.uid(1) || '/front.jpg')), 'ERR_IDEMPOTENCY_KEY_INVALID', 'and a call has to have a key');
SELECT is(pg_temp.form(1, 'again', 'nin', '18600000001', 'front.jpg'), 'in_review / in_review',
  'the same answers under a new key are taken');
SELECT is(pg_temp.on_file(1), 'nin 18600000001; number in_review x1; photo in_review x1 front.jpg',
  'and move nothing that is already waiting');
SELECT is(pg_temp.form(1, 'corrected', 'passport', 'a 1234567', 'second.jpg'),
  'in_review / in_review', 'while nobody has decided, another ID may take its place');
SELECT is(pg_temp.on_file(1),
  'passport A1234567; number in_review x2; photo in_review x2 second.jpg',
  'whole: the first number and the first photo are gone');
SELECT is(pg_temp.call(1, format(
  $$SELECT public.submit_identity('key-186-form-first', 'nin', '18600000001', %L,
      'Ngozi', 'Eze', '1990-05-04')$$, pg_temp.uid(1) || '/front.jpg'))::jsonb,
  (SELECT answer FROM told WHERE name = 'first'), 'a retry that comes late still has its answer');
SELECT is(pg_temp.on_file(1),
  'passport A1234567; number in_review x2; photo in_review x2 second.jpg',
  'and does not bring the first number back');

-- ---------------------------------------------------------------------------
-- Both halves or neither.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.call(2, format(
  $$SELECT public.submit_identity('key-186-theirs-00001', 'nin', '18600000002', %L)$$,
  pg_temp.uid(1) || '/front.jpg')), 'ERR_INVALID_ARGUMENT',
  'a photo in somebody else''s folder is refused');
SELECT is(pg_temp.form(2, 'missing', 'nin', '18600000002', 'nothing.jpg'), 'ERR_UPLOAD_NOT_FOUND',
  'so is one that was never uploaded');
SELECT is(pg_temp.form(2, 'bucket', 'nin', '18600000002', 'face.jpg'), 'ERR_UPLOAD_NOT_FOUND',
  'or one that is in another bucket');
SELECT is(pg_temp.call(2, format(
  $$SELECT public.submit_identity('key-186-climb-000001', 'nin', '18600000002', %L)$$,
  pg_temp.uid(2) || '/../' || pg_temp.uid(1) || '/front.jpg')), 'ERR_UPLOAD_NOT_FOUND',
  'and a path cannot climb out of the folder');
SELECT is(pg_temp.form(2, 'without', 'nin', '18600000002', NULL),
  'ERR_INVALID_ARGUMENT (photo_path)', 'a number without any photo is refused');
SELECT is(pg_temp.call(2,
  $$SELECT public.submit_identity('key-186-empty-000001', 'nin', '18600000002', '')$$),
  'ERR_INVALID_ARGUMENT', 'and an empty path is no photo');
SELECT is(pg_temp.on_file(2), 'no number', 'after all of that the good number is not on file');
SELECT is(pg_temp.form(2, 'taken', 'passport', 'A-123 4567', 'front.jpg'),
  'ERR_IDENTITY_ALREADY_REGISTERED', 'a number another account holds is refused, however it is typed');
SELECT is(pg_temp.form(2, 'kind', 'library_card', '18600000002', 'front.jpg'),
  'ERR_INVALID_ARGUMENT (id_type)', 'a kind of ID the country does not take is refused by name');
SELECT is(pg_temp.form(2, 'shape', 'nin', '1860000000', 'front.jpg'),
  'ERR_INVALID_ARGUMENT (id_number)', 'and a number that cannot be one, too');
SELECT is(pg_temp.on_file(2), 'no number', 'and the good photo is not on file either');
SELECT is(pg_temp.traces(2), 0,
  'nothing at all is left of nine refused calls: no event, no count, no used key');

-- ---------------------------------------------------------------------------
-- Somebody who already has one half on file.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.old_number(3, 'three', 'nin', '18600000003'), 'taken',
  'an installed app sends the number alone');
SELECT is(pg_temp.form(3, 'three', 'nin', '18600000003', 'front.jpg'), 'in_review / in_review',
  'the form then takes the same number with its photo');
SELECT is(pg_temp.on_file(3), 'nin 18600000003; number in_review x1; photo in_review x1 front.jpg',
  'and only the photo was new');

SELECT is(pg_temp.old_photo(4, 'four', 'front.jpg'), 'in_review',
  'another sends the photo alone');
SELECT is(pg_temp.form(4, 'four', 'drivers_licence', 'ABC186004', NULL), 'in_review / in_review',
  'the form then takes the number, and the photo need not be sent again');
SELECT is(pg_temp.on_file(4),
  'drivers_licence ABC186004; number in_review x1; photo in_review x1 front.jpg',
  'and only the number was new');

SELECT is(pg_temp.call(5,
  $$SELECT public.submit_kyc_step('key-186-photo-none-1', 'id_document_capture')::text$$),
  'in_review', 'a photo step that was sent without a file');
SELECT is(pg_temp.form(5, 'nofile', 'nin', '18600000005', NULL),
  'ERR_INVALID_ARGUMENT (photo_path)', 'does not stand in for a photo');
SELECT is(pg_temp.form(5, 'file', 'nin', '18600000005', 'front.jpg'), 'in_review / in_review',
  'the form with its photo puts that right');
SELECT is(pg_temp.on_file(5), 'nin 18600000005; number in_review x1; photo in_review x2 front.jpg',
  'and the photo is on file');

-- ---------------------------------------------------------------------------
-- What an officer has approved stays. Person 3 has both halves waiting.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.decide(3, 'three-number', 'number', 'approved'), 'verified',
  'an officer approves the number');
SELECT is(pg_temp.form(3, 'swap', 'nin', '18600000033', 'second.jpg'), 'ERR_KYC_STEP_INVALID',
  'another number does not take the place of an approved one');
SELECT is(pg_temp.form(3, 'swapkind', 'passport', 'B1860003', 'second.jpg'), 'ERR_KYC_STEP_INVALID',
  'nor does another kind of ID');
SELECT is(pg_temp.on_file(3), 'nin 18600000003; number verified x1; photo in_review x1 front.jpg',
  'and the photo that came with it is not kept');
SELECT is(pg_temp.form(3, 'photo', 'nin', '18600000003', 'second.jpg'), 'verified / in_review',
  'a better photo for the approved number is taken');
SELECT is(pg_temp.on_file(3), 'nin 18600000003; number verified x1; photo in_review x2 second.jpg',
  'and the number stays approved');
SELECT is(pg_temp.decide(3, 'three-photo', 'photo', 'rejected'), 'rejected',
  'the officer refuses the photo');
SELECT is(pg_temp.form(3, 'nophoto', 'nin', '18600000003', NULL),
  'ERR_INVALID_ARGUMENT (photo_path)', 'a refused photo has to be sent again');
SELECT is(pg_temp.form(3, 'samephoto', 'nin', '18600000003', 'second.jpg'), 'verified / in_review',
  'and even the same file is a new submission then');
SELECT is(pg_temp.decide(3, 'three-photo-2', 'photo', 'approved'), 'verified',
  'the photo is approved in the end');
SELECT is(pg_temp.standing(3), 'verified', 'which makes the person verified');
SELECT is(pg_temp.form(3, 'done', 'nin', '18600000003', 'front.jpg'), 'ERR_KYC_STEP_INVALID',
  'an ID that is approved whole takes no new form');
SELECT is(pg_temp.form(3, 'donesame', 'nin', '18600000003', NULL), 'ERR_KYC_STEP_INVALID',
  'not even with nothing new in it');
SELECT is(pg_temp.on_file(3), 'nin 18600000003; number verified x1; photo verified x3 second.jpg',
  'and keeps what was approved');
SELECT is(pg_temp.standing(3), 'verified', 'with the standing');

-- Person 4: the photo approved, the number refused.
SELECT is(pg_temp.decide(4, 'four-photo', 'photo', 'approved'), 'verified', 'another photo is approved');
SELECT is(pg_temp.decide(4, 'four-number', 'number', 'rejected'), 'rejected',
  'and the number that came with it is refused');
SELECT is(pg_temp.on_file(4), 'no number; number rejected x1; photo verified x1 front.jpg',
  'a refused number goes off file');
SELECT is(pg_temp.standing(4), 'rejected', 'and the person is somebody who was refused');
SELECT is(pg_temp.form(4, 'retype', 'drivers_licence', 'ABC186044', NULL), 'in_review / verified',
  'the person types it again and need not take the picture again');
SELECT is(pg_temp.standing(4), 'in_review', 'which ends that at once, as before');
SELECT is(pg_temp.form(4, 'other', 'passport', 'B1860004', 'second.jpg'), 'in_review / in_review',
  'another ID with its own photo is judged whole, although the old photo was approved');
SELECT is(pg_temp.on_file(4), 'passport B1860004; number in_review x3; photo in_review x2 second.jpg',
  'and nothing of the first one is left');
UPDATE public.provider_profiles SET suspended_until = now() + interval '7 days'
WHERE user_id = pg_temp.uid(12);
SELECT is(pg_temp.form(12, 'suspended', 'nin', '18600000012', 'front.jpg'), 'in_review / in_review',
  'somebody who is suspended may send the form');
SELECT is(pg_temp.decide(12, 'twelve-number', 'number', 'approved') || ' '
          || pg_temp.decide(12, 'twelve-photo', 'photo', 'approved') || ' '
          || private.provider_status(pg_temp.uid(12)), 'verified verified suspended',
  'and approved or not, stays suspended');

-- ---------------------------------------------------------------------------
-- The switch on, for one country.
-- ---------------------------------------------------------------------------
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible)
VALUES ('kyc.id_details', 'NG', true, 100, true);
SELECT is(pg_temp.call(6, $$SELECT public.get_bootstrap() #>> '{feature_flags,kyc.id_details}'$$),
  'true', 'in Nigeria the apps now ask');
SELECT is(pg_temp.call(8, $$SELECT public.get_bootstrap() #>> '{feature_flags,kyc.id_details}'$$),
  'false', 'and in Rwanda they do not');
-- What the server insists on is what the app was told, however the switch is set.
CREATE FUNCTION pg_temp.told_and_asked(p_share integer, p_visible boolean) RETURNS text
LANGUAGE plpgsql AS $fn$
BEGIN
  UPDATE public.feature_flags SET rollout_pct = p_share, client_visible = p_visible
  WHERE key = 'kyc.id_details' AND country_code = 'NG';
  RETURN (
    SELECT string_agg(DISTINCT t.told || ' ' || t.asked, ', ')
    FROM (SELECT coalesce(pg_temp.call(n, $$SELECT public.get_bootstrap()
                                             #>> '{feature_flags,kyc.id_details}'$$), 'false') AS told,
                 private.id_details_asked(pg_temp.uid(n), 'NG') AS asked
          FROM generate_series(1, 7) n) t);
END $fn$;
SELECT is(pg_temp.told_and_asked(50, true), 'false false, true true',
  'switched on for some people, it asks those who were told so and nobody else');
SELECT is(pg_temp.told_and_asked(100, false), 'false false',
  'and a switch no app is shown asks nobody');
SELECT pg_temp.told_and_asked(100, true);
SELECT is(pg_temp.form(8, 'rwanda', 'nin', '1860000000000008', 'front.jpg', 'Keza', 'Uwase',
                       '1980-01-01'), 'in_review / in_review',
  'where the form goes on without them');
SELECT is(pg_temp.on_file(8),
  'national_id 1860000000000008; number in_review x1; photo in_review x1 front.jpg',
  'and keeps none of them, and calls the ID what that country calls it');

SELECT is(pg_temp.form(6, 'nofirst', 'nin', '18600000006', 'front.jpg', NULL, 'Eze', '1990-05-04'),
  'ERR_INVALID_ARGUMENT (first_name)', 'where they are asked, the first name is needed');
SELECT is(pg_temp.form(6, 'nolast', 'nin', '18600000006', 'front.jpg', 'Ngozi', '  ', '1990-05-04'),
  'ERR_INVALID_ARGUMENT (last_name)', 'and the last name');
SELECT is(pg_temp.form(6, 'noborn', 'nin', '18600000006', 'front.jpg', 'Ngozi', 'Eze', NULL),
  'ERR_INVALID_ARGUMENT (date_of_birth)', 'and the birth date');
SELECT is(pg_temp.form(6, 'markup', 'nin', '18600000006', 'front.jpg', '<b>Ngozi</b>', 'Eze',
                       '1990-05-04'),
  'ERR_INVALID_ARGUMENT (first_name)', 'a name is a name, and the refusal does not repeat it');
SELECT is(pg_temp.on_file(6) || ', ' || pg_temp.traces(6), 'no number, 0',
  'and without all three nothing is kept');

-- The age, on both sides of both birthdays. The day is the person's own and not the server's:
-- one of these two places always has another date than the server.
UPDATE public.profiles SET timezone = (
  SELECT z FROM unnest(ARRAY['Pacific/Kiritimati', 'Etc/GMT+12']) z
  WHERE (now() AT TIME ZONE z)::date <> current_date LIMIT 1)
WHERE user_id = pg_temp.uid(6);
SELECT is(
  (SELECT array_agg(pg_temp.form(6, 'age' || n, 'nin', '18600000006', 'front.jpg', 'Ngozi', 'Eze', born)
                    ORDER BY n)
   FROM private.meet_local_today(pg_temp.uid(6)) AS t(today)
   CROSS JOIN LATERAL unnest(ARRAY[
     (today - interval '18 years' + interval '1 day')::date::text,
     (today - interval '101 years')::date::text,
     (today + 1)::text, 'infinity', '-infinity', '0044-03-15 BC']) WITH ORDINALITY AS b(born, n)),
  array_fill('ERR_INVALID_ARGUMENT (date_of_birth)'::text, ARRAY[6]),
  'somebody who is 18 tomorrow, 101 today, not born yet or born at no date is refused');
SELECT is(
  (SELECT array_agg(c.date_of_birth = b.born ORDER BY b.n)
   FROM private.meet_local_today(pg_temp.uid(6)) AS t(today)
   CROSS JOIN LATERAL unnest(ARRAY[
     (today - interval '18 years')::date,
     (today - interval '101 years' + interval '1 day')::date]) WITH ORDINALITY AS b(born, n)
   CROSS JOIN LATERAL private.check_id_details(pg_temp.uid(6), 'A', 'B', b.born) c),
  ARRAY[true, true], 'somebody who is 18 today or 101 tomorrow is not');

-- The name.
SELECT is(
  (SELECT array_agg(private.legal_name(v) ORDER BY n) FROM unnest(ARRAY[
     '  Ngozi   Ada ', U&'O\2019Neil\2010Ade', 'J', U&'\1ECCla\0301ju\0300mo\0323\0300ke\0323\0301',
     U&'\0645\064F\062D\064E\0645\0651\064E\062F', U&'\0915\0943\0937\094D\0923\093E',
     U&'\738B\5C0F\660E', U&'Ng\200Bozi', U&'Jose\0301', repeat('a', 80)]) WITH ORDINALITY AS x(v, n)),
  ARRAY['Ngozi Ada', 'O''Neil-Ade', 'J',
        normalize(U&'\1ECCla\0301ju\0300mo\0323\0300ke\0323\0301', NFC),
        normalize(U&'\0645\064F\062D\064E\0645\0651\064E\062F', NFC),
        U&'\0915\0943\0937\094D\0923\093E', U&'\738B\5C0F\660E', 'Ngozi', U&'Jos\00E9', repeat('a', 80)],
  'names of any language are kept, trimmed and as they read');
SELECT is(
  (SELECT array_agg(x.v ORDER BY n) FROM unnest(ARRAY[
     '', '   ', 'Ngozi1', 'Ngozi_Ada', 'ngozi@ada', 'Ngozi; DROP', '-', '''', '- ''', E'Ngozi\\Ada',
     U&'Ngozi\0661', U&'Ngozi\0966', U&'\200B\2060', U&'\061C', U&'\180E', U&'\3164',
     U&'Ngozi \+01F600', '{"a":1}', repeat('a', 81), U&'\0301']) WITH ORDINALITY AS x(v, n)
   WHERE private.legal_name(x.v) IS NOT NULL),
  NULL, 'and no digit, sign, picture, empty line or 81st letter is one');

-- Kept, and sealed.
SELECT is(pg_temp.form(6, 'six', 'nin', '18600000006', 'front.jpg', ' Ngozi ', U&'O\2019Neil-Ade',
                       '1990-05-04'), 'in_review / in_review', 'with all three the form is taken');
SELECT is(pg_temp.on_file(6),
  'nin 18600000006; number in_review x1; photo in_review x1 front.jpg; Ngozi O''Neil-Ade 1990-05-04',
  'and the name and the birth date are on file beside the number');
SELECT is((
  SELECT count(*)::int
  FROM kyc.identity_documents d
  CROSS JOIN unnest(ARRAY[d.first_name_ciphertext, d.last_name_ciphertext,
                          d.date_of_birth_ciphertext]) c
  WHERE d.user_id = pg_temp.uid(6)
    AND get_byte(c, 0) = 1
    AND position('Ngozi'::bytea IN c) = 0 AND position('Neil'::bytea IN c) = 0
    AND position('1990'::bytea IN c) = 0), 3, 'all three sealed');
SELECT throws_ok(format(
  $$SELECT private.open('identity_details', d.first_name_ciphertext, 'identity_document:%s:first_name')
    FROM kyc.identity_documents d WHERE d.user_id = %L$$,
  (SELECT d.id FROM kyc.identity_documents d WHERE d.user_id = pg_temp.uid(1)), pg_temp.uid(6)),
  'P0001', 'ERR_CIPHERTEXT_INVALID', 'to that one document: on another row they do not open');
SELECT ok(NOT has_table_privilege('authenticated', 'kyc.identity_documents', 'SELECT')
  AND NOT has_table_privilege('service_role', 'kyc.identity_documents', 'SELECT')
  AND NOT has_schema_privilege('authenticated', 'kyc', 'USAGE'),
  'and nobody reads the row itself');
SELECT is((
  SELECT count(*)::int FROM (
    SELECT o.payload::text AS line FROM private.outbox o
    WHERE o.aggregate_id = pg_temp.uid(6)::text OR o.payload::text LIKE '%' || pg_temp.uid(6) || '%'
    UNION ALL
    SELECT to_jsonb(l)::text FROM audit.log l
    WHERE l.actor_id = pg_temp.uid(6) OR to_jsonb(l)::text LIKE '%' || pg_temp.uid(6) || '%'
    UNION ALL
    SELECT to_jsonb(k)::text || encode(k.request_hash, 'escape') FROM private.idempotency_keys k
    WHERE k.user_id = pg_temp.uid(6)
    UNION ALL
    SELECT to_jsonb(n)::text FROM public.notifications n WHERE n.user_id = pg_temp.uid(6)) t
  WHERE t.line ~* 'ngozi|neil|1990-05-04|18600000006'), 0,
  'no event, no audit row, no stored answer and no notice has any of it');
SELECT is((SELECT k.request_hash FROM private.idempotency_keys k
           WHERE k.user_id = pg_temp.uid(6) AND right(k.key, 9) = '-form-six'),
  sha256(convert_to(jsonb_build_object(
    'id_type', 'nin',
    'blind_index', encode(private.blind_index('identity_number', '18600000006'), 'hex'),
    'issuing_country', NULL,
    'photo_path', pg_temp.uid(6) || '/front.jpg',
    'details', encode(private.blind_index('identity_details',
      jsonb_build_array(' Ngozi ', U&'O\2019Neil-Ade', '1990-05-04')::text), 'hex'))::text, 'UTF8')),
  'what a retry is recognised by holds them only under a key of the server');
SELECT is((
  SELECT array[a ~ 'government_id', a ~* 'ngozi|neil|1990-05-04|18600000006']
  FROM pg_temp.call(6, $$
    SELECT public.get_bootstrap()::text || string_agg(k::text, ' ')
    FROM public.get_my_kyc_profile('provider') k$$) a), ARRAY[true, false],
  'and no app reads any of it back');

-- Corrected, and left alone.
SELECT is(pg_temp.form(6, 'typo', 'nin', '18600000006', NULL, 'Ngozi', 'Eze', '1990-05-04'),
  'in_review / in_review', 'while it waits, a wrong name can be put right');
SELECT is(pg_temp.on_file(6),
  'nin 18600000006; number in_review x2; photo in_review x1 front.jpg; Ngozi Eze 1990-05-04',
  'which is a new submission of the number and not of the photo');
SELECT is(pg_temp.form(6, 'same', 'nin', '18600000006', 'front.jpg', 'Ngozi', 'Eze', '1990-05-04'),
  'in_review / in_review', 'the same answers again are taken');
SELECT is(pg_temp.on_file(6),
  'nin 18600000006; number in_review x2; photo in_review x1 front.jpg; Ngozi Eze 1990-05-04',
  'and move nothing');
SELECT is(pg_temp.old_number(6, 'six', 'nin', '18600000006'), 'taken',
  'an installed app, which cannot ask, sends the number while the switch is on');
SELECT is(pg_temp.on_file(6),
  'nin 18600000006; number in_review x2; photo in_review x1 front.jpg; Ngozi Eze 1990-05-04',
  'and what was told about the same number stays');
SELECT is(pg_temp.old_number(6, 'six-b', 'nin', '18600000066'), 'taken', 'with another number');
SELECT is(pg_temp.on_file(6), 'nin 18600000066; number in_review x3; photo in_review x1 front.jpg',
  'it goes: it was told about the first');

-- Approved with them, and approved without.
SELECT is(pg_temp.form(6, 'back', 'nin', '18600000006', 'front.jpg', 'Ngozi', 'Eze', '1990-05-04'),
  'in_review / in_review', 'the first number comes back with its name');
SELECT pg_temp.decide(6, 'six-number', 'number', 'approved');
SELECT is(pg_temp.form(6, 'renamed', 'nin', '18600000006', 'second.jpg', 'Amaka', 'Eze', '1990-05-04'),
  'ERR_KYC_STEP_INVALID', 'another name does not take the place of the approved one');
SELECT is(pg_temp.form(6, 'reborn', 'nin', '18600000006', 'second.jpg', 'Ngozi', 'Eze', '1991-05-04'),
  'ERR_KYC_STEP_INVALID', 'nor does another birth date');
SELECT is(pg_temp.on_file(6),
  'nin 18600000006; number verified x4; photo in_review x1 front.jpg; Ngozi Eze 1990-05-04',
  'and the approved ones stay');
SELECT is(pg_temp.decide(5, 'five-number', 'number', 'approved'), 'verified',
  'a number is approved that came without a name');
SELECT is(pg_temp.form(5, 'later', 'nin', '18600000005', 'second.jpg', 'Bola', 'Ade', '1988-08-08'),
  'verified / in_review', 'its photo can still be sent with the form that asks for one');
SELECT is(pg_temp.on_file(5), 'nin 18600000005; number verified x1; photo in_review x3 second.jpg',
  'and a name no officer will look at is not kept');

-- Refused, and the switch off again.
SELECT is(pg_temp.form(7, 'seven', 'nin', '18600000007', 'front.jpg', 'Sade', 'Bello', '1985-02-28'),
  'in_review / in_review', 'somebody else sends all of it');
SELECT pg_temp.decide(7, 'seven-number', 'number', 'rejected');
SELECT is(pg_temp.on_file(7), 'no number; number rejected x1; photo in_review x1 front.jpg',
  'a refusal takes the name and the birth date off file with the number');
SELECT is(pg_temp.form(7, 'again', 'nin', '18600000007', NULL, 'Sade', 'Bello', '1985-02-28'),
  'in_review / in_review', 'the person sends them again, without another picture');
UPDATE public.feature_flags SET enabled = false WHERE key = 'kyc.id_details' AND country_code = 'NG';
SELECT is(pg_temp.form(7, 'again', 'nin', '18600000007', NULL, 'Sade', 'Bello', '1985-02-28'),
  'in_review / in_review', 'a retry that comes after the switch was turned off is still that call');
SELECT is(pg_temp.form(7, 'off', 'nin', '18600000007', 'front.jpg', 'Another', 'Name', '1970-01-01'),
  'in_review / in_review', 'and a new form then is taken without the name');
SELECT is(pg_temp.on_file(7),
  'nin 18600000007; number in_review x2; photo in_review x1 front.jpg; Sade Bello 1985-02-28',
  'what was told while it was on stays with the number');

-- ---------------------------------------------------------------------------
-- Ten a day, by whichever function.
-- ---------------------------------------------------------------------------
SELECT is((
  SELECT string_agg(CASE WHEN n % 2 = 0
                         THEN pg_temp.form(10, 'day' || n, 'nin', '186000010' || lpad(n::text, 2, '0'),
                                           'front.jpg')
                         ELSE pg_temp.old_number(10, 'day' || n, 'nin',
                                                 '186000010' || lpad(n::text, 2, '0')) END,
                    ', ' ORDER BY n)
  FROM generate_series(1, 9) n),
  'taken, in_review / in_review, taken, in_review / in_review, taken, in_review / in_review, '
  || 'taken, in_review / in_review, taken', 'nine numbers go through the two functions in turn');
SELECT is(pg_temp.form(10, 'refused', 'nin', '18600000003', 'front.jpg'),
  'ERR_IDENTITY_ALREADY_REGISTERED', 'a refused one does not count');
SELECT is(pg_temp.old_number(10, 'day9', 'nin', '18600001009'), 'taken', 'nor does a repeated one');
SELECT is(pg_temp.old_photo(10, 'photo', 'second.jpg'), 'in_review', 'nor a photo alone');
SELECT is(pg_temp.form(10, 'day10', 'nin', '18600001010', 'front.jpg'), 'in_review / in_review',
  'the tenth is taken');
SELECT is(pg_temp.form(10, 'day11', 'nin', '18600001011', 'front.jpg'), 'ERR_RATE_LIMITED',
  'the eleventh is not');
SELECT is(pg_temp.old_number(10, 'day11', 'nin', '18600001011'), 'ERR_RATE_LIMITED',
  'by neither function');
SELECT is(pg_temp.on_file(10), 'nin 18600001010; number in_review x10; photo in_review x3 front.jpg',
  'and the tenth is what stays on file');
SELECT is(pg_temp.form(11, 'day1', 'nin', '18600001101', 'front.jpg'), 'in_review / in_review',
  'somebody else has their own ten');

-- ---------------------------------------------------------------------------
-- No kind of ID goes without its photo, also when the call leaves the photo out altogether.
-- ---------------------------------------------------------------------------
SELECT is((
  SELECT array_agg(pg_temp.call(p.who, format(
           $$SELECT public.submit_identity(%L, %L, %L)::text$$,
           'key-186-bare-' || p.who || '-' || k.kind, k.kind, '18600000013')))
  FROM (VALUES (13, 'NG'), (17, 'RW')) AS p(who, country)
  JOIN public.countries c ON c.code = p.country
  CROSS JOIN LATERAL jsonb_array_elements_text(c.config #> '{client,accepted_id_types}') AS k(kind)),
  array_fill('ERR_INVALID_ARGUMENT (photo_path)'::text, ARRAY[8]),
  'each of the kinds Nigeria and Rwanda take is refused without a photo');

-- ---------------------------------------------------------------------------
-- The country that issued it.
-- ---------------------------------------------------------------------------
SELECT is((
  SELECT count(*)::int || ' ' || min(private.iso_country_code(lower(a.c || b.c)))
         || ' ' || max(private.iso_country_code(a.c || b.c))
  FROM (SELECT chr(n) FROM generate_series(65, 90) n) AS a(c)
  CROSS JOIN (SELECT chr(n) FROM generate_series(65, 90) n) AS b(c)
  WHERE private.iso_country_code(a.c || b.c) IS NOT NULL),
  '250 AD ZW', 'the list has the 249 countries of the standard, and Kosovo');
CREATE FUNCTION pg_temp.issued(p_user integer, p_key text, p_type text, p_number text,
                               p_country text, p_file text DEFAULT 'front.jpg')
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.call(p_user, format(
    $$SELECT concat_ws(' ', a ->> 'id_type', a ->> 'issuing_country', a ->> 'number_status',
                       a ->> 'photo_status')
      FROM public.submit_identity(p_idempotency_key => %L, p_id_type => %L, p_id_number => %L,
        p_photo_path => %L, p_issuing_country => %L) a$$,
    'key-186-issued-' || p_key, p_type, p_number, pg_temp.uid(p_user) || '/' || p_file, p_country));
$fn$;
-- Which country is on file, and whether the person named it.
CREATE FUNCTION pg_temp.country_on_file(p_user integer) RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg(concat_ws(' ', d.id_type, d.issuing_country,
                              CASE WHEN NOT d.issuing_country_given THEN 'not' END, 'named'), ' + ')
  FROM kyc.identity_documents d WHERE d.user_id = pg_temp.uid(p_user);
$fn$;
SELECT is(pg_temp.issued(17, 'uganda', 'passport', 'U1860017', ' ug '),
  'passport UG in_review in_review', 'somebody in Rwanda sends the passport of another country');
SELECT is(pg_temp.country_on_file(17), 'passport UG named', 'which is kept beside the kind');
SELECT is((
  SELECT array_agg(pg_temp.issued(18, 'none' || n, 'drivers_licence', 'R1860018', c) ORDER BY n)
  FROM unnest(ARRAY['XX', 'ZZ', 'EU', 'UK', 'UGA', 'U', '12', 'Uganda', U&'\FF35\FF27'])
       WITH ORDINALITY AS t(c, n)),
  array_fill('ERR_INVALID_ARGUMENT (issuing_country)'::text, ARRAY[9]),
  'a country there is not is refused');
SELECT is((
  SELECT array_agg(pg_temp.issued(18, 'blank' || n, 'drivers_licence', 'R1860018', c) ORDER BY n)
  FROM unnest(ARRAY[NULL, '', '  ']) WITH ORDINALITY AS t(c, n)),
  array_fill('drivers_licence RW in_review in_review'::text, ARRAY[3]),
  'where none is named it is the account''s own');
SELECT is(pg_temp.country_on_file(18), 'drivers_licence RW not named', 'and is known to be only that');
SELECT is(pg_temp.issued(19, 'ignored', 'national_id', '1186000000000019', 'XX') || ', '
          || pg_temp.country_on_file(19),
  'national_id RW in_review in_review, national_id RW not named',
  'a national ID is its own country''s, whatever is sent for it');

-- One identity, one account.
SELECT is(pg_temp.issued(19, 'kenya', 'passport', 'U1860017', 'KE'),
  'passport KE in_review in_review', 'the same number from another country is another passport');
SELECT is(pg_temp.issued(13, 'uganda', 'passport', 'U1860017', 'UG'),
  'ERR_IDENTITY_ALREADY_REGISTERED', 'from the same country it is the same one, wherever it is sent');
SELECT is(pg_temp.old_number(20, 'uganda', 'passport', 'U1860017'),
  'ERR_IDENTITY_ALREADY_REGISTERED', 'and an older app, which names no country, is no way round that');
SELECT is(pg_temp.old_number(21, 'old', 'passport', 'P1860021') || ', ' || pg_temp.country_on_file(21),
  'taken, passport RW not named', 'what an older app sends is filed as it always was');
SELECT is(pg_temp.issued(22, 'named', 'passport', 'P1860021', 'UG'),
  'ERR_IDENTITY_ALREADY_REGISTERED',
  'nor does naming a country free a passport that is on file without one');
SELECT is(pg_temp.issued(14, 'elsewhere', 'passport', 'P1860021', 'GH'),
  'passport GH in_review in_review', 'two passports of two countries may have one number');
SELECT is(pg_temp.old_number(26, 'uganda', 'passport', 'U1860017') || ', '
          || pg_temp.country_on_file(26),
  'taken, passport NG not named', 'without a country it is filed under the account''s');
SELECT is(pg_temp.issued(26, 'uganda', 'passport', 'U1860017', 'UG') || ', '
          || pg_temp.country_on_file(26),
  'ERR_IDENTITY_ALREADY_REGISTERED, passport NG not named',
  'and it cannot be moved to a country where that number is on file');

-- What its holder may change.
SELECT is(pg_temp.issued(21, 'named', 'passport', 'P1860021', 'UG') || ', '
          || pg_temp.country_on_file(21),
  'passport UG in_review in_review, passport UG named', 'its holder may name the country later');
SELECT is(pg_temp.on_file(21),
  'passport P1860021; number in_review x2; photo in_review x1 front.jpg',
  'which is another thing for the officer to look at');
SELECT is(pg_temp.old_number(21, 'again', 'passport', 'P1860021') || ', '
          || pg_temp.country_on_file(21) || ', ' || pg_temp.on_file(21),
  'taken, passport UG named, passport P1860021; number in_review x2; photo in_review x1 front.jpg',
  'and the number alone, sent again by an older app, leaves it there');
UPDATE public.profiles SET country_code = 'RW' WHERE user_id = pg_temp.uid(14);
SELECT is(pg_temp.old_number(21, 'neighbour', 'passport', 'P1860021'), 'taken',
  'also when somebody whose passport has the same number moves to their country');
SELECT is(pg_temp.old_number(23, 'old', 'passport', 'P1860023') || ' '
          || pg_temp.old_photo(23, 'old', 'front.jpg') || ' '
          || pg_temp.decide(23, 'old-number', 'number', 'approved') || ' '
          || pg_temp.decide(23, 'old-photo', 'photo', 'rejected'),
  'taken in_review verified rejected', 'a number approved without a country waits for its photo');
SELECT is(pg_temp.issued(23, 'named', 'passport', 'P1860023', 'UG', 'second.jpg') || ', '
          || pg_temp.country_on_file(23),
  'passport RW verified in_review, passport RW not named',
  'the form takes the photo and leaves what was approved');
SELECT is(pg_temp.decide(17, 'uganda-number', 'number', 'approved') || ' '
          || pg_temp.issued(17, 'moved', 'passport', 'U1860017', 'TZ', 'second.jpg'),
  'verified ERR_KYC_STEP_INVALID', 'approved with a country, it cannot be moved to another');

-- ---------------------------------------------------------------------------
-- Rwanda's three cards of one register.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.issued(24, 'resident', 'resident_id', '2 1860 0000 0000-024', NULL),
  'resident_id RW in_review in_review', 'a foreign resident sends their card');
SELECT is((
  SELECT array_agg(pg_temp.issued(25, 'one' || n, k, '2186000000000024', 'UG') ORDER BY n)
         || array_agg(pg_temp.old_number(25, 'one' || n, k, '2186000000000024') ORDER BY n)
  FROM unnest(ARRAY['resident_id', 'refugee_id', 'national_id', 'nin', 'refugeeId'])
       WITH ORDINALITY AS t(k, n)),
  array_fill('ERR_IDENTITY_ALREADY_REGISTERED'::text, ARRAY[10]),
  'its number is taken for all three cards, under every name an app has for them, and naming '
  || 'another country changes nothing');
SELECT throws_ok(format(
  $$INSERT INTO kyc.identity_documents (user_id, id_type, id_number_ciphertext,
                                        id_number_blind_index, issuing_country)
    SELECT %L, 'national_id', d.id_number_ciphertext, d.id_number_blind_index, 'RW'
    FROM kyc.identity_documents d WHERE d.user_id = %L$$, pg_temp.uid(25), pg_temp.uid(24)),
  '23505', NULL, 'the table itself holds to that');
SELECT is(pg_temp.issued(25, 'passport', 'passport', '2186000000000024', NULL),
  'passport RW in_review in_review', 'while on a passport it is another document');
SELECT is(pg_temp.issued(24, 'refugee', 'refugee_id', '2186000000000024', NULL) || ', '
          || pg_temp.on_file(24),
  'refugee_id RW in_review in_review, '
  || 'refugee_id 2186000000000024; number in_review x2; photo in_review x1 front.jpg',
  'its holder may still say which of the three it is');
SELECT is(pg_temp.decide(24, 'register-number', 'number', 'approved') || ' '
          || pg_temp.old_number(24, 'back', 'national_id', '2186000000000024'),
  'verified ERR_KYC_STEP_INVALID', 'until it is approved as one of them');
SELECT ok((
  SELECT bool_and(private.identity_number_fits('RW', k, repeat('7', n)))
  FROM unnest(ARRAY['national_id', 'resident_id', 'refugee_id', 'passport', 'drivers_licence']) k
  CROSS JOIN unnest(ARRAY[4, 8, 13, 15, 16, 17, 20, 36, 40]) n),
  'no number from Rwanda is refused for its length');

SELECT * FROM finish();
ROLLBACK;
