-- The Meet staff functions, for the console's Meet safety page (fix round 2026-12-22, item 10).
--
--   admin_meet_take_report       "I have this one": open to `reviewing`, which clears the page
--   admin_meet_report_queue      gains who has a taken one, and since when
--   admin_meet_moderation_queue  gains whose content it is, why a photo waits, whether another account
--                                has the same picture and a photo status's small copy (RB-17 section 2)
--   admin_meet_report_detail     gains the profile as it is now, for a child-safety report (RB-17
--                                section 3), who has it and who closed it
--   admin_meet_user_summary      gains the photos refused or taken down with their reasons, the latest
--                                reports by id and the note on a suspension (RB-17 section 6)
--   admin_meet_decide_case       a photo status rejected as `underage_appearance` now holds the person
--                                and opens the child-safety review, as a profile photo does
--
-- Fields are only added. The safety alarm's half of the item is in 20261222130100.

-- ---------------------------------------------------------------------------
-- Taking a report. It decides nothing, so it asks for no fresh code: whoever the alarm woke can
-- answer it first and enter the code when they decide.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.admin_meet_take_report(p_idempotency_key text, p_report_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_report public.meet_reports%ROWTYPE;
  v_result jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_report_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_take_report',
    jsonb_build_object('report_id', p_report_id));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_report FROM public.meet_reports r WHERE r.id = p_report_id FOR UPDATE;
  -- One about the caller is not found, as in the queue and the detail (D25).
  IF NOT FOUND OR v_report.subject_user_id = v_uid OR NOT private.admin_may_read_user(
                        coalesce(v_report.subject_user_id, v_report.reporter_user_id),
                        ARRAY['meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MEET_REPORT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_report.reporter_user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own report';
  END IF;
  IF v_report.status <> 'open' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  PERFORM private.audit_write('meet.report.take', 'public.meet_reports', p_report_id::text,
    jsonb_build_object('status', v_report.status), jsonb_build_object('status', 'reviewing'), NULL);
  UPDATE public.meet_reports r SET status = 'reviewing', taken_by = v_uid, taken_at = now()
  WHERE r.id = p_report_id;

  v_result := jsonb_build_object('report_id', p_report_id, 'status', 'reviewing');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- ---------------------------------------------------------------------------
-- What a reviewer reads.
-- ---------------------------------------------------------------------------

-- The whole profile as it is now, in the shape of a report's evidence. RB-17 section 3 decides on what
-- the photos show and what the bio says, and a report or a held text about one message has neither.
CREATE FUNCTION private.meet_profile_now(p_profile_id uuid)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT jsonb_build_object('snapshot', s.snapshot, 'media', to_jsonb(s.media))
  FROM private.meet_report_subject('meet_profile', p_profile_id::text) s;
$$;

-- Restated whole from 20261126120600; a photo status gained `thumb_path`, as a profile photo has. The
-- app uploads the small copy as a file of its own, so either of the two can be what is wrong.
CREATE OR REPLACE FUNCTION private.meet_case_content(p_subject_kind text, p_subject_id text)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE p_subject_kind
    WHEN 'meet_profile' THEN (
      SELECT jsonb_build_object('first_name', mp.first_name, 'bio', mp.bio,
                                'text_moderation', mp.text_moderation)
      FROM public.meet_profiles mp WHERE mp.id = private.try_uuid(p_subject_id))
    WHEN 'meet_prompt' THEN (
      SELECT jsonb_build_object('prompt_key', pr.prompt_key, 'text', pr.answer,
                                'moderation', pr.moderation)
      FROM public.meet_prompts pr WHERE pr.id = private.try_uuid(p_subject_id))
    WHEN 'meet_photo' THEN (
      SELECT jsonb_build_object('media_path', ph.media_path, 'thumb_path', ph.thumb_path,
                                'status', ph.status, 'position', ph.position)
      FROM public.meet_photos ph WHERE ph.id = private.try_uuid(p_subject_id))
    WHEN 'meet_message' THEN coalesce(
      (SELECT jsonb_build_object('text', m.body, 'kind', m.kind,
                                 'conversation_id', m.conversation_id, 'sent_at', m.created_at,
                                 'hold', m.hold, 'removed', m.removed_at IS NOT NULL)
       FROM public.meet_messages m WHERE m.id = private.meet_message_ref(p_subject_id)),
      (SELECT jsonb_build_object('text', l -> 'snapshot' ->> 'text',
                                 'kind', l -> 'snapshot' ->> 'kind',
                                 'conversation_id', l -> 'snapshot' -> 'conversation_id',
                                 'sent_at', l -> 'snapshot' -> 'sent_at',
                                 'hold', true, 'removed', false, 'purged', true)
       FROM public.moderation_cases mc, jsonb_array_elements(mc.labels) l
       WHERE mc.subject_kind = 'meet_message' AND mc.subject_id = p_subject_id
         AND l ? 'snapshot'
       ORDER BY mc.created_at
       LIMIT 1),
      (SELECT jsonb_build_object('text', ev.snapshot ->> 'body',
                                 'kind', ev.snapshot ->> 'message_kind',
                                 'conversation_id', ev.snapshot -> 'conversation_id',
                                 'sent_at', ev.snapshot -> 'sent_at',
                                 'hold', false, 'removed', false, 'purged', true)
       FROM public.meet_reports r
       JOIN public.meet_report_evidence ev ON ev.report_id = r.id
       WHERE r.subject_kind = 'meet_message' AND r.subject_id = p_subject_id
       ORDER BY r.created_at
       LIMIT 1))
    WHEN 'meet_status' THEN coalesce(
      (SELECT jsonb_build_object('text', s.body, 'kind', s.kind, 'state', s.state,
                                 'background_key', s.background_key, 'media_path', s.media_path,
                                 'thumb_path', s.thumb_path, 'posted_at', s.created_at)
       FROM public.meet_statuses s WHERE s.id = private.try_uuid(p_subject_id)),
      (SELECT jsonb_build_object('text', ev.snapshot ->> 'body',
                                 'kind', ev.snapshot ->> 'status_kind',
                                 'background_key', ev.snapshot ->> 'background_key',
                                 'posted_at', ev.snapshot -> 'posted_at', 'purged', true)
       FROM public.meet_reports r
       JOIN public.meet_report_evidence ev ON ev.report_id = r.id
       WHERE r.subject_kind = 'meet_status' AND r.subject_id = p_subject_id
       ORDER BY r.created_at
       LIMIT 1))
    WHEN 'meet_game_answer' THEN coalesce(
      (SELECT jsonb_build_object('text', a.answer_text, 'choice', a.answer -> 'choice',
                                 'moderation', a.moderation, 'prompt_key', r.prompt_key,
                                 'prompt', private.meet_game_prompt(r.prompt_key, 'en') ->> 'prompt',
                                 'answered_at', a.answered_at)
       FROM public.meet_game_answers a
       JOIN public.meet_game_rounds r ON r.id = a.round_id
       WHERE a.id = private.try_uuid(p_subject_id)),
      (SELECT jsonb_build_object('text', l -> 'snapshot' ->> 'text',
                                 'prompt_key', l -> 'snapshot' ->> 'prompt_key',
                                 'answered_at', l -> 'snapshot' -> 'answered_at',
                                 'moderation', 'held', 'purged', true)
       FROM public.moderation_cases mc, jsonb_array_elements(mc.labels) l
       WHERE mc.subject_kind = 'meet_game_answer' AND mc.subject_id = p_subject_id
         AND l ? 'snapshot'
       ORDER BY mc.created_at
       LIMIT 1),
      (SELECT jsonb_build_object('text', ev.snapshot ->> 'text',
                                 'prompt_key', ev.snapshot ->> 'prompt_key',
                                 'answered_at', ev.snapshot -> 'answered_at', 'purged', true)
       FROM public.meet_reports r
       JOIN public.meet_report_evidence ev ON ev.report_id = r.id
       WHERE r.subject_kind = 'meet_game_answer' AND r.subject_id = p_subject_id
       ORDER BY r.created_at
       LIMIT 1))
  END;
$$;

-- Restated whole from 20261126120300; `context` gained five fields. `author_user_id` is what the
-- summary, a suspension and a birth-date correction are asked by, and a case without a report had
-- nothing else to give it. The country says whose police to call.
CREATE OR REPLACE FUNCTION public.admin_meet_moderation_queue(
  p_kind text DEFAULT NULL, p_limit integer DEFAULT 50)
RETURNS TABLE (case_id uuid, subject_kind text, subject_id text, priority smallint,
               labels text[], sla_due_at timestamptz, author_profile_id uuid, content jsonb,
               context jsonb)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_kind IS NOT NULL AND p_kind NOT IN ('meet_profile', 'meet_prompt', 'meet_photo',
                                           'meet_status', 'meet_message', 'meet_game_answer') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  PERFORM private.audit_write('meet.moderation_queue.read', 'public.moderation_cases', NULL, NULL,
    jsonb_build_object('kind', p_kind), NULL);
  RETURN QUERY
  SELECT q.id, q.subject_kind, q.subject_id, q.priority, q.labels,
         private.meet_sla_due(q.priority, q.created_at), q.author_profile_id, q.content, q.context
  FROM (
    SELECT c.id, c.subject_kind, c.subject_id, c.created_at,
           p.priority,
           ARRAY(SELECT DISTINCT v.x
                 FROM jsonb_array_elements(c.labels) l,
                      LATERAL (VALUES (l ->> 'review'), (l ->> 'category'), (l ->> 'reason_code'),
                                      (l ->> 'rule_key')) v (x)
                 WHERE v.x IS NOT NULL ORDER BY v.x) AS labels,
           mp.id AS author_profile_id,
           private.meet_case_content(c.subject_kind, c.subject_id) AS content,
           jsonb_build_object(
             'profile_status', mp.status, 'hold_reason', mp.hold_reason,
             'source', c.source,
             'reports', (SELECT count(*) FROM public.meet_reports r
                         WHERE r.case_id = c.id AND r.status IN ('open', 'reviewing', 'escalated')),
             'first_photo', c.labels @> '[{"first_photo": true}]',
             'opened_at', c.created_at,
             'author_user_id', c.author_id,
             'author_country_code', (SELECT ap.country_code FROM public.profiles ap
                                     WHERE ap.user_id = c.author_id),
             'photo_label', (SELECT l FROM jsonb_array_elements(c.labels) l
                             WHERE l ->> 'review' = 'photo' LIMIT 1),
             'same_picture_accounts', CASE WHEN c.subject_kind = 'meet_photo' THEN (
                SELECT count(DISTINCT op.user_id)
                FROM public.meet_photos ph
                JOIN public.meet_photos other ON other.sha256 = ph.sha256
                JOIN public.meet_profiles op ON op.id = other.profile_id
                WHERE ph.id = private.try_uuid(c.subject_id)
                  AND op.user_id IS DISTINCT FROM c.author_id) END,
             'profile_now', CASE WHEN p.priority = 1 THEN private.meet_profile_now(mp.id) END
           ) AS context
    FROM public.moderation_cases c
    CROSS JOIN LATERAL (
      SELECT private.meet_case_priority(c.subject_kind, c.labels) AS priority) p
    LEFT JOIN public.meet_profiles mp ON mp.user_id = c.author_id
    WHERE c.status = 'open' AND c.subject_kind LIKE 'meet\_%'
      AND (p_kind IS NULL OR c.subject_kind = p_kind)
      AND c.author_id IS DISTINCT FROM v_uid
      AND private.admin_may_read_countries(
            private.moderation_subject_countries(c.subject_kind, c.subject_id, c.author_id),
            ARRAY['meet_moderator']::public.admin_role[])
  ) q
  ORDER BY q.priority, private.meet_sla_due(q.priority, q.created_at), q.id
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- Restated whole from 20261126120300; gained who has a taken one, and since when.
CREATE OR REPLACE FUNCTION public.admin_meet_report_queue(
  p_status text DEFAULT 'open', p_limit integer DEFAULT 50)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_status IS NULL OR p_status NOT IN ('open', 'reviewing', 'actioned', 'dismissed',
                                          'escalated') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  PERFORM private.audit_write('meet.report_queue.read', 'public.meet_reports', NULL, NULL,
    jsonb_build_object('status', p_status), NULL);
  RETURN QUERY
  SELECT jsonb_build_object(
           'report_id', r.id, 'origin', r.origin, 'subject_kind', r.subject_kind,
           'subject_profile_id', r.subject_profile_id, 'reason_code', r.reason_code,
           'priority', r.priority, 'status', r.status, 'outcome', r.outcome,
           'sla_due_at', r.sla_due_at, 'overdue', r.sla_due_at < now(), 'case_id', r.case_id,
           'held', r.held_subject, 'taken_by', r.taken_by,
           'taken_by_first_name', nullif(private.first_name(tp.display_name), ''),
           'taken_at', r.taken_at,
           'created_at', r.created_at, 'resolved_at', r.resolved_at)
  FROM public.meet_reports r
  LEFT JOIN public.profiles tp ON tp.user_id = r.taken_by
  WHERE r.status = p_status
    AND r.subject_user_id IS DISTINCT FROM v_uid
    AND private.admin_may_read_user(coalesce(r.subject_user_id, r.reporter_user_id),
                                    ARRAY['meet_moderator']::public.admin_role[])
  ORDER BY r.priority, r.sla_due_at, r.id
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- Restated whole from 20261126120300; gained who has it, `resolved_by`, `subject_now.profile_now` and
-- the countries: a report about nobody in particular has only its reporter's.
CREATE OR REPLACE FUNCTION public.admin_meet_report_detail(p_report_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_report   public.meet_reports%ROWTYPE;
  v_evidence public.meet_report_evidence%ROWTYPE;
  v_profile  public.meet_profiles%ROWTYPE;
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_report_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_report FROM public.meet_reports r WHERE r.id = p_report_id;
  IF NOT FOUND OR v_report.subject_user_id = v_uid OR NOT private.admin_may_read_user(
                        coalesce(v_report.subject_user_id, v_report.reporter_user_id),
                        ARRAY['meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MEET_REPORT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_evidence FROM public.meet_report_evidence ev WHERE ev.report_id = p_report_id;
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_report.subject_user_id;
  PERFORM private.audit_write('meet.report.read', 'public.meet_reports', p_report_id::text, NULL,
    NULL, NULL);
  RETURN jsonb_build_object(
    'report_id', v_report.id, 'origin', v_report.origin,
    'reporter_user_id', v_report.reporter_user_id,
    'reporter_profile_id', v_report.reporter_profile_id,
    'reporter_country_code', (SELECT p.country_code FROM public.profiles p
                              WHERE p.user_id = v_report.reporter_user_id),
    'subject_user_id', v_report.subject_user_id,
    'subject_profile_id', v_report.subject_profile_id,
    'subject_country_code', (SELECT p.country_code FROM public.profiles p
                             WHERE p.user_id = v_report.subject_user_id),
    'subject_kind', v_report.subject_kind, 'subject_id', v_report.subject_id,
    'reason_code', v_report.reason_code, 'details', v_report.details,
    'priority', v_report.priority, 'status', v_report.status, 'outcome', v_report.outcome,
    'sla_due_at', v_report.sla_due_at, 'created_at', v_report.created_at,
    'taken_by', v_report.taken_by, 'taken_at', v_report.taken_at,
    'taken_by_first_name', (SELECT nullif(private.first_name(p.display_name), '')
                            FROM public.profiles p WHERE p.user_id = v_report.taken_by),
    'resolved_at', v_report.resolved_at, 'resolved_by', v_report.resolved_by,
    'resolution_note', v_report.resolution_note, 'case_id', v_report.case_id,
    'evidence', jsonb_build_object('snapshot', v_evidence.snapshot,
                                   'media', to_jsonb(coalesce(v_evidence.media_copies,
                                                             ARRAY[]::text[])),
                                   'captured_at', v_evidence.captured_at,
                                   'retain_until', v_evidence.retain_until),
    'subject_now', jsonb_build_object(
      'profile_status', v_profile.status, 'hold_reason', v_profile.hold_reason,
      'suspended_until', private.meet_suspended_until(v_report.subject_user_id),
      'profile_now', CASE WHEN v_report.priority = 1
                          THEN private.meet_profile_now(v_profile.id) END));
END $$;

-- Restated whole from 20261126120300; gained the country, `refused_photos`, `recent_reports` and the
-- note on each suspension. Still never the birth date, "show me" or anything the person wrote. A photo has a reason
-- only when somebody refused it or took it down; one taken down has no file left to show.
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
                          'reason_code', x.reason_code, 'decided_by', x.reviewed_by,
                          'decided_at', x.reviewed_at)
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

-- ---------------------------------------------------------------------------
-- A photo status of somebody who appears under 18.
-- ---------------------------------------------------------------------------

-- What `meet_underage_photo_review` does for a profile photo: the person is out of discovery, and a
-- child-safety report with a copy of the picture waits for a decision about them. Both files are
-- copied, because both are erased with the status.
CREATE FUNCTION private.meet_underage_status_review(p_status_id uuid, p_actor uuid)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_status  public.meet_statuses%ROWTYPE;
  v_owner   uuid;
  v_report  uuid;
  v_sources text[] := ARRAY[]::text[];
  v_copies  text[] := ARRAY[]::text[];
BEGIN
  SELECT s.* INTO v_status FROM public.meet_statuses s WHERE s.id = p_status_id;
  IF v_status.id IS NULL THEN
    RETURN NULL;
  END IF;
  UPDATE public.meet_profiles mp
  SET hold_reason = coalesce(mp.hold_reason, 'underage_report'),
      hold_at = coalesce(mp.hold_at, now())
  WHERE mp.id = v_status.profile_id
  RETURNING mp.user_id INTO v_owner;

  INSERT INTO public.meet_reports (origin, subject_user_id, subject_profile_id, subject_kind,
                                   subject_id, reason_code, priority, held_subject, sla_due_at)
  VALUES ('system', v_owner, v_status.profile_id, 'meet_status', p_status_id::text, 'underage', 1,
          true, private.meet_sla_due(1::smallint, now()))
  RETURNING id INTO v_report;
  -- One that ran out or was deleted while it waited has no file left to copy.
  IF v_status.state IN ('pending_review', 'live') THEN
    v_sources := array_remove(ARRAY[v_status.media_path, v_status.thumb_path], NULL);
    v_copies := ARRAY(SELECT private.meet_copy_evidence(v_status.profile_id, x.path, v_report)
                      FROM unnest(v_sources) WITH ORDINALITY x (path, n) ORDER BY x.n);
  END IF;
  INSERT INTO public.meet_report_evidence (report_id, snapshot, media_sources, media_copies)
  VALUES (v_report,
          jsonb_build_object('kind', 'status', 'status_id', p_status_id,
                             'status_kind', v_status.kind, 'body', v_status.body,
                             'background_key', v_status.background_key,
                             'audience', v_status.audience, 'posted_at', v_status.created_at,
                             'decision', 'underage_appearance', 'decided_by', p_actor),
          v_sources, v_copies);
  RETURN v_report;
END $$;

-- Restated whole from 20261126120600 with that one call added, before the files are erased: the
-- erase event names the copies to make first.
CREATE OR REPLACE FUNCTION private.meet_case_decided()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uphold  boolean := NEW.status = 'upheld';
  v_reason  text := nullif(current_setting('meet.case_reason', true), '');
  v_profile uuid;
  v_message bigint;
  v_conv    uuid;
  v_status  uuid;
  v_tell    boolean;
BEGIN
  -- Closed because its owner replaced the content (`meet_supersede_cases`, from inside the content
  -- row's own trigger): nothing to act on, nobody to tell.
  IF NEW.labels @> '[{"superseded": true}]' THEN
    RETURN NULL;
  END IF;
  IF NEW.subject_kind = 'meet_photo' THEN
    PERFORM private.meet_apply_photo_decision(private.try_uuid(NEW.subject_id), NOT v_uphold,
      CASE WHEN v_uphold THEN coalesce(v_reason, 'other') END, NEW.reviewer_id);
  ELSIF NEW.subject_kind = 'meet_prompt' THEN
    UPDATE public.meet_prompts pr
    SET moderation = CASE WHEN v_uphold THEN 'removed' ELSE 'clean' END
    WHERE pr.id = private.try_uuid(NEW.subject_id) AND pr.moderation <> 'removed';
  ELSIF NEW.subject_kind = 'meet_profile' AND NEW.labels @> '[{"review": "text"}]' THEN
    v_profile := private.try_uuid(NEW.subject_id);
    IF v_uphold AND NEW.labels @> '[{"surface": "bio"}]' THEN
      UPDATE public.meet_profiles mp SET bio = NULL, version = mp.version + 1
      WHERE mp.id = v_profile;
    ELSIF NOT v_uphold THEN
      UPDATE public.meet_profiles mp SET text_moderation = 'clean'
      WHERE mp.id = v_profile AND mp.text_moderation = 'held';
    END IF;
    PERFORM private.meet_refresh_profile(v_profile);
  ELSIF NEW.subject_kind = 'meet_message' THEN
    v_message := private.meet_message_ref(NEW.subject_id);
    IF v_uphold THEN
      UPDATE public.meet_messages m SET removed_at = now()
      WHERE m.id = v_message AND m.removed_at IS NULL
      RETURNING m.conversation_id INTO v_conv;
      IF v_conv IS NOT NULL THEN
        PERFORM private.broadcast('meet:' || v_conv::text, 'meet.message',
          jsonb_build_object('conversation_id', v_conv, 'message_id', v_message));
      END IF;
    ELSE
      UPDATE public.meet_messages m SET hold = false WHERE m.id = v_message AND m.hold;
    END IF;
  ELSIF NEW.subject_kind = 'meet_status' THEN
    v_status := private.try_uuid(NEW.subject_id);
    IF v_uphold THEN
      IF v_reason = 'underage_appearance' THEN
        PERFORM private.meet_underage_status_review(v_status, NEW.reviewer_id);
      END IF;
      UPDATE public.meet_statuses s SET state = 'removed', removed_at = now()
      WHERE s.id = v_status AND s.state <> 'removed';
      IF FOUND THEN
        PERFORM private.meet_erase_status_files(v_status);
      END IF;
    ELSE
      UPDATE public.meet_statuses s SET state = 'live'
      WHERE s.id = v_status AND s.state = 'pending_review' AND s.expires_at > now();
    END IF;
  ELSIF NEW.subject_kind = 'meet_game_answer' THEN
    IF v_uphold THEN
      UPDATE public.meet_game_answers a SET moderation = 'removed'
      FROM public.meet_game_rounds r
      WHERE a.id = private.try_uuid(NEW.subject_id) AND a.moderation <> 'removed'
        AND r.id = a.round_id
      RETURNING r.conversation_id, r.id INTO v_conv, v_status;
      IF v_conv IS NOT NULL THEN
        PERFORM private.broadcast('meet:' || v_conv::text, 'meet.game',
          jsonb_build_object('round_id', v_status));
      END IF;
    ELSE
      UPDATE public.meet_game_answers a SET moderation = 'clean'
      WHERE a.id = private.try_uuid(NEW.subject_id) AND a.moderation = 'held';
    END IF;
  END IF;

  v_tell := NEW.labels @> '[{"review": "photo"}]' OR NEW.labels @> '[{"review": "text"}]'
            OR (v_uphold AND NEW.labels @> '[{"review": "report"}]');
  IF v_tell AND NEW.author_id IS NOT NULL THEN
    PERFORM private.notify(NEW.author_id, 'meet_account', 'notification.meet.review.title',
      CASE WHEN v_uphold THEN 'notification.meet.review.upheld'
           ELSE 'notification.meet.review.overturned' END,
      '{}'::jsonb, '/meet/me');
  END IF;
  RETURN NULL;
END $$;

-- ---------------------------------------------------------------------------
-- Grants. `CREATE OR REPLACE` keeps the ones the restated functions had.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.meet_profile_now(uuid),
  private.meet_underage_status_review(uuid, uuid),
  public.admin_meet_take_report(text, uuid)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_meet_take_report(text, uuid) TO authenticated;
