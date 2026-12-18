-- Security pass 2026-12-18, Ask Suskii (findings AI.3, AI.8, AI.9, AI.10 and RL.11). Stacked on
-- 20261218120000_concierge_settle_server_only (ADR-0052), whose functions this does not touch.
--
-- * The allowance counts the last 24 hours and the last 30 days, in absolute time. It counted the
--   person's own calendar day and month before, and those were read from `profiles.timezone`,
--   which the person sets. "Comes back at" is now when a counted message leaves its window.
-- * A new account gets a smaller daily allowance while it is new. Remote config, global row,
--   `ai.quota.new_account` = {"daily": 5, "hours": 24}: whole numbers, a daily allowance of 0 to
--   10000 and an age of 0 to 720 hours (0 switches the rule off). It can only lower the tier's
--   daily allowance, never raise it, and a daily limit that staff set for the person wins. The
--   reply is the ordinary daily limit, so every app already says it plainly.
-- * Ask Suskii is for accounts: an anonymous session cannot open a conversation or begin a turn.
--   `concierge_start` and `concierge_begin_turn` are restated whole for that line.
-- * A request's landmark notes go through the moderation rules when it is published, as its
--   description does (the notes are free text, and Ask Suskii can write them from a chat).

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('ai.quota.new_account', NULL, '{"daily": 5, "hours": 24}', false)
ON CONFLICT DO NOTHING;

