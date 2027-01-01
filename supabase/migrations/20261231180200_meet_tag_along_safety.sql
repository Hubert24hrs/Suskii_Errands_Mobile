-- Tag along: reports, what staff see and decide, blocks, and a person's own data (ADR-0071).
--
-- A post or a request can be reported by whoever could read it, also after it is over. Something
-- serious hides a post from everybody at once, except its author, who is not told, and the person who
-- is already coming; a waiting request is closed. (Where a report holds the author as well, nobody is
-- coming any more: 20261231180300.) A person of the team then decides, in the queue that holds Meet's
-- other content. "Asked for or offered money for company" is the reason `asking_for_gifts`.

-- ---------------------------------------------------------------------------
-- Steps of its own.
-- ---------------------------------------------------------------------------
-- What a serious report does at once, to a post or to a request, whichever the id is. A request is
-- declined, which its writer is never told.
CREATE FUNCTION private.meet_hide_tag_along(p_id uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  PERFORM 1 FROM public.meet_tag_alongs p
  WHERE p.id = p_id
     OR p.id = (SELECT r.tag_along_id FROM public.meet_tag_along_requests r WHERE r.id = p_id)
  FOR UPDATE;
  UPDATE public.meet_tag_alongs p SET moderation = 'held'
  WHERE p.id = p_id AND p.moderation = 'clean';
  UPDATE public.meet_tag_along_requests r SET status = 'declined', responded_at = now()
  WHERE r.id = p_id AND r.status = 'pending';
END $$;

-- What a decision does. A post that is taken down is called off, so whoever was coming is told, and so
-- is whoever still waited for an answer; one that is let through is shown again. A request that is
-- taken down loses its words.
CREATE FUNCTION private.meet_decide_tag_along(p_id uuid, p_take_down boolean)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  PERFORM 1 FROM public.meet_tag_alongs p WHERE p.id = p_id FOR UPDATE;
  IF FOUND THEN
    IF p_take_down THEN
      PERFORM private.meet_call_off_tag_along(p_id);
    END IF;
    UPDATE public.meet_tag_alongs p
    SET moderation = CASE WHEN p_take_down THEN 'removed' ELSE 'clean' END
    WHERE p.id = p_id AND (p_take_down OR p.moderation = 'held');
  ELSIF p_take_down THEN
    PERFORM 1 FROM public.meet_tag_alongs p
    WHERE p.id = (SELECT r.tag_along_id FROM public.meet_tag_along_requests r WHERE r.id = p_id)
    FOR UPDATE;
    UPDATE public.meet_tag_along_requests r
    SET note = NULL, status = CASE WHEN r.status = 'pending' THEN 'declined' ELSE r.status END,
        responded_at = coalesce(r.responded_at, now())
    WHERE r.id = p_id;
  END IF;
END $$;

-- Two people have nothing to do with each other any more, and p_by is the one who said so: their
-- requests to each other end. Whoever was coming, or was counting on it, is told what they are always
-- told, and never why. All their posts are locked first, also those with no request between the two:
-- what is asked or answered at the same moment is then either seen here or refused there.
CREATE FUNCTION private.meet_end_tag_alongs_between(p_by uuid, p_other uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_post record;
BEGIN
  FOR v_post IN
    SELECT p.id, p.profile_id FROM public.meet_tag_alongs p
    WHERE p.status IN ('open', 'filled') AND p.profile_id IN (p_by, p_other)
    ORDER BY p.id
    FOR UPDATE
  LOOP
    PERFORM private.meet_end_tag_along_request(r.id, v_post.profile_id = p_by)
    FROM public.meet_tag_along_requests r
    WHERE r.tag_along_id = v_post.id AND r.from_profile_id IN (p_by, p_other)
      AND r.status IN ('pending', 'accepted');
  END LOOP;
END $$;

REVOKE ALL ON FUNCTION
  private.meet_hide_tag_along(uuid),
  private.meet_decide_tag_along(uuid, boolean),
  private.meet_end_tag_alongs_between(uuid, uuid)
FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Restated whole, each from its newest definition, with `meet_tag_along` added.
-- ---------------------------------------------------------------------------
-- From 20261222150600: the kind in both lists, and a serious report hides the post at once.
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
  v_me       uuid;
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
                               'meet_status', 'meet_game_answer', 'meet_reach', 'meet_tag_along',
                               'none')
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

  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  -- Locked in the order everything else uses, because a report can put its subject on hold: an open
  -- case, then the Tag alongs that may be hidden or end below, and people last.
  IF p_subject_kind = 'meet_tag_along' THEN
    PERFORM 1 FROM public.moderation_cases c
    WHERE c.subject_kind = p_subject_kind AND c.subject_id = p_subject_id AND c.status = 'open'
    FOR UPDATE;
  END IF;
  PERFORM 1 FROM public.meet_tag_alongs p
  WHERE (p_subject_kind = 'meet_tag_along'
         AND (p.id = private.try_uuid(p_subject_id)
              OR p.id = (SELECT r.tag_along_id FROM public.meet_tag_along_requests r
                         WHERE r.id = private.try_uuid(p_subject_id))))
     OR (p_block AND p.status IN ('open', 'filled') AND p.profile_id IN (v_me, v_su_prof))
  ORDER BY p.id
  FOR UPDATE;

  v_priority := CASE WHEN v_child THEN 1 ELSE 2 END;
  INSERT INTO public.meet_reports (reporter_user_id, reporter_profile_id, subject_user_id,
                                   subject_profile_id, subject_kind, subject_id, reason_code,
                                   details, priority, held_subject, sla_due_at)
  VALUES (v_uid, v_me,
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
                        'meet_game_answer', 'meet_tag_along') THEN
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

  IF p_subject_kind = 'meet_tag_along'
     AND (v_child OR p_reason_code IN ('scam_or_money_request', 'asking_for_gifts', 'sexual_content',
                                       'threat_or_violence', 'offline_safety')) THEN
    PERFORM private.meet_hide_tag_along(private.try_uuid(p_subject_id));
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

-- From 20261126120600. Whoever has seen a post can report it, as they can a profile or a photo: also
-- when it is over, when somebody else's report has already hidden it, or when their own plan has ended
-- since. When it has been taken down, whoever had asked about it still can: they have its page and may
-- have been there, and a refusal would tell them what happened to it. A request can be reported by the
-- author it was sent to and by nobody else. The copy names nobody and carries no coordinates.
CREATE OR REPLACE FUNCTION private.meet_report_subject(p_kind text, p_id text)
RETURNS TABLE (user_id uuid, profile_id uuid, snapshot jsonb, media text[])
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_message bigint;
  v_caller  uuid;
BEGIN
  IF p_kind = 'meet_profile' THEN
    RETURN QUERY
    SELECT mp.user_id, mp.id,
           jsonb_build_object(
             'kind', 'profile', 'first_name', mp.first_name, 'bio', mp.bio, 'intent', mp.intent,
             'prompts', (SELECT coalesce(jsonb_agg(jsonb_build_object('prompt_key', pr.prompt_key,
                                                                      'answer', pr.answer)
                                                   ORDER BY pr.position), '[]'::jsonb)
                         FROM public.meet_prompts pr
                         WHERE pr.profile_id = mp.id AND pr.moderation <> 'removed'),
             'photos', (SELECT coalesce(jsonb_agg(jsonb_build_object('photo_id', ph.id,
                                                                     'position', ph.position,
                                                                     'status', ph.status)
                                                  ORDER BY ph.position), '[]'::jsonb)
                        FROM public.meet_photos ph
                        WHERE ph.profile_id = mp.id AND ph.status IN ('pending_review', 'approved'))),
           ARRAY(SELECT ph.media_path FROM public.meet_photos ph
                 WHERE ph.profile_id = mp.id AND ph.status IN ('pending_review', 'approved')
                   AND ph.media_path IS NOT NULL
                 ORDER BY ph.position)
    FROM public.meet_profiles mp
    WHERE mp.id = private.try_uuid(p_id) AND mp.status <> 'removed';
  ELSIF p_kind = 'meet_photo' THEN
    RETURN QUERY
    SELECT mp.user_id, mp.id,
           jsonb_build_object('kind', 'photo', 'photo_id', ph.id, 'position', ph.position,
                              'status', ph.status),
           ARRAY[ph.media_path]
    FROM public.meet_photos ph
    JOIN public.meet_profiles mp ON mp.id = ph.profile_id
    WHERE ph.id = private.try_uuid(p_id) AND ph.status = 'approved' AND ph.media_path IS NOT NULL;
  ELSIF p_kind = 'meet_prompt' THEN
    RETURN QUERY
    SELECT mp.user_id, mp.id,
           jsonb_build_object('kind', 'prompt', 'prompt_id', pr.id, 'prompt_key', pr.prompt_key,
                              'answer', pr.answer),
           ARRAY[]::text[]
    FROM public.meet_prompts pr
    JOIN public.meet_profiles mp ON mp.id = pr.profile_id
    WHERE pr.id = private.try_uuid(p_id) AND pr.moderation <> 'removed';
  ELSIF p_kind = 'meet_message' THEN
    v_message := private.meet_message_ref(p_id);
    RETURN QUERY
    SELECT sm.user_id, sm.profile_id,
           jsonb_build_object(
             'kind', 'message', 'message_id', m.id, 'conversation_id', m.conversation_id,
             'message_kind', m.kind, 'body', m.body, 'sent_at', m.created_at,
             'context', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                           'from', CASE WHEN x.sender_profile_id = sm.profile_id
                                                        THEN 'subject' ELSE 'other' END,
                                           'kind', x.kind, 'body', x.body, 'at', x.created_at)
                                         ORDER BY x.id), '[]'::jsonb)
                         FROM (SELECT p.id, p.sender_profile_id, p.kind, p.body, p.created_at
                               FROM public.meet_messages p
                               WHERE p.conversation_id = m.conversation_id AND p.id < m.id
                                 AND p.removed_at IS NULL
                               ORDER BY p.id DESC
                               LIMIT 10) x)),
           ARRAY[]::text[]
    FROM public.meet_messages m
    JOIN public.meet_conversation_members sm
      ON sm.conversation_id = m.conversation_id AND sm.profile_id = m.sender_profile_id
    WHERE m.id = v_message AND m.removed_at IS NULL AND m.kind <> 'system'
      AND EXISTS (SELECT 1 FROM public.meet_conversation_members cm
                  JOIN public.meet_profiles me ON me.id = cm.profile_id AND me.user_id = cm.user_id
                  WHERE cm.conversation_id = m.conversation_id AND cm.user_id = auth.uid());
  ELSIF p_kind = 'meet_status' THEN
    SELECT me.id INTO v_caller FROM public.meet_profiles me
    WHERE me.user_id = auth.uid() AND me.status <> 'removed';
    RETURN QUERY
    SELECT mp.user_id, mp.id,
           jsonb_build_object('kind', 'status', 'status_id', s.id, 'status_kind', s.kind,
                              'body', s.body, 'background_key', s.background_key,
                              'audience', s.audience, 'posted_at', s.created_at),
           array_remove(ARRAY[s.media_path], NULL)
    FROM public.meet_statuses s
    JOIN public.meet_profiles mp ON mp.id = s.profile_id
    WHERE s.id = private.try_uuid(p_id) AND s.state = 'live' AND s.expires_at > now()
      AND private.meet_status_audience(v_caller, mp.id, s.audience);
  ELSIF p_kind = 'meet_game_answer' THEN
    RETURN QUERY
    SELECT sm.user_id, sm.profile_id,
           jsonb_build_object('kind', 'game_answer', 'answer_id', a.id, 'round_id', r.id,
                              'conversation_id', r.conversation_id, 'game_key', r.game_key,
                              'prompt_key', r.prompt_key,
                              'prompt', private.meet_game_prompt(r.prompt_key, 'en') ->> 'prompt',
                              'text', a.answer_text, 'answered_at', a.answered_at),
           ARRAY[]::text[]
    FROM public.meet_game_answers a
    JOIN public.meet_game_rounds r ON r.id = a.round_id
    JOIN public.meet_conversation_members sm
      ON sm.conversation_id = r.conversation_id AND sm.profile_id = a.profile_id
    WHERE a.id = private.try_uuid(p_id) AND r.state = 'revealed'
      AND a.answer_text IS NOT NULL AND a.moderation <> 'removed'
      AND EXISTS (SELECT 1 FROM public.meet_conversation_members cm
                  JOIN public.meet_profiles me ON me.id = cm.profile_id AND me.user_id = cm.user_id
                  WHERE cm.conversation_id = r.conversation_id AND cm.user_id = auth.uid());
  ELSIF p_kind = 'meet_tag_along' THEN
    RETURN QUERY
    SELECT mp.user_id, mp.id,
           jsonb_build_object('kind', 'tag_along', 'tag_along_id', p.id, 'title', p.title,
                              'text', p.note, 'place_name', p.place_name, 'city_code', p.city_code,
                              'starts_at', p.starts_at, 'ends_at', p.ends_at,
                              'posted_at', p.created_at),
           ARRAY[]::text[]
    FROM public.meet_tag_alongs p
    JOIN public.meet_profiles mp ON mp.id = p.profile_id
    WHERE p.id = private.try_uuid(p_id)
      AND (p.moderation <> 'removed'
           OR EXISTS (SELECT 1 FROM public.meet_tag_along_requests r
                      JOIN public.meet_profiles me ON me.id = r.from_profile_id
                      WHERE r.tag_along_id = p.id AND me.user_id = auth.uid()));
    IF NOT FOUND THEN
      RETURN QUERY
      SELECT mp.user_id, mp.id,
             jsonb_build_object('kind', 'tag_along_request', 'request_id', r.id,
                                'tag_along_id', p.id, 'title', p.title, 'text', r.note,
                                'posted_at', r.created_at),
             ARRAY[]::text[]
      FROM public.meet_tag_along_requests r
      JOIN public.meet_tag_alongs p ON p.id = r.tag_along_id
      JOIN public.meet_profiles mp ON mp.id = r.from_profile_id
      WHERE r.id = private.try_uuid(p_id)
        AND EXISTS (SELECT 1 FROM public.meet_profiles me
                    WHERE me.user_id = auth.uid() AND me.id IN (p.profile_id, r.from_profile_id));
    END IF;
  END IF;
