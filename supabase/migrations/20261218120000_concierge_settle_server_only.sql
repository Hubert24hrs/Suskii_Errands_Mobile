-- Ask Suskii: settling a turn becomes the server's job alone (ADR-0052, superseding the
-- "every database call is made as the customer" clause of ADR-0024 for these two calls).
--
-- A turn is reserved by concierge_begin_turn, answered by the model, and then settled: recorded
-- with the reply and the tokens the model reported, or released when it failed. Until now both
-- settling calls were open to any signed-in session, which made the token counts — and so the
-- allowance and the platform's AI budget — something a caller could state for themselves. They now
-- take the user explicitly and only the service role may call them; the concierge Edge Function
-- calls them with the identity it verified from the session (ctx.userClaims), never one from the
-- request body.
--
-- concierge_begin_turn stays a client-reachable call made as the customer: it can only spend the
-- caller's own allowance, and every limit it applies still holds once nobody but the server can
-- settle or release a reservation.
--
-- ai_settle also stops trusting any count it is given: each figure is clamped far above what one
-- turn can really use (six model calls, 600 output tokens each), and a row's running totals are
-- clamped too, so the new upper-bound CHECKs below can never fire from inside a settlement — a
-- CHECK that fired there would roll back a reply the model had already been paid for.
--
-- Deploy order: `db push` runs before `functions deploy`, so for the minute between them the
-- function already deployed answers a turn with ERR_INTERNAL and the app offers the form. On the
-- sandbox the owner applies this migration and deploys `concierge` back to back.

-- ---------------------------------------------------------------------------------------------
-- 1. Settlement clamps
-- ---------------------------------------------------------------------------------------------
ALTER TABLE public.ai_usage
  ADD CONSTRAINT ai_usage_tokens_in_ceiling CHECK (tokens_in <= 100000000) NOT VALID,
  ADD CONSTRAINT ai_usage_tokens_out_ceiling CHECK (tokens_out <= 100000000) NOT VALID,
  ADD CONSTRAINT ai_usage_tokens_thought_ceiling CHECK (tokens_thought <= 100000000) NOT VALID;

CREATE OR REPLACE FUNCTION private.ai_settle(p_user uuid, p_key text, p_model text, p_location text,
                                             p_in integer, p_out integer, p_thought integer,
                                             p_failed boolean)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  -- Per settlement: well above one real turn, far below anything that could empty the budget in
  -- a single call. Row totals are held under the table's CHECKs by the least() calls below.
  v_in      integer := least(greatest(coalesce(p_in, 0), 0), 1000000);
  v_out     integer := least(greatest(coalesce(p_out, 0), 0), 100000);
  v_thought integer := least(greatest(coalesce(p_thought, 0), 0), 100000);
  v_row     public.ai_usage%ROWTYPE;
  v_ran     boolean := v_in + v_out + v_thought > 0;
  v_status  text;
BEGIN
  SELECT * INTO v_row FROM public.ai_usage u
  WHERE u.user_id = p_user AND u.idempotency_key = p_key FOR UPDATE;
  IF NOT FOUND OR v_row.status NOT IN ('reserved', 'abandoned') THEN
    RETURN;
  END IF;
  v_status := CASE
    WHEN v_ran AND NOT p_failed THEN 'completed'
    WHEN v_ran OR v_row.tokens_in + v_row.tokens_out + v_row.tokens_thought > 0 THEN 'failed'
    ELSE 'released' END;
  UPDATE public.ai_usage u
  SET status = v_status,
      model_id = CASE WHEN v_ran THEN left(p_model, 80) ELSE u.model_id END,
      location = CASE WHEN v_ran AND p_location ~ '^[a-z0-9-]{2,40}$' THEN p_location ELSE u.location END,
      tokens_in = least(u.tokens_in::bigint + v_in, 100000000)::integer,
      tokens_out = least(u.tokens_out::bigint + v_out, 100000000)::integer,
      tokens_thought = least(u.tokens_thought::bigint + v_thought, 100000000)::integer,
      cost_micros = u.cost_micros + CASE WHEN v_ran THEN private.ai_cost_micros(
                      p_model, p_location, v_in, v_out + v_thought) ELSE 0 END,
      settled_at = now()
  WHERE u.id = v_row.id;
  IF v_status = 'released' AND v_row.funded_by = 'credit' THEN
    UPDATE public.ai_usage_accounts a SET bonus_credits = a.bonus_credits + 1 WHERE a.user_id = p_user;
  END IF;
END $$;

-- ---------------------------------------------------------------------------------------------
-- 2. The two settling calls, server-only
-- ---------------------------------------------------------------------------------------------
DROP FUNCTION public.concierge_record_turn(uuid, text, text, text, text, jsonb, jsonb, text, text[],
                                           text, text, integer, integer, integer, integer, jsonb, text,
                                           uuid);
DROP FUNCTION public.concierge_release_turn(uuid, text, text, text, integer, integer, integer);

-- 20261202140000's concierge_record_turn, with the person passed in by the service role rather
-- than read from a session. The idempotency operation keeps its old name, so a retry that spans
-- the deploy still replays the answer recorded before it.
CREATE FUNCTION public.gateway_concierge_record_turn(
  p_user_id uuid,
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
  v_uid    uuid := p_user_id;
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
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'ERR_UNAUTHENTICATED' USING ERRCODE = '28000';
  END IF;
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

  -- A request to open is one of the person's own, or the list instead.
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

-- 20261103120200's concierge_release_turn, likewise: called by the function when a turn fails
-- after begin_turn reserved it. Tokens reported means the model ran and the message counts; none
-- means it did not.
CREATE FUNCTION public.gateway_concierge_release_turn(
  p_user_id uuid,
  p_conversation_id uuid,
  p_idempotency_key text,
  p_model_id text DEFAULT NULL,
  p_location text DEFAULT NULL,
  p_tokens_in integer DEFAULT 0,
  p_tokens_out integer DEFAULT 0,
  p_tokens_thought integer DEFAULT 0)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'ERR_UNAUTHENTICATED' USING ERRCODE = '28000';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.ai_conversations c
                 WHERE c.id = p_conversation_id AND c.user_id = p_user_id) THEN
    RAISE EXCEPTION 'ERR_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  PERFORM private.ai_settle(p_user_id, p_idempotency_key, p_model_id, p_location,
                            p_tokens_in, p_tokens_out, p_tokens_thought, true);
END $$;

REVOKE ALL ON FUNCTION
  public.gateway_concierge_record_turn(uuid, uuid, text, text, text, text, jsonb, jsonb, text,
                                       text[], text, text, integer, integer, integer, integer,
                                       jsonb, text, uuid),
  public.gateway_concierge_release_turn(uuid, uuid, text, text, text, integer, integer, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.gateway_concierge_record_turn(uuid, uuid, text, text, text, text, jsonb, jsonb, text,
                                       text[], text, text, integer, integer, integer, integer,
                                       jsonb, text, uuid),
  public.gateway_concierge_release_turn(uuid, uuid, text, text, text, integer, integer, integer)
  TO service_role;