-- private.ai_quota, restated whole from 20261126120550_ai_quota_reset_times with the windows above
-- and the new-account allowance. The result has the same keys as before.
CREATE OR REPLACE FUNCTION private.ai_quota(p_user uuid, p_for_update boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_acct        public.ai_usage_accounts%ROWTYPE;
  v_day_start   timestamptz := now() - interval '24 hours';
  v_month_start timestamptz := now() - interval '30 days';
  v_tiers       jsonb := private.remote_config_json('ai.quota.tiers');
  v_rule        jsonb := private.remote_config_json('ai.quota.new_account');
  v_new_daily   integer;
  v_new_hours   integer;
  v_new_until   timestamptz;
  v_daily       integer;
  v_tier_daily  integer;
  v_monthly     integer;
  v_used_day    integer;
  v_used_month  integer;
  v_day_reset   timestamptz;
  v_month_reset timestamptz;
BEGIN
  IF p_for_update THEN
    INSERT INTO public.ai_usage_accounts (user_id) VALUES (p_user) ON CONFLICT DO NOTHING;
    SELECT * INTO v_acct FROM public.ai_usage_accounts a WHERE a.user_id = p_user FOR UPDATE;
  ELSE
    SELECT * INTO v_acct FROM public.ai_usage_accounts a WHERE a.user_id = p_user;
  END IF;

  v_daily := coalesce((v_tiers -> coalesce(v_acct.tier, 'free') ->> 'daily')::integer,
                      (v_tiers -> 'free' ->> 'daily')::integer, 10);
  v_monthly := coalesce((v_tiers -> coalesce(v_acct.tier, 'free') ->> 'monthly')::integer,
                        (v_tiers -> 'free' ->> 'monthly')::integer, 150);
  IF v_acct.override_expires_at IS NULL OR v_acct.override_expires_at > now() THEN
    v_daily := coalesce(v_acct.daily_limit_override, v_daily);
    v_monthly := coalesce(v_acct.monthly_limit_override, v_monthly);
  END IF;
  v_tier_daily := v_daily;

  -- The new-account allowance, unless staff set this person's daily limit and it still holds. The
  -- age is the profile's, which the sign-up trigger writes and no client can change. A setting
  -- that is not a whole number in range is ignored for the default, so a typo cannot stop every
  -- turn on the platform.
  IF v_acct.daily_limit_override IS NULL
     OR (v_acct.override_expires_at IS NOT NULL AND v_acct.override_expires_at <= now()) THEN
    v_new_daily := CASE WHEN jsonb_typeof(v_rule -> 'daily') = 'number' AND (v_rule ->> 'daily') ~ '^[0-9]{1,5}$'
                        THEN least((v_rule ->> 'daily')::integer, 10000) ELSE 5 END;
    v_new_hours := CASE WHEN jsonb_typeof(v_rule -> 'hours') = 'number' AND (v_rule ->> 'hours') ~ '^[0-9]{1,3}$'
                        THEN least((v_rule ->> 'hours')::integer, 720) ELSE 24 END;
    SELECT p.created_at + make_interval(hours => v_new_hours) INTO v_new_until
    FROM public.profiles p WHERE p.user_id = p_user;
    IF v_new_until > now() AND v_new_daily < v_daily THEN
      v_daily := v_new_daily;
    ELSE
      v_new_until := NULL;
    END IF;
  END IF;

  SELECT count(*) FILTER (WHERE u.created_at > v_day_start), count(*)
  INTO v_used_day, v_used_month
  FROM public.ai_usage u
  WHERE u.user_id = p_user AND u.created_at > v_month_start
    AND u.funded_by = 'allowance' AND u.status <> 'released';

  -- When a message comes back: the counted message whose leaving brings the count under the limit
  -- leaves its window. With nothing counted, a full window from now.
  SELECT u.created_at + interval '24 hours' INTO v_day_reset
  FROM public.ai_usage u
  WHERE u.user_id = p_user AND u.created_at > v_day_start
    AND u.funded_by = 'allowance' AND u.status <> 'released'
  ORDER BY u.created_at, u.id
  OFFSET greatest(v_used_day - v_daily, 0) LIMIT 1;
  v_day_reset := coalesce(v_day_reset, now() + interval '24 hours');
  -- Or sooner, when the account stops being new and the ordinary allowance has room.
  IF v_new_until IS NOT NULL AND v_used_day < v_tier_daily THEN
    v_day_reset := least(v_day_reset, v_new_until);
  END IF;

  SELECT u.created_at + interval '30 days' INTO v_month_reset
  FROM public.ai_usage u
  WHERE u.user_id = p_user AND u.created_at > v_month_start
    AND u.funded_by = 'allowance' AND u.status <> 'released'
  ORDER BY u.created_at, u.id
  OFFSET greatest(v_used_month - v_monthly, 0) LIMIT 1;
  v_month_reset := coalesce(v_month_reset, now() + interval '30 days');

  RETURN jsonb_build_object(
    'tier', coalesce(v_acct.tier, 'free'),
    'daily_limit', v_daily,
    'monthly_limit', v_monthly,
    'used_today', v_used_day,
    'used_this_month', v_used_month,
    'remaining_today', greatest(least(v_daily - v_used_day, v_monthly - v_used_month), 0),
    'remaining_this_month', greatest(v_monthly - v_used_month, 0),
    'credits', coalesce(v_acct.bonus_credits, 0),
    'suspended_until', CASE WHEN v_acct.suspended_until > now() THEN v_acct.suspended_until END,
    'day_resets_at', v_day_reset,
    'month_resets_at', v_month_reset);
END $$;

-- concierge_start, restated from 20261026190000_concierge (its only definition) with the
-- anonymous-session check.
CREATE OR REPLACE FUNCTION public.concierge_start(p_idempotency_key text)
RETURNS TABLE (id uuid, created_at timestamptz, language text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_country char(2);
  v_id      uuid;
BEGIN
  -- An anonymous session is not an account: Ask Suskii's allowance is per person, so it is for
  -- people who have signed up (anonymous sign-ins are off; this holds if one is ever switched on).
  IF auth.jwt() -> 'is_anonymous' = 'true'::jsonb THEN
    RAISE EXCEPTION 'ERR_UNAUTHENTICATED' USING ERRCODE = '28000';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'concierge_start', '{}'::jsonb);
  IF v_claim IS NOT NULL THEN
    RETURN QUERY SELECT c.id, c.created_at, c.language FROM public.ai_conversations c
      WHERE c.id = (v_claim ->> 'conversation_id')::uuid AND c.user_id = v_uid;
    RETURN;
  END IF;

  v_country := private.require_profile_country(v_uid);
  IF NOT private.concierge_enabled(v_uid, v_country) THEN
    RAISE EXCEPTION 'ERR_FEATURE_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.ai_conversations (user_id, country_code, language)
  VALUES (v_uid, v_country,
          (SELECT CASE WHEN p.language IN ('en', 'pcm') THEN p.language END
           FROM public.profiles p WHERE p.user_id = v_uid))
  RETURNING ai_conversations.id INTO v_id;

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('conversation_id', v_id));
  RETURN QUERY SELECT c.id, c.created_at, c.language FROM public.ai_conversations c WHERE c.id = v_id;
