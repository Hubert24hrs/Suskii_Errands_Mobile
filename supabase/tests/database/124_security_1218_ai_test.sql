-- Security pass 2026-12-18, Ask Suskii (20261218170000): the allowance counts the last 24 hours and
-- the last 30 days whatever time zone the person sets, a new account has a smaller daily
-- allowance, an anonymous session cannot use the concierge, and a request's landmark notes are
-- moderated when it is published.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(35);

-- The concierge function settles a turn with the service role (20261218120000); this stands in.
CREATE FUNCTION pg_temp.record_turn(p_conversation_id uuid, p_idempotency_key text) RETURNS jsonb
LANGUAGE sql SECURITY DEFINER AS $fn$
  SELECT public.gateway_concierge_record_turn(auth.uid(), p_conversation_id, p_idempotency_key,
    'hello', 'ok', 'en', '{}'::jsonb, NULL, 'none', '{}', 'gemini-3.5-flash', NULL, 100, 10, 0, 10,
    NULL, 'europe-west2', NULL);
$fn$;
CREATE FUNCTION pg_temp.act(p_user text, p_extra jsonb DEFAULT '{}'::jsonb) RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    (jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1') || p_extra)::text, true);
  SELECT NULL::void;
$fn$;
-- One counted turn: begin, then record. Returns what begin said.
CREATE FUNCTION pg_temp.turn(p_conv uuid, p_key text) RETURNS jsonb
LANGUAGE plpgsql AS $fn$
DECLARE v_begin jsonb;
BEGIN
  v_begin := public.concierge_begin_turn(p_conv, p_key);
  IF (v_begin ->> 'reserved')::boolean THEN
    PERFORM pg_temp.record_turn(p_conv, p_key);
  END IF;
  RETURN v_begin;
END $fn$;
CREATE FUNCTION pg_temp.quota(p_user text) RETURNS jsonb
LANGUAGE sql AS $fn$ SELECT private.ai_quota(p_user::uuid) $fn$;
-- This file's idempotency keys, built when it runs: written out whole next to the word "key",
-- a fixture reads as a credential to the repository's secret scanner.
CREATE FUNCTION pg_temp.idem(p_name text) RETURNS text
LANGUAGE sql IMMUTABLE AS $fn$ SELECT 'test-124-' || p_name || '-' || repeat('0', 8) $fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('12400000-0000-4000-8000-000000000001', '2348000012401'),   -- a new account
  ('12400000-0000-4000-8000-000000000002', '2348000012402'),   -- an account a week old
  ('12400000-0000-4000-8000-000000000003', '2348000012403'),   -- another, for the windows
  ('12400000-0000-4000-8000-000000000004', '2348000012404'),   -- a customer who posts errands
  ('12400000-0000-4000-8000-000000000005', '2348000012405');   -- a new account with an override
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id::text LIKE '12400000-%';
UPDATE public.profiles SET created_at = now() - interval '7 days'
WHERE user_id IN ('12400000-0000-4000-8000-000000000002', '12400000-0000-4000-8000-000000000003',
                  '12400000-0000-4000-8000-000000000004');
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible)
VALUES ('concierge.text', NULL, true, 100, true)
ON CONFLICT (key, country_code) DO UPDATE SET enabled = true, rollout_pct = 100;
UPDATE public.remote_config SET value = value || '{"cooldown_seconds": 0}'::jsonb
WHERE key = 'ai.limits.concierge' AND country_code IS NULL;

CREATE TEMP TABLE cv (name text PRIMARY KEY, id uuid);
GRANT ALL ON cv TO authenticated;

-- ---------------------------------------------------------------------------------------------
-- A new account's daily allowance.
-- ---------------------------------------------------------------------------------------------
SELECT is(private.remote_config_json('ai.quota.new_account'), '{"daily": 5, "hours": 24}'::jsonb,
  'a new account starts at 5 a day for its first 24 hours');
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000001') ->> 'daily_limit')::int, 5,
  'an account created today has the smaller allowance');
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000002') ->> 'daily_limit')::int, 10,
  'an account a week old has the tier''s');

