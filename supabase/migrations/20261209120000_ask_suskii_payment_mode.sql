-- Ask Suskii must know how this country pays (owner's phone test, 2026-12-09). Asked "what fees do I
-- pay", v3 answered from the direct-payment facts ("no extra fees, pay the provider in cash") in a
-- country that pays in the app with a 5% service charge: the knowledge base holds both modes and
-- nothing told the model which one is live. concierge_begin_turn now sends the country's
-- payment_mode (private.country_payment_mode: 'in_app' or 'direct'), and the v3 prompt names the
-- facts that apply. The function is otherwise the 20261202140000 definition, unchanged.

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
    'payment_mode', private.country_payment_mode(v_conv.country_code),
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
