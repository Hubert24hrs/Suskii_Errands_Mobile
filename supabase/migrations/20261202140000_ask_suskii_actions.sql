-- Ask Suskii takes the customer somewhere (owner brief 2026-12-01). Until now a reply could only
-- hand the customer to the form or show the SOS card. A reply may now also propose:
--
--   show_publish_card  the errand is complete: the app shows it with a map pin and a Post button,
--                      and the customer's own tap creates and publishes it (the model never does:
--                      `publish_request` stays on the AI deny list)
--   open_requests      the customer's requests list
--   open_request       one of the customer's requests, named in `action_target`
--   open_support       help and support
--   open_settings      settings
--
-- Every one of them is a card the customer taps. `show_publish_card` was already allowed by the
-- column; the four `open_*` values are new, and so is `action_target`, which only `open_request`
-- carries and only for a request the caller owns: anything else is dropped to `open_requests`
-- here, whatever the function sent, because the model chose that id.
--
-- Additive for the app in the store: an app that does not know a value shows no card, and the
-- function sends the new values only to an app that says it can show them (`client_actions`).

ALTER TABLE public.ai_messages DROP CONSTRAINT ai_messages_proposed_action_check;
ALTER TABLE public.ai_messages ADD CONSTRAINT ai_messages_proposed_action_check
  CHECK (proposed_action IN ('none', 'show_publish_card', 'show_offer_comparison', 'show_sos_card',
                             'handoff_to_form', 'open_requests', 'open_request', 'open_support',
                             'open_settings'));
ALTER TABLE public.ai_messages ADD COLUMN action_target uuid;
ALTER TABLE public.ai_messages ADD CONSTRAINT ai_messages_action_target_check
  CHECK (action_target IS NULL OR proposed_action = 'open_request');
GRANT SELECT (action_target) ON public.ai_messages TO authenticated;

-- The customer's latest requests, for "where is my request" (the concierge tool
-- `find_my_requests`). SECURITY INVOKER: it reads through the caller's own RLS, so it can never
-- show the model a request the caller could not open in the app.
CREATE FUNCTION public.concierge_recent_requests()
RETURNS TABLE (id uuid, status public.job_status, category_key text, is_custom_category boolean,
               custom_category_label text, description text, created_at timestamptz)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT r.id, r.status, sc.key, r.is_custom_category, r.custom_category_label,
         left(r.description, 120), r.created_at
  FROM public.requests r
  JOIN public.service_categories sc ON sc.id = r.category_id
  WHERE r.customer_id = (SELECT auth.uid())
  ORDER BY r.created_at DESC
  LIMIT 5
$$;
REVOKE ALL ON FUNCTION public.concierge_recent_requests() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.concierge_recent_requests() TO authenticated;

-- Restated with `p_action_target` (and the action stored with it). Everything else is
-- 20261103120200's function unchanged. The new argument defaults to NULL, so the function already
-- deployed keeps working against this migration until the new one replaces it.
DROP FUNCTION public.concierge_record_turn(uuid, text, text, text, text, jsonb, jsonb, text, text[],
                                           text, text, integer, integer, integer, integer, jsonb, text);
