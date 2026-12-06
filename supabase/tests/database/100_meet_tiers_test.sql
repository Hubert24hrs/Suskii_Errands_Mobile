-- Meet tiers (migration 20261206150000): one subscription row per entitlement, Gold includes
-- Premium, VIP stacks on either, perks come from `meet.tiers`, allowances take the best tier.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(26);

INSERT INTO auth.users (id, phone) VALUES
  ('c1111111-1111-4111-8111-999999991001', '2348000099101'),
  ('c2222222-2222-4222-8222-999999991002', '2348000099102');

CREATE TEMP TABLE mt (name text PRIMARY KEY, val text);
GRANT ALL ON mt TO authenticated, service_role;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.sub(p_ents text[], p_access boolean, p_days int, p_product text) RETURNS jsonb
LANGUAGE sql AS $fn$
  SELECT jsonb_build_object('gives_access', p_access, 'status', CASE WHEN p_access THEN 'active' ELSE 'expired' END,
    'store', 'play_store', 'product_id', p_product, 'environment', 'production',
    'auto_renewal_status', 'will_renew', 'entitlements', to_jsonb(p_ents),
    'current_period_ends_at', (extract(epoch FROM now() + make_interval(days => p_days)) * 1000)::bigint);
$fn$;

SELECT pg_temp.act('c1111111-1111-4111-8111-999999991001');
SET LOCAL ROLE authenticated;
INSERT INTO mt VALUES ('ref', public.meet_billing_customer_ref()::text);
SELECT is(public.my_meet_entitlements() -> 'entitlements', '[]'::jsonb, 'nobody starts with a tier');
SELECT is(public.my_meet_entitlements() -> 'perks', '[]'::jsonb, 'nor a perk');
RESET ROLE;
SELECT ok(NOT has_function_privilege('anon', 'public.my_meet_entitlements()', 'EXECUTE'),
  'nobody signed out reads entitlements');
SELECT ok(NOT has_function_privilege('authenticated', 'private.meet_has_perk(uuid, text)', 'EXECUTE'),
  'a client cannot ask the perk question for somebody else');

-- Premium.
SELECT is(public.gateway_meet_subscription_apply((SELECT val FROM mt WHERE name = 'ref'),
  jsonb_build_array(pg_temp.sub(ARRAY['premium'], true, 7, 'meet_premium:weekly')), 'evt-p'),
  'premium', 'a Premium purchase applies to the premium row only');
SELECT ok(private.meet_has_perk('c1111111-1111-4111-8111-999999991001', 'more_likes'), 'Premium has more likes');
SELECT ok(private.meet_has_perk('c1111111-1111-4111-8111-999999991001', 'ad_free'),
  'and is ad-free, ready for when ads exist');
SELECT ok(NOT private.meet_has_perk('c1111111-1111-4111-8111-999999991001', 'rewind'), 'but no Gold perk');
SELECT ok(NOT private.meet_is_vip('c1111111-1111-4111-8111-999999991001'), 'and is not VIP');
SELECT is(private.meet_allowance('meet.limits.likes_per_day', 'member', 50), 200, 'Premium likes figure');

-- Gold on top: includes Premium, and its figure wins.
SELECT is(public.gateway_meet_subscription_apply((SELECT val FROM mt WHERE name = 'ref'),
  jsonb_build_array(pg_temp.sub(ARRAY['premium'], false, -1, 'meet_premium:weekly'),
                    pg_temp.sub(ARRAY['gold'], true, 30, 'meet_gold:monthly')), 'evt-g'),
  'gold', 'an upgrade: Premium lapsed, Gold active');
SELECT ok(private.meet_has_entitlement('c1111111-1111-4111-8111-999999991001', 'premium'),
  'Gold includes Premium');
SELECT ok(private.meet_has_perk('c1111111-1111-4111-8111-999999991001', 'more_chats')
      AND private.meet_has_perk('c1111111-1111-4111-8111-999999991001', 'event_fee_waiver'),
  'so a Gold member has Premium and Gold perks');