END $$;

-- From 20261222150300: a post or a request as it stands, or as it stood when it was reported.
CREATE OR REPLACE FUNCTION private.meet_case_content(p_subject_kind text, p_subject_id text)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT CASE p_subject_kind
    WHEN 'meet_profile' THEN coalesce(
      (SELECT jsonb_build_object('first_name', mp.first_name, 'bio', mp.bio,
                                 'text_moderation', mp.text_moderation)
              || coalesce(private.meet_case_words(p_subject_kind, p_subject_id), '{}'::jsonb)
       FROM public.meet_profiles mp WHERE mp.id = private.try_uuid(p_subject_id)),
      private.meet_case_words(p_subject_kind, p_subject_id)
        || '{"text_moderation": "held", "purged": true}'::jsonb)
    WHEN 'meet_prompt' THEN coalesce(
      private.meet_case_words(p_subject_kind, p_subject_id) || '{"moderation": "held"}'::jsonb,
      (SELECT jsonb_build_object('prompt_key', pr.prompt_key, 'text', pr.answer,
                                 'moderation', pr.moderation)
       FROM public.meet_prompts pr WHERE pr.id = private.try_uuid(p_subject_id)))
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
    WHEN 'meet_tag_along' THEN coalesce(
      (SELECT jsonb_build_object('kind', 'tag_along', 'title', p.title, 'text', p.note,
                                 'place_name', p.place_name, 'city_code', p.city_code,
                                 'starts_at', p.starts_at, 'ends_at', p.ends_at,
                                 'posted_at', p.created_at, 'status', p.status,
                                 'moderation', p.moderation)
       FROM public.meet_tag_alongs p WHERE p.id = private.try_uuid(p_subject_id)),
      (SELECT jsonb_build_object('kind', 'tag_along_request', 'title', p.title, 'text', r.note,
                                 'posted_at', r.created_at, 'status', r.status)
       FROM public.meet_tag_along_requests r
       JOIN public.meet_tag_alongs p ON p.id = r.tag_along_id
       WHERE r.id = private.try_uuid(p_subject_id)),
      (SELECT x.words || '{"purged": true}'::jsonb
       FROM (SELECT ev.snapshot AS words, r.created_at
             FROM public.meet_reports r
             JOIN public.meet_report_evidence ev ON ev.report_id = r.id
             WHERE r.subject_kind = 'meet_tag_along' AND r.subject_id = p_subject_id
             UNION ALL
             SELECT private.meet_case_words(p_subject_kind, p_subject_id), 'infinity') x
       WHERE x.words IS NOT NULL
       ORDER BY x.created_at
       LIMIT 1))
  END;
