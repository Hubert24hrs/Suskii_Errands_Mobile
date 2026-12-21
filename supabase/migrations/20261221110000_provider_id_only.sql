-- Providers are verified with an identity document alone (ADR-0063). The owner, 2026-12-21: the
-- police step goes, and a provider is verified by submitting any valid identification card.
--
-- Since 20261220160000 a provider with no `kyc_steps_provider` row, which is every environment the
-- migrations build, was asked for a police clearance beside the typed ID number and the photo of
-- the ID. Nobody could send one: `submit_police_clearance` refuses anyone who has not recorded the
-- `criminal_record_check` consent (20261012130000), and neither the app nor the website records it.
-- So `submit_kyc_for_review` refused every applicant and no provider could be verified.
--
-- The default is now the ID number and its photo. A configured list still wins, so a country can
-- ask for a police clearance again by configuration, but only once the clients record that consent
-- (today the app's checkbox and the website's line send nothing): until then nobody applying
-- through the app or the website can complete a list naming `police_clearance`.
--
-- With the police step gone, the typed ID number is what a verified provider stands on, so the
-- rules around it must have no way round. They had one (review of 2026-12-21): `submit_kyc_step`
-- took any kind, so the ID number, the police clearance and the face checks could each be put in
-- the officer's queue without the function that checks them. A verified provider could reopen
-- their approved number and swap it, which freed it for a second account; an applicant could be
-- approved with no number on file at all; and a police clearance went in without its consent.
-- Now `submit_kyc_step` takes only the steps that have no function of their own (section 4), and
-- an officer cannot approve an ID number or a police clearance with nothing on file (section 5).

-- ---------------------------------------------------------------------------
-- 1. The steps a provider must complete.
-- ---------------------------------------------------------------------------

-- Replaced from 20261220160000_provider_verification_by_officer.sql. Only the provider default
-- changes.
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
    -- A provider: the ID they typed and a photo of it, which an officer holds the number against.
    -- A customer's list is not enforced (`customer_verification_required`).
    RETURN CASE WHEN p_mode = 'provider'
      THEN ARRAY['government_id', 'id_document_capture']::public.kyc_step_kind[]
      ELSE ARRAY['customer_facial']::public.kyc_step_kind[] END;
  END IF;

  SELECT array_agg(value::public.kyc_step_kind ORDER BY ord) INTO v_steps
  FROM jsonb_array_elements_text(v_config) WITH ORDINALITY AS t(value, ord);
  RETURN coalesce(v_steps, '{}'::public.kyc_step_kind[]);
END $$;

-- ---------------------------------------------------------------------------
-- 2. Rwanda accepts a driver's licence, as Nigeria does.
-- ---------------------------------------------------------------------------