CREATE FUNCTION public.concierge_record_turn(
  p_conversation_id uuid,
  p_idempotency_key text,
  p_user_body text,
  p_reply text,
  p_language text,
  p_state jsonb,
  p_draft jsonb,
  p_proposed_action text,
  p_safety_flags text[] DEFAULT '{}',
  p_model_id text DEFAULT NULL,
  p_prompt_version text DEFAULT NULL,
  p_tokens_in integer DEFAULT NULL,
  p_tokens_out integer DEFAULT NULL,
  p_tokens_thought integer DEFAULT NULL,
  p_latency_ms integer DEFAULT NULL,
  p_tool_calls jsonb DEFAULT NULL,
  p_location text DEFAULT NULL,
  p_action_target uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_conv   public.ai_conversations%ROWTYPE;
  -- What a slot may be. Anything else in the state or the draft is dropped, money above all:
  -- the validator in the function refuses it too, and this is the half nothing can route around.
  v_slots  constant text[] := ARRAY['category_key', 'category_id', 'is_custom_category',
    'custom_category_label', 'description', 'pickup_label', 'pickup_landmark_note',
    'destination_label', 'destination_landmark_note', 'urgency', 'scheduled_at', 'missing_slots'];
  v_state  jsonb;
  v_draft  jsonb;
  v_action text := p_proposed_action;
  v_target uuid;
  v_reply  public.ai_messages%ROWTYPE;
  v_out    jsonb;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'concierge_record_turn',
    jsonb_build_object('conversation_id', p_conversation_id, 'user_body', p_user_body));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_conv FROM public.ai_conversations c
  WHERE c.id = p_conversation_id AND c.user_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF p_user_body IS NULL OR length(p_user_body) NOT BETWEEN 1 AND 2000
     OR p_reply IS NULL OR length(p_reply) NOT BETWEEN 1 AND 2000
     OR (p_language IS NOT NULL AND p_language NOT IN ('en', 'pcm'))
     OR p_proposed_action IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  -- New (20261202140000): a request to open is one of the caller's own, or the list instead.
  IF v_action = 'open_request' THEN
    SELECT r.id INTO v_target FROM public.requests r
    WHERE r.id = p_action_target AND r.customer_id = v_uid;
    IF v_target IS NULL THEN
      v_action := 'open_requests';
    END IF;
  END IF;

  SELECT coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) INTO v_state
  FROM jsonb_each(CASE WHEN jsonb_typeof(p_state) = 'object' THEN p_state ELSE '{}'::jsonb END) e
  WHERE e.key = ANY (v_slots);
  IF jsonb_typeof(p_draft) = 'object' THEN
    SELECT coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) INTO v_draft
    FROM jsonb_each(p_draft) e WHERE e.key = ANY (v_slots);
  END IF;

  INSERT INTO public.ai_messages (conversation_id, user_id, role, body, language)
  VALUES (v_conv.id, v_uid, 'user', p_user_body, p_language);
  INSERT INTO public.ai_messages (conversation_id, user_id, role, body, structured_draft,
                                  proposed_action, action_target, safety_flags, language, model_id,
                                  prompt_version, tokens_in, tokens_out, tokens_thought, latency_ms,
                                  tool_calls, idempotency_key)
  VALUES (v_conv.id, v_uid, 'assistant', p_reply, v_draft, v_action, v_target,
          coalesce(p_safety_flags, '{}'), p_language, p_model_id, p_prompt_version,
          p_tokens_in, p_tokens_out, p_tokens_thought, p_latency_ms, p_tool_calls, p_idempotency_key)
  RETURNING * INTO v_reply;

  UPDATE public.ai_conversations c
  SET state = v_state, turn_count = c.turn_count + 1, last_turn_at = now(),
      language = coalesce(p_language, c.language)
  WHERE c.id = v_conv.id;

  PERFORM private.ai_settle(v_uid, p_idempotency_key, p_model_id, p_location,
                            p_tokens_in, p_tokens_out, p_tokens_thought, false);

  v_out := jsonb_build_object('id', v_reply.id::text, 'conversation_id', v_reply.conversation_id,
    'body', v_reply.body, 'structured_draft', v_reply.structured_draft,
    'proposed_action', v_reply.proposed_action, 'action_target', v_reply.action_target,
    'language', v_reply.language, 'created_at', v_reply.created_at);
  -- "Look again" for the app's message stream; the payload names nothing a stranger could use.
  PERFORM private.broadcast('user:' || v_uid::text, 'concierge.turn',
    jsonb_build_object('conversation_id', v_conv.id));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_out);
  RETURN v_out;
END $$;