$$;

-- From 20261222130400: a decision takes a post down, or lets it through.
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
  ELSIF NEW.subject_kind = 'meet_tag_along' THEN
    -- Words that say nothing about a child after all may still be ones no post may hold.
    v_uphold := v_uphold OR EXISTS (SELECT 1 FROM jsonb_array_elements(NEW.labels) l
                                    WHERE l ? 'also_refused');
    PERFORM private.meet_decide_tag_along(private.try_uuid(NEW.subject_id), v_uphold);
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

-- From 20261222130400: the queue can be asked for this kind alone.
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
                                           'meet_status', 'meet_message', 'meet_game_answer',
                                           'meet_tag_along') THEN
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

-- From 20261222150300: somebody who wrote in a post that they are under 18 is on hold like somebody who
-- wrote it in their profile, on a new profile and for the phone as well, until a person has decided.
CREATE OR REPLACE FUNCTION private.meet_report_hold_reason(p_user uuid)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE x.reason_code WHEN 'child_safety' THEN 'child_safety_report'
                            WHEN 'underage' THEN 'underage_report'
                            ELSE 'report_threshold' END
  FROM (SELECT r.subject_user_id, r.reason_code
        FROM public.meet_reports r
        WHERE r.held_subject AND r.status IN ('open', 'reviewing', 'escalated')
        UNION ALL
        SELECT r.subject_user_id, r.reason_code
        FROM public.reports r
        WHERE r.held_subject AND r.status IN ('open', 'reviewing')
        UNION ALL
        SELECT c.author_id, 'underage'
        FROM public.moderation_cases c
        WHERE c.status = 'open' AND c.subject_kind IN ('meet_profile', 'meet_prompt',
                                                        'meet_tag_along')
          AND private.meet_case_priority(c.subject_kind, c.labels) = 1
          AND private.meet_child_words(c.labels)) x
  WHERE x.subject_user_id = p_user
     OR x.subject_user_id IN (SELECT other.user_id FROM public.user_devices d
                              JOIN public.user_devices other
                                ON other.device_fingerprint_hash = d.device_fingerprint_hash
                               AND other.user_id <> d.user_id
                              WHERE d.user_id = p_user)
  ORDER BY (x.reason_code = 'child_safety') DESC, (x.reason_code = 'underage') DESC
  LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION private.meet_profiles_inherit_hold()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_reason text;
