-- Ask Suskii's cards (20261202140000): the new actions are stored, a request to open is always
-- one of the caller's own, and the recent-requests tool reads only what the caller could read.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(14);
-- The concierge function settles a turn with the service role, for the person it verified from the
-- session (20261218120000). These stand in for it, as whoever the test is acting as.
CREATE FUNCTION pg_temp.record_turn(
  p_conversation_id uuid, p_idempotency_key text, p_user_body text, p_reply text, p_language text,
  p_state jsonb, p_draft jsonb, p_proposed_action text, p_safety_flags text[] DEFAULT '{}',
  p_model_id text DEFAULT NULL, p_prompt_version text DEFAULT NULL, p_tokens_in integer DEFAULT NULL,
  p_tokens_out integer DEFAULT NULL, p_tokens_thought integer DEFAULT NULL,
  p_latency_ms integer DEFAULT NULL, p_tool_calls jsonb DEFAULT NULL, p_location text DEFAULT NULL,
  p_action_target uuid DEFAULT NULL) RETURNS jsonb
LANGUAGE sql SECURITY DEFINER AS $fn$
  SELECT public.gateway_concierge_record_turn(auth.uid(), p_conversation_id, p_idempotency_key,
    p_user_body, p_reply, p_language, p_state, p_draft, p_proposed_action, p_safety_flags,
    p_model_id, p_prompt_version, p_tokens_in, p_tokens_out, p_tokens_thought, p_latency_ms,
    p_tool_calls, p_location, p_action_target);
$fn$;
CREATE FUNCTION pg_temp.release_turn(
  p_conversation_id uuid, p_idempotency_key text, p_model_id text DEFAULT NULL,
  p_location text DEFAULT NULL, p_tokens_in integer DEFAULT 0, p_tokens_out integer DEFAULT 0,
  p_tokens_thought integer DEFAULT 0) RETURNS void
LANGUAGE sql SECURITY DEFINER AS $fn$
  SELECT public.gateway_concierge_release_turn(auth.uid(), p_conversation_id, p_idempotency_key,
    p_model_id, p_location, p_tokens_in, p_tokens_out, p_tokens_thought);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('a5c00000-0000-4000-8000-000000000001', '2348000009401'),
  ('a5c00000-0000-4000-8000-000000000002', '2348000009402');
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id IN ('a5c00000-0000-4000-8000-000000000001', 'a5c00000-0000-4000-8000-000000000002');
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible)
VALUES ('concierge.text', NULL, true, 100, true)
ON CONFLICT (key, country_code) DO UPDATE SET enabled = true, rollout_pct = 100;

INSERT INTO public.requests (id, customer_id, country_code, category_id, description, pickup_label, currency)
VALUES
  ('a5c0aaaa-0000-4000-8000-000000000001', 'a5c00000-0000-4000-8000-000000000001', 'NG',
   (SELECT id FROM public.service_categories WHERE active ORDER BY sort_order LIMIT 1),
   'Pick up my laundry from Yaba', 'Yaba, Lagos', 'NGN'),
  ('a5c0aaaa-0000-4000-8000-000000000002', 'a5c00000-0000-4000-8000-000000000002', 'NG',
   (SELECT id FROM public.service_categories WHERE active ORDER BY sort_order LIMIT 1),
   'Somebody else''s errand', 'Ikeja, Lagos', 'NGN');

CREATE TEMP TABLE cv (name text PRIMARY KEY, id uuid);
GRANT ALL ON cv TO authenticated;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

