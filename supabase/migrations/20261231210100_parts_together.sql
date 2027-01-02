-- Small points from the day on which all server parts of version 1.7 were tried together.
--
-- Every function here is restated whole from its newest definition, which is named above it, and only
-- the lines named there are different. None gets another argument or another shape of its answer, apart
-- from the copy of somebody's data, which has one list more.

-- ---------------------------------------------------------------------------
-- Meet
-- ---------------------------------------------------------------------------

-- From 20261231180100. The number is for people who do not take part yet. A member whose plan includes
-- Tag along and whose selfie was approved takes part, also while another main photo keeps the tick away:
-- no number for them either.
CREATE OR REPLACE FUNCTION public.meet_tag_along_count()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_country char(2);
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.tag_along', false);
  SELECT coalesce(mp.country_code, p.country_code) INTO v_country
  FROM public.profiles p LEFT JOIN public.meet_profiles mp ON mp.user_id = p.user_id
  WHERE p.user_id = v_uid;
  IF NOT private.meet_tag_along_listed(v_uid, v_country) THEN
    RAISE EXCEPTION 'ERR_FEATURE_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  IF private.meet_has_perk(v_uid, 'tag_along')
     AND EXISTS (SELECT 1 FROM public.meet_profiles mp
                 WHERE mp.user_id = v_uid
                   AND (mp.photo_verified_at IS NOT NULL OR mp.photo_verification_id IS NOT NULL)) THEN
    RETURN NULL;
  END IF;
  RETURN (
    WITH authors AS MATERIALIZED (
      SELECT DISTINCT a.id
      FROM public.meet_tag_alongs p
      JOIN public.meet_profiles a ON a.id = p.profile_id
      WHERE p.country_code = v_country AND p.status = 'open' AND p.moderation = 'clean'
        AND p.starts_at > now()
        AND a.status = 'active' AND a.paused_at IS NULL AND a.hold_reason IS NULL
        AND a.photo_verified_at IS NOT NULL)
    SELECT count(*)::integer
    FROM (SELECT 1 FROM authors a WHERE private.meet_tag_along_standing(a.id) LIMIT 100) counted);
END $$;