BEGIN
  IF NEW.hold_reason IS NULL THEN
    v_reason := private.meet_report_hold_reason(NEW.user_id);
    IF v_reason IS NOT NULL THEN
      NEW.hold_reason := v_reason;
      NEW.hold_at := now();
      IF NOT EXISTS (SELECT 1 FROM public.meet_reports r
                     WHERE r.subject_user_id = NEW.user_id AND r.held_subject
                       AND r.status IN ('open', 'reviewing', 'escalated'))
         AND NOT EXISTS (SELECT 1 FROM public.reports r
                         WHERE r.subject_user_id = NEW.user_id AND r.held_subject
                           AND r.status IN ('open', 'reviewing'))
         AND NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                         WHERE c.author_id = NEW.user_id AND c.status = 'open'
                           AND c.subject_kind IN ('meet_profile', 'meet_prompt', 'meet_tag_along')
                           AND private.meet_child_words(c.labels)) THEN
        PERFORM private.raise_fraud_flag('user', NEW.user_id::text, 'meet_hold_evasion',
          80::smallint, jsonb_build_object('source', 'meet', 'hold', v_reason));
      END IF;
    END IF;
  END IF;
  RETURN NEW;
END $$;

-- The decision ends that hold. It runs after `moderation_cases_meet_decided`, as its twin for profiles
-- does: triggers of one event run in the order of their names.
CREATE TRIGGER moderation_cases_meet_tag_along_words_decided
  AFTER UPDATE OF status ON public.moderation_cases
  FOR EACH ROW
  WHEN (OLD.status = 'open' AND NEW.status <> 'open' AND NEW.subject_kind = 'meet_tag_along'
        AND private.meet_child_words(NEW.labels))
  EXECUTE FUNCTION private.meet_child_words_decided();

