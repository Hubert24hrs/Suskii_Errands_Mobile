-- P3 (fix round 2026-12-22). `submit_identity_document` took any four to forty characters as an ID
-- number, so a NIN of five digits went to an officer's queue as if it were one. The two numbers
-- whose shape is certain are held to it now: a Nigerian NIN and a BVN are eleven digits each.
-- Everything else is taken as before, because a rule that is wrong turns away somebody with a good
-- document. Rwanda's national ID is sixteen digits by a secondary source only, and the format of
-- the ID that is replacing it is not published yet (OD-59).

-- Whether a number, already normalised, can be one of this kind. By the country and the pack's own
-- name for the document, never by what the client called it.
CREATE FUNCTION private.identity_number_fits(p_country char(2), p_id_type text, p_number text)
RETURNS boolean
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_number IS NULL OR length(p_number) NOT BETWEEN 4 AND 40 THEN false
    WHEN p_country = 'NG' AND p_id_type IN ('nin', 'bvn') THEN p_number ~ '^[0-9]{11}$'
    ELSE true END;
$$;
REVOKE ALL ON FUNCTION private.identity_number_fits(char, text, text)
  FROM PUBLIC, anon, authenticated;

-- Replaced whole. Otherwise the 20261222120330 definition.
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
  IF v_type IS NULL OR NOT private.identity_number_fits(v_country, v_type, v_number) THEN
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