-- What somebody had agreed with another ends for both, and both are told what they are told when Meet
-- keeps one of the two away (`private.meet_end_parted_tag_alongs`): the same step, for one person and at
-- once. What nobody has said yes to only waits, as it does without a tick.
--
-- The locks are those of `private.meet_end_tag_alongs_of`. The caller has written the audit line before
-- and changes the profile afterwards. Every post they wrote or asked about is locked, also one without a
-- yes: a yes that is being given at this moment is seen here, and one that comes later finds no tick.
CREATE FUNCTION private.meet_part_tag_alongs_of(p_profile uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_post record;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('meet_tag_along:' || mp.user_id::text, 0))
  FROM public.meet_profiles mp WHERE mp.id = p_profile;
  FOR v_post IN
    SELECT p.id, p.profile_id FROM public.meet_tag_alongs p
    WHERE p.status IN ('open', 'filled')
      AND p.id IN (SELECT own.id FROM public.meet_tag_alongs own WHERE own.profile_id = p_profile
                   UNION ALL
                   SELECT r.tag_along_id FROM public.meet_tag_along_requests r
                   WHERE r.from_profile_id = p_profile AND r.status IN ('pending', 'accepted'))
    ORDER BY p.id
    FOR UPDATE
  LOOP
    PERFORM private.meet_end_tag_along_request(r.id, NULL)
    FROM public.meet_tag_along_requests r
    WHERE r.tag_along_id = v_post.id AND r.status = 'accepted'
      AND p_profile IN (r.from_profile_id, v_post.profile_id);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION private.meet_part_tag_alongs_of(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- From 20261230230000. `not_same_person` ends what the member had agreed in a Tag along, for both, as
-- `underage_appearance` does through its hold. Every other refusal leaves it as it is.
CREATE OR REPLACE FUNCTION public.admin_meet_decide_verification(
  p_idempotency_key text, p_verification_id uuid, p_approve boolean, p_reason_code text,
  p_photo_ids uuid[] DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_row     public.meet_verifications%ROWTYPE;
  v_profile public.meet_profiles%ROWTYPE;
  v_status  text;
  v_report  uuid;
  v_again   boolean;
  v_result  jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['verification_officer', 'meet_moderator',
       'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_verification_id IS NULL OR p_approve IS NULL
     OR (p_approve AND p_reason_code IS NOT NULL)
     OR (NOT p_approve AND (p_reason_code IS NULL OR p_reason_code NOT IN (
           'pose_mismatch', 'not_same_person', 'not_clear', 'no_face', 'underage_appearance',
           'other')))
     OR (p_approve AND p_photo_ids IS NOT NULL
         AND (cardinality(p_photo_ids) NOT BETWEEN 1 AND 20
              OR array_position(p_photo_ids, NULL) IS NOT NULL)) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_decide_verification',
    jsonb_build_object('verification_id', p_verification_id, 'approve', p_approve,
                       'reason_code', p_reason_code)
    || CASE WHEN p_approve AND p_photo_ids IS NOT NULL
            THEN jsonb_build_object('photo_ids', p_photo_ids) ELSE '{}'::jsonb END);
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_row FROM public.meet_verifications v WHERE v.id = p_verification_id FOR UPDATE;
  SELECT * INTO v_profile FROM public.meet_profiles mp
  WHERE mp.user_id = v_row.user_id AND mp.status <> 'removed';
  IF v_row.id IS NULL OR v_profile.id IS NULL
     OR NOT private.admin_may_read_country(v_profile.country_code,
              ARRAY['verification_officer', 'meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MEET_VERIFICATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_row.user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own verification';
  END IF;
  IF v_row.status <> 'submitted' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF p_approve AND EXISTS (SELECT 1 FROM unnest(p_photo_ids) i (id)
                           WHERE NOT EXISTS (SELECT 1 FROM public.meet_photos ph
                                             WHERE ph.id = i.id AND ph.profile_id = v_profile.id)) THEN
    RAISE EXCEPTION 'ERR_MEET_PHOTO_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  v_status := CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END;
  PERFORM private.audit_write('meet.verification.decide', 'public.meet_verifications',
    p_verification_id::text, jsonb_build_object('status', v_row.status),
    jsonb_build_object('status', v_status, 'reason_code', p_reason_code), p_reason_code);

  IF p_approve THEN
    IF private.meet_approve_verification(p_verification_id, p_photo_ids, v_uid) IS NULL THEN
      IF p_photo_ids IS NOT NULL AND private.meet_main_photo(v_profile.id) IS NOT NULL THEN
        RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
          DETAIL = 'the main photo is not among them';
      END IF;
      RAISE EXCEPTION 'ERR_MEET_PHOTO_NOT_FOUND' USING ERRCODE = 'P0001';
    END IF;
  ELSE
    IF p_reason_code = 'not_same_person' THEN
      PERFORM private.meet_part_tag_alongs_of(v_profile.id);
    END IF;
    UPDATE public.meet_verifications v
    SET status = v_status, reason_code = p_reason_code, decided_by = v_uid, decided_at = now(),
        purge_after = now() + make_interval(days => private.meet_retention_days(
                                              'verification_selfie_days', 30))
    WHERE v.id = p_verification_id;
    IF p_reason_code IN ('not_same_person', 'underage_appearance') THEN
      UPDATE public.meet_profiles mp SET photo_verified_at = NULL, photo_verification_id = NULL
      WHERE mp.id = v_profile.id
        AND (mp.photo_verified_at IS NOT NULL OR mp.photo_verification_id IS NOT NULL);
    END IF;
  END IF;
  IF p_reason_code = 'underage_appearance' THEN
    UPDATE public.meet_profiles mp
    SET hold_reason = coalesce(mp.hold_reason, 'underage_report'),
        hold_at = coalesce(mp.hold_at, now())
    WHERE mp.id = v_profile.id;
    INSERT INTO public.meet_reports (origin, subject_user_id, subject_profile_id, subject_kind,
                                     subject_id, reason_code, priority, held_subject, sla_due_at)
    VALUES ('system', v_row.user_id, v_profile.id, 'meet_profile', v_profile.id::text, 'underage',
            1, true, private.meet_sla_due(1::smallint, now()))
    RETURNING id INTO v_report;
    INSERT INTO public.meet_report_evidence (report_id, snapshot)
    VALUES (v_report, jsonb_build_object('kind', 'verification',
                                         'verification_id', p_verification_id,
                                         'decision', 'underage_appearance', 'decided_by', v_uid,
                                         'first_name', v_profile.first_name));
  END IF;
  v_again := private.meet_may_take_selfie(v_row.user_id);
  IF NOT p_approve AND v_again THEN
    PERFORM private.notify(v_row.user_id, 'meet_account', 'notification.meet.verification.title',
      'notification.meet.verification.rejected', '{}'::jsonb, '/meet/me/verify');
  END IF;

  v_result := jsonb_build_object(
    'verification_id', p_verification_id, 'status', v_status,
    'verified', (SELECT mp.photo_verified_at IS NOT NULL FROM public.meet_profiles mp
                 WHERE mp.id = v_profile.id),
    'can_try_again', v_again);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- From 20261126120300, where the outcomes are explained. About a Tag along the reason `asking_for_gifts`
-- reads "asked for or offered money for company", which can be said of a friendly offer, such as to pay
-- somebody's ticket. So a report with it may also end with the Tag along, or the request for one, taken
-- down (`content_removed`). Every other report about money ends as before.
CREATE OR REPLACE FUNCTION public.admin_meet_resolve_report(
  p_idempotency_key text, p_report_id uuid, p_outcome text, p_note text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_note   text := nullif(btrim(coalesce(p_note, '')), '');
  v_claim  jsonb;
  v_report public.meet_reports%ROWTYPE;
  v_money  boolean;
  v_until  timestamptz;
  v_status text;
  v_result jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_report_id IS NULL OR p_outcome IS NULL
     OR p_outcome NOT IN ('dismissed', 'content_removed', 'warned', 'restricted', 'suspended',
                          'escalated')
     OR length(v_note) > 1000 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_resolve_report',
    jsonb_build_object('report_id', p_report_id, 'outcome', p_outcome, 'note', v_note));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_report FROM public.meet_reports r WHERE r.id = p_report_id FOR UPDATE;
  IF NOT FOUND OR NOT private.admin_may_read_user(
                        coalesce(v_report.subject_user_id, v_report.reporter_user_id),
                        ARRAY['meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MEET_REPORT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_report.status NOT IN ('open', 'reviewing', 'escalated') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF v_report.subject_user_id = v_uid OR v_report.reporter_user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own report';
  END IF;
  -- An escalated report is a super admin's: the moderator who sent it up cannot bring it back.
  IF v_report.status = 'escalated'
     AND NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'escalated';
  END IF;
  IF (p_outcome = 'content_removed' AND v_report.case_id IS NULL)
     OR (p_outcome IN ('warned', 'restricted', 'suspended') AND v_report.subject_user_id IS NULL) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'outcome';
  END IF;

  v_money := v_report.reason_code IN ('scam_or_money_request', 'asking_for_gifts');
  v_until := private.meet_suspended_until(v_report.subject_user_id);
  IF v_money AND p_outcome IN ('content_removed', 'warned', 'restricted')
     AND NOT (p_outcome = 'content_removed' AND v_report.subject_kind = 'meet_tag_along'
              AND v_report.reason_code = 'asking_for_gifts') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'asking for money: suspend for at least 30 days, dismiss or escalate';
  END IF;
  IF p_outcome = 'suspended'
     AND (v_until IS NULL OR (v_money AND v_until < now() + interval '30 days')) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'suspend first (admin_meet_suspend)';
  END IF;
  IF v_money AND p_outcome = 'suspended'
     AND NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[])
     AND EXISTS (SELECT 1 FROM public.meet_reports r
                 WHERE r.subject_user_id = v_report.subject_user_id AND r.id <> v_report.id
                   AND r.reason_code IN ('scam_or_money_request', 'asking_for_gifts')
                   AND r.outcome = 'suspended') THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'a repeat goes to a super admin: escalate it';
  END IF;

  v_status := CASE p_outcome WHEN 'dismissed' THEN 'dismissed' WHEN 'escalated' THEN 'escalated'
                             ELSE 'actioned' END;
  PERFORM private.audit_write('meet.report.resolve', 'public.meet_reports', p_report_id::text,
    jsonb_build_object('status', v_report.status),
    jsonb_build_object('status', v_status, 'outcome', p_outcome), NULL);

  UPDATE public.meet_reports r
  SET status = v_status,
      outcome = p_outcome,
      resolved_by = CASE WHEN v_status = 'escalated' THEN NULL ELSE v_uid END,
      resolved_at = CASE WHEN v_status = 'escalated' THEN NULL ELSE now() END,
      resolution_note = v_note
  WHERE r.id = p_report_id;

  IF p_outcome = 'content_removed' THEN
    PERFORM set_config('meet.case_reason', 'other', true);
    UPDATE public.moderation_cases c SET status = 'upheld', reviewer_id = v_uid, reviewed_at = now()
    WHERE c.id = v_report.case_id AND c.status = 'open';
    PERFORM set_config('meet.case_reason', '', true);
  ELSIF p_outcome = 'dismissed' THEN
    -- A case this report opened, and nothing else is waiting on, is closed with it.
    UPDATE public.moderation_cases c SET status = 'overturned', reviewer_id = v_uid, reviewed_at = now()
    WHERE c.id = v_report.case_id AND c.status = 'open'
      AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(c.labels) l
                      WHERE l ->> 'review' <> 'report')
      AND NOT EXISTS (SELECT 1 FROM public.meet_reports r
                      WHERE r.case_id = c.id AND r.id <> v_report.id
                        AND r.status IN ('open', 'reviewing', 'escalated'));
  ELSIF p_outcome = 'warned' THEN
    PERFORM private.notify(v_report.subject_user_id, 'meet_account',
      'notification.meet.warning.title', 'notification.meet.warning.body', '{}'::jsonb,
      '/meet/me');
  ELSIF p_outcome = 'restricted' THEN
    INSERT INTO public.meet_restrictions (user_id, scope, source, reason_code, ends_at, created_by)
    SELECT v_report.subject_user_id, s.scope, 'moderator', v_report.reason_code,
           now() + make_interval(hours => greatest(coalesce(
             private.remote_config_int('meet.moderation.restrict_hours'), 72), 1)), v_uid
    FROM unnest(ARRAY['messages', 'new_conversations']) s (scope);
  END IF;

  IF v_status <> 'escalated' THEN
    UPDATE public.meet_report_evidence ev
    SET retain_until = now() + make_interval(
          days => private.meet_retention_days('evidence_after_close_days', 90))
    WHERE ev.report_id = p_report_id;
    IF v_report.held_subject THEN
      PERFORM private.meet_release_hold(v_report.subject_user_id);
    END IF;
  END IF;

  v_result := jsonb_build_object('report_id', p_report_id, 'status', v_status,
                                 'outcome', p_outcome);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- From 20261230230100. A selfie also waits for as long as its owner is on hold for a case, and not only
-- for a report, about their age or about a child. What the hold stands for is asked anew, because the
-- profile keeps the first reason when another one is added.
CREATE OR REPLACE FUNCTION private.meet_verification_daily()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_due     record;
  v_profile uuid;
  v_old     integer := 0;
  v_gone    integer := 0;
  v_told    integer := 0;
  v_adopted integer;
  v_ticks   integer := 0;
BEGIN
  FOR v_due IN
    SELECT v.id, v.user_id, v.selfie_path, f.there
    FROM public.meet_verifications v
    CROSS JOIN LATERAL (SELECT EXISTS (SELECT 1 FROM storage.objects o
                                       WHERE o.bucket_id = 'meet-verify'
                                         AND o.name = v.selfie_path) AS there) f
    WHERE v.status = 'submitted' AND NOT v.delete_on_purge
      AND CASE WHEN f.there
               THEN v.submitted_at <= now() - make_interval(days => private.meet_retention_days(
                                                              'verification_undecided_days', 30))
                    AND NOT private.meet_verification_held(v.user_id)
                    AND NOT EXISTS (SELECT 1 FROM public.meet_profiles mp
                                    WHERE mp.user_id = v.user_id AND mp.hold_reason IS NOT NULL
                                      AND private.meet_report_hold_reason(mp.user_id)
                                          IN ('underage_report', 'child_safety_report'))
               ELSE v.submitted_at <= now() - interval '1 day' END
    ORDER BY v.submitted_at, v.id
    LIMIT 500
    FOR UPDATE OF v SKIP LOCKED
  LOOP
    IF v_due.there THEN
      PERFORM private.meet_erase_selfie(v_due.selfie_path);
      v_old := v_old + 1;
    ELSE
      v_gone := v_gone + 1;
    END IF;
    UPDATE public.meet_verifications v
    SET status = 'expired', selfie_path = NULL, purged_at = now()
    WHERE v.id = v_due.id;
    IF private.meet_ask_for_selfie(v_due.user_id, 'notification.meet.verification.expired') THEN
      v_told := v_told + 1;
    END IF;
  END LOOP;

  v_adopted := private.meet_adopt_ticks();
  FOR v_profile IN
    SELECT mp.id
    FROM public.meet_profiles mp
    JOIN public.meet_verifications v ON v.id = mp.photo_verification_id
    CROSS JOIN LATERAL (SELECT private.meet_main_photo(mp.id) AS photo) main
    WHERE mp.status <> 'removed' AND main.photo IS NOT NULL
      AND (mp.photo_verified_at IS NOT NULL)
          <> coalesce(main.photo = ANY (v.compared_photo_ids), false)
    ORDER BY mp.id
  LOOP
    PERFORM private.meet_refresh_tick(v_profile);
    v_ticks := v_ticks + 1;
  END LOOP;

  RETURN jsonb_build_object('unanswered_closed', v_old, 'without_picture_closed', v_gone,
                            'told', v_told, 'ticks_adopted', v_adopted, 'ticks_corrected', v_ticks);
END $$;

-- ---------------------------------------------------------------------------
-- The provider's ID
-- ---------------------------------------------------------------------------

-- From 20261230210300. A number that is taken back is free for every account at once. While its provider
-- is suspended only a super admin does that, for a number that belongs to somebody else, whom it keeps
-- out until then. Everybody else hears `ERR_ILLEGAL_TRANSITION` with the detail `suspended`. The photo of
-- the ID and every other step can be taken back at any time.
CREATE OR REPLACE FUNCTION public.reopen_kyc_step(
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
  IF v_step.kind = 'government_id'
     AND NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[])
     AND EXISTS (SELECT 1 FROM public.provider_profiles pp
                 WHERE pp.user_id = v_step.user_id AND pp.suspended_until > now()) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001', DETAIL = 'suspended';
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

-- From 20261230210300. While its provider is suspended, and for 90 days after that, an approval is on the
-- list however old it is: an officer who has to take the number back can do that only afterwards. The time
-- at which a suspension was lifted early is in the audit log.
CREATE OR REPLACE FUNCTION public.kyc_decided_steps(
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
    AND (s.reviewed_at > now() - interval '90 days'
         OR (s.status = 'verified'
             AND (EXISTS (SELECT 1 FROM public.provider_profiles pp
                          WHERE pp.user_id = s.user_id
                            AND pp.suspended_until > now() - interval '90 days')
                  OR EXISTS (SELECT 1 FROM audit.log l
                             WHERE l.target_table = 'public.provider_profiles'
                               AND l.target_id = s.user_id::text
                               AND l.action = 'admin.reinstate_provider'
                               AND l.created_at > now() - interval '90 days'))))
    AND (p_before IS NULL OR s.reviewed_at < p_before)
    AND (SELECT a.country_scope IS NULL OR p.country_code = ANY (a.country_scope)
         FROM public.admin_users a WHERE a.user_id = v_uid)
    AND s.user_id <> v_uid
  ORDER BY s.reviewed_at DESC, s.id
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- From 20261231110200. `account` has the IDs that are on file, in a list: an account that sent several
-- before there was one row for each has them all.
CREATE OR REPLACE FUNCTION private.collect_personal_data(p_user uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'generated_at', now(),
    'account', (SELECT jsonb_build_object('id', u.id, 'phone', u.phone, 'email', u.email,
                                          'created_at', u.created_at,
                                          -- OD-79: the number given for Suskii's safety
                                          -- and support staff, opened for its owner.
                                          'contact_phone', private.open('contact_phone',
                                             cph.phone_ciphertext,
                                             'contact_phone:' || cph.user_id),
                                          'contact_phone_verified_at', cph.verified_at,
                                          'contact_phone_set_at', pr.contact_phone_set_at,
                                          -- The ID they sent, without its number: the kind, the country
                                          -- and what the form asked for, opened for its owner. The birth
                                          -- date stays the text it was kept as.
                                          'identity_documents', (
                                             SELECT coalesce(jsonb_agg(jsonb_build_object(
                                                      'id_type', d.id_type,
                                                      'issuing_country', d.issuing_country,
                                                      'first_name', private.open('identity_details',
                                                         d.first_name_ciphertext,
                                                         'identity_document:' || d.id || ':first_name'),
                                                      'last_name', private.open('identity_details',
                                                         d.last_name_ciphertext,
                                                         'identity_document:' || d.id || ':last_name'),
                                                      'date_of_birth', private.open('identity_details',
                                                         d.date_of_birth_ciphertext,
                                                         'identity_document:' || d.id || ':date_of_birth'))
                                                    ORDER BY d.created_at, d.id), '[]'::jsonb)
                                             FROM kyc.identity_documents d WHERE d.user_id = u.id))
                FROM auth.users u
                LEFT JOIN private.contact_phones cph ON cph.user_id = u.id
                LEFT JOIN public.profiles pr ON pr.user_id = u.id
                WHERE u.id = p_user),
    'profile', (SELECT to_jsonb(p) - 'version' FROM public.profiles p WHERE p.user_id = p_user),
    'consents', (SELECT coalesce(jsonb_agg(jsonb_build_object('kind', c.kind, 'granted', c.granted,
                                                              'recorded_at', c.recorded_at)
                                           ORDER BY c.id), '[]'::jsonb)
                 FROM public.consents c WHERE c.user_id = p_user),
    'devices', (SELECT coalesce(jsonb_agg(jsonb_build_object('platform', d.platform,
                                                             'app_version', d.app_version,
                                                             'created_at', d.created_at,
                                                             'last_seen_at', d.last_seen_at)
                                          ORDER BY d.created_at), '[]'::jsonb)
                FROM public.user_devices d WHERE d.user_id = p_user),
    'saved_places', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                       'label', sp.label,
                                       'lat', extensions.ST_Y(sp.point::extensions.geometry),
                                       'lng', extensions.ST_X(sp.point::extensions.geometry),
                                       'landmark_note', sp.landmark_note,
                                       'access_note', private.open('access_note',
                                          sp.access_note_ciphertext, 'saved_place:' || sp.id),
                                       'created_at', sp.created_at)
                                     ORDER BY sp.created_at), '[]'::jsonb)
                     FROM public.saved_places sp WHERE sp.user_id = p_user),
    'trusted_contacts', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                           'name', tc.name,
                                           -- Rows written before this migration carried bytes
                                           -- nothing can open; they export masked or empty.
                                           'phone', CASE WHEN tc.phone_masked IS NOT NULL THEN
                                             private.open('trusted_contact_phone',
                                               tc.phone_ciphertext, 'trusted_contact:' || tc.id)
                                           END,
                                           'relationship_key', tc.relationship_key,
                                           'created_at', tc.created_at)
                                         ORDER BY tc.created_at), '[]'::jsonb)
                         FROM public.trusted_contacts tc WHERE tc.user_id = p_user),
    'requests', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'status', r.status,
                                                              'created_at', r.created_at,
                                                              -- Who the customer said would meet
                                                              -- the provider, if anybody.
                                                              'onsite_contact',
                                             CASE WHEN bd.onsite_contact_name IS NOT NULL
                                                    OR bd.onsite_contact_phone IS NOT NULL
                                                  THEN jsonb_build_object(
                                                    'name', bd.onsite_contact_name,
                                                    'phone', bd.onsite_contact_phone) END)
                                           ORDER BY r.created_at), '[]'::jsonb)
                 FROM public.requests r
                 LEFT JOIN public.request_business_details bd ON bd.request_id = r.id
                 WHERE r.customer_id = p_user),
    'jobs_as_provider', (SELECT coalesce(jsonb_agg(jsonb_build_object('request_id', j.request_id,
                                                                      'assigned_at', j.assigned_at)
                                                   ORDER BY j.assigned_at), '[]'::jsonb)
                         FROM public.jobs j WHERE j.provider_id = p_user OR j.worker_id = p_user),
    'payments', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', pm.id, 'status', pm.status,
                                                              'amount_minor', pm.amount_minor,
                                                              'currency', pm.currency,
                                                              'created_at', pm.created_at)
                                           ORDER BY pm.created_at), '[]'::jsonb)
                 FROM public.payments pm WHERE pm.payer_id = p_user),
    'ratings_given', (SELECT coalesce(jsonb_agg(jsonb_build_object('request_id', rt.request_id,
                                                                   'stars', rt.stars,
                                                                   'comment', rt.comment)), '[]'::jsonb)
                      FROM public.ratings rt WHERE rt.rater_id = p_user),
    'support_tickets', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'category', t.category,
                                                                     'status', t.status,
                                                                     'created_at', t.created_at)
                                                  ORDER BY t.created_at), '[]'::jsonb)
                        FROM public.support_tickets t WHERE t.user_id = p_user),
    'meetups_hosted', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'title', m.title,
                                                                    'description', m.description,
                                                                    'venue_name', m.venue_name,
                                                                    'starts_at', m.starts_at,
                                                                    'status', m.status)
                                                 ORDER BY m.starts_at), '[]'::jsonb)
                       FROM public.meetups m WHERE m.host_id = p_user),
    'meetups_joined', (SELECT coalesce(jsonb_agg(jsonb_build_object('meetup_id', a.meetup_id,
                                                                    'joined_at', a.joined_at)
                                                 ORDER BY a.joined_at), '[]'::jsonb)
                       FROM public.meetup_attendees a WHERE a.user_id = p_user),
    -- Meet v5 M1-PR2: whether the account is a Meet tester, and since when. The note is the
    -- staff's working note and stays out.
    'meet_tester', (SELECT jsonb_build_object('tester', true, 'added_at', mt.added_at)
                    FROM private.meet_testers mt WHERE mt.user_id = p_user),
    -- Meet v5 M1-PR8: the person's own Meet data (above).
    'meet', private.meet_collect_personal_data(p_user)
  );
