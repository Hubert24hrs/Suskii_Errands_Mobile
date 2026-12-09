-- Meet VIP through RevenueCat (ADR-0035, migration 20261206120000): the app can only ask; the
-- subscription is written by service_role from RevenueCat's own answer; a sandbox purchase counts
-- only while config says so. (Written before `20261206150000`: VIP alone no longer lifts the daily
-- allowances, which are Premium's and Gold's; see 100_meet_tiers_test.)
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(27);

INSERT INTO auth.users (id, phone) VALUES
  ('c1111111-1111-4111-8111-999999990001', '2348000099001'),
  ('c2222222-2222-4222-8222-999999990002', '2348000099002');

CREATE TEMP TABLE mv (name text PRIMARY KEY, val text);
GRANT ALL ON mv TO authenticated, service_role;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

-- Structure and grants.
SELECT ok(NOT has_table_privilege('authenticated', 'public.meet_billing_customers', 'SELECT'),
  'no client reads the customer id table');
SELECT ok(NOT has_table_privilege('authenticated', 'public.meet_subscriptions', 'INSERT')
      AND NOT has_table_privilege('authenticated', 'public.meet_subscriptions', 'UPDATE'),
  'no client writes a subscription');
SELECT ok(NOT has_column_privilege('authenticated', 'public.meet_subscriptions', 'last_event_id', 'SELECT'),
  'the event id is not client-readable');
SELECT ok(NOT has_function_privilege('authenticated',
  'public.gateway_meet_subscription_apply(text, jsonb, text)', 'EXECUTE'), 'a client cannot apply a subscription');
SELECT ok(NOT has_function_privilege('authenticated', 'public.gateway_meet_customer(text)', 'EXECUTE'),
  'nor resolve a customer id');
SELECT ok(NOT has_function_privilege('anon', 'public.my_meet_subscription()', 'EXECUTE'),
  'nobody signed out reads a subscription');

-- The customer id: minted once, stable, and the caller's own.
SELECT pg_temp.act('c1111111-1111-4111-8111-999999990001');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('ref1', public.meet_billing_customer_ref()::text);
SELECT is(public.meet_billing_customer_ref()::text, (SELECT val FROM mv WHERE name = 'ref1'),
  'the customer id is stable');
SELECT is((SELECT is_vip FROM public.my_meet_subscription()), false, 'nobody starts VIP');
SELECT is((SELECT count(*)::int FROM public.my_meet_subscription()), 1, 'the answer is always one row');
RESET ROLE;

SELECT is(public.gateway_meet_customer((SELECT val FROM mv WHERE name = 'ref1')),
  'c1111111-1111-4111-8111-999999990001'::uuid, 'the id resolves to its owner');
SELECT is(public.gateway_meet_customer('$RCAnonymousID:abc'), NULL, 'an id we never minted resolves to nobody');
SELECT is(public.gateway_meet_subscription_apply('$RCAnonymousID:abc', '[]'::jsonb), 'unknown_customer',
  'and applying to it is a no-op');

-- Member allowance before VIP.
SELECT pg_temp.act('c1111111-1111-4111-8111-999999990001');
SELECT is(private.meet_allowance('meet.limits.likes_per_day', 'member', 50), 50, 'members get the member figure');

-- RevenueCat says active, production.
SELECT is(public.gateway_meet_subscription_apply((SELECT val FROM mv WHERE name = 'ref1'),
  jsonb_build_array(
    jsonb_build_object('gives_access', false, 'status', 'expired', 'store', 'play_store',
      'current_period_ends_at', (extract(epoch FROM now() - interval '40 days') * 1000)::bigint),
    jsonb_build_object('gives_access', true, 'status', 'active', 'store', 'play_store',
      'product_id', 'meet_vip:monthly', 'environment', 'production', 'auto_renewal_status', 'will_renew',
      'current_period_ends_at', (extract(epoch FROM now() + interval '30 days') * 1000)::bigint)),
  'evt-a'), 'vip', 'an active entitlement wins over an expired one');
-- Since 20261206150000 more likes is a Premium perk; VIP is the visibility add-on (100_meet_tiers_test).
SELECT is(private.meet_allowance('meet.limits.likes_per_day', 'member', 50), 50, 'VIP alone does not lift likes');
SELECT is(private.meet_allowance('meet.limits.winks_per_day', 'member_free', 10), 10, 'nor winks');
SELECT is(private.meet_allowance('meet.limits.pokes_per_day', 'member', 20), 20,
  'an allowance with no tier figure is unchanged');

SET LOCAL ROLE authenticated;
SELECT results_eq($$SELECT is_vip, status, product_id, will_renew FROM public.my_meet_subscription()$$,
  $$VALUES (true, 'active'::text, 'meet_vip:monthly'::text, true)$$, 'the app sees its VIP state');
RESET ROLE;

SELECT pg_temp.act('c2222222-2222-4222-8222-999999990002');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.meet_subscriptions), 0, 'nobody reads another person''s subscription');
RESET ROLE;

-- Sandbox counts only while meet.vip.accept_sandbox is true.
UPDATE public.meet_subscriptions SET environment = 'sandbox'
WHERE user_id = 'c1111111-1111-4111-8111-999999990001';
SELECT ok(private.meet_is_vip('c1111111-1111-4111-8111-999999990001'), 'a sandbox purchase counts by default');
UPDATE public.remote_config SET value = 'false' WHERE key = 'meet.vip.accept_sandbox';
SELECT ok(NOT private.meet_is_vip('c1111111-1111-4111-8111-999999990001'), 'and not once config turns it off');

-- A lapsed period stops VIP even before the webhook says so (past the renewal grace for a plan
-- set to renew, migration 20261206150000); an empty answer revokes it.
UPDATE public.meet_subscriptions SET environment = 'production', current_period_ends_at = now() - interval '2 hours'
WHERE user_id = 'c1111111-1111-4111-8111-999999990001';
SELECT ok(NOT private.meet_is_vip('c1111111-1111-4111-8111-999999990001'), 'an ended period is not VIP');
SELECT is(public.gateway_meet_subscription_apply((SELECT val FROM mv WHERE name = 'ref1'), '[]'::jsonb), 'none',
  'RevenueCat answering nothing revokes access');

-- Readiness: meet.vip has RevenueCat's checklist, not ADR-0028's.
SELECT is(private.meet_readiness_missing('vip_testers'),
  ARRAY['payments_profile_ok', 'products_created', 'revenuecat_configured', 'revenuecat_webhook_received'],
  'VIP for testers waits on the Play profile, the products, RevenueCat and one received webhook');
SELECT throws_ok($$INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible, payload)
                   VALUES ('meet.vip', 'NG', true, 0, true, '{"testers_only": true}')$$,
  'P0001', 'ERR_MEET_NOT_READY', 'so meet.vip cannot be switched on before then');
INSERT INTO public.webhook_events (gateway, gateway_event_id, signature_valid, payload, processed_at)
VALUES ('revenuecat', 'rc-test-1', true, '{"event": {"type": "TEST"}}', now());
SELECT ok(NOT 'revenuecat_webhook_received' = ANY (private.meet_readiness_missing('vip_testers')),
  'a processed RevenueCat event ticks the webhook item by itself');

-- The app shows the VIP entry only for features meet_get_state lists (20261206140000).
SELECT ok(pg_get_functiondef('public.meet_get_state()'::regprocedure) ~ '''vip''',
  'meet_get_state lists meet.vip among the features it reports');

SELECT * FROM finish();
ROLLBACK;
