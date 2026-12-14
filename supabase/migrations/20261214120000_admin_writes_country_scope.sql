-- Audit 2026-12-14, finding B.1: country admins (and any country-scoped officer) could act
-- outside their country. `has_admin_role` lets `country_admin` stand in for
-- `verification_officer` and `support_agent` (20261210170100), and the queues scope by country,
-- but these five write paths checked the role only. Passing an id directly decided another
-- country's KYC step, opened its identity documents, or closed its SOS incident, fraud flag or
-- moderation case. Each now asks the same scope helper its queue uses, after loading the row.
-- Signatures, grants and behaviour for a super admin or an unscoped officer are unchanged.

-- Latest definition was in 20260921120100_kyc.sql; only the country check is new.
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

-- Latest definition was in 20261013120200_admin_step_up.sql; only the country check is new.
CREATE OR REPLACE FUNCTION public.request_document_access(p_upload_ref text, p_reason_code text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_subject uuid;
BEGIN
  IF NOT private.has_admin_role(ARRAY['verification_officer', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_upload_ref IS NULL OR p_reason_code IS NULL OR btrim(p_reason_code) = '' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  v_subject := private.try_uuid((string_to_array(p_upload_ref, '/'))[1]);
  IF v_subject IS NULL OR v_subject = v_uid THEN
    -- The folder is the subject's user id, and an officer may not fetch their own documents
    -- through the review path.
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF NOT private.admin_may_read_user(v_subject, ARRAY['verification_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  INSERT INTO audit.kyc_access (officer_id, subject_id, upload_ref, reason_code)
  VALUES (v_uid, v_subject, p_upload_ref, p_reason_code);
  PERFORM private.audit_write('kyc.document_access', 'storage.objects', p_upload_ref,
    NULL, jsonb_build_object('subject_id', v_subject), p_reason_code);
  RETURN p_upload_ref;
END $$;

-- Latest definition was in 20260921120000_safety.sql; only the country check is new.
CREATE OR REPLACE FUNCTION public.update_sos_incident(
  p_idempotency_key text,
  p_incident_id uuid,
  p_status public.sos_status,
  p_note text DEFAULT NULL
)
RETURNS public.sos_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_claim jsonb;
  v_from  public.sos_status;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'update_sos_incident',
    jsonb_build_object('incident_id', p_incident_id, 'status', p_status));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.sos_status;
  END IF;

  SELECT s.status INTO v_from FROM public.sos_incidents s
  WHERE s.id = p_incident_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_SOS_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.admin_may_read_user(
           (SELECT s.raised_by FROM public.sos_incidents s WHERE s.id = p_incident_id),
           ARRAY['support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- A closed incident stays closed: reopening hides how long the first one really took.
  IF v_from IN ('resolved', 'false_alarm') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.sos_incidents s
  SET status = p_status,
      ops_assignee_id = coalesce(s.ops_assignee_id, v_uid),
      ops_ack_at = coalesce(s.ops_ack_at, now()),
      partner_ack_at = CASE WHEN p_status = 'dispatched' THEN coalesce(s.partner_ack_at, now())
                            ELSE s.partner_ack_at END,
      resolution_note = coalesce(p_note, s.resolution_note),
      resolved_at = CASE WHEN p_status IN ('resolved', 'false_alarm') THEN now()
                         ELSE s.resolved_at END
  WHERE s.id = p_incident_id;

  PERFORM private.emit_event('sos', p_incident_id::text, 'sos.' || p_status::text,
    jsonb_build_object('incident_id', p_incident_id, 'from_status', v_from,
                       'to_status', p_status, 'by', v_uid, 'note', p_note));
  PERFORM private.broadcast('ops:sos', 'sos.updated',
    jsonb_build_object('incident_id', p_incident_id, 'status', p_status));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', p_status));
  RETURN p_status;
END $$;

-- Latest definition was in 20260921120300_risk.sql; only the country check is new.
CREATE OR REPLACE FUNCTION public.review_fraud_flag(
  p_idempotency_key text, p_flag_id uuid, p_confirmed boolean, p_note text)
RETURNS public.fraud_flag_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_flag   public.fraud_flags%ROWTYPE;
  v_status public.fraud_flag_status;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF nullif(btrim(coalesce(p_note, '')), '') IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a review needs a note';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'review_fraud_flag',
    jsonb_build_object('flag_id', p_flag_id, 'confirmed', p_confirmed));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.fraud_flag_status;
  END IF;

  SELECT * INTO v_flag FROM public.fraud_flags f WHERE f.id = p_flag_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_FRAUD_FLAG_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.admin_may_read_countries(
           private.fraud_subject_countries(v_flag.subject_kind, v_flag.subject_id),
           ARRAY['support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_flag.status <> 'open' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  v_status := CASE WHEN p_confirmed THEN 'confirmed' ELSE 'cleared'
              END::public.fraud_flag_status;
  UPDATE public.fraud_flags f
  SET status = v_status, reviewer_id = v_uid, reviewed_at = now(),
      resolution_note = btrim(p_note)
  WHERE f.id = p_flag_id;

  PERFORM private.audit_write('risk.review_flag', 'public.fraud_flags', p_flag_id::text,
    jsonb_build_object('status', v_flag.status, 'rule_key', v_flag.rule_key),
    jsonb_build_object('status', v_status), NULL);
  PERFORM private.emit_event('risk', p_flag_id::text, 'risk.flag_reviewed',
    jsonb_build_object('flag_id', p_flag_id, 'status', v_status, 'rule_key', v_flag.rule_key,
                       'subject_kind', v_flag.subject_kind, 'subject_id', v_flag.subject_id,
                       'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;

-- Latest definition was in 20261126120300_meet_v5_safety.sql; only the country check is new.
CREATE OR REPLACE FUNCTION public.decide_moderation_case(
  p_idempotency_key text, p_case_id uuid, p_uphold boolean)
RETURNS public.moderation_case_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_case   public.moderation_cases%ROWTYPE;
  v_status public.moderation_case_status;
  v_new    public.moderation_status;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'decide_moderation_case',
    jsonb_build_object('case_id', p_case_id, 'uphold', p_uphold));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.moderation_case_status;
  END IF;

  SELECT * INTO v_case FROM public.moderation_cases c WHERE c.id = p_case_id FOR UPDATE;
  -- Meet v5 M1-PR4: a Meet case is decided only through admin_meet_decide_case.
  IF NOT FOUND OR v_case.subject_kind LIKE 'meet\_%' THEN
    RAISE EXCEPTION 'ERR_MODERATION_CASE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.admin_may_read_countries(
           private.moderation_subject_countries(v_case.subject_kind, v_case.subject_id,
                                                v_case.author_id),
           ARRAY['support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_case.status <> 'open' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  v_status := CASE WHEN p_uphold THEN 'upheld' ELSE 'overturned' END::public.moderation_case_status;
  v_new := CASE WHEN p_uphold THEN 'rejected' ELSE 'approved' END::public.moderation_status;

  UPDATE public.moderation_cases c
  SET status = v_status, reviewer_id = v_uid, reviewed_at = now()
  WHERE c.id = p_case_id;

  IF v_case.subject_kind = 'message' THEN
    UPDATE public.messages m SET moderation_status = v_new
    WHERE m.id = v_case.subject_id::bigint;
  ELSIF v_case.subject_kind = 'rating' THEN
    UPDATE public.ratings r SET moderation_status = v_new WHERE r.id = v_case.subject_id::uuid;
  ELSIF v_case.subject_kind = 'request' THEN
    UPDATE public.requests r SET moderation_status = v_new WHERE r.id = v_case.subject_id::uuid;
    -- A rejected request has to leave the market, not merely carry a flag: the feed and the
    -- matcher read `status`, and a reviewer who takes content down expects it gone. Only while
    -- nobody has agreed to it — once there is a job and money behind it, taking it down is a
    -- dispute (Phase 5), not a moderation decision.
    IF p_uphold THEN
      UPDATE public.requests r
      SET status = 'cancelled', cancelled_at = now(),
          cancellation_reason_code = 'moderation_upheld', version = r.version + 1
      WHERE r.id = v_case.subject_id::uuid
        AND r.status IN ('draft', 'published', 'offers_received', 'negotiating');
    END IF;
  END IF;

  -- The author is told either way. A hold that is overturned is worth knowing about too: it is
  -- the difference between "the app is broken" and "somebody looked at it".
  IF v_case.author_id IS NOT NULL THEN
    PERFORM private.notify(v_case.author_id, 'system',
      'notification.moderation.title',
      CASE WHEN p_uphold THEN 'notification.moderation.upheld'
           ELSE 'notification.moderation.overturned' END,
      jsonb_build_object('case_id', p_case_id, 'subject_kind', v_case.subject_kind,
                         'rule_keys', ARRAY(SELECT l ->> 'rule_key'
                                            FROM jsonb_array_elements(v_case.labels) AS l)));
  END IF;

  PERFORM private.audit_write('moderation.decide', 'public.moderation_cases', p_case_id::text,
    jsonb_build_object('status', v_case.status), jsonb_build_object('status', v_status), NULL);
  PERFORM private.emit_event('moderation', p_case_id::text, 'moderation.decided',
    jsonb_build_object('case_id', p_case_id, 'status', v_status, 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;
