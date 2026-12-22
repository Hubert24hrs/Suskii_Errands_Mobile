-- Somebody who writes "I am 16" in Meet waits for a person (fix round 2026-12-22).
--
-- A bio or an answer that says its author is a child opens a case at the top of the queue, with two
-- hours to look at it (RB-17). The author's next edit closed that case, decided by nobody: the
-- profile was shown again and the words were gone. That is right for a phone number in a bio, which
-- the author has then taken out, and wrong here: what was said about the person's age is still said.
--
--   the case      stays open whatever its author does to the words, until a person has decided;
--   the words     it was opened for stay on it, under `snapshot`, which `meet_daily_maintenance`
--                 already takes off 90 days after a case closes;
--   the profile   stays hidden until then, as it does when somebody else reports a child.

-- The words of an open case about a child, kept once: from the first edit after it was opened.
CREATE FUNCTION private.meet_keep_case_words(p_subject_kind text, p_subject_id text, p_words jsonb)
RETURNS void
LANGUAGE sql
SET search_path = ''
AS $$
  UPDATE public.moderation_cases c
  SET labels = c.labels || jsonb_build_array(jsonb_build_object('snapshot', p_words))
  WHERE c.subject_kind = p_subject_kind AND c.subject_id = p_subject_id AND c.status = 'open'
    AND c.labels @> '[{"review": "text"}]'
    AND private.meet_case_priority(c.subject_kind, c.labels) = 1
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(c.labels) l WHERE l ? 'snapshot');
$$;

CREATE FUNCTION private.meet_case_words(p_subject_kind text, p_subject_id text)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT l -> 'snapshot'
  FROM public.moderation_cases c, jsonb_array_elements(c.labels) l
  WHERE c.subject_kind = p_subject_kind AND c.subject_id = p_subject_id AND c.status = 'open'
    AND l ? 'snapshot'
  ORDER BY c.created_at
  LIMIT 1;
$$;

REVOKE ALL ON FUNCTION
  private.meet_keep_case_words(text, text, jsonb),
  private.meet_case_words(text, text)
FROM PUBLIC, anon, authenticated;

-- Restated from 20261126120300: a case about a child is not its author's to close.
CREATE OR REPLACE FUNCTION private.meet_supersede_cases(p_subject_kind text, p_subject_id text,
                                                        p_text_only boolean)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer;
BEGIN
  UPDATE public.moderation_cases c
  SET status = 'overturned', reviewer_id = NULL, reviewed_at = now(),
      labels = c.labels || '[{"superseded": true}]'::jsonb
  WHERE c.subject_kind = p_subject_kind AND c.subject_id = p_subject_id AND c.status = 'open'
    AND (NOT p_text_only OR c.labels @> '[{"review": "text"}]')
    AND private.meet_case_priority(c.subject_kind, c.labels) <> 1;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END $$;

-- Restated from 20261126120300 with the two steps marked "a child".
CREATE OR REPLACE FUNCTION private.meet_profiles_screen()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_first  boolean := TG_OP = 'INSERT' OR NEW.first_name IS DISTINCT FROM OLD.first_name;
  v_bio    boolean := TG_OP = 'INSERT' OR NEW.bio IS DISTINCT FROM OLD.bio;
  v_labels jsonb := '[]'::jsonb;
BEGIN
  -- A child: the words as they were, before this edit replaces them.
  IF TG_OP = 'UPDATE' AND (v_first OR v_bio) THEN
    PERFORM private.meet_keep_case_words('meet_profile', NEW.id::text,
      jsonb_build_object('first_name', OLD.first_name, 'bio', OLD.bio));
  END IF;
  IF v_first THEN
    v_labels := v_labels || (private.meet_screen_field_verdict(NEW.first_name, NEW.country_code,
                                                               'first_name') -> 'labels');
  END IF;
  IF v_bio THEN
    v_labels := v_labels || (private.meet_screen_field_verdict(NEW.bio, NEW.country_code, 'bio')
                             -> 'labels');
  END IF;
  IF jsonb_array_length(v_labels) > 0 THEN
    NEW.text_moderation := 'held';
    UPDATE public.moderation_cases c SET labels = c.labels || v_labels
    WHERE c.subject_kind = 'meet_profile' AND c.subject_id = NEW.id::text
      AND c.status = 'open' AND c.labels @> '[{"review": "text"}]';
    IF NOT FOUND THEN
      PERFORM private.open_moderation_case('meet_profile', NEW.id::text, NEW.user_id,
        jsonb_build_object('action', 'hold', 'labels', v_labels));
    END IF;
  ELSIF TG_OP = 'UPDATE' AND OLD.text_moderation = 'held' AND (v_first OR v_bio) THEN
    IF NOT v_first AND private.meet_screen_field(NEW.first_name, NEW.country_code, 'first_name') = 'held' THEN
      RETURN NEW;
    END IF;
    IF NOT v_bio AND private.meet_screen_field(NEW.bio, NEW.country_code, 'bio') = 'held' THEN
      RETURN NEW;
    END IF;
    -- A child: hidden until a person has decided, however harmless the words are now.
    IF EXISTS (SELECT 1 FROM public.moderation_cases c
               WHERE c.subject_kind = 'meet_profile' AND c.subject_id = NEW.id::text
                 AND c.status = 'open' AND c.labels @> '[{"review": "text"}]'
                 AND private.meet_case_priority(c.subject_kind, c.labels) = 1) THEN
      RETURN NEW;
    END IF;
    NEW.text_moderation := 'clean';
    PERFORM private.meet_supersede_cases('meet_profile', NEW.id::text, true);
  END IF;
  RETURN NEW;