$$;

-- ---------------------------------------------------------------------------
-- The person at the place
-- ---------------------------------------------------------------------------

-- From 20261231110500. An errand that is confirmed and only waits for its provider to be paid out
-- (`settlement_pending`) has ended as well: the time for a dispute is over before it comes there.
CREATE OR REPLACE FUNCTION private.purge_onsite_contacts()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_days  integer := least(greatest(
            private.alarm_threshold('requests.onsite_contact_retention_days', 90), 1), 365);
  v_count integer;
BEGIN
  WITH due AS (
    SELECT d.request_id
    FROM public.request_business_details d
    JOIN public.requests r ON r.id = d.request_id
    WHERE (d.onsite_contact_name IS NOT NULL OR d.onsite_contact_phone IS NOT NULL)
      AND r.status IN ('settlement_pending', 'settled', 'closed', 'cancelled', 'expired', 'refunded')
      -- A job's last step is the last line of its history. An errand cancelled before there was a job
      -- has the time on its row, and one that expired only the row's last change.
      AND CASE WHEN r.status = 'expired' THEN r.updated_at
               ELSE coalesce(greatest(r.cancelled_at,
                                      (SELECT max(e.created_at) FROM public.job_events e
                                       WHERE e.request_id = r.id)), r.updated_at)
          END < now() - make_interval(days => v_days)
  ), gone AS (
    -- The row of a personal errand holds nothing else.
    DELETE FROM public.request_business_details d
    USING due
    WHERE d.request_id = due.request_id AND d.organization_id IS NULL
    RETURNING d.request_id
  ), emptied AS (
    UPDATE public.request_business_details d
    SET onsite_contact_name = NULL, onsite_contact_phone = NULL
    FROM due
    WHERE d.request_id = due.request_id AND d.organization_id IS NOT NULL
    RETURNING d.request_id
  )
  SELECT (SELECT count(*) FROM gone) + (SELECT count(*) FROM emptied) INTO v_count;
  RETURN v_count;
END $$;
