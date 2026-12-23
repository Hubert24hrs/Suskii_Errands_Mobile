-- B5, V13 and V16 (fix round 2026-12-22).
--
--   * B5, V13. An officer checks a typed ID number against the photo of the ID, which is a step of
--     its own. The number's row in the queue carried no file, so the console borrowed the photo from
--     the photo's row, and that row leaves the queue once it is decided: with the photo approved
--     first, or the number refused and sent again, there was nothing to check the number against.
--     The number's row now carries the photo itself, whatever was decided about it.
--   * V16. A step sent again after a refusal, or after a document ran out, went back to review while
--     the person's standing stayed "rejected" or "expired" until an officer next decided something,
--     so the app went on asking for documents that had already arrived.

-- After a step is sent. Only a standing that was refused or has run out is worked out again.
-- Somebody sending their first step is not in review until they ask to be
-- (`submit_kyc_for_review`), and somebody verified stays verified while a newer document waits
-- (ADR-0062). The provider's standing alone decides: these steps are the provider's, and the
-- customer's one step, the face check, comes back through `record_vendor_check`.
CREATE FUNCTION private.refresh_refused_verification(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.profiles p
             WHERE p.user_id = p_user
               AND p.provider_verification IN ('rejected', 'expired')) THEN
    PERFORM private.refresh_verification(p_user);
  END IF;
END $$;
REVOKE ALL ON FUNCTION private.refresh_refused_verification(uuid) FROM PUBLIC, anon, authenticated;