SELECT pg_temp.act('a5c00000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
INSERT INTO cv SELECT 'c', id FROM public.concierge_start('key-as-start-00000000001');

-- The tool's read: the caller's own requests and nobody else's.
SELECT is((SELECT count(*)::int FROM public.concierge_recent_requests()), 1,
  'the recent requests are the caller''s own');
SELECT is((SELECT id FROM public.concierge_recent_requests()), 'a5c0aaaa-0000-4000-8000-000000000001'::uuid,
  'and only theirs');
SELECT is((SELECT status::text FROM public.concierge_recent_requests()), 'draft', 'with the status');

-- Opening one of their own requests stores the target.
SELECT is((pg_temp.record_turn((SELECT id FROM cv WHERE name = 'c'), 'key-as-turn-000000000001',
  'where is my laundry request', 'Here it is.', 'en', '{}'::jsonb, NULL, 'open_request', '{}',
  NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'a5c0aaaa-0000-4000-8000-000000000001') ->> 'action_target'),
  'a5c0aaaa-0000-4000-8000-000000000001', 'open_request keeps a request the caller owns');
SELECT is((SELECT action_target FROM public.ai_messages
           WHERE role = 'assistant' AND body = 'Here it is.'),
  'a5c0aaaa-0000-4000-8000-000000000001'::uuid, 'and the app reads it from its own history');
-- A retry of that message (its response was lost) replays the answer, target included.
SELECT is((public.concierge_begin_turn((SELECT id FROM cv WHERE name = 'c'), 'key-as-turn-000000000001')
           -> 'replay' ->> 'action_target'),
  'a5c0aaaa-0000-4000-8000-000000000001', 'a replayed open_request carries its target');

-- Somebody else's request (or none) becomes the list: the model chose that id, not the caller.
SELECT is((pg_temp.record_turn((SELECT id FROM cv WHERE name = 'c'), 'key-as-turn-000000000002',
  'open the other one', 'Opening it.', 'en', '{}'::jsonb, NULL, 'open_request', '{}',
  NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'a5c0aaaa-0000-4000-8000-000000000002') ->> 'proposed_action'),
  'open_requests', 'a request the caller does not own is never named; the list opens instead');
SELECT is((SELECT action_target FROM public.ai_messages WHERE role = 'assistant' AND body = 'Opening it.'),
  NULL, 'and no target is stored');
SELECT is((pg_temp.record_turn((SELECT id FROM cv WHERE name = 'c'), 'key-as-turn-000000000003',
  'open it', 'Opening.', 'en', '{}'::jsonb, NULL, 'open_request') ->> 'proposed_action'),
  'open_requests', 'no target at all is the list too');

-- A target on any other action is dropped.
SELECT is((pg_temp.record_turn((SELECT id FROM cv WHERE name = 'c'), 'key-as-turn-000000000004',
  'help', 'Support can help.', 'en', '{}'::jsonb, NULL, 'open_support', '{}',
  NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 'a5c0aaaa-0000-4000-8000-000000000001') -> 'action_target'),
  'null'::jsonb, 'only open_request carries a target');

-- The other new actions are stored as they are.
SELECT is((pg_temp.record_turn((SELECT id FROM cv WHERE name = 'c'), 'key-as-turn-000000000005',
  'settings', 'Settings.', 'en', '{}'::jsonb, NULL, 'open_settings') ->> 'proposed_action'),
  'open_settings', 'open_settings is stored');
SELECT is((pg_temp.record_turn((SELECT id FROM cv WHERE name = 'c'), 'key-as-turn-000000000006',
  'post it', 'Check it and post.', 'en', '{}'::jsonb, NULL, 'show_publish_card') ->> 'proposed_action'),
  'show_publish_card', 'show_publish_card is stored');
SELECT throws_ok($$SELECT pg_temp.record_turn((SELECT id FROM cv WHERE name = 'c'),
    'key-as-turn-000000000007', 'x', 'y', 'en', '{}'::jsonb, NULL, 'publish_request')$$,
  '23514', NULL, 'an action the column does not know is refused');
RESET ROLE;

SELECT is(has_function_privilege('anon', 'public.concierge_recent_requests()', 'EXECUTE'), false,
  'a signed out caller cannot list requests');

SELECT * FROM finish();
ROLLBACK;