SELECT pg_temp.act('12400000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
INSERT INTO cv SELECT 'new', id FROM public.concierge_start(pg_temp.idem('start-1'));
CREATE TEMP TABLE t1 AS SELECT pg_temp.turn((SELECT id FROM cv WHERE name = 'new'),
  pg_temp.idem('new-turn-' || g)) AS b FROM generate_series(1, 5) g;
CREATE TEMP TABLE b1 AS SELECT public.concierge_begin_turn((SELECT id FROM cv WHERE name = 'new'),
  pg_temp.idem('new-turn-6')) AS b;
RESET ROLE;
SELECT is((SELECT count(*)::int FROM t1 WHERE b ->> 'reserved' = 'true'), 5,
  'five messages are answered');
SELECT is((SELECT b ->> 'limited' FROM b1), 'day',
  'and the sixth is the ordinary daily limit, which every app already explains');
SELECT is((SELECT b ->> 'reserved' FROM b1), 'false', 'with nothing reserved for it');

UPDATE public.profiles SET created_at = now() - interval '20 hours'
WHERE user_id = '12400000-0000-4000-8000-000000000001';
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000001') ->> 'day_resets_at')::timestamptz,
  now() + interval '4 hours',
  'it comes back when the account stops being new, before any message is a day old');
UPDATE public.profiles SET created_at = now() - interval '25 hours'
WHERE user_id = '12400000-0000-4000-8000-000000000001';
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000001') ->> 'remaining_today')::int, 5,
  'and a day after sign-up the same account has the rest of the tier''s allowance');

-- Staff decide over the default, either way.
INSERT INTO public.ai_usage_accounts (user_id, daily_limit_override)
VALUES ('12400000-0000-4000-8000-000000000005', 8);
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000005') ->> 'daily_limit')::int, 8,
  'a daily limit staff set for a new account holds');
UPDATE public.ai_usage_accounts SET override_expires_at = now() - interval '1 second'
WHERE user_id = '12400000-0000-4000-8000-000000000005';
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000005') ->> 'daily_limit')::int, 5,
  'and once it expires the new-account allowance applies again');

-- The setting, read defensively.
UPDATE public.remote_config SET value = '{"daily": 3, "hours": 24}'
WHERE key = 'ai.quota.new_account' AND country_code IS NULL;
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000005') ->> 'daily_limit')::int, 3,
  'the allowance is configuration');
UPDATE public.remote_config SET value = '{"daily": 50, "hours": 24}'
WHERE key = 'ai.quota.new_account' AND country_code IS NULL;
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000005') ->> 'daily_limit')::int, 10,
  'which can lower the tier''s allowance but never raise it');
UPDATE public.remote_config SET value = '{"daily": 2.5, "hours": "soon"}'
WHERE key = 'ai.quota.new_account' AND country_code IS NULL;
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000005') ->> 'daily_limit')::int, 5,
  'a value that is not a whole number falls back to the default instead of failing every turn');
UPDATE public.remote_config SET value = '{"daily": 5, "hours": 0}'
WHERE key = 'ai.quota.new_account' AND country_code IS NULL;
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000005') ->> 'daily_limit')::int, 10,
  'and an age of 0 hours switches the rule off');
UPDATE public.remote_config SET value = '{"daily": 5, "hours": 24}'
WHERE key = 'ai.quota.new_account' AND country_code IS NULL;

-- ---------------------------------------------------------------------------------------------
-- The windows: the last 24 hours and the last 30 days, whatever the person's time zone says.
-- ---------------------------------------------------------------------------------------------
INSERT INTO public.ai_usage (user_id, country_code, idempotency_key, status, created_at)
SELECT '12400000-0000-4000-8000-000000000003', 'NG', pg_temp.idem('window-' || k), 'completed', now() - age
FROM (VALUES ('a-23h', interval '23 hours'), ('b-22h', interval '22 hours'),
             ('c-25h', interval '25 hours'), ('d-29d', interval '29 days'),
             ('e-29d', interval '29 days'), ('f-31d', interval '31 days')) v(k, age);
