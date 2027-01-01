-- Well lit and sharp pictures, part 4: whose decision a refused photo was, for staff (ADR-0073).
--
-- The system can send a photo back now (20261231100200), and then nobody is named with the refusal. Each
-- entry of `refused_photos` says who decided, also after another photo took the place of the refused one
-- and its status turned to `removed`:
--   review_source   auto     the system
--                   person   a member of staff, in `decided_by` for as long as they have an account
--                   null     a member of staff, before 20261202120000 kept the difference
--
-- Restated whole from 20261222130400 (its latest definition).
CREATE OR REPLACE FUNCTION public.admin_meet_user_summary(p_user_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_full    boolean;
  v_support boolean;
  v_elig    public.meet_eligibility%ROWTYPE;
  v_profile public.meet_profiles%ROWTYPE;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['meet_moderator', 'super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_full := p_user_id <> v_uid
            AND private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[])
            AND private.admin_may_read_user(p_user_id, ARRAY['meet_moderator']::public.admin_role[]);
  v_support := NOT v_full
               AND private.has_admin_role(ARRAY['support_agent']::public.admin_role[])
               AND private.admin_may_read_user(p_user_id,
                                               ARRAY['support_agent']::public.admin_role[]);
  IF NOT (v_full OR v_support)
     OR NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.user_id = p_user_id) THEN
    RAISE EXCEPTION 'ERR_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  PERFORM private.audit_write('meet.user_summary.read', 'auth.users', p_user_id::text, NULL,
    jsonb_build_object('full', v_full), NULL);

  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = p_user_id;
  IF NOT v_full THEN
    RETURN jsonb_build_object('has_profile', v_profile.id IS NOT NULL,
                              'status', v_profile.status,
                              'suspended_until', private.meet_suspended_until(p_user_id));
  END IF;
  SELECT * INTO v_elig FROM public.meet_eligibility e WHERE e.user_id = p_user_id;
  RETURN jsonb_build_object(
    'user_id', p_user_id,
    'country_code', (SELECT p.country_code FROM public.profiles p WHERE p.user_id = p_user_id),
    'eligibility', CASE WHEN v_elig.user_id IS NULL THEN NULL ELSE jsonb_build_object(
      'status', v_elig.status, 'method', v_elig.method,
      'age', CASE WHEN v_elig.birth_date IS NOT NULL
                  THEN private.meet_age_on(v_elig.birth_date, private.meet_local_today(p_user_id)) END,
      'guidelines_version', v_elig.guidelines_version) END,
    'profile', CASE WHEN v_profile.id IS NULL THEN NULL ELSE jsonb_build_object(
      'id', v_profile.id, 'status', v_profile.status, 'discoverable', v_profile.discoverable,
      'paused', v_profile.paused_at IS NOT NULL, 'hold_reason', v_profile.hold_reason,
      'text_moderation', v_profile.text_moderation,
      'verified', v_profile.photo_verified_at IS NOT NULL,
      'created_at', v_profile.created_at) END,
    'photos', (SELECT coalesce(jsonb_object_agg(x.status, x.n), '{}'::jsonb)
               FROM (SELECT ph.status, count(*) AS n FROM public.meet_photos ph
                     WHERE ph.profile_id = v_profile.id GROUP BY ph.status) x),
    'refused_photos', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                          'photo_id', x.id, 'status', x.status,
                          'media_path', CASE WHEN x.status = 'rejected' THEN x.media_path END,
                          'thumb_path', CASE WHEN x.status = 'rejected' THEN x.thumb_path END,
                          'reason_code', x.reason_code, 'review_source', x.review_source,
                          'decided_by', x.reviewed_by, 'decided_at', x.reviewed_at)
                          ORDER BY x.reviewed_at DESC), '[]'::jsonb)
                       FROM (SELECT ph.* FROM public.meet_photos ph
                             WHERE ph.profile_id = v_profile.id AND ph.reason_code IS NOT NULL
                             ORDER BY ph.reviewed_at DESC LIMIT 20) x),
    'reports_received', (SELECT coalesce(jsonb_object_agg(x.reason_code, x.n), '{}'::jsonb)
                         FROM (SELECT r.reason_code, count(*) AS n FROM public.meet_reports r
                               WHERE r.subject_user_id = p_user_id GROUP BY r.reason_code) x),
    'recent_reports', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                          'report_id', x.id, 'reason_code', x.reason_code, 'status', x.status,
                          'outcome', x.outcome, 'created_at', x.created_at)
                          ORDER BY x.created_at DESC), '[]'::jsonb)
                       FROM (SELECT r.id, r.reason_code, r.status, r.outcome, r.created_at
                             FROM public.meet_reports r WHERE r.subject_user_id = p_user_id
                             ORDER BY r.created_at DESC LIMIT 20) x),
    'safety_events_30d', (SELECT coalesce(jsonb_object_agg(x.kind, x.n), '{}'::jsonb)
                          FROM (SELECT e.kind, count(*) AS n FROM public.meet_safety_events e
                                WHERE e.user_id = p_user_id
                                  AND e.created_at > now() - interval '30 days'
                                GROUP BY e.kind) x),
    'restrictions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                        'scope', r.scope, 'source', r.source, 'reason_code', r.reason_code,
                        'starts_at', r.starts_at, 'ends_at', r.ends_at, 'lifted_at', r.lifted_at)
                        ORDER BY r.starts_at DESC), '[]'::jsonb)
                     FROM public.meet_restrictions r WHERE r.user_id = p_user_id),
    'suspensions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                       'id', s.id, 'reason_code', s.reason_code, 'starts_at', s.starts_at,
                       'ends_at', s.ends_at, 'approval_id', s.approval_id,
                       'lifted_at', s.lifted_at, 'decided_by', s.decided_by, 'note', s.note)
                       ORDER BY s.starts_at DESC), '[]'::jsonb)
                    FROM public.meet_suspensions s WHERE s.user_id = p_user_id));
END $$;
