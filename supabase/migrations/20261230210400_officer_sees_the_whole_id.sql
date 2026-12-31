-- The provider's ID in one form (ADR-0070), part 6: the officer sees the whole ID on one page.
--
-- The number and the photo of an ID are two steps, and an officer holds one against the other. The
-- number could be opened from its own step only, which leaves the officer's list once it is
-- decided: with the number approved first, the photo was judged without it. Both steps now answer
-- with everything that is on file about that person's ID: the kind, the number and the country
-- that issued it, the name and the birth date where they were asked for, and how each of the two
-- halves stands.

-- One row for each thing that is opened, written before it is answered.
CREATE FUNCTION private.record_payload_access(
  p_officer uuid, p_subject uuid, p_what text, p_reason_code text)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  INSERT INTO audit.kyc_access (officer_id, subject_id, upload_ref, reason_code)
  VALUES (p_officer, p_subject, 'payload:' || p_what, p_reason_code);
  PERFORM private.audit_write('kyc.payload_access', 'kyc.kyc_step_payloads',
    p_subject || ':' || p_what, NULL,
    jsonb_build_object('subject_id', p_subject), p_reason_code);
END $$;
REVOKE ALL ON FUNCTION private.record_payload_access(uuid, uuid, text, text)
  FROM PUBLIC, anon, authenticated, service_role;

-- Replaced whole. Otherwise the 20261220160000 definition. New, for the two steps of an ID and for
-- no other:
--   * `issuing_country_given`: false where nobody was asked, and `issuing_country` is then only the
--     country of the account;
--   * `number_on_another_account`: the same kind and number is on file for another account under
--     another country, for the officer to compare with the photo;
--   * `first_name`, `last_name` and `date_of_birth`, NULL where they were not asked for;
--   * `number` and `photo`, each {"step_id", "status", "reason_key", "submitted_at",
--     "reviewed_at"} and for the photo its files as well, or NULL where that half was never sent;
--   * the same answer from the photo's step, which had none.
-- And for every step: an account without a country is open to the staff who work for all countries
-- and to nobody else, as everywhere.
-- The number's step still answers NULL while no number is on file. The photo's step always
-- answers, with NULL for what is not there, because its files have to be found from it.
CREATE OR REPLACE FUNCTION public.get_kyc_step_payload(p_step_id uuid, p_reason_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_step    kyc.kyc_steps%ROWTYPE;
  v_country char(2);
  v_blob    bytea;
  v_doc     kyc.identity_documents%ROWTYPE;
  v_place   text;
BEGIN
  IF NOT private.has_admin_role(ARRAY['verification_officer', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- Decrypted identity data: a second factor in the last five minutes, as document access asks.
  PERFORM private.require_recent_mfa();
  IF p_reason_code IS NULL OR btrim(p_reason_code) = '' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_step FROM kyc.kyc_steps s WHERE s.id = p_step_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001';
  END IF;
  IF v_step.user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- The officer's country scope, as on the queue (RLS matrix §4).
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_step.user_id;
  IF NOT coalesce((SELECT a.country_scope IS NULL OR v_country = ANY (a.country_scope)
                   FROM public.admin_users a WHERE a.user_id = v_uid), false) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  IF v_step.kind IN ('government_id', 'id_document_capture') THEN
    -- One row per account from now on; the newest, for an account that sent several before.
    SELECT * INTO v_doc FROM kyc.identity_documents d
    WHERE d.user_id = v_step.user_id
    ORDER BY d.created_at DESC, d.id
    LIMIT 1;
    IF FOUND THEN
      PERFORM private.record_payload_access(v_uid, v_step.user_id, 'government_id', p_reason_code);
      IF v_doc.first_name_ciphertext IS NOT NULL THEN
        PERFORM private.record_payload_access(v_uid, v_step.user_id, 'id_details', p_reason_code);
      END IF;
    ELSIF v_step.kind = 'government_id' THEN
      RETURN NULL;
    END IF;

    v_place := 'identity_document:' || v_doc.id;
    RETURN jsonb_build_object(
      'id_type', v_doc.id_type,
      'id_number', private.open('identity_number', v_doc.id_number_ciphertext, v_place),
      'issuing_country', v_doc.issuing_country,
      'issuing_country_given', v_doc.issuing_country_given,
      'number_on_another_account', EXISTS (
        SELECT 1 FROM kyc.identity_documents o
        WHERE o.id_number_blind_index = v_doc.id_number_blind_index
          AND o.register = v_doc.register AND o.user_id <> v_doc.user_id),
      'first_name', private.open('identity_details', v_doc.first_name_ciphertext,
                                 v_place || ':first_name'),
      'last_name', private.open('identity_details', v_doc.last_name_ciphertext,
                                v_place || ':last_name'),
      'date_of_birth', private.open('identity_details', v_doc.date_of_birth_ciphertext,
                                    v_place || ':date_of_birth'),
      'number', (
        SELECT jsonb_build_object('step_id', s.id, 'status', s.status,
                                  'reason_key', s.rejection_reason_key,
                                  'submitted_at', s.submitted_at, 'reviewed_at', s.reviewed_at)
        FROM kyc.kyc_steps s
        WHERE s.user_id = v_step.user_id AND s.kind = 'government_id'),
      'photo', (
        SELECT jsonb_build_object('step_id', s.id, 'status', s.status,
                                  'reason_key', s.rejection_reason_key,
                                  'submitted_at', s.submitted_at, 'reviewed_at', s.reviewed_at,
                                  'upload_refs', to_jsonb(s.upload_refs))
        FROM kyc.kyc_steps s
        WHERE s.user_id = v_step.user_id AND s.kind = 'id_document_capture'));
  END IF;

  SELECT pl.payload_ciphertext INTO v_blob FROM kyc.kyc_step_payloads pl
  WHERE pl.user_id = v_step.user_id AND pl.kind = v_step.kind;
  IF v_blob IS NULL THEN
    RETURN NULL;
  END IF;
  PERFORM private.record_payload_access(v_uid, v_step.user_id, v_step.kind::text, p_reason_code);
  RETURN private.open('kyc_payload', v_blob,
                      'kyc_payload:' || v_step.user_id || ':' || v_step.kind)::jsonb;
END $$;
