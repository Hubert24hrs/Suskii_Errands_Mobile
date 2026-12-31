-- The provider's ID in one form (ADR-0070), part 3: one call for the whole form.
--
-- The number of an ID and the photo of it are two steps, sent by two functions. Between the two
-- calls a person could stop, and a number without its photo is something no officer can check
-- (20261230120000). `submit_identity` takes both in one transaction: either both are on file
-- afterwards, or neither.
--
-- It has no rules of its own. Those of the two functions are moved into the helpers below, and
-- all three functions call them. Apps already installed go on sending the two halves by
-- themselves, in either order.

-- ---------------------------------------------------------------------------
-- 1. The rules, once.
-- ---------------------------------------------------------------------------

-- Whether a number, already normalised, can be one of this kind. Replaced whole, from the
-- 20261222120400 definition. New:
--   * The letters A to Z and digits, and nothing else. An officer compares a number with the photo
--     by reading it, so what reads the same has to be the same number.
--   * No length for a number from Rwanda. The new digital ID has another number than the cards it
--     replaces, and its holder may show a token in its place. The 200 characters are a limit to
--     what is kept, far beyond any number somebody types.
CREATE OR REPLACE FUNCTION private.identity_number_fits(
  p_country char(2), p_id_type text, p_number text)
RETURNS boolean
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_number IS NULL OR p_number !~ '^[A-Z0-9]+$' THEN false
    WHEN p_country = 'RW' THEN length(p_number) <= 200
    WHEN length(p_number) NOT BETWEEN 4 AND 40 THEN false
    WHEN p_country = 'NG' AND p_id_type IN ('nin', 'bvn') THEN p_number ~ '^[0-9]{11}$'
    ELSE true END;
$$;

-- The kind, the number and the country, as they will be kept. DETAIL names the answer that is
-- wrong, which somebody who has just filled in a whole form needs to know.
--
-- `country` is the account's own. `issuing_country` is the one the person named for a passport or
-- a driver's licence, which may be another country's, and NULL where none was named. Every other ID
-- is taken as the account's own country's, whatever was sent.
CREATE FUNCTION private.check_id_number(
  p_user uuid, p_id_type text, p_id_number text, p_issuing_country text DEFAULT NULL)
RETURNS TABLE (
  country char(2), id_type text, id_number text, number_index bytea, issuing_country char(2))
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
BEGIN
  SELECT p.country_code INTO country FROM public.profiles p WHERE p.user_id = p_user;
  IF country IS NULL THEN
    RAISE EXCEPTION 'ERR_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  id_type := private.canonical_id_type(country, p_id_type);
  IF id_type IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'id_type';
  END IF;
  IF id_type IN ('passport', 'drivers_licence') AND btrim(p_issuing_country) <> '' THEN
    issuing_country := private.iso_country_code(p_issuing_country);
    IF issuing_country IS NULL THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'issuing_country';
    END IF;
  END IF;
  -- How a number is printed, typed or copied is no part of it: no space and no dash of any kind,
  -- and no character that shows nothing.
  id_number := private.normalise_identifier(regexp_replace(
    private.without_invisible(p_id_number),
    '[\u00A0\u1680\u2000-\u200A\u2010-\u2015\u202F\u205F\u2212\u3000]', '', 'g'));
  IF NOT private.identity_number_fits(coalesce(issuing_country, country), id_type, id_number) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'id_number';
  END IF;
  number_index := private.blind_index('identity_number', id_number);
  RETURN NEXT;
END $$;
REVOKE ALL ON FUNCTION private.check_id_number(uuid, text, text, text)
  FROM PUBLIC, anon, authenticated, service_role;

-- Every upload must sit in the person's own folder, `kyc-docs/<user_id>/<file>`, and be there.
CREATE FUNCTION private.check_kyc_files(p_user uuid, p_refs text[])
RETURNS void
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_ref text;
BEGIN
  IF p_refs IS NULL THEN
    RETURN;
  END IF;
  FOREACH v_ref IN ARRAY p_refs LOOP
    IF (string_to_array(v_ref, '/'))[1] IS DISTINCT FROM p_user::text THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM storage.objects o
                   WHERE o.bucket_id = 'kyc-docs' AND o.name = v_ref) THEN
      RAISE EXCEPTION 'ERR_UPLOAD_NOT_FOUND' USING ERRCODE = 'P0001';
    END IF;
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION private.check_kyc_files(uuid, text[])
  FROM PUBLIC, anon, authenticated, service_role;