-- From 20261126120600: a block ends their requests to each other, before it closes their match.
CREATE OR REPLACE FUNCTION private.meet_after_block(p_blocker uuid, p_blocked uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_blocker_profile uuid;
  v_blocked_profile uuid;
  v_match           uuid;
BEGIN
  IF p_blocker IS NULL OR p_blocked IS NULL OR p_blocker = p_blocked THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_blocker_profile FROM public.meet_profiles mp WHERE mp.user_id = p_blocker;
  SELECT mp.id INTO v_blocked_profile FROM public.meet_profiles mp WHERE mp.user_id = p_blocked;
  IF v_blocker_profile IS NULL OR v_blocked_profile IS NULL THEN
    RETURN;
  END IF;
  PERFORM private.meet_end_tag_alongs_between(v_blocker_profile, v_blocked_profile);
  FOR v_match IN
    UPDATE public.meet_matches m
    SET status = 'closed_block', closed_at = now(), closed_by_profile = v_blocker_profile
    WHERE m.profile_low = least(v_blocker_profile, v_blocked_profile)
      AND m.profile_high = greatest(v_blocker_profile, v_blocked_profile)
      AND m.status IN ('pending', 'active')
    RETURNING m.id
  LOOP
    PERFORM private.meet_close_conversation(v_match, 'blocked');
  END LOOP;
  PERFORM private.meet_close_conversation_row(c.id, 'blocked')
  FROM public.meet_conversations c
  WHERE c.profile_low = least(v_blocker_profile, v_blocked_profile)
    AND c.profile_high = greatest(v_blocker_profile, v_blocked_profile)
    AND c.status = 'open';
  DELETE FROM public.meet_status_views w
  USING public.meet_statuses s
  WHERE w.status_id = s.id
    AND ((s.profile_id = v_blocker_profile AND w.viewer_profile_id = v_blocked_profile)
         OR (s.profile_id = v_blocked_profile AND w.viewer_profile_id = v_blocker_profile));
END $$;

-- From 20261126120800: a person's own posts and requests are in their data.
CREATE OR REPLACE FUNCTION private.meet_collect_personal_data(p_user uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  WITH me AS (
    SELECT mp.* FROM public.meet_profiles mp WHERE mp.user_id = p_user
  ), mine AS (
    SELECT cm.conversation_id, cm.profile_id, cm.muted, cm.messages_sent
    FROM public.meet_conversation_members cm WHERE cm.user_id = p_user
  )
  SELECT jsonb_build_object(
    'eligibility', (SELECT jsonb_build_object('status', e.status, 'birth_date', e.birth_date,
                                              'method', e.method,
                                              'guidelines_version', e.guidelines_version,
                                              'guidelines_accepted_at', e.guidelines_accepted_at,
                                              'attested_at', e.attested_at)
                    FROM public.meet_eligibility e WHERE e.user_id = p_user),
    'profile', (SELECT jsonb_build_object(
                         'id', m.id, 'country_code', m.country_code, 'first_name', m.first_name,
                         'bio', m.bio, 'intent', m.intent, 'gender', m.gender,
                         'show_gender', m.show_gender, 'interests', to_jsonb(m.interests),
                         'area_geohash', m.area_geohash, 'area_city_code', m.area_city_code,
                         'area_set_at', m.area_set_at, 'status', m.status,
                         'text_moderation', m.text_moderation, 'discoverable', m.discoverable,
                         'paused_at', m.paused_at,
                         'hide_from_errand_contacts', m.hide_from_errand_contacts,
                         'read_receipts', m.read_receipts, 'photo_verified_at', m.photo_verified_at,
                         'last_active_on', m.last_active_on, 'created_at', m.created_at,
                         'updated_at', m.updated_at)
                FROM me m),
    -- Everything the person set except "show me" (§8.7; see the header).
    'discovery_prefs', (SELECT jsonb_build_object('age_min', dp.age_min, 'age_max', dp.age_max,
                                                  'max_band_km', dp.max_band_km,
                                                  'intents', to_jsonb(dp.intents),
                                                  'updated_at', dp.updated_at)
                        FROM public.meet_discovery_prefs dp WHERE dp.user_id = p_user),
    'photos', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                 'id', ph.id, 'position', ph.position, 'status', ph.status,
                                 'media_path', ph.media_path, 'mime', ph.mime, 'width', ph.width,
                                 'height', ph.height, 'created_at', ph.created_at,
                                 -- They did this themselves. That a check took a photo for blurred is not told.
                                 'asked_for_a_person', ph.needs_person IS NOT DISTINCT FROM 'asked')
                               ORDER BY ph.created_at, ph.id), '[]'::jsonb)
               FROM public.meet_photos ph JOIN me m ON m.id = ph.profile_id),
    'prompts', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                  'prompt_key', pr.prompt_key, 'answer', pr.answer,
                                  'position', pr.position, 'moderation', pr.moderation,
                                  'created_at', pr.created_at)
                                ORDER BY pr.position), '[]'::jsonb)
                FROM public.meet_prompts pr JOIN me m ON m.id = pr.profile_id),
    'swipes_made', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                      'to_profile_id', s.to_profile_id, 'action', s.action,
                                      'like_kind', s.like_kind, 'source', s.source,
                                      'created_at', s.created_at)
                                    ORDER BY s.created_at, s.to_profile_id), '[]'::jsonb)
                    FROM public.meet_swipes s JOIN me m ON m.id = s.from_profile_id),
    'signals_sent', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                       'to_profile_id', g.to_profile_id, 'kind', g.kind,
                                       'created_at', g.created_at)
                                     ORDER BY g.id), '[]'::jsonb)
                     FROM public.meet_signals g JOIN me m ON m.id = g.from_profile_id),
    -- A match the other member closed is just `closed`: `closed_block` would tell the person they
    -- were blocked (§8.8, never shown to the blocked person), `closed_moderation` that the other
    -- member was suspended, `unmatched` that the other member walked away. Their own closing keeps
    -- its status; their own suspension sets no `closed_by_profile` and so reads `closed` too.
    'matches', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                  'id', x.id,
                                  'partner_profile_id', CASE WHEN x.profile_low = m.id
                                                             THEN x.profile_high
                                                             ELSE x.profile_low END,
                                  'origin', x.origin,
                                  'status', CASE WHEN x.status IN ('pending', 'active', 'expired')
                                                   THEN x.status
                                                 WHEN x.closed_by_profile = m.id THEN x.status
                                                 ELSE 'closed' END,
                                  'matched_at', x.matched_at, 'expires_at', x.expires_at,
                                  'engaged_at', x.engaged_at, 'closed_at', x.closed_at,
                                  'closed_by_me', coalesce(x.closed_by_profile = m.id, false))
                                ORDER BY x.matched_at, x.id), '[]'::jsonb)
                FROM public.meet_matches x JOIN me m ON m.id IN (x.profile_low, x.profile_high)),
    -- The conversation's state, never why it closed (the reason may be the other member's
    -- erasure, block or moderation), and only the person's own messages: the other member's
    -- words are theirs (§8.7's partner-copy rule).
    'conversations', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'id', c.id, 'my_profile_id', mn.profile_id,
                                        'peer_profile_id', CASE WHEN c.profile_low = mn.profile_id
                                                                THEN c.profile_high
                                                                ELSE c.profile_low END,
                                        'status', c.status, 'opened_at', c.opened_at,
                                        'closed_at', c.closed_at, 'muted', mn.muted,
                                        'messages_sent', mn.messages_sent,
                                        'my_messages', (
                                          SELECT coalesce(jsonb_agg(jsonb_build_object(
                                                   'id', msg.id, 'kind', msg.kind,
                                                   'body', msg.body,
                                                   'removed', msg.removed_at IS NOT NULL,
                                                   'sent_at', msg.created_at)
                                                 ORDER BY msg.id), '[]'::jsonb)
                                          FROM public.meet_messages msg
                                          WHERE msg.conversation_id = c.id
                                            AND msg.sender_profile_id = mn.profile_id))
                                      ORDER BY c.opened_at, c.id), '[]'::jsonb)
                      FROM mine mn JOIN public.meet_conversations c ON c.id = mn.conversation_id),
    'reactions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                    'conversation_id', rx.conversation_id,
                                    'message_id', rx.message_id, 'emoji', rx.emoji,
                                    'created_at', rx.created_at)
                                  ORDER BY rx.created_at, rx.message_id), '[]'::jsonb)
                  FROM public.meet_message_reactions rx
                  JOIN mine mn ON mn.conversation_id = rx.conversation_id
                              AND mn.profile_id = rx.profile_id),
    'statuses', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                   'id', st.id, 'kind', st.kind, 'body', st.body,
                                   'background_key', st.background_key,
                                   'media_path', st.media_path, 'audience', st.audience,
                                   'state', st.state, 'created_at', st.created_at,
                                   'expires_at', st.expires_at, 'removed_at', st.removed_at,
                                   'asked_for_a_person', st.needs_person IS NOT DISTINCT FROM 'asked',
                                   'view_count', (SELECT count(*) FROM public.meet_status_views v
                                                  WHERE v.status_id = st.id))
                                 ORDER BY st.created_at, st.id), '[]'::jsonb)
                 FROM public.meet_statuses st JOIN me m ON m.id = st.profile_id),
    'statuses_viewed', (SELECT coalesce(jsonb_agg(jsonb_build_object('status_id', v.status_id,
                                                                     'viewed_at', v.viewed_at)
                                                  ORDER BY v.viewed_at, v.status_id), '[]'::jsonb)
                        FROM public.meet_status_views v JOIN me m ON m.id = v.viewer_profile_id),
    'game_rounds_started', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                              'id', r.id, 'conversation_id', r.conversation_id,
                                              'game_key', r.game_key, 'prompt_key', r.prompt_key,
                                              'state', r.state, 'created_at', r.created_at)
                                            ORDER BY r.created_at, r.id), '[]'::jsonb)
                            FROM public.meet_game_rounds r
                            JOIN mine mn ON mn.conversation_id = r.conversation_id
                                        AND mn.profile_id = r.started_by_profile),
    'game_answers', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                       'round_id', a.round_id, 'answer', a.answer,
                                       'text', a.answer_text, 'answered_at', a.answered_at)
                                     ORDER BY a.answered_at, a.round_id), '[]'::jsonb)
                     FROM public.meet_game_answers a
                     JOIN public.meet_game_rounds r ON r.id = a.round_id
                     JOIN mine mn ON mn.conversation_id = r.conversation_id
                                 AND mn.profile_id = a.profile_id),
    'daily_question_answers', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                                 'day', q.day, 'prompt_key', q.prompt_key,
                                                 'answer', q.answer, 'answered_at', q.answered_at)
                                               ORDER BY q.day), '[]'::jsonb)
                               FROM public.meet_daily_question_answers q WHERE q.user_id = p_user),
    'daily_counters', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                         'day', dc.day, 'likes', dc.likes,
                                         'super_interests', dc.super_interests,
                                         'winks', dc.winks, 'pokes', dc.pokes,
                                         'new_conversations', dc.new_conversations,
                                         'reports', dc.reports, 'nearby_seen', dc.nearby_seen,
                                         'statuses_posted', dc.statuses_posted,
                                         'game_rounds', dc.game_rounds)
                                       ORDER BY dc.day), '[]'::jsonb)
                       FROM public.meet_daily_counters dc WHERE dc.user_id = p_user),
    'profile_views', (SELECT coalesce(jsonb_agg(jsonb_build_object('day', pv.day,
                                                                   'views', pv.views)
                                                ORDER BY pv.day), '[]'::jsonb)
                      FROM public.meet_profile_view_counts pv JOIN me m ON m.id = pv.profile_id),
    -- A Meet block names the other person by their Meet profile, never the auth uid behind it
    -- (D15), and only while they still have one.
    'blocks', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                 'profile_id', (SELECT bp.id FROM public.meet_profiles bp
                                                WHERE bp.user_id = b.blocked_id),
                                 'created_at', b.created_at)
                               ORDER BY b.created_at), '[]'::jsonb)
               FROM public.blocks b WHERE b.blocker_id = p_user AND b.source = 'meet'),
    -- What the person reported and why, in their own words; never what came of it (D25).
    'reports_filed', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'id', rp.id, 'subject_kind', rp.subject_kind,
                                        'subject_id', rp.subject_id,
                                        'reason_code', rp.reason_code, 'details', rp.details,
                                        'created_at', rp.created_at)
                                      ORDER BY rp.created_at, rp.id), '[]'::jsonb)
                      FROM public.meet_reports rp
                      WHERE rp.reporter_user_id = p_user AND rp.origin = 'member'),
    -- A restriction and a suspension as the app shows them (`meet_state_safety`): never the
    -- restriction's `source`, which says whether a report was actioned (D25), and never a
    -- suspension reason that names a child-safety or under-18 review (OD-49: naming it would tell
    -- the person what was noticed); those read `other`.
    'restrictions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                       'scope', rs.scope,
                                       'starts_at', rs.starts_at, 'ends_at', rs.ends_at,
                                       'lifted_at', rs.lifted_at)
                                     ORDER BY rs.starts_at, rs.id), '[]'::jsonb)
                     FROM public.meet_restrictions rs WHERE rs.user_id = p_user),
    'suspensions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                      'reason_code', CASE WHEN su.reason_code IN ('underage',
                                                                                  'child_safety')
                                                          THEN 'other'
                                                          ELSE su.reason_code END,
                                      'starts_at', su.starts_at,
                                      'ends_at', su.ends_at, 'lifted_at', su.lifted_at)
                                    ORDER BY su.starts_at, su.id), '[]'::jsonb)
                    FROM public.meet_suspensions su WHERE su.user_id = p_user),
    -- Refusals the person was answered with at the time, by kind and surface. Rule keys stay out
    -- (they would map the filter), and so does the silent platform-mention signal.
    'safety_events', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'kind', se.kind, 'surface', se.surface,
                                        'created_at', se.created_at)
                                      ORDER BY se.created_at, se.id), '[]'::jsonb)
                      FROM public.meet_safety_events se
                      WHERE se.user_id = p_user AND se.kind <> 'platform_mention'),
    -- M1-PR9: verification attempts. Never who decided, and a rejection for appearing under 18
    -- reads `other` (OD-49, as for a suspension). The selfie is not in the file: `selfie_kept`
    -- says whether it still exists; it is erased on its own clock.
    'verifications', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'id', v.id, 'pose_key', v.pose_key, 'status', v.status,
                                        'reason_code', CASE WHEN v.reason_code = 'underage_appearance'
                                                            THEN 'other' ELSE v.reason_code END,
                                        'created_at', v.created_at,
                                        'submitted_at', v.submitted_at,
                                        'decided_at', v.decided_at,
                                        'compared_photo_ids', v.compared_photo_ids,
                                        'selfie_kept', v.selfie_path IS NOT NULL)
                                      ORDER BY v.created_at, v.id), '[]'::jsonb)
                      FROM public.meet_verifications v WHERE v.user_id = p_user),
    -- Their own posts and requests, and a request in the word of its page: one that nobody answered
    -- and one that was declined both read `closed`, and a review after a report is not mentioned (D25).
    'tag_alongs', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                     'id', ta.id, 'title', ta.title, 'place_name', ta.place_name,
                                     'place_lat', extensions.ST_Y(ta.place_point::extensions.geometry),
                                     'place_lng', extensions.ST_X(ta.place_point::extensions.geometry),
                                     'city_code', ta.city_code, 'starts_at', ta.starts_at,
                                     'ends_at', ta.ends_at, 'note', ta.note, 'status', ta.status,
                                     'created_at', ta.created_at, 'cancelled_at', ta.cancelled_at)
                                   ORDER BY ta.created_at, ta.id), '[]'::jsonb)
                   FROM public.meet_tag_alongs ta JOIN me m ON m.id = ta.profile_id),
    'tag_along_requests', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                             'id', tr.id, 'tag_along_id', tr.tag_along_id,
                                             'note', tr.note,
                                             'status', (SELECT private.meet_tag_along_word(tp, tr)
                                                        FROM public.meet_tag_alongs tp
                                                        WHERE tp.id = tr.tag_along_id),
                                             'created_at', tr.created_at)
                                           ORDER BY tr.created_at, tr.id), '[]'::jsonb)
                           FROM public.meet_tag_along_requests tr JOIN me m ON m.id = tr.from_profile_id)
  );
$$;