-- Added to the end of the pack's own list, under Nigeria's name for it, and only where the list
-- exists and holds no licence under any spelling (`private.canonical_id_type` compares letters
-- only). Nothing else in the pack changes. The app, the website and the console already name the
-- document, and a number has no rule by kind: 4 to 40 characters once spaces, dots, slashes and
-- dashes are dropped.
UPDATE public.countries c
SET config = jsonb_set(c.config, '{client,accepted_id_types}',
                       (c.config #> '{client,accepted_id_types}') || '["drivers_licence"]'::jsonb)
WHERE c.code = 'RW'
  AND jsonb_typeof(c.config #> '{client,accepted_id_types}') = 'array'
  AND NOT EXISTS (
    SELECT 1
    FROM jsonb_array_elements_text(c.config #> '{client,accepted_id_types}') AS t(kind)
    WHERE lower(regexp_replace(t.kind, '[^A-Za-z]', '', 'g'))
          IN ('driverslicence', 'driverslicense'));

-- ---------------------------------------------------------------------------
-- 3. Standing worked out against the old list.
-- ---------------------------------------------------------------------------

-- `provider_verification` is derived from the steps by `private.refresh_verification`, which runs
-- only when a step is decided or a profile is submitted. Somebody whose ID number and photo were
-- both approved before this change would go on waiting for a police step nobody asks for. They
-- are verified now. Only `verified` is written, only from a standing the steps produce, and only
-- where every step the list now asks for is verified, so no standing goes down. An approved ID
-- number counts only with the number on file: before section 4, `submit_kyc_step` could put the
-- step in review with none, and an approval of that is the one section 5 now refuses.
UPDATE public.profiles p
SET provider_verification = 'verified'
WHERE p.provider_verification IN ('pending', 'in_review', 'rejected', 'expired')
  AND p.country_code IS NOT NULL
  AND cardinality(private.required_kyc_steps(p.country_code, 'provider')) > 0
  AND NOT EXISTS (
    SELECT 1
    FROM unnest(private.required_kyc_steps(p.country_code, 'provider')) AS r(kind)
    LEFT JOIN kyc.kyc_steps s ON s.user_id = p.user_id AND s.kind = r.kind
    WHERE s.status IS DISTINCT FROM 'verified'
       OR (r.kind = 'government_id'
           AND NOT EXISTS (SELECT 1 FROM kyc.identity_documents d WHERE d.user_id = p.user_id)));

-- ---------------------------------------------------------------------------
-- 4. A step that has its own function is sent only through it.
-- ---------------------------------------------------------------------------

-- Replaced from 20261218150400_inputs_checked.sql. The kinds it takes are the ones with no
-- function of their own; everything else is refused before anything is recorded. The others are
-- sent where their rules are: the ID number to `submit_identity_document` (one identity per
-- account, and an approved number cannot be swapped), the police clearance to
-- `submit_police_clearance` (the criminal-record consent and OD-09's age limit), the face checks
-- through the vendor's session (`record_vendor_check`: the vendor's verdict, never an officer's),
-- and the payout account waits on the gateway's name check. Sent here, each went to the officer's
-- queue with none of those checks, and the upsert below reopened a step already verified.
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

  PERFORM private.emit_event('kyc', v_uid::text, 'kyc.step_submitted',
    jsonb_build_object('user_id', v_uid, 'kind', p_kind));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'in_review'));
  RETURN 'in_review'::public.kyc_step_status;
END $$;

-- ---------------------------------------------------------------------------
-- 5. An approval stands on what is on file.
-- ---------------------------------------------------------------------------

-- Replaced from 20261217150000_audit_2026_12_17_fixes.sql. The two steps whose own function keeps
-- a record are approved only with that record: an ID number with its `kyc.identity_documents`
-- row, which one identity per account rests on, and a police clearance with a certificate waiting
-- for this decision. Neither can be missing for a step sent since section 4. One sent through
-- `submit_kyc_step` before it may be in review with nothing behind it, and approving it would be
-- approving nothing; rejecting it is still allowed, which asks the person to send it properly.
CREATE OR REPLACE FUNCTION public.decide_kyc_step(
  p_idempotency_key text,
  p_step_id uuid,
  p_decision public.kyc_decision,
  p_reason_key text DEFAULT NULL
)
RETURNS public.kyc_step_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_step   kyc.kyc_steps%ROWTYPE;
  v_status public.kyc_step_status;
BEGIN
  IF NOT private.has_admin_role(ARRAY['verification_officer', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'decide_kyc_step',
    jsonb_build_object('step_id', p_step_id, 'decision', p_decision));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.kyc_step_status;
  END IF;

  SELECT * INTO v_step FROM kyc.kyc_steps s WHERE s.id = p_step_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001';
  END IF;
  -- An officer cannot decide their own KYC. The matrix names this as a required deny test, and
  -- it is the one review that nobody else would notice.
  IF v_step.user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- C.2: nor the KYC of an account they onboarded, which admin-onboard created on a number of
  -- their choosing. Somebody else reviews it.
  IF EXISTS (SELECT 1 FROM public.admin_onboardings o
             WHERE o.user_id = v_step.user_id AND o.onboarded_by = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you onboarded this account';
  END IF;
  IF NOT private.admin_may_read_user(v_step.user_id,
                                     ARRAY['verification_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_step.status <> 'in_review' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF p_decision = 'rejected' AND (p_reason_key IS NULL OR btrim(p_reason_key) = '') THEN
    -- A rejection the person cannot act on is a rejection that will come back tomorrow.
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF p_decision = 'approved'
     AND ((v_step.kind = 'government_id'
           AND NOT EXISTS (SELECT 1 FROM kyc.identity_documents d
                           WHERE d.user_id = v_step.user_id))
          OR (v_step.kind = 'police_clearance'
              AND NOT EXISTS (SELECT 1 FROM kyc.police_clearances c
                              WHERE c.user_id = v_step.user_id AND c.decision IS NULL))) THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001',
      DETAIL = 'nothing is on file for this step; reject it so it is sent again';
  END IF;

  v_status := CASE WHEN p_decision = 'approved' THEN 'verified'::public.kyc_step_status
                   ELSE 'rejected'::public.kyc_step_status END;

  UPDATE kyc.kyc_steps s
  SET status = v_status, reviewer_id = v_uid, reviewed_at = now(),
      rejection_reason_key = CASE WHEN p_decision = 'rejected' THEN p_reason_key END
  WHERE s.id = p_step_id;

  IF v_step.kind = 'police_clearance' THEN
    UPDATE kyc.police_clearances c
    SET decision = p_decision, reviewer_id = v_uid, decided_at = now()
    WHERE c.user_id = v_step.user_id AND c.decision IS NULL;
  END IF;

  -- A decision on someone's identity is exactly the kind of act the hash-chained log is for.
  PERFORM private.audit_write('kyc.decide_step', 'kyc.kyc_steps', p_step_id::text,
    jsonb_build_object('status', v_step.status),
    jsonb_build_object('status', v_status, 'reviewer_id', v_uid),
    p_reason_key);
  PERFORM private.refresh_verification(v_step.user_id);
  PERFORM private.notify(v_step.user_id, 'system',
    CASE WHEN p_decision = 'approved' THEN 'notifKycApprovedTitle' ELSE 'notifKycRejectedTitle' END,
    CASE WHEN p_decision = 'approved' THEN 'notifKycApprovedBody' ELSE 'notifKycRejectedBody' END,
    jsonb_build_object('kind', v_step.kind, 'reason_key', p_reason_key), '/verify');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;