-- Replaced whole. Otherwise the 20260921120100 definition.
CREATE OR REPLACE FUNCTION public.kyc_review_queue(p_limit integer DEFAULT 50)
RETURNS TABLE (
  step_id       uuid,
  user_id       uuid,
  kind          public.kyc_step_kind,
  attempt_count smallint,
  upload_refs   text[],
  submitted_at  timestamptz,
  country_code  char(2)
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF NOT private.has_admin_role(ARRAY['verification_officer', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT s.id, s.user_id, s.kind, s.attempt_count,
         -- A number has no file of its own: it is checked against the same person's photo of the ID.
         CASE WHEN s.kind = 'government_id'
              THEN coalesce((SELECT nullif(ph.upload_refs, '{}') FROM kyc.kyc_steps ph
                             WHERE ph.user_id = s.user_id AND ph.kind = 'id_document_capture'),
                            s.upload_refs)
              ELSE s.upload_refs END,
         s.submitted_at, p.country_code
  FROM kyc.kyc_steps s
  JOIN public.profiles p ON p.user_id = s.user_id
  WHERE s.status = 'in_review'
    -- An officer works their own countries only, where a scope is set (RLS matrix §4).
    AND (SELECT a.country_scope IS NULL OR p.country_code = ANY (a.country_scope)
         FROM public.admin_users a WHERE a.user_id = v_uid)
    -- Nobody reviews themselves.
    AND s.user_id <> v_uid
  ORDER BY s.submitted_at
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- Replaced whole. Otherwise the 20261221110000 definition.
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
  v_ref     text;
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

  -- Every upload must sit in the caller's own folder: `kyc-docs/<user_id>/<file>`.
  IF p_upload_refs IS NOT NULL THEN
    FOREACH v_ref IN ARRAY p_upload_refs LOOP
      IF (string_to_array(v_ref, '/'))[1] IS DISTINCT FROM v_uid::text THEN
        RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
      END IF;
      IF NOT EXISTS (SELECT 1 FROM storage.objects o
                     WHERE o.bucket_id = 'kyc-docs' AND o.name = v_ref) THEN
        RAISE EXCEPTION 'ERR_UPLOAD_NOT_FOUND' USING ERRCODE = 'P0001';
      END IF;
    END LOOP;
  END IF;

  IF v_payload IS NOT NULL THEN
    INSERT INTO kyc.kyc_step_payloads (user_id, kind, payload_ciphertext)
    VALUES (v_uid, p_kind,
            private.seal('kyc_payload', v_payload::text, 'kyc_payload:' || v_uid || ':' || p_kind))
    ON CONFLICT (user_id, kind) DO UPDATE
    SET payload_ciphertext = excluded.payload_ciphertext, updated_at = now();
  END IF;

  INSERT INTO kyc.kyc_steps (user_id, kind, status, upload_refs, attempt_count, submitted_at)
  VALUES (v_uid, p_kind, 'in_review', coalesce(p_upload_refs, '{}'::text[]), 1, now())
  ON CONFLICT (user_id, kind) DO UPDATE
  SET status = 'in_review',
      upload_refs = coalesce(excluded.upload_refs, kyc.kyc_steps.upload_refs),
      attempt_count = kyc.kyc_steps.attempt_count + 1,
      rejection_reason_key = NULL,
      reviewer_id = NULL,
      reviewed_at = NULL,
      submitted_at = now();
  PERFORM private.refresh_refused_verification(v_uid);

  PERFORM private.emit_event('kyc', v_uid::text, 'kyc.step_submitted',
    jsonb_build_object('user_id', v_uid, 'kind', p_kind));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'in_review'));
  RETURN 'in_review'::public.kyc_step_status;
END $$;

-- Replaced whole. Otherwise the 20261220160000 definition.
CREATE OR REPLACE FUNCTION public.submit_identity_document(
  p_idempotency_key text, p_id_type text, p_id_number text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_type    text;
  v_number  text := private.normalise_identifier(p_id_number);
  v_index   bytea;
  v_claim   jsonb;
  v_country char(2);
  v_owner   uuid;
  v_id      uuid;
  v_same    boolean;
  v_moved   integer;
BEGIN
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  IF v_country IS NULL THEN
    RAISE EXCEPTION 'ERR_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  v_type := private.canonical_id_type(v_country, p_id_type);
  IF v_type IS NULL OR v_number IS NULL OR length(v_number) NOT BETWEEN 4 AND 40 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_index := private.blind_index('identity_number', v_number);

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'submit_identity_document',
    jsonb_build_object('id_type', v_type, 'blind_index', encode(v_index, 'hex')));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'document_id')::uuid;
  END IF;

  -- One identity, one account. The index tells us two submissions match without anything here
  -- reading either number.
  SELECT d.id, d.user_id INTO v_id, v_owner FROM kyc.identity_documents d
  WHERE d.issuing_country = v_country AND d.id_type = v_type
    AND d.id_number_blind_index = v_index;
  IF v_owner IS NOT NULL AND v_owner <> v_uid THEN
    RAISE EXCEPTION 'ERR_IDENTITY_ALREADY_REGISTERED' USING ERRCODE = 'P0001';
  END IF;
  v_same := v_id IS NOT NULL;

  -- An approved number is the one this account stands on, and its holder cannot swap it: the swap
  -- would free it for a second account, which is the way round a suspension.
  IF NOT v_same AND EXISTS (SELECT 1 FROM kyc.kyc_steps s
                            WHERE s.user_id = v_uid AND s.kind = 'government_id'
                              AND s.status = 'verified') THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001';
  END IF;

  IF v_id IS NULL THEN
    v_id := gen_random_uuid();
    BEGIN
      INSERT INTO kyc.identity_documents (id, user_id, id_type, id_number_ciphertext,
                                          id_number_blind_index, issuing_country)
      VALUES (v_id, v_uid, v_type,
              private.seal('identity_number', v_number, 'identity_document:' || v_id),
              v_index, v_country);
    EXCEPTION WHEN unique_violation THEN
      -- Somebody else registered the same number between the look and the write.
      RAISE EXCEPTION 'ERR_IDENTITY_ALREADY_REGISTERED' USING ERRCODE = 'P0001';
    END;
  ELSE
    -- The same person sending the same number again re-seals it under the current key version.
    UPDATE kyc.identity_documents d
    SET id_number_ciphertext = private.seal('identity_number', v_number,
                                            'identity_document:' || v_id)
    WHERE d.id = v_id;
  END IF;

  -- And one account, one identity: the number just sent is the one this account now asks to
  -- stand on, so an earlier one that was never approved stops keeping anybody else out.
  DELETE FROM kyc.identity_documents d WHERE d.user_id = v_uid AND d.id <> v_id;

  -- The verdict is an officer's until a vendor's lookup can give one (CR-20260923-09). The same
  -- number sent again changes nothing that is already waiting or already approved.
  INSERT INTO kyc.kyc_steps (user_id, kind, status, upload_refs, attempt_count, submitted_at)
  VALUES (v_uid, 'government_id', 'in_review', '{}'::text[], 1, now())
  ON CONFLICT (user_id, kind) DO UPDATE
  SET status = 'in_review',
      attempt_count = kyc.kyc_steps.attempt_count + 1,
      rejection_reason_key = NULL,
      reviewer_id = NULL,
      reviewed_at = NULL,
      submitted_at = now()
  WHERE NOT (v_same AND kyc.kyc_steps.status IN ('in_review', 'verified'));
  GET DIAGNOSTICS v_moved = ROW_COUNT;
  IF v_moved > 0 THEN
    PERFORM private.emit_event('kyc', v_uid::text, 'kyc.step_submitted',
      jsonb_build_object('user_id', v_uid, 'kind', 'government_id'));
  END IF;
  -- Even when nothing moved: the step can be waiting already under a standing left behind.
  PERFORM private.refresh_refused_verification(v_uid);

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('document_id', v_id));
  RETURN v_id;
