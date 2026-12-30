-- Two sign-ups that people left halfway, found on the live system on 2026-12-30.
--
--   * Meet. A profile with a photo and no area is stored as `pending_review`. The app leads back to
--     the sign-up only from `draft`, and about the rest it says "In review", so somebody who left
--     between the photo and the area read that their photos were being checked, however often they
--     came back. `meet_get_state` now says `draft` about a sign-up that was left there.
--   * A provider's ID. The number went to staff by itself. The person read "in review", the officer
--     had no photo to check it against, and after a day the alarm for waiting work rang about
--     something nobody could do, and an alarm that is open does not ring again for the next thing.
--     Until there is a photo, the number now waits for the person: they read that it is not done,
--     it is not counted as work, and it cannot be approved. The officer's page goes on listing it,
--     because a number keeps everybody else from using it and only a refusal lets it go. Refused
--     and sent again, it does not put the whole person "in review" either.
--
-- The released app reads all of it as well. Nothing already stored is touched.

-- ---------------------------------------------------------------------------
-- 1. Meet: a sign-up that was left.
-- ---------------------------------------------------------------------------

-- Not while somebody is in it: the released app goes on from its last page by the state it read
-- before, and `draft` there makes them press Finish twice. Nor while they look around afterwards,
-- because the app leaves whatever is open for the sign-up. Their last photo tells (`updated_at`
-- also moves on the first call of every day), and six hours fall between two visits.
-- And nobody for whom the sign-up would stand in the way: of the people they have met, by the test
-- `meet_set_area` makes (a change of country empties the area too), or of a meet-up they host or
-- go to, which needs no finished profile.
CREATE FUNCTION private.meet_signup_left(p_profile public.meet_profiles)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p_profile.status = 'pending_review'
     AND p_profile.area_geohash IS NULL
     AND p_profile.newcomer_until IS NULL
     AND NOT EXISTS (SELECT 1 FROM public.meet_photos ph
                     WHERE ph.profile_id = p_profile.id
                       AND ph.created_at > now() - interval '6 hours')
     AND NOT EXISTS (SELECT 1 FROM public.meet_matches m
                     WHERE p_profile.id IN (m.profile_low, m.profile_high))
     AND NOT EXISTS (SELECT 1 FROM public.meet_swipes s WHERE s.to_profile_id = p_profile.id)
     AND NOT EXISTS (SELECT 1 FROM public.meet_signals g WHERE g.to_profile_id = p_profile.id)
     AND NOT EXISTS (SELECT 1 FROM public.meetups e
                     WHERE e.host_id = p_profile.user_id
                       AND e.status = 'published' AND e.ends_at > now())
     AND NOT EXISTS (SELECT 1 FROM public.meetup_attendees a
                     JOIN public.meetups e ON e.id = a.meetup_id
                     WHERE a.user_id = p_profile.user_id
                       AND e.status = 'published' AND e.ends_at > now());
$$;
REVOKE ALL ON FUNCTION private.meet_signup_left(public.meet_profiles)
  FROM PUBLIC, anon, authenticated;

-- Replaced whole. Otherwise the 20261222130000 definition.
CREATE OR REPLACE FUNCTION public.meet_get_state()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_country  char(2);
  v_elig     public.meet_eligibility%ROWTYPE;
  v_profile  public.meet_profiles%ROWTYPE;
  v_required integer := private.meet_guidelines_version();
  v_safety   jsonb;