-- Neither of these counts: a message the model never saw, and one a credit paid for.
INSERT INTO public.ai_usage (user_id, country_code, idempotency_key, status, funded_by, created_at)
VALUES ('12400000-0000-4000-8000-000000000003', 'NG', pg_temp.idem('window-released'), 'released',
        'allowance', now() - interval '1 hour'),
       ('12400000-0000-4000-8000-000000000003', 'NG', pg_temp.idem('window-credit'), 'completed',
        'credit', now() - interval '1 hour');
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000003') ->> 'used_today')::int, 2,
  'today is the last 24 hours');
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000003') ->> 'used_this_month')::int, 5,
  'and this month the last 30 days');
CREATE TEMP TABLE q0 AS SELECT pg_temp.quota('12400000-0000-4000-8000-000000000003') AS q;
UPDATE public.profiles SET timezone = 'Pacific/Kiritimati'
WHERE user_id = '12400000-0000-4000-8000-000000000003';
SELECT is(pg_temp.quota('12400000-0000-4000-8000-000000000003'), (SELECT q FROM q0),
  'moving the time zone a day ahead changes nothing');
UPDATE public.profiles SET timezone = 'Pacific/Pago_Pago'
WHERE user_id = '12400000-0000-4000-8000-000000000003';
SELECT is(pg_temp.quota('12400000-0000-4000-8000-000000000003'), (SELECT q FROM q0),
  'and nor does moving it a day behind');

INSERT INTO public.ai_usage_accounts (user_id, daily_limit_override, monthly_limit_override)
VALUES ('12400000-0000-4000-8000-000000000003', 1, 5);
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000003') ->> 'day_resets_at')::timestamptz,
  now() + interval '2 hours',
  'two used against one allowed: a message comes back when the second is a day old');
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000003') ->> 'month_resets_at')::timestamptz,
  now() + interval '1 day',
  'and the month''s when the oldest counted is 30 days old');
SELECT is((pg_temp.quota('12400000-0000-4000-8000-000000000002') ->> 'day_resets_at')::timestamptz,
  now() + interval '24 hours', 'with nothing counted, a whole window from now');

-- ---------------------------------------------------------------------------------------------
-- An anonymous session is not an account.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.act('12400000-0000-4000-8000-000000000002', '{"is_anonymous": false}');
SET LOCAL ROLE authenticated;
INSERT INTO cv SELECT 'old', id FROM public.concierge_start(pg_temp.idem('start-2'));
SELECT ok((SELECT id FROM cv WHERE name = 'old') IS NOT NULL,
  'a signed-up account opens a conversation');
SELECT pg_temp.act('12400000-0000-4000-8000-000000000002', '{"is_anonymous": true}');
SELECT throws_ok(format($$SELECT * FROM public.concierge_start(%L)$$, pg_temp.idem('start-3')),
  '28000', 'ERR_UNAUTHENTICATED', 'an anonymous session cannot open one');
SELECT throws_ok(format($$SELECT public.concierge_begin_turn(%L, %L)$$,
                        (SELECT id FROM cv WHERE name = 'old'), pg_temp.idem('anon-turn')),
  '28000', 'ERR_UNAUTHENTICATED', 'or begin a turn in one');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.ai_usage WHERE idempotency_key = pg_temp.idem('anon-turn')),
  0, 'and nothing is reserved for it');

