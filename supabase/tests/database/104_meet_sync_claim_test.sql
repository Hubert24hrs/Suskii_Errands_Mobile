-- The `meet-subscription` sync throttle (migration 20261208120600): the slot is claimed on the
-- billing customer row before RevenueCat is asked, so a member with no subscription row is
-- throttled like everyone else, and of several syncs inside ten seconds one goes through.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(12);

INSERT INTO auth.users (id, phone) VALUES
  ('c6d00001-0000-4000-8000-000000000001', '2348000072001'),
  ('c6d00002-0000-4000-8000-000000000002', '2348000072002');

CREATE TEMP TABLE mc (name text PRIMARY KEY, val text);
GRANT ALL ON mc TO authenticated, service_role;

SELECT ok(has_function_privilege('service_role', 'public.gateway_meet_claim_sync(uuid)', 'EXECUTE'),
  'the function claims as service_role, for the user whose session it verified');
SELECT ok(NOT has_function_privilege('authenticated', 'public.gateway_meet_claim_sync(uuid)', 'EXECUTE')
      AND NOT has_function_privilege('anon', 'public.gateway_meet_claim_sync(uuid)', 'EXECUTE'),
  'no client can claim, for themselves or for anybody else');

-- A member who never subscribed, which is most of them.
SELECT is((SELECT count(*)::int FROM public.meet_billing_customers
           WHERE user_id = 'c6d00001-0000-4000-8000-000000000001'), 0,
  'a member who never synced has no billing row');
INSERT INTO mc VALUES ('ref1',
  public.gateway_meet_claim_sync('c6d00001-0000-4000-8000-000000000001')::text);
SELECT ok((SELECT val FROM mc WHERE name = 'ref1')
          = (SELECT customer_ref::text FROM public.meet_billing_customers
             WHERE user_id = 'c6d00001-0000-4000-8000-000000000001'),
  'their first sync claims the slot and is given their customer id, minted for it');
SELECT is(public.gateway_meet_claim_sync('c6d00001-0000-4000-8000-000000000001'), NULL,
  'a second sync at once is inside the window, so RevenueCat is not asked');

SELECT set_config('request.jwt.claims', jsonb_build_object('sub',
  'c6d00001-0000-4000-8000-000000000001', 'role', 'authenticated', 'aal', 'aal1')::text, true);
SET LOCAL ROLE authenticated;
SELECT is(public.meet_billing_customer_ref()::text, (SELECT val FROM mc WHERE name = 'ref1'),
  'it is the id the app gives RevenueCat');
RESET ROLE;

UPDATE public.meet_billing_customers SET last_sync_at = now() - interval '9 seconds'
WHERE user_id = 'c6d00001-0000-4000-8000-000000000001';
SELECT is(public.gateway_meet_claim_sync('c6d00001-0000-4000-8000-000000000001'), NULL,
  'nine seconds after the last claim, still inside');
UPDATE public.meet_billing_customers SET last_sync_at = now() - interval '10 seconds'
WHERE user_id = 'c6d00001-0000-4000-8000-000000000001';
SELECT is(public.gateway_meet_claim_sync('c6d00001-0000-4000-8000-000000000001')::text,
  (SELECT val FROM mc WHERE name = 'ref1'), 'ten seconds after, the slot is free again');
SELECT is((SELECT last_sync_at FROM public.meet_billing_customers
           WHERE user_id = 'c6d00001-0000-4000-8000-000000000001'), now(),
  'and taking it starts the window again');

-- A member whose billing row was minted before the slot existed.
INSERT INTO public.meet_billing_customers (user_id) VALUES ('c6d00002-0000-4000-8000-000000000002');
SELECT ok(public.gateway_meet_claim_sync('c6d00002-0000-4000-8000-000000000002')::text
          = (SELECT customer_ref::text FROM public.meet_billing_customers
             WHERE user_id = 'c6d00002-0000-4000-8000-000000000002'),
  'can sync, whatever another member has just claimed');

SELECT throws_ok($$SELECT public.gateway_meet_claim_sync(NULL)$$, '22023', 'ERR_INVALID_ARGUMENT',
  'a claim names the user');
SELECT set_config('request.jwt.claims', jsonb_build_object('sub',
  'c6d00001-0000-4000-8000-000000000001', 'role', 'authenticated', 'aal', 'aal1')::text, true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.gateway_meet_claim_sync('c6d00001-0000-4000-8000-000000000001')$$,
  '42501', NULL, 'and a client calling it directly is refused');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