BEGIN
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  IF NOT private.meet_flag_on('meet.v5', v_uid, v_country) THEN
    RETURN jsonb_build_object('v5', false, 'features', '[]'::jsonb, 'eligibility', NULL,
      'guidelines', NULL, 'profile', NULL, 'restrictions', '[]'::jsonb, 'suspension', NULL,
      'unread', NULL);
  END IF;
  IF v_country IS NULL THEN
    RAISE EXCEPTION 'ERR_COUNTRY_NOT_SET' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_elig FROM public.meet_eligibility e WHERE e.user_id = v_uid;
  IF private.meet_age_refusal_lapsed(v_elig) THEN
    v_elig := NULL;
  END IF;
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_safety := private.meet_state_safety(v_uid);
  RETURN jsonb_build_object(
    'v5', true,
    'features', (SELECT coalesce(jsonb_agg(f.name ORDER BY f.n), '[]'::jsonb)
                 FROM unnest(ARRAY['discovery', 'nearby', 'chat', 'statuses', 'games',
                                   'photo_verification', 'vip']) WITH ORDINALITY f (name, n)
                 WHERE private.meet_flag_on('meet.' || f.name, v_uid, v_country)),
    'eligibility', CASE
      WHEN v_elig.status = 'refused_minor' THEN 'refused'
      WHEN v_elig.status = 'revoked' OR private.meet_device_refused(v_uid) THEN 'unavailable'
      WHEN v_elig.status = 'eligible' THEN 'eligible'
      ELSE 'none' END,
    'guidelines', jsonb_build_object(
      'required_version', v_required,
      'accepted_version', v_elig.guidelines_version,
      'url', (private.meet_guidelines_document(v_uid, v_country, v_required)).url),
    'profile', CASE WHEN v_profile.id IS NULL THEN NULL ELSE jsonb_build_object(
      'id', v_profile.id,
      'status', CASE WHEN private.meet_signup_left(v_profile) THEN 'draft'
                     ELSE v_profile.status END,
      'discoverable', v_profile.discoverable,
      'paused', v_profile.paused_at IS NOT NULL,
      'verified', v_profile.photo_verified_at IS NOT NULL,
      'held', v_profile.text_moderation = 'held'
              OR (v_profile.hold_reason IS NOT NULL
                  AND v_profile.hold_reason NOT IN ('child_safety_report', 'underage_report',
                                                    'report_threshold')),
      'completeness', private.meet_profile_completeness(v_profile.id)) END,
    'restrictions', coalesce(v_safety -> 'restrictions', '[]'::jsonb),
    'suspension', v_safety -> 'suspension',
    'unread', private.meet_state_unread(v_profile.id));
END $$;

-- ---------------------------------------------------------------------------
-- 2. An ID number without its photo.
-- ---------------------------------------------------------------------------

