-- Provider verification that can finish without an identity vendor (audit 2026-12-20, R.15;
-- ADR-0062).
--
-- The owner decided on 2026-12-15 that until an identity vendor is contracted providers are
-- verified by an officer's manual review, with no selfie step. The schema still assumed the
-- vendor in three places, and together they meant that on a database built from the migrations
-- nobody could ever become a verified provider, so no customer would ever receive an offer:
--
--   1. With no `kyc_steps_provider` row, `private.required_kyc_steps` asked for `provider_facial`.
--      No function accepts a liveness result (CR-20260923-09), both apps refuse to submit the
--      step, and `submit_kyc_for_review` refuses a profile with a required step not started.
--   2. `submit_identity_document` stored the number and never touched `kyc.kyc_steps`: the
--      `government_id` step was to be settled by the vendor's lookup. Without one it stayed
--      `not_started` for ever, so the same refusal followed even with the face step gone.
--   3. Nothing let an officer read the number that was typed, so the step could only have been
--      approved blind, and the number is what "one identity, one account" rests on.
--
-- So: the default list is the three steps a person can complete and an officer can check; a typed
-- ID number goes to the officer's queue like every other step; and the officer reads it the way
-- the other typed answers are read, with a second factor in the last five minutes and the read
-- written down before anything is returned.
--
-- One account, one identity, in both directions. Until a number is approved, sending a different
-- one replaces it, and a rejected number is let go: a mistyped number must not keep its real owner
-- out (`ERR_IDENTITY_ALREADY_REGISTERED`) with nobody able to release it. Once it is approved its
-- holder cannot swap it, because the swap would free it for a second account, which is the way
-- round a suspension.
--
-- And the kind of document is one the person's country accepts, under the country pack's own name
-- for it. It was any text at all, the app and the website spelled the same documents differently
-- (`votersCard`, `voters_card`), and the uniqueness is per kind: the same card could stand behind
-- two accounts.

-- ---------------------------------------------------------------------------
-- 1. The steps a provider must complete.
-- ---------------------------------------------------------------------------

-- Replaced from 20260921120100_kyc.sql. With no configuration the list is what can be completed
-- today. `provider_facial` returns by configuration, once something can answer it (RB-05).
CREATE OR REPLACE FUNCTION private.required_kyc_steps(p_country char(2), p_mode public.user_mode)
RETURNS public.kyc_step_kind[]
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_config jsonb;
  v_key    text := CASE WHEN p_mode = 'provider' THEN 'kyc_steps_provider'
                        ELSE 'kyc_steps_customer' END;
  v_steps  public.kyc_step_kind[];
BEGIN
  v_config := private.remote_config_json(v_key, p_country);
  IF v_config IS NULL OR jsonb_typeof(v_config) <> 'array' THEN
    -- A provider: who they are, the document that says so, and that they may be trusted in
    -- someone's home. A customer's list is not enforced (`customer_verification_required`).
    RETURN CASE WHEN p_mode = 'provider'
      THEN ARRAY['government_id', 'id_document_capture',
                 'police_clearance']::public.kyc_step_kind[]
      ELSE ARRAY['customer_facial']::public.kyc_step_kind[] END;
  END IF;

  SELECT array_agg(value::public.kyc_step_kind ORDER BY ord) INTO v_steps
  FROM jsonb_array_elements_text(v_config) WITH ORDINALITY AS t(value, ord);
  RETURN coalesce(v_steps, '{}'::public.kyc_step_kind[]);
END $$;

-- A list already configured with the face step would keep every applicant out, as the default did.
UPDATE public.remote_config rc
SET value = coalesce(
  (SELECT jsonb_agg(t.step ORDER BY t.ord)
   FROM jsonb_array_elements(rc.value) WITH ORDINALITY AS t(step, ord)
   WHERE t.step <> '"provider_facial"'::jsonb),
  '[]'::jsonb)
WHERE rc.key = 'kyc_steps_provider'
  AND jsonb_typeof(rc.value) = 'array'
  AND rc.value @> '["provider_facial"]'::jsonb;

-- ---------------------------------------------------------------------------
-- 2. A typed ID number is a step an officer reviews.
-- ---------------------------------------------------------------------------

