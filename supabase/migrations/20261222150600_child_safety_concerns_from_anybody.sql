-- A child-safety concern is taken from everybody who can open Suskii Meet.
--
-- The public child-safety page and the declaration in Google Play name one way to report inside the
-- app that needs no profile, no proof and nobody's name: Safety centre, Report a child-safety
-- concern. The server refused it to whoever had not passed Meet's date of birth and to whoever Meet
-- had turned away as under 18, a child who has something to tell among them. That one report, with
-- subject `none` and reason `child_safety`, now only asks that Meet is open in the person's country.
-- The daily limit counts it as before, and a report about somebody still needs a Meet account.

-- Restated whole from 20261126120600, its newest definition; only the first check is new.
CREATE OR REPLACE FUNCTION public.meet_report(
  p_idempotency_key text, p_subject_kind text, p_subject_id text, p_reason_code text,
  p_details text DEFAULT NULL, p_block boolean DEFAULT true)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_details  text := nullif(btrim(p_details), '');
  v_child    boolean := p_reason_code IN ('underage', 'child_safety');
  v_su_user  uuid;
  v_su_prof  uuid;
  v_snapshot jsonb;
  v_media    text[];
  v_claim    jsonb;
  v_priority smallint;
  v_report   uuid;
  v_case     uuid;
  v_label    jsonb;
  v_src      text;
  v_copies   text[] := ARRAY[]::text[];
  v_result   jsonb;
  v_refusal  text;
BEGIN
  -- New: a child-safety concern that names nobody needs no Meet of one's own, only Meet open here.
  IF p_subject_kind = 'none' AND p_reason_code = 'child_safety' THEN
    v_refusal := private.meet_access_refusal(v_uid, 'meet.v5', false);
    IF v_refusal IN ('ERR_FEATURE_UNAVAILABLE', 'ERR_COUNTRY_NOT_SET') THEN
      RAISE EXCEPTION '%', v_refusal USING ERRCODE = 'P0001';
    END IF;
  ELSE
    PERFORM private.meet_require_safety(v_uid);
  END IF;
  IF p_subject_kind IS NULL
     OR p_subject_kind NOT IN ('meet_profile', 'meet_photo', 'meet_prompt', 'meet_message',
                               'meet_status', 'meet_game_answer', 'meet_reach', 'none')
     OR p_reason_code IS NULL
     OR p_reason_code NOT IN ('underage', 'child_safety', 'fake_or_impersonation',
                              'scam_or_money_request', 'asking_for_gifts', 'sexual_content',
                              'harassment', 'hate', 'threat_or_violence', 'contact_sharing', 'spam',
                              'offline_safety', 'other')
     OR p_block IS NULL OR length(v_details) > 2000 OR length(p_subject_id) > 100
     OR (p_subject_kind = 'none') <> (p_subject_id IS NULL)
     OR (p_subject_kind = 'none' AND p_reason_code <> 'child_safety') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- Claimed before the cap and the subject are checked, so a replay returns the report it made
  -- even once the cap is reached or the subject has gone; a refusal below rolls the claim back.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_report',
    jsonb_build_object('subject_kind', p_subject_kind, 'subject_id', p_subject_id,
                       'reason_code', p_reason_code, 'details', v_details, 'block', p_block));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  IF (SELECT count(*) FROM public.meet_reports r
      WHERE r.reporter_user_id = v_uid AND r.created_at > now() - interval '24 hours')
     >= greatest(coalesce(private.remote_config_int('meet.limits.reports_per_day'), 20), 1) THEN
    RAISE EXCEPTION 'ERR_MEET_RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;
  IF p_subject_kind <> 'none' THEN
    SELECT s.user_id, s.profile_id, s.snapshot, s.media
    INTO v_su_user, v_su_prof, v_snapshot, v_media
    FROM private.meet_report_subject(p_subject_kind, p_subject_id) s;
    IF v_su_user IS NULL THEN
      RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
    END IF;
    IF v_su_user = v_uid THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'own content';
    END IF;
  END IF;

  v_priority := CASE WHEN v_child THEN 1 ELSE 2 END;
  INSERT INTO public.meet_reports (reporter_user_id, reporter_profile_id, subject_user_id,
                                   subject_profile_id, subject_kind, subject_id, reason_code,
                                   details, priority, held_subject, sla_due_at)
  VALUES (v_uid, (SELECT mp.id FROM public.meet_profiles mp WHERE mp.user_id = v_uid),
          v_su_user, v_su_prof, p_subject_kind, p_subject_id, p_reason_code,
          v_details, v_priority, v_child AND v_su_user IS NOT NULL,
          private.meet_sla_due(v_priority, now()))
  RETURNING id INTO v_report;

  FOREACH v_src IN ARRAY coalesce(v_media, ARRAY[]::text[]) LOOP
    v_copies := v_copies || private.meet_copy_evidence(v_su_prof, v_src, v_report);
  END LOOP;
  INSERT INTO public.meet_report_evidence (report_id, snapshot, media_sources, media_copies)
  VALUES (v_report, coalesce(v_snapshot, jsonb_build_object('kind', 'none')),
          coalesce(v_media, ARRAY[]::text[]), v_copies);

  -- Content gets a case, or joins the one already open on it (a photo still in review, a held
  -- answer, a held message, a held status or game answer), so a moderator decides it once.
  IF p_subject_kind IN ('meet_photo', 'meet_prompt', 'meet_message', 'meet_status',
                        'meet_game_answer') THEN
    v_label := jsonb_build_object('review', 'report', 'reason_code', p_reason_code,
                                  'report_id', v_report);
    SELECT c.id INTO v_case FROM public.moderation_cases c
    WHERE c.subject_kind = p_subject_kind AND c.subject_id = p_subject_id AND c.status = 'open'
    ORDER BY c.created_at LIMIT 1
    FOR UPDATE;
    IF v_case IS NULL THEN
      v_case := private.open_moderation_case(p_subject_kind, p_subject_id, v_su_user,
        jsonb_build_object('action', 'hold', 'labels', jsonb_build_array(v_label)), 'report');
    ELSE
      UPDATE public.moderation_cases c SET labels = c.labels || v_label WHERE c.id = v_case;
    END IF;
    UPDATE public.meet_reports r SET case_id = v_case WHERE r.id = v_report;
  END IF;

  IF v_child AND v_su_prof IS NOT NULL THEN
    UPDATE public.meet_profiles mp
    SET hold_reason = coalesce(mp.hold_reason,
                               CASE WHEN p_reason_code = 'child_safety' THEN 'child_safety_report'
                                    ELSE 'underage_report' END),
        hold_at = coalesce(mp.hold_at, now())
    WHERE mp.id = v_su_prof;
  END IF;

  IF p_block AND v_su_user IS NOT NULL THEN
    INSERT INTO public.blocks (blocker_id, blocked_id, reason_code, source)
    VALUES (v_uid, v_su_user, 'meet_report', 'meet')
    ON CONFLICT (blocker_id, blocked_id) DO NOTHING;
    PERFORM private.meet_after_block(v_uid, v_su_user);
  END IF;

  v_result := jsonb_build_object('report_id', v_report);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;