-- With no photo sent, or the one sent refused, the next step is the person's. A country whose list
-- asks for no photo has none to wait for.
CREATE FUNCTION private.id_number_lacks_photo(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT 'id_document_capture' = ANY (private.required_kyc_steps(
           (SELECT p.country_code FROM public.profiles p WHERE p.user_id = p_user), 'provider'))
     AND NOT EXISTS (SELECT 1 FROM kyc.kyc_steps ph
                     WHERE ph.user_id = p_user AND ph.kind = 'id_document_capture'
                       AND ph.status IN ('in_review', 'verified'));
$$;
REVOKE ALL ON FUNCTION private.id_number_lacks_photo(uuid) FROM PUBLIC, anon, authenticated;

-- Replaced whole. Otherwise the 20260921120100 definition.
CREATE OR REPLACE FUNCTION private.refresh_verification(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_country char(2);
  v_mode    public.user_mode;
BEGIN
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = p_user;

  FOREACH v_mode IN ARRAY ARRAY['customer', 'provider']::public.user_mode[] LOOP
    UPDATE public.profiles p
    SET customer_verification = CASE WHEN v_mode = 'customer' THEN v_new.value
                                     ELSE p.customer_verification END,
        provider_verification = CASE WHEN v_mode = 'provider' THEN v_new.value
                                     ELSE p.provider_verification END
    FROM (
      SELECT CASE
        -- Any required step expired: the whole standing lapses, which is what stops new work.
        WHEN bool_or(coalesce(s.status, 'not_started') = 'expired') THEN 'expired'
        WHEN bool_and(coalesce(s.status, 'not_started') = 'verified') THEN 'verified'
        WHEN bool_or(coalesce(s.status, 'not_started') = 'rejected') THEN 'rejected'
        -- Once nothing is missing any more, by the test `submit_kyc_for_review` makes. Before that
        -- the app would stop asking for what is.
        WHEN bool_or(coalesce(s.status, 'not_started') = 'in_review')
             AND bool_and(coalesce(s.status, 'not_started')
                          IN ('in_progress', 'in_review', 'verified')) THEN 'in_review'
        WHEN bool_or(coalesce(s.status, 'not_started') <> 'not_started') THEN 'pending'
        ELSE 'unverified' END::public.verification_status AS value
      FROM unnest(private.required_kyc_steps(v_country, v_mode)) AS r(kind)
      LEFT JOIN kyc.kyc_steps s ON s.user_id = p_user AND s.kind = r.kind
    ) AS v_new
    WHERE p.user_id = p_user;
  END LOOP;
END $$;

-- Replaced whole. Otherwise the 20261024140000 definition.
CREATE OR REPLACE FUNCTION public.get_my_kyc_profile(p_mode public.user_mode DEFAULT NULL)
RETURNS TABLE (
  kind                    public.kyc_step_kind,
  status                  public.kyc_step_status,
  rejection_reason_key    text,
  attempt_count           smallint,
  expires_at              timestamptz,
  required                boolean,
  submitted_at            timestamptz,
  reviewed_at             timestamptz,
  overall_status          public.verification_status,
  submitted_for_review_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_country   char(2);
  v_mode      public.user_mode;
  v_required  public.kyc_step_kind[];
  v_overall   public.verification_status;
  v_submitted timestamptz;
BEGIN
  SELECT p.country_code, coalesce(p_mode, p.active_mode, 'customer'),
         CASE WHEN coalesce(p_mode, p.active_mode) = 'provider' THEN p.provider_verification
              ELSE p.customer_verification END
  INTO v_country, v_mode, v_overall
  FROM public.profiles p WHERE p.user_id = v_uid;
  v_required := private.required_kyc_steps(v_country, coalesce(v_mode, 'customer'));
  SELECT r.submitted_at INTO v_submitted FROM kyc.kyc_reviews r WHERE r.user_id = v_uid;

  RETURN QUERY
  SELECT r.kind,
         CASE WHEN v_mode = 'provider' AND s.kind = 'government_id' AND s.status = 'in_review'
                   AND private.id_number_lacks_photo(v_uid)
              THEN 'in_progress'::public.kyc_step_status
              ELSE coalesce(s.status, 'not_started'::public.kyc_step_status) END,
         s.rejection_reason_key,
         coalesce(s.attempt_count, 0::smallint),
         s.expires_at,
         true,
         s.submitted_at,
         s.reviewed_at,
         v_overall,
         v_submitted
  FROM unnest(v_required) AS r(kind)
  LEFT JOIN kyc.kyc_steps s ON s.user_id = v_uid AND s.kind = r.kind
  UNION ALL
  SELECT s.kind, s.status, s.rejection_reason_key, s.attempt_count, s.expires_at, false,
         s.submitted_at, s.reviewed_at, v_overall, v_submitted
  FROM kyc.kyc_steps s
  WHERE s.user_id = v_uid AND NOT (s.kind = ANY (v_required));
END $$;

-- Replaced whole. Otherwise the 20261221110000 definition.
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
  IF p_decision = 'approved' AND v_step.kind = 'government_id'
     AND private.id_number_lacks_photo(v_step.user_id) THEN
    RAISE EXCEPTION 'ERR_KYC_INCOMPLETE' USING ERRCODE = 'P0001',
      DETAIL = 'there is no photo of the ID to check this number against';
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

-- Replaced whole. Otherwise the 20261222120510 definition.
CREATE OR REPLACE FUNCTION private.staff_queue_items()
RETURNS TABLE (queue text, country_code char(2), about_user uuid, waiting_since timestamptz,
               escalated boolean)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  -- A ticket waits from the first message nobody has answered. A note to a colleague is no answer.
  SELECT 'tickets', p.country_code, NULL::uuid,
         coalesce((SELECT min(m.created_at) FROM public.ticket_messages m
                   WHERE m.ticket_id = t.id AND m.author_id = t.user_id
                     AND m.id > coalesce((SELECT max(s.id) FROM public.ticket_messages s
                                          WHERE s.ticket_id = t.id AND s.author_id <> t.user_id
                                            AND NOT s.internal), 0)),
                  t.updated_at),
         false
  FROM public.support_tickets t
  LEFT JOIN public.profiles p ON p.user_id = t.user_id
  WHERE t.status IN ('open', 'waiting_on_support')
  UNION ALL
  -- An ID number is work from the day there is a photo to check it against.
  SELECT 'id_checks', p.country_code, k.user_id,
         greatest(coalesce(k.submitted_at, k.updated_at),
                  (SELECT ph.submitted_at FROM kyc.kyc_steps ph
                   WHERE k.kind = 'government_id'
                     AND ph.user_id = k.user_id AND ph.kind = 'id_document_capture')),
         false
  FROM kyc.kyc_steps k
  LEFT JOIN public.profiles p ON p.user_id = k.user_id
  WHERE k.status = 'in_review'
    AND NOT (k.kind = 'government_id' AND private.id_number_lacks_photo(k.user_id))
  UNION ALL
  -- The same page lists the businesses to check, from the day each registered until it is decided.
  SELECT 'id_checks', o.country_code, NULL::uuid, o.created_at, false
  FROM public.organizations o
  WHERE o.verification_status IN ('unverified', 'pending', 'in_review')
  UNION ALL
  SELECT 'withdrawals', p.country_code, NULL::uuid, w.created_at, false
  FROM public.withdrawals w
  LEFT JOIN public.profiles p ON p.user_id = w.user_id
  WHERE w.status = 'awaiting_approval'
  UNION ALL
  SELECT 'exports', p.country_code, NULL::uuid, e.requested_at, false
  FROM public.data_export_requests e
  LEFT JOIN public.profiles p ON p.user_id = e.user_id
  WHERE e.status IN ('requested', 'processing')
  UNION ALL
  -- `case_id` and `escalated_at` come with the page for these reports, in a later migration, so
  -- they are read by name. Escalating a report escalates everything on its case.
  SELECT 'reports', coalesce(e.country_code, p.country_code), r.subject_user_id, r.created_at,
         bool_or(to_jsonb(r) ->> 'escalated_at' IS NOT NULL)
           OVER (PARTITION BY coalesce(to_jsonb(r) ->> 'case_id', r.id::text))
  FROM public.reports r
  LEFT JOIN public.requests e ON e.id = r.request_id
  LEFT JOIN public.profiles p ON p.user_id = r.reporter_id
  WHERE r.status IN ('open', 'reviewing')
  UNION ALL
  SELECT 'meet_reports', p.country_code, r.subject_user_id, r.created_at, r.status = 'escalated'
  FROM public.meet_reports r
  LEFT JOIN public.profiles p ON p.user_id = coalesce(r.subject_user_id, r.reporter_user_id)
  WHERE r.status IN ('open', 'reviewing', 'escalated')
  UNION ALL
  -- Held Meet content. With a live report on it, it is decided from the report and counted there.
  SELECT 'meet_content', p.country_code, c.author_id, c.created_at, false
  FROM public.moderation_cases c
  LEFT JOIN public.profiles p ON p.user_id = c.author_id
  WHERE c.status = 'open' AND c.subject_kind LIKE 'meet\_%'
    AND NOT EXISTS (SELECT 1 FROM public.meet_reports r
                    WHERE r.case_id = c.id AND r.status IN ('open', 'reviewing', 'escalated'));
$$;