-- The kinds of document a country accepts are in its pack (`config.client.accepted_id_types`, which
-- a country cannot go live without), and this answers from that list, under the pack's own name
-- whatever the client called the document. NULL for anything else, which the caller refuses: a
-- Rwandan has no BVN.
CREATE FUNCTION private.canonical_id_type(p_country char(2), p_id_type text)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH asked AS (
    SELECT CASE raw.k
             WHEN 'driverslicense' THEN 'driverslicence'
             WHEN 'intlpassport' THEN 'passport'
             WHEN 'internationalpassport' THEN 'passport'
             ELSE raw.k END AS k
    FROM (SELECT lower(regexp_replace(coalesce(p_id_type, ''), '[^A-Za-z]', '', 'g')) AS k) AS raw
  )
  SELECT t.kind
  FROM public.countries c
  CROSS JOIN LATERAL jsonb_array_elements_text(
    CASE WHEN jsonb_typeof(c.config #> '{client,accepted_id_types}') = 'array'
         THEN c.config #> '{client,accepted_id_types}' ELSE '[]'::jsonb END) AS t(kind)
  CROSS JOIN asked
  WHERE c.code = p_country
    AND (lower(regexp_replace(t.kind, '[^A-Za-z]', '', 'g')) = asked.k
         -- The national identity number is one document under two names: the apps' lists said
         -- `nin` in every country, and most packs say `national_id`.
         OR (asked.k = 'nin' AND t.kind = 'national_id')
         OR (asked.k = 'nationalid' AND t.kind = 'nin'))
  ORDER BY (lower(regexp_replace(t.kind, '[^A-Za-z]', '', 'g')) = asked.k) DESC
  LIMIT 1;
$$;
REVOKE ALL ON FUNCTION private.canonical_id_type(char, text) FROM PUBLIC, anon, authenticated;

-- Numbers already on file take the one name too, unless that would collide with another row: two
-- accounts that registered one document under two spellings are for an officer, not a migration.
UPDATE kyc.identity_documents d
SET id_type = private.canonical_id_type(d.issuing_country, d.id_type)
WHERE private.canonical_id_type(d.issuing_country, d.id_type) IS NOT NULL
  AND d.id_type <> private.canonical_id_type(d.issuing_country, d.id_type)
  AND NOT EXISTS (
    SELECT 1 FROM kyc.identity_documents o
    WHERE o.id <> d.id AND o.issuing_country = d.issuing_country
      AND o.id_number_blind_index = d.id_number_blind_index
      AND coalesce(private.canonical_id_type(o.issuing_country, o.id_type), o.id_type)
          = private.canonical_id_type(d.issuing_country, d.id_type));

-- Replaced from 20261012130000_sealed_pii.sql.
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

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('document_id', v_id));
  RETURN v_id;
END $$;

-- A rejected number is let go, by whatever rejected it. The person has to send a number again to
-- be reviewed again, so nothing is lost; and one that was mistyped, or was never theirs, stops
-- answering ERR_IDENTITY_ALREADY_REGISTERED to the person it does belong to.
CREATE FUNCTION private.release_rejected_identity()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  DELETE FROM kyc.identity_documents d WHERE d.user_id = NEW.user_id;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.release_rejected_identity() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER kyc_steps_release_rejected_identity
  AFTER UPDATE OF status ON kyc.kyc_steps
  FOR EACH ROW
  WHEN (NEW.kind = 'government_id' AND NEW.status = 'rejected'
        AND OLD.status IS DISTINCT FROM NEW.status)
  EXECUTE FUNCTION private.release_rejected_identity();

-- ---------------------------------------------------------------------------
-- 3. The officer reads what was typed.
-- ---------------------------------------------------------------------------

-- Replaced from 20261218160000_staff_scope_and_admin_sessions.sql. A `government_id` step answers
-- with the ID type and number, so the officer can hold them against the photograph of the
-- document. The gates are the ones the other typed answers already have.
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
  IF NOT (SELECT a.country_scope IS NULL OR v_country = ANY (a.country_scope)
          FROM public.admin_users a WHERE a.user_id = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  IF v_step.kind = 'government_id' THEN
    -- One row per account from now on; the newest, for an account that sent several before.
    SELECT * INTO v_doc FROM kyc.identity_documents d
    WHERE d.user_id = v_step.user_id
    ORDER BY d.created_at DESC, d.id
    LIMIT 1;
    IF NOT FOUND THEN
      RETURN NULL;
    END IF;
  ELSE
    SELECT pl.payload_ciphertext INTO v_blob FROM kyc.kyc_step_payloads pl
    WHERE pl.user_id = v_step.user_id AND pl.kind = v_step.kind;
    IF v_blob IS NULL THEN
      RETURN NULL;
    END IF;
  END IF;

  INSERT INTO audit.kyc_access (officer_id, subject_id, upload_ref, reason_code)
  VALUES (v_uid, v_step.user_id, 'payload:' || v_step.kind, p_reason_code);
  PERFORM private.audit_write('kyc.payload_access', 'kyc.kyc_step_payloads',
    v_step.user_id || ':' || v_step.kind, NULL,
    jsonb_build_object('subject_id', v_step.user_id), p_reason_code);

  IF v_step.kind = 'government_id' THEN
    RETURN jsonb_build_object(
      'id_type', v_doc.id_type,
      'id_number', private.open('identity_number', v_doc.id_number_ciphertext,
                                'identity_document:' || v_doc.id),
      'issuing_country', v_doc.issuing_country);
  END IF;
  RETURN private.open('kyc_payload', v_blob,
                      'kyc_payload:' || v_step.user_id || ':' || v_step.kind)::jsonb;
END $$;