-- Ten accepted submissions of an ID in a day, by whichever function. One that is refused raises
-- and takes its count back with it; one that is only repeated never comes this far.
CREATE FUNCTION private.count_id_submission(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  -- Past the limit this raises ERR_RATE_LIMITED.
  PERFORM private.consume_rate_limit(p_user, 'id_submission',
    coalesce(private.remote_config_int('limits.id_submissions_per_day'), 10), interval '1 day');
END $$;
REVOKE ALL ON FUNCTION private.count_id_submission(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- One person's ID is changed by one call at a time. Two at once could each miss the number the
-- other was writing and leave both on file, one of which no officer would ever be shown. The two
-- steps are locked as well, so a decision an officer is just taking is either seen here or waits.
CREATE FUNCTION private.lock_id_steps(p_user uuid)
RETURNS TABLE (
  number_status public.kyc_step_status, photo_status public.kyc_step_status, photo_refs text[])
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_step record;
BEGIN
  number_status := 'not_started';
  photo_status := 'not_started';
  photo_refs := '{}';
  PERFORM pg_advisory_xact_lock(hashtextextended('id_steps:' || p_user::text, 0));
  FOR v_step IN
    SELECT s.kind, s.status, s.upload_refs FROM kyc.kyc_steps s
    WHERE s.user_id = p_user AND s.kind IN ('government_id', 'id_document_capture')
    ORDER BY s.kind
    FOR UPDATE
  LOOP
    IF v_step.kind = 'government_id' THEN
      number_status := v_step.status;
    ELSE
      photo_status := v_step.status;
      photo_refs := v_step.upload_refs;
    END IF;
  END LOOP;
  RETURN NEXT;
END $$;
REVOKE ALL ON FUNCTION private.lock_id_steps(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- The number half, from the 20261222120400 definition of `submit_identity_document`. New: the
-- issuing country, the kinds that share a register, and the name and the birth date beside the
-- number, all three or none. What is not given does not change what is on file for the same
-- number; another number starts with none of it.
CREATE FUNCTION private.store_id_number(
  p_user uuid, p_country char(2), p_id_type text, p_id_number text, p_number_index bytea,
  p_issuing_country char(2) DEFAULT NULL, p_first_name text DEFAULT NULL,
  p_last_name text DEFAULT NULL, p_date_of_birth date DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_approved boolean;
  v_named    boolean := p_issuing_country IS NOT NULL;
  v_issuer   char(2) := coalesce(p_issuing_country, p_country);
  v_told     boolean := num_nulls(p_first_name, p_last_name, p_date_of_birth) = 0;
  v_doc      kyc.identity_documents%ROWTYPE;
  v_same     boolean;
  v_renamed  boolean := false;
  v_changed  boolean;
  v_place    text;
  v_moved    integer;
BEGIN
  SELECT s.number_status = 'verified' INTO v_approved FROM private.lock_id_steps(p_user) s;
  -- Two accounts sending one number at the same moment take turns, so the second finds the first.
  PERFORM pg_advisory_xact_lock(
    hashtextextended('id_number:' || encode(p_number_index, 'hex'), 0));

  -- One identity, one account. The index tells us two submissions match without anything here
  -- reading either number. Where only one of the two names a country, the countries of the two
  -- accounts count, as they did for everybody before there was a country to name: the one the ID
  -- on file was sent from, and the one its holder lives in now.
  SELECT d.* INTO v_doc
  FROM kyc.identity_documents d
  WHERE d.id_number_blind_index = p_number_index
    AND d.register = private.id_register(v_issuer, p_id_type)
    AND (d.issuing_country = v_issuer
         OR (d.issuing_country_given <> v_named
             AND p_country IN (coalesce(d.account_country, d.issuing_country),
                               (SELECT p.country_code FROM public.profiles p
                                WHERE p.user_id = d.user_id))))
  ORDER BY d.user_id = p_user DESC
  LIMIT 1;
  v_same := coalesce(v_doc.user_id = p_user, false);

  -- An approved number is the one this account stands on, and its holder cannot swap it: the swap
  -- would free it for a second account, which is the way round a suspension. It comes first,
  -- because the answer is the same whether somebody else has the number that was sent or nobody.
  IF v_approved AND NOT v_same THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001';
  END IF;
  IF v_doc.id IS NOT NULL AND NOT v_same THEN
    RAISE EXCEPTION 'ERR_IDENTITY_ALREADY_REGISTERED' USING ERRCODE = 'P0001';
  END IF;
  IF NOT v_same THEN
    v_doc.id := gen_random_uuid();
  END IF;
  v_place := 'identity_document:' || v_doc.id;

  IF v_same AND v_told THEN
    v_renamed := (private.open('identity_details', v_doc.first_name_ciphertext,
                               v_place || ':first_name'),
                  private.open('identity_details', v_doc.last_name_ciphertext,
                               v_place || ':last_name'),
                  private.open('identity_details', v_doc.date_of_birth_ciphertext,
                               v_place || ':date_of_birth'))
                 IS DISTINCT FROM (p_first_name, p_last_name, p_date_of_birth::text);
  END IF;

  -- Nor can they change the kind, the name or the birth date it was approved with. What it was
  -- approved without, a name or an issuing country, stays off file: no officer would be asked to
  -- look at it.
  IF v_approved
     AND (v_doc.id_type <> p_id_type
          OR (v_renamed AND v_doc.first_name_ciphertext IS NOT NULL)) THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001';
  END IF;
  v_told := v_told AND NOT v_approved;
  -- The same number, and something else about it that the officer may have read already.
  v_changed := NOT v_approved
               AND (v_renamed OR v_doc.id_type <> p_id_type
                    OR (v_named AND v_doc.issuing_country <> v_issuer));

  BEGIN
    IF NOT v_same THEN
      INSERT INTO kyc.identity_documents (id, user_id, id_type, id_number_ciphertext,
                                          id_number_blind_index, issuing_country,
                                          issuing_country_given, account_country)
      VALUES (v_doc.id, p_user, p_id_type,
              private.seal('identity_number', p_id_number, v_place), p_number_index, v_issuer,
              v_named, p_country);
    ELSE
      -- The same person sending the same number again re-seals it under the current key version.
      UPDATE kyc.identity_documents d
      SET id_number_ciphertext = private.seal('identity_number', p_id_number, v_place),
          id_type = p_id_type,
          issuing_country = CASE WHEN v_named AND NOT v_approved
                                 THEN v_issuer ELSE d.issuing_country END,
          issuing_country_given = d.issuing_country_given OR (v_named AND NOT v_approved),
          account_country = coalesce(d.account_country, d.issuing_country)
      WHERE d.id = v_doc.id;
    END IF;
  EXCEPTION WHEN unique_violation THEN
    -- Somebody else's, under the country that was named just now.
    RAISE EXCEPTION 'ERR_IDENTITY_ALREADY_REGISTERED' USING ERRCODE = 'P0001';
  END;
  IF v_told THEN
    UPDATE kyc.identity_documents d
    SET first_name_ciphertext = private.seal('identity_details', p_first_name,
                                             v_place || ':first_name'),
        last_name_ciphertext = private.seal('identity_details', p_last_name,
                                            v_place || ':last_name'),
        date_of_birth_ciphertext = private.seal('identity_details', p_date_of_birth::text,
                                                v_place || ':date_of_birth')
    WHERE d.id = v_doc.id;
  END IF;

  -- And one account, one identity: the number just sent is the one this account now asks to
  -- stand on, so an earlier one that was never approved stops keeping anybody else out.
  DELETE FROM kyc.identity_documents d WHERE d.user_id = p_user AND d.id <> v_doc.id;

  -- The verdict is an officer's until a vendor's lookup can give one (CR-20260923-09). The same
  -- answers sent again change nothing that is already waiting or already approved. Other ones for
  -- a number that waits do.
  INSERT INTO kyc.kyc_steps (user_id, kind, status, upload_refs, attempt_count, submitted_at)
  VALUES (p_user, 'government_id', 'in_review', '{}'::text[], 1, now())
  ON CONFLICT (user_id, kind) DO UPDATE
  SET status = 'in_review',
      attempt_count = kyc.kyc_steps.attempt_count + 1,
      rejection_reason_key = NULL,
      reviewer_id = NULL,
      reviewed_at = NULL,
      submitted_at = now()
  WHERE NOT (v_same AND NOT v_changed
             AND kyc.kyc_steps.status IN ('in_review', 'verified'));
  GET DIAGNOSTICS v_moved = ROW_COUNT;
  IF v_moved > 0 THEN
    PERFORM private.emit_event('kyc', p_user::text, 'kyc.step_submitted',
      jsonb_build_object('user_id', p_user, 'kind', 'government_id'));
  END IF;
  RETURN v_doc.id;
END $$;
REVOKE ALL ON FUNCTION private.store_id_number(
  uuid, char, text, text, bytea, char, text, text, date)
  FROM PUBLIC, anon, authenticated, service_role;

-- A step made of files, from the 20261222120330 definition of `submit_kyc_step`.
CREATE FUNCTION private.store_kyc_files(p_user uuid, p_kind public.kyc_step_kind, p_refs text[])
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  INSERT INTO kyc.kyc_steps (user_id, kind, status, upload_refs, attempt_count, submitted_at)
  VALUES (p_user, p_kind, 'in_review', coalesce(p_refs, '{}'::text[]), 1, now())
  ON CONFLICT (user_id, kind) DO UPDATE
  SET status = 'in_review',
      upload_refs = coalesce(excluded.upload_refs, kyc.kyc_steps.upload_refs),
      attempt_count = kyc.kyc_steps.attempt_count + 1,
      rejection_reason_key = NULL,
      reviewer_id = NULL,
      reviewed_at = NULL,
      submitted_at = now();
  PERFORM private.emit_event('kyc', p_user::text, 'kyc.step_submitted',
    jsonb_build_object('user_id', p_user, 'kind', p_kind));
END $$;
REVOKE ALL ON FUNCTION private.store_kyc_files(uuid, public.kyc_step_kind, text[])
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. The two functions installed apps call.
-- ---------------------------------------------------------------------------

-- Replaced whole, from the 20261222120400 definition. The rules are in the helpers. New: the
-- day's limit. What a retry is recognised by is unchanged, so one that crosses this migration is
-- still answered as the first call was. The exception is a kind of ID or a number that is no longer
-- taken as it was: both are looked at before the retry is.
CREATE OR REPLACE FUNCTION public.submit_identity_document(
  p_idempotency_key text, p_id_type text, p_id_number text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_number record;
  v_claim  jsonb;
  v_id     uuid;
BEGIN
  SELECT * INTO v_number FROM private.check_id_number(v_uid, p_id_type, p_id_number);

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'submit_identity_document',
    jsonb_build_object('id_type', v_number.id_type,
                       'blind_index', encode(v_number.number_index, 'hex')));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'document_id')::uuid;
  END IF;
  PERFORM private.count_id_submission(v_uid);

  v_id := private.store_id_number(v_uid, v_number.country, v_number.id_type, v_number.id_number,
                                  v_number.number_index);
  -- Even when nothing moved: the step can be waiting already under a standing left behind.
  PERFORM private.refresh_refused_verification(v_uid);

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('document_id', v_id));
  RETURN v_id;
END $$;

-- Replaced whole, from the 20261222120330 definition. The rules about files are in the helpers;
-- nothing else is changed.
CREATE OR REPLACE FUNCTION public.submit_kyc_step(
  p_idempotency_key text,
  p_kind public.kyc_step_kind,
  p_upload_refs text[] DEFAULT NULL,
  p_payload jsonb DEFAULT NULL
)
RETURNS public.kyc_step_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_payload jsonb;
BEGIN
  IF p_kind IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF p_kind NOT IN ('id_document_capture', 'vehicle_documents', 'credentials', 'address',
                    'guarantor') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = CASE p_kind
                 WHEN 'government_id' THEN 'an ID number is sent through submit_identity_document'
                 WHEN 'police_clearance' THEN 'a police clearance is sent through submit_police_clearance'
                 ELSE 'this step is not sent through submit_kyc_step' END;
  END IF;
  -- The answer steps need their answer; the others never take one.
  IF p_kind IN ('address', 'guarantor', 'credentials') THEN
    IF p_payload IS NOT NULL OR p_kind <> 'credentials' THEN
      v_payload := private.kyc_payload_clean(p_kind, p_payload);
    END IF;
  ELSIF p_payload IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'submit_kyc_step',
    jsonb_build_object('kind', p_kind, 'refs', p_upload_refs,
                       'payload', CASE WHEN v_payload IS NOT NULL
                                       THEN md5(v_payload::text) END));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.kyc_step_status;
  END IF;

  PERFORM private.check_kyc_files(v_uid, p_upload_refs);

  IF v_payload IS NOT NULL THEN
    INSERT INTO kyc.kyc_step_payloads (user_id, kind, payload_ciphertext)
    VALUES (v_uid, p_kind,
            private.seal('kyc_payload', v_payload::text, 'kyc_payload:' || v_uid || ':' || p_kind))
    ON CONFLICT (user_id, kind) DO UPDATE
    SET payload_ciphertext = excluded.payload_ciphertext, updated_at = now();
  END IF;

  PERFORM private.store_kyc_files(v_uid, p_kind, p_upload_refs);
  PERFORM private.refresh_refused_verification(v_uid);

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'in_review'));
  RETURN 'in_review'::public.kyc_step_status;
