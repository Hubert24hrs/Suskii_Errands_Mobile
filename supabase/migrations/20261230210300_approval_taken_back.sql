-- The provider's ID in one form (ADR-0070), part 5: an approval can be taken back, and what was
-- decided can be found again.
--
-- `decide_kyc_step` takes a step that waits and nothing else. `reopen_kyc_step` takes an approved
-- one and turns it into a refused one, and everything after that is what a refusal has always
-- done: the person is asked for that step again, a number goes off file and is free for the person
-- it belongs to, and the standing is worked out from the steps.
--
-- What it does to somebody at work is what a document that ran out does (`expire_kyc_documents`):
-- every place that gives out work asks for the standing `verified` and for no other, so nothing
-- new can be taken on, and an errand already under way is finished. One that was agreed and is not
-- paid yet is given out when its payment arrives, which asks for the same standing; where it is
-- not given out, the customer is paid back.

-- ---------------------------------------------------------------------------
-- 1. Taking an approval back.
-- ---------------------------------------------------------------------------

-- One step per call. The photo of an ID keeps its own approval when the number loses its, and the
-- other way round: the officer says which of the two was wrong.
--
-- A step keeps its id when something else is sent for it. `p_reviewed_at` is the time of the
-- approval the officer has in front of them, as `kyc_decided_steps` and the officer's page give it:
-- that approval is taken back and no later one. It has no default, so no caller can forget it.
CREATE FUNCTION public.reopen_kyc_step(
  p_idempotency_key text,
  p_step_id uuid,
  p_reason_key text,
  p_reviewed_at timestamptz
)
RETURNS public.kyc_step_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_claim jsonb;
  v_step  kyc.kyc_steps%ROWTYPE;
BEGIN
  IF NOT private.has_admin_role(ARRAY['verification_officer', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- It takes somebody's work away: a second factor in the last five minutes.
  PERFORM private.require_recent_mfa();
  -- The reasons every installed app has words for. One it does not know would read "other".
  IF p_reason_key IS NULL
     OR p_reason_key NOT IN ('kycRejectDocUnreadable', 'kycRejectDocExpired',
                             'kycRejectMismatch', 'kycRejectOther') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'reason_key';
  END IF;
  IF p_reviewed_at IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'reviewed_at';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'reopen_kyc_step',
    jsonb_build_object('step_id', p_step_id, 'reason_key', p_reason_key,
                       'reviewed_at', p_reviewed_at));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.kyc_step_status;
  END IF;

  SELECT * INTO v_step FROM kyc.kyc_steps s WHERE s.id = p_step_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001';
  END IF;
  -- Whoever may not decide a step may not take its decision back, by the same three tests as in
  -- `decide_kyc_step`: not one's own, not of an account one onboarded, and not another country's.
  IF v_step.user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF EXISTS (SELECT 1 FROM public.admin_onboardings o
             WHERE o.user_id = v_step.user_id AND o.onboarded_by = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you onboarded this account';
  END IF;
  IF NOT private.admin_may_read_user(v_step.user_id,
                                     ARRAY['verification_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- Only what the person can send again. A face check is a company's verdict, and the payout
  -- account has a check of its own.
  IF v_step.kind NOT IN ('government_id', 'id_document_capture', 'police_clearance', 'address',
                         'guarantor', 'credentials', 'vehicle_documents') THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001';
  END IF;
  IF v_step.status <> 'verified' OR v_step.reviewed_at IS DISTINCT FROM p_reviewed_at THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  -- For an ID number, `kyc_steps_release_rejected_identity` takes it off file.
  UPDATE kyc.kyc_steps s
  SET status = 'rejected', reviewer_id = v_uid, reviewed_at = now(),
      rejection_reason_key = p_reason_key
  WHERE s.id = p_step_id;

  IF v_step.kind = 'police_clearance' THEN
    -- The certificates this approval had decided: the step and they were written at one time.
    UPDATE kyc.police_clearances c
    SET decision = 'rejected', reviewer_id = v_uid, decided_at = now()
    WHERE c.user_id = v_step.user_id AND c.decision = 'approved'
      AND c.decided_at >= v_step.reviewed_at;
  END IF;

  -- With the officer who had approved it: the step itself now names the one who took it back.
  PERFORM private.audit_write('kyc.reopen_step', 'kyc.kyc_steps', p_step_id::text,
    jsonb_build_object('status', v_step.status, 'reviewer_id', v_step.reviewer_id,
                       'reviewed_at', v_step.reviewed_at),
    jsonb_build_object('status', 'rejected', 'reviewer_id', v_uid),
    p_reason_key);
  PERFORM private.refresh_verification(v_step.user_id);
  -- The notice of a refusal: it says what the person has to do, and that is the same.
  PERFORM private.notify(v_step.user_id, 'system', 'notifKycRejectedTitle', 'notifKycRejectedBody',
    jsonb_build_object('kind', v_step.kind, 'reason_key', p_reason_key), '/verify');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'rejected'));
  RETURN 'rejected'::public.kyc_step_status;
END $$;
REVOKE ALL ON FUNCTION public.reopen_kyc_step(text, uuid, text, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reopen_kyc_step(text, uuid, text, timestamptz) TO authenticated;

-- ---------------------------------------------------------------------------
-- 2. What was decided in the last 90 days.
-- ---------------------------------------------------------------------------

CREATE INDEX kyc_steps_decided ON kyc.kyc_steps (reviewed_at DESC)
  WHERE status IN ('verified', 'rejected');

-- The last decision on each step, by the rule of `kyc_review_queue`: an officer's own countries
-- and never their own steps. A step that was sent again is back in the queue and not here. No
-- number and no file: those are opened one person at a time, and each time is written down.
-- `p_before` is the last row's `reviewed_at`, for the page after it.
CREATE FUNCTION public.kyc_decided_steps(
  p_limit integer DEFAULT 50,
  p_before timestamptz DEFAULT NULL
)
RETURNS TABLE (
  step_id       uuid,
  user_id       uuid,
  person_name   text,
  kind          public.kyc_step_kind,
  decision      public.kyc_decision,
  reason_key    text,
  reviewer_id   uuid,
  reviewer_name text,
  reviewed_at   timestamptz,
  submitted_at  timestamptz,
  attempt_count smallint,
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
  SELECT s.id, s.user_id, nullif(btrim(p.display_name), ''), s.kind,
         CASE WHEN s.status = 'verified' THEN 'approved'
              ELSE 'rejected' END::public.kyc_decision,
         -- Nobody's name where a company's check decided.
         s.rejection_reason_key, s.reviewer_id, private.staff_name(s.reviewer_id),
         s.reviewed_at, s.submitted_at, s.attempt_count, p.country_code
  FROM kyc.kyc_steps s
  JOIN public.profiles p ON p.user_id = s.user_id
  WHERE s.status IN ('verified', 'rejected')
    AND s.reviewed_at > now() - interval '90 days'
    AND (p_before IS NULL OR s.reviewed_at < p_before)
    AND (SELECT a.country_scope IS NULL OR p.country_code = ANY (a.country_scope)
         FROM public.admin_users a WHERE a.user_id = v_uid)
    AND s.user_id <> v_uid
  ORDER BY s.reviewed_at DESC, s.id
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;
REVOKE ALL ON FUNCTION public.kyc_decided_steps(integer, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.kyc_decided_steps(integer, timestamptz) TO authenticated;