END $$;

-- Restated from 20261126120300: the words of an answer about a child are kept before they change.
CREATE OR REPLACE FUNCTION private.meet_prompts_screen()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_owner   uuid;
  v_country char(2);
  v_verdict jsonb;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.answer IS NOT DISTINCT FROM OLD.answer THEN
    NEW.moderation := OLD.moderation;
    RETURN NEW;
  END IF;
  SELECT mp.user_id, mp.country_code INTO v_owner, v_country
  FROM public.meet_profiles mp WHERE mp.id = NEW.profile_id;
  v_verdict := private.meet_screen_field_verdict(NEW.answer, v_country, 'prompt');
  NEW.moderation := v_verdict ->> 'state';
  IF TG_OP = 'UPDATE' THEN
    PERFORM private.meet_keep_case_words('meet_prompt', NEW.id::text,
      jsonb_build_object('prompt_key', OLD.prompt_key, 'text', OLD.answer));
    PERFORM private.meet_supersede_cases('meet_prompt', NEW.id::text, false);
  END IF;
  IF NEW.moderation = 'held' THEN
    -- The case that stayed open, about a child, hears of the new words too.
    UPDATE public.moderation_cases c SET labels = c.labels || (v_verdict -> 'labels')
    WHERE c.subject_kind = 'meet_prompt' AND c.subject_id = NEW.id::text AND c.status = 'open';
    IF NOT FOUND THEN
      PERFORM private.open_moderation_case('meet_prompt', NEW.id::text, v_owner,
        jsonb_build_object('action', 'hold', 'labels', v_verdict -> 'labels'));
    END IF;
  END IF;
  RETURN NEW;
END $$;

-- Restated from 20261126120200: an answer about a child leaves its words on the case.
CREATE OR REPLACE FUNCTION public.meet_remove_prompt(p_idempotency_key text, p_prompt_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_prompt public.meet_prompts%ROWTYPE;
BEGIN
  PERFORM private.meet_require_exit(v_uid);
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_remove_prompt',
    jsonb_build_object('prompt_id', p_prompt_id));
  IF v_claim IS NOT NULL THEN
    RETURN;
  END IF;
  DELETE FROM public.meet_prompts pr
  USING public.meet_profiles mp
  WHERE pr.id = p_prompt_id AND mp.id = pr.profile_id AND mp.user_id = v_uid
  RETURNING pr.* INTO v_prompt;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'no such prompt';
  END IF;
  PERFORM private.meet_keep_case_words('meet_prompt', v_prompt.id::text,
    jsonb_build_object('prompt_key', v_prompt.prompt_key, 'text', v_prompt.answer));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, NULL);
END $$;

-- What the queue shows for a case. Restated from 20261222130400 so that a profile and an answer
-- read as they did when their case was opened, where that was kept; the queue shows the profile as
-- it is now beside it (`context.profile_now`).
CREATE OR REPLACE FUNCTION private.meet_case_content(p_subject_kind text, p_subject_id text)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT CASE p_subject_kind
    WHEN 'meet_profile' THEN (
      SELECT jsonb_build_object('first_name', mp.first_name, 'bio', mp.bio,
                                'text_moderation', mp.text_moderation)
             || coalesce(private.meet_case_words(p_subject_kind, p_subject_id), '{}'::jsonb)
      FROM public.meet_profiles mp WHERE mp.id = private.try_uuid(p_subject_id))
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
  END;
$$;