-- ---------------------------------------------------------------------------------------------
-- Landmark notes are moderated when a request is published.
-- ---------------------------------------------------------------------------------------------
CREATE TEMP TABLE rq (name text PRIMARY KEY, id uuid);
GRANT ALL ON rq TO authenticated;
SELECT pg_temp.act('12400000-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
INSERT INTO rq VALUES ('phone', public.create_request(
  p_idempotency_key => pg_temp.idem('request-phone'), p_category_key => 'personal_assistance',
  p_description => 'Queue at the bank and collect my card', p_pickup_label => 'GTBank Admiralty',
  p_pickup_landmark_note => 'Blue gate, call me on 08031234567 when you get there',
  p_pickup_lat => 6.4459, p_pickup_lng => 3.4750));
INSERT INTO rq VALUES ('place', public.create_request(
  p_idempotency_key => pg_temp.idem('request-place'), p_category_key => 'document_delivery',
  p_description => 'Deliver an envelope of documents', p_pickup_label => 'Victoria Island',
  p_destination_label => 'Walter Carrington Crescent',
  p_destination_landmark_note => 'Opposite the Ivory Coast embassy',
  p_pickup_lat => 6.4281, p_pickup_lng => 3.4219, p_destination_lat => 6.4300, p_destination_lng => 3.4100));
INSERT INTO rq VALUES ('item', public.create_request(
  p_idempotency_key => pg_temp.idem('request-item'), p_category_key => 'personal_assistance',
  p_description => 'Buy an ivory carving and deliver it', p_pickup_label => 'Lekki Arts Market',
  p_pickup_lat => 6.4400, p_pickup_lng => 3.4900));
INSERT INTO rq VALUES ('split', public.create_request(
  p_idempotency_key => pg_temp.idem('request-split'), p_category_key => 'document_delivery',
  p_description => 'Deliver an envelope of documents', p_pickup_label => 'Ikoyi',
  p_pickup_landmark_note => 'Ask the guard where to pay',
  p_destination_label => 'Yaba', p_destination_landmark_note => 'outside the app store kiosk',
  p_pickup_lat => 6.4500, p_pickup_lng => 3.4300, p_destination_lat => 6.5100, p_destination_lng => 3.3800));
INSERT INTO rq VALUES ('both', public.create_request(
  p_idempotency_key => pg_temp.idem('request-both'), p_category_key => 'personal_assistance',
  p_description => 'My phone was stolen, please report it at the station',
  p_pickup_label => 'Panti Police Station', p_pickup_landmark_note => 'Call 08031234567 at the gate',
  p_pickup_lat => 6.5244, p_pickup_lng => 3.3792));

SELECT is(public.publish_request((SELECT id FROM rq WHERE name = 'phone'), pg_temp.idem('publish-phone')),
  'published'::public.job_status, 'a phone number in a landmark note does not stop the request');
SELECT is(public.publish_request((SELECT id FROM rq WHERE name = 'place'), pg_temp.idem('publish-place')),
  'published'::public.job_status,
  'nor does a restricted word inside the name of a place: a note is held, never refused');
SELECT throws_ok(format($$SELECT public.publish_request(%L, %L)$$,
                        (SELECT id FROM rq WHERE name = 'item'), pg_temp.idem('publish-item')),
  'P0001', 'ERR_CONTENT_NOT_ALLOWED', 'the same word in the description is still refused');
SELECT is(public.publish_request((SELECT id FROM rq WHERE name = 'split'), pg_temp.idem('publish-split')),
  'published'::public.job_status, 'two ordinary notes publish');
SELECT is(public.publish_request((SELECT id FROM rq WHERE name = 'both'), pg_temp.idem('publish-both')),
  'published'::public.job_status, 'and so does a request held for its description and a note');
RESET ROLE;

SELECT is((SELECT moderation_status::text || ':' || array_to_string(moderation_flags, ',')
           FROM public.requests WHERE id = (SELECT id FROM rq WHERE name = 'phone')),
  'pending:contact_in_text', 'the one with a number in its note waits on a person, flagged for it');
SELECT is((SELECT c.labels -> 0 ->> 'field' FROM public.moderation_cases c
           WHERE c.subject_kind = 'request' AND c.subject_id = (SELECT id FROM rq WHERE name = 'phone')::text),
  'landmark_note', 'and its case says the note is where the rule matched');
SELECT is((SELECT moderation_status::text || ':' || array_to_string(moderation_flags, ',')
           FROM public.requests WHERE id = (SELECT id FROM rq WHERE name = 'place')),
  'pending:wildlife_products', 'the place name is held for a person to look at');
SELECT is((SELECT moderation_status::text FROM public.requests WHERE id = (SELECT id FROM rq WHERE name = 'split')),
  'approved', 'the two notes are read as separate sentences, so no rule matches across them');
SELECT is((SELECT count(*)::int || ':' || string_agg(array_to_string(r.moderation_flags, ','), '')
           FROM public.moderation_cases c JOIN public.requests r ON r.id::text = c.subject_id
           WHERE c.subject_kind = 'request' AND c.subject_id = (SELECT id FROM rq WHERE name = 'both')::text),
  '1:stolen_goods,contact_in_text', 'one case per request, naming every rule that held it');

SELECT * FROM finish();
ROLLBACK;