END $$;

-- Replaced whole. Otherwise the 20261012130000 definition.
CREATE OR REPLACE FUNCTION public.submit_police_clearance(
  p_idempotency_key text,
  p_certificate_number text,
  p_issued_on date,
  p_expires_on date,
  p_upload_ref text DEFAULT NULL,
  p_document_name text DEFAULT NULL
)
RETURNS public.kyc_step_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_number  text := private.normalise_identifier(p_certificate_number);
  v_index   bytea;
  v_claim   jsonb;
  v_country char(2);
  v_max_age integer := coalesce(private.remote_config_int('police_clearance_max_age_months'), 6);
  v_id      uuid := gen_random_uuid();
BEGIN
  IF v_number IS NULL OR length(v_number) NOT BETWEEN 3 AND 60
     OR p_issued_on IS NULL OR p_expires_on IS NULL OR p_expires_on <= p_issued_on THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- The upload, when there is one, must sit in the caller's own kyc-docs folder.
  IF p_upload_ref IS NOT NULL
     AND (string_to_array(p_upload_ref, '/'))[1] IS DISTINCT FROM v_uid::text THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_index := private.blind_index('police_certificate', v_number);

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'submit_police_clearance',
    jsonb_build_object('blind_index', encode(v_index, 'hex'), 'issued_on', p_issued_on));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.kyc_step_status;
  END IF;

  IF NOT private.has_consent(v_uid, 'criminal_record_check') THEN
    RAISE EXCEPTION 'ERR_CONSENT_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
  -- OD-09's default: a certificate older than six months is not evidence of anything current.
  IF p_issued_on < (now() - make_interval(months => v_max_age))::date THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001';
  END IF;

  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;

  INSERT INTO kyc.police_clearances (id, user_id, country_code, document_name,
                                     certificate_number_ciphertext, certificate_blind_index,
                                     issued_on, expires_on, upload_ref)
  VALUES (v_id, v_uid, v_country, p_document_name,
          private.seal('police_certificate', v_number, 'police_clearance:' || v_id), v_index,
          p_issued_on, p_expires_on, p_upload_ref);

  INSERT INTO kyc.kyc_steps (user_id, kind, status, upload_refs, attempt_count, submitted_at,
                             expires_at)
  VALUES (v_uid, 'police_clearance', 'in_review',
          CASE WHEN p_upload_ref IS NULL THEN '{}'::text[] ELSE ARRAY[p_upload_ref] END,
          1, now(), p_expires_on::timestamptz)
  ON CONFLICT (user_id, kind) DO UPDATE
  SET status = 'in_review', attempt_count = kyc.kyc_steps.attempt_count + 1,
      upload_refs = excluded.upload_refs, expires_at = excluded.expires_at,
      rejection_reason_key = NULL, reviewer_id = NULL, reviewed_at = NULL, submitted_at = now();
  PERFORM private.refresh_refused_verification(v_uid);

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'in_review'));
  RETURN 'in_review'::public.kyc_step_status;
END $$;