END $$;

-- concierge_begin_turn, restated from 20261215130000_remove_direct_payment (its latest definition)
-- with the anonymous-session check.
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
  -- An anonymous session is not an account: Ask Suskii's allowance is per person, so it is for
  -- people who have signed up (anonymous sign-ins are off; this holds if one is ever switched on).
  IF auth.jwt() -> 'is_anonymous' = 'true'::jsonb THEN
    RAISE EXCEPTION 'ERR_UNAUTHENTICATED' USING ERRCODE = '28000';
  END IF;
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

-- private.requests_moderate, restated from 20260921120200_moderation (its only definition). The
-- description and the custom service name are judged as before, and `block` still refuses the
-- request. The landmark notes are now judged by the same rules, and any match there holds the
-- request for a person (it publishes, per OD-21, flagged and with a case open) rather than
-- refusing it: a restricted word inside the name of a place, "Ivory Coast embassy", is not an
-- item, and `block` is kept for words that cannot mean anything else. The two notes are joined as
-- separate sentences, so a rule cannot match across them. One case per request, whichever field
-- held it; a label from a note says so (`"field": "landmark_note"`).
CREATE OR REPLACE FUNCTION private.requests_moderate()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_verdict jsonb;
  v_place   jsonb;
  v_labels  jsonb;
  v_action  public.moderation_action;
BEGIN
  v_verdict := private.moderate_text(
    coalesce(NEW.description, '') || ' ' || coalesce(NEW.custom_category_label, ''),
    NEW.country_code);
  v_action := (v_verdict ->> 'action')::public.moderation_action;

  IF v_action = 'block' THEN
    -- The one deterministic refusal: we do not carry this, and the person is told which rule, so
    -- the screen can name it rather than saying "something went wrong".
    RAISE EXCEPTION 'ERR_CONTENT_NOT_ALLOWED' USING ERRCODE = 'P0001',
      DETAIL = coalesce(v_verdict -> 'labels' -> 0 ->> 'rule_key', 'restricted');
  END IF;

  v_place := private.moderate_text(
    coalesce(NEW.pickup_landmark_note, '') || '. ' || coalesce(NEW.destination_landmark_note, ''),
    NEW.country_code);
  v_labels := coalesce(v_verdict -> 'labels', '[]'::jsonb)
    || coalesce((SELECT jsonb_agg(l || jsonb_build_object('field', 'landmark_note') ORDER BY o)
                 FROM jsonb_array_elements(v_place -> 'labels') WITH ORDINALITY AS t(l, o)),
                '[]'::jsonb);
  IF (v_place ->> 'action') <> 'allow' THEN
    v_action := 'hold';
  END IF;

  IF v_action = 'hold' THEN
    -- OD-21 fail-open: it publishes, and a person looks at it afterwards.
    NEW.moderation_flags := ARRAY(
      SELECT f.rule_key FROM (
        SELECT l ->> 'rule_key' AS rule_key, min(o) AS first_seen
        FROM jsonb_array_elements(v_labels) WITH ORDINALITY AS t(l, o)
        GROUP BY 1) f
      ORDER BY f.first_seen);
    PERFORM private.open_moderation_case('request', NEW.id::text, NEW.customer_id,
      jsonb_build_object('action', 'hold', 'labels', v_labels));
  ELSE
    NEW.moderation_status := 'approved';
  END IF;
  RETURN NEW;
END $$;