END $$;

-- ---------------------------------------------------------------------------
-- 3. The whole form.
-- ---------------------------------------------------------------------------

-- Every kind of ID needs its photo. `p_photo_path` may be missing only when a photo is already
-- waiting or approved, and that photo stays: an officer can refuse the number alone, and a number
-- goes off file with the name and the birth date beside it, so the person sends those again and no
-- picture. While a number is on file, the photo is the photo of that kind of ID: a number of another
-- kind brings one, and the same picture sent for another kind goes back to the officers. The
-- argument has a default so that a kind can go without a photo one day, should a country's rules ask
-- for that, without a new version of the app.
--
-- What is approved stays. Another number over an approved one is refused, and so is a form for an
-- ID that is approved whole. While the number is not approved, a new photo replaces the one on
-- file even if that one was approved: another ID comes with its own photo.
--
-- `p_issuing_country` is two letters and counts for a passport and a driver's licence only.
--
-- Answers what is on file now and never the number, the name or the birth date:
--   {"document_id", "id_type", "issuing_country", "number_status", "photo_status"}
CREATE FUNCTION public.submit_identity(
  p_idempotency_key text,
  p_id_type text,
  p_id_number text,
  p_photo_path text DEFAULT NULL,
  p_first_name text DEFAULT NULL,
  p_last_name text DEFAULT NULL,
  p_date_of_birth date DEFAULT NULL,
  p_issuing_country text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid        uuid := private.require_user();
  v_number     record;
  v_claim      jsonb;
  v_first      text;
  v_last       text;
  v_born       date;
  v_steps      record;
  v_photo_good boolean;
  v_id         uuid;
  v_answer     jsonb;
BEGIN
  SELECT * INTO v_number
  FROM private.check_id_number(v_uid, p_id_type, p_id_number, p_issuing_country);

  -- The record of a request keeps no name and no date, only a keyed fingerprint of them. It is
  -- made of what was sent and not of what is asked, so a retry is still a retry when the switch
  -- was turned in between.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'submit_identity',
    jsonb_build_object(
      'id_type', v_number.id_type,
      'blind_index', encode(v_number.number_index, 'hex'),
      'issuing_country', v_number.issuing_country,
      'photo_path', p_photo_path,
      'details', encode(private.blind_index('identity_details',
        jsonb_build_array(p_first_name, p_last_name, p_date_of_birth)::text), 'hex')));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  PERFORM private.count_id_submission(v_uid);

  IF private.id_details_asked(v_uid, v_number.country) THEN
    SELECT * INTO v_first, v_last, v_born
    FROM private.check_id_details(v_uid, p_first_name, p_last_name, p_date_of_birth);
  END IF;

  SELECT * INTO v_steps FROM private.lock_id_steps(v_uid);
  -- Another kind over an approved number is refused below, and nobody needs a photo for that.
  v_photo_good := v_steps.photo_status IN ('in_review', 'verified')
                  AND cardinality(v_steps.photo_refs) > 0
                  AND (v_steps.number_status = 'verified'
                       OR NOT EXISTS (SELECT 1 FROM kyc.identity_documents d
                                      WHERE d.user_id = v_uid AND d.id_type <> v_number.id_type));
  IF p_photo_path IS NOT NULL THEN
    PERFORM private.check_kyc_files(v_uid, ARRAY[p_photo_path]);
  ELSIF NOT v_photo_good THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'photo_path';
  END IF;
  IF v_steps.number_status = 'verified' AND v_steps.photo_status = 'verified' THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001';
  END IF;

  v_id := private.store_id_number(v_uid, v_number.country, v_number.id_type, v_number.id_number,
                                  v_number.number_index, v_number.issuing_country, v_first, v_last,
                                  v_born);
  -- The photo that is on file and good, sent again, stays as it is.
  IF p_photo_path IS NOT NULL
     AND NOT (v_photo_good AND p_photo_path = ANY (v_steps.photo_refs)) THEN
    PERFORM private.store_kyc_files(v_uid, 'id_document_capture', ARRAY[p_photo_path]);
  END IF;
  PERFORM private.refresh_refused_verification(v_uid);

  SELECT * INTO v_steps FROM private.lock_id_steps(v_uid);
  v_answer := jsonb_build_object(
    'document_id', v_id,
    'id_type', v_number.id_type,
    'issuing_country', (SELECT d.issuing_country FROM kyc.identity_documents d
                        WHERE d.id = v_id),
    'number_status', v_steps.number_status,
    'photo_status', v_steps.photo_status);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_answer);
  RETURN v_answer;
END $$;
REVOKE ALL ON FUNCTION public.submit_identity(text, text, text, text, text, text, date, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_identity(text, text, text, text, text, text, date, text)
  TO authenticated;