SELECT is(private.meet_allowance('meet.limits.likes_per_day', 'member', 50), 300, 'Gold gets the ceiling');

-- VIP stacks.
SELECT is(public.gateway_meet_subscription_apply((SELECT val FROM mt WHERE name = 'ref'),
  jsonb_build_array(pg_temp.sub(ARRAY['gold'], true, 30, 'meet_gold:monthly'),
                    pg_temp.sub(ARRAY['vip'], true, 7, 'meet_vip:weekly')), 'evt-v'),
  'gold,vip', 'VIP is bought on top of Gold');
SELECT ok(private.meet_has_perk('c1111111-1111-4111-8111-999999991001', 'vip_badge')
      AND private.meet_has_perk('c1111111-1111-4111-8111-999999991001', 'rewind'), 'and both sets of perks hold');

SET LOCAL ROLE authenticated;
SELECT is(public.my_meet_entitlements() -> 'entitlements', '["premium", "gold", "vip"]'::jsonb,
  'the app sees every entitlement held, Premium through Gold');
SELECT is(jsonb_array_length(public.my_meet_entitlements() -> 'subscriptions'), 3,
  'and a row per subscription it ever held');
RESET ROLE;

-- Another person sees none of it.
SELECT pg_temp.act('c2222222-2222-4222-8222-999999991002');
SET LOCAL ROLE authenticated;
SELECT is(public.my_meet_entitlements() -> 'entitlements', '[]'::jsonb, 'entitlements are per person');
RESET ROLE;

-- Gold lapses and RevenueCat stops naming it: Premium goes with it, VIP stays.
SELECT is(public.gateway_meet_subscription_apply((SELECT val FROM mt WHERE name = 'ref'),
  jsonb_build_array(pg_temp.sub(ARRAY['vip'], true, 7, 'meet_vip:weekly')), 'evt-x'),
  'vip', 'only VIP still gives access');
SELECT ok(NOT private.meet_has_entitlement('c1111111-1111-4111-8111-999999991001', 'premium'),
  'Premium ended with the Gold that included it');

-- The owner moves a perk by configuration alone.
UPDATE public.remote_config SET value = jsonb_set(value, '{vip,perks}', (value #> '{vip,perks}') || '"rewind"')
WHERE key = 'meet.tiers' AND country_code IS NULL;
SELECT ok(private.meet_has_perk('c1111111-1111-4111-8111-999999991001', 'rewind'),
  'a perk added to a tier in config applies at once');

-- A renewal is reported minutes after the period it starts.
UPDATE public.meet_subscriptions SET current_period_ends_at = now() - interval '7 minutes'
WHERE user_id = 'c1111111-1111-4111-8111-999999991001' AND entitlement = 'vip';
SELECT ok(private.meet_entitlement_active('c1111111-1111-4111-8111-999999991001', 'vip'),
  'a plan set to renew keeps its perks while the renewal is on its way');
UPDATE public.meet_subscriptions SET auto_renewal_status = 'will_not_renew'
WHERE user_id = 'c1111111-1111-4111-8111-999999991001' AND entitlement = 'vip';
SELECT ok(NOT private.meet_entitlement_active('c1111111-1111-4111-8111-999999991001', 'vip'),
  'one set to lapse ends with its period');
UPDATE public.meet_subscriptions SET auto_renewal_status = 'will_renew',
       current_period_ends_at = now() - interval '2 hours'
WHERE user_id = 'c1111111-1111-4111-8111-999999991001' AND entitlement = 'vip';
SELECT ok(NOT private.meet_entitlement_active('c1111111-1111-4111-8111-999999991001', 'vip'),
  'and the wait is bounded: a renewal two hours late is not coming');
UPDATE public.remote_config SET value = '180'
WHERE key = 'meet.vip.renewal_grace_minutes' AND country_code IS NULL;
SELECT ok(private.meet_entitlement_active('c1111111-1111-4111-8111-999999991001', 'vip'),
  'the wait is configuration');

SELECT * FROM finish();
ROLLBACK;