REVOKE ALL ON FUNCTION
  public.concierge_record_turn(uuid, text, text, text, text, jsonb, jsonb, text, text[], text, text,
                               integer, integer, integer, integer, jsonb, text, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.concierge_record_turn(uuid, text, text, text, text, jsonb, jsonb, text, text[], text, text,
                               integer, integer, integer, integer, jsonb, text, uuid)
  TO authenticated;

-- Restated so a replayed turn (the same idempotency key after a lost response) answers with the
-- `action_target` it was recorded with, as the first answer did; before, a replayed `open_request`
-- came back with no target and the app could only offer the list. Only the replay object changes:
-- everything else is 20261103120200's function. CREATE OR REPLACE with the same signature and
-- return type keeps its grants. An app that does not read the key ignores it.
CREATE OR REPLACE FUNCTION public.concierge_begin_turn(p_conversation_id uuid, p_idempotency_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_conv      public.ai_conversations%ROWTYPE;
  v_profile   public.profiles%ROWTYPE;
  v_replay    jsonb;
  v_enabled   boolean;
  v_quota     jsonb;
  v_budget    jsonb;
  v_limits    jsonb;
  v_existing  public.ai_usage%ROWTYPE;
  v_minute    integer;
  v_last      timestamptz;
  v_per_min   integer;
  v_max_turns integer;
  v_limited   text;
  v_reset_at  timestamptz;
  v_funded    text;
  v_reserved  boolean := false;
BEGIN
  IF p_idempotency_key IS NULL OR length(p_idempotency_key) NOT BETWEEN 16 AND 128 THEN
    RAISE EXCEPTION 'ERR_IDEMPOTENCY_KEY_INVALID' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_conv FROM public.ai_conversations c
  WHERE c.id = p_conversation_id AND c.user_id = v_uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_profile FROM public.profiles p WHERE p.user_id = v_uid;

  SELECT jsonb_build_object('body', m.body, 'structured_draft', m.structured_draft,
                            'proposed_action', m.proposed_action, 'language', m.language,
                            'created_at', m.created_at, 'id', m.id::text,
                            'action_target', m.action_target)
  INTO v_replay
  FROM public.ai_messages m
  WHERE m.user_id = v_uid AND m.role = 'assistant' AND m.idempotency_key = p_idempotency_key;

  v_enabled := private.concierge_enabled(v_uid, v_conv.country_code);
  v_limits := private.ai_limits();

  IF v_replay IS NULL AND v_enabled THEN
    -- The lock that makes the limit hold: everything from here to the reservation runs one turn
    -- at a time per person, so a second message waits for the first and then counts it.
    v_quota := private.ai_quota(v_uid, true);
    v_budget := private.ai_budget_state();

    SELECT * INTO v_existing FROM public.ai_usage u
    WHERE u.user_id = v_uid AND u.idempotency_key = p_idempotency_key;

    v_per_min := coalesce(private.remote_config_int('concierge.messages_per_minute'), 20);
    v_max_turns := coalesce(private.remote_config_int('concierge.turns_per_conversation'), 30);
    SELECT count(*) FILTER (WHERE u.created_at > now() - interval '1 minute'), max(u.created_at)
    INTO v_minute, v_last
    FROM public.ai_usage u
    WHERE u.user_id = v_uid AND u.status <> 'released' AND u.created_at > now() - interval '1 minute'
      AND u.idempotency_key <> p_idempotency_key;

    IF v_existing.id IS NOT NULL AND v_existing.status = 'reserved'
       AND v_existing.created_at > now() - interval '2 minutes' THEN
      -- The same message is already being answered: a double tap, or a retry racing the first.
      v_limited := 'in_progress';
    ELSIF (v_quota ->> 'suspended_until') IS NOT NULL THEN
      v_limited := 'suspended';
      v_reset_at := (v_quota ->> 'suspended_until')::timestamptz;
    ELSIF (v_budget ->> 'month_exceeded')::boolean THEN
      v_limited := 'budget';
      v_reset_at := (v_budget ->> 'month_resets_at')::timestamptz;
    ELSIF (v_budget ->> 'day_exceeded')::boolean THEN
      v_limited := 'budget';
      v_reset_at := (v_budget ->> 'day_resets_at')::timestamptz;
    ELSIF v_conv.turn_count >= v_max_turns THEN
      v_limited := 'turns';
    -- Only when a cooldown is set: a turn that waited on the lock started before the one it waited
    -- for was stamped, so with no cooldown the comparison below would still refuse it.
    ELSIF (v_limits ->> 'cooldown_seconds')::integer > 0 AND v_last IS NOT NULL
          AND v_last > now() - make_interval(secs => (v_limits ->> 'cooldown_seconds')::integer) THEN
      v_limited := 'cooldown';
      v_reset_at := v_last + make_interval(secs => (v_limits ->> 'cooldown_seconds')::integer);
    ELSIF v_minute >= v_per_min THEN
      v_limited := 'minute';
      v_reset_at := now() + interval '1 minute';
    ELSIF v_existing.id IS NOT NULL AND v_existing.status <> 'released' THEN
      -- A retry of a message already counted (it failed, or the function died): same row, same
      -- funding, not counted twice.
      v_funded := v_existing.funded_by;
    ELSIF (v_quota ->> 'remaining_today')::integer > 0 THEN
      v_funded := 'allowance';
    ELSIF (v_quota ->> 'credits')::integer > 0 THEN
      v_funded := 'credit';
    ELSIF (v_quota ->> 'remaining_this_month')::integer <= 0 THEN
      v_limited := 'month';
      v_reset_at := (v_quota ->> 'month_resets_at')::timestamptz;
    ELSE
      v_limited := 'day';
      v_reset_at := (v_quota ->> 'day_resets_at')::timestamptz;
    END IF;

    IF v_limited IS NULL THEN
      IF v_existing.id IS NOT NULL THEN
        UPDATE public.ai_usage u
        SET status = 'reserved', funded_by = v_funded, created_at = now(), settled_at = NULL
        WHERE u.id = v_existing.id;
      ELSE
        INSERT INTO public.ai_usage (user_id, conversation_id, feature, country_code,
                                     idempotency_key, funded_by)
        VALUES (v_uid, v_conv.id, v_conv.feature, v_conv.country_code, p_idempotency_key, v_funded);
      END IF;
      -- A credit is spent when it newly pays for a message, and only then.
      IF v_funded = 'credit' AND (v_existing.id IS NULL OR v_existing.status = 'released') THEN
        UPDATE public.ai_usage_accounts a SET bonus_credits = a.bonus_credits - 1
        WHERE a.user_id = v_uid AND a.bonus_credits > 0;
      END IF;
      v_reserved := true;
      v_quota := private.ai_quota(v_uid, false);
    END IF;
  ELSIF v_replay IS NULL THEN
    v_quota := private.ai_quota(v_uid, false);
  END IF;

  RETURN jsonb_build_object(
    'conversation_id', v_conv.id,
    'enabled', v_enabled,
    'limited', v_limited,
    'reset_at', v_reset_at,
    'reserved', v_reserved,
    'usage', CASE WHEN v_quota IS NULL THEN NULL ELSE v_quota - 'tier' END,
    'limits', v_limits - 'cooldown_seconds',
    'replay', v_replay,
    'country_code', v_conv.country_code,
    'language', coalesce(v_conv.language,
                         CASE WHEN v_profile.language IN ('en', 'pcm') THEN v_profile.language END, 'en'),
    'currency', (SELECT jsonb_build_object('code', cu.code, 'exponent', cu.exponent)
                 FROM public.countries co JOIN public.currencies cu ON cu.code = co.currency_code
                 WHERE co.code = v_conv.country_code),
    'state', v_conv.state,
    'turn_count', v_conv.turn_count,
    -- ADR-0006: model ids are configuration. No row, no model: the function hands off to the form.
    'routes', coalesce(private.remote_config_json('ai.routes.concierge.text', v_conv.country_code),
                       '[]'::jsonb),
    'history', coalesce((
      SELECT jsonb_agg(jsonb_build_object('role', h.role, 'body', h.body) ORDER BY h.id)
      FROM (SELECT m.id, m.role, m.body FROM public.ai_messages m
            WHERE m.conversation_id = v_conv.id ORDER BY m.id DESC LIMIT 8) h), '[]'::jsonb),
    'categories', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', sc.id, 'key', sc.key,
                                          'allows_custom', sc.allows_custom) ORDER BY sc.sort_order, sc.key)
      FROM public.service_categories sc WHERE sc.active), '[]'::jsonb));
END $$;

REVOKE ALL ON FUNCTION public.concierge_begin_turn(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.concierge_begin_turn(uuid, text) TO authenticated;
