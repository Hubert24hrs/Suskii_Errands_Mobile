-- The geocode allowance (20261202130100): `geocode.hourly_per_user` calls per account per clock
-- hour, spent only by the service role on the caller's behalf.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(9);

INSERT INTO public.remote_config (key, value, client_visible)
VALUES ('geocode.hourly_per_user', '3', false)
ON CONFLICT (key, country_code) DO UPDATE SET value = excluded.value;

SET LOCAL ROLE service_role;
SELECT is(public.consume_geocode_quota('f9333333-3333-4333-8333-333333333333'), true, 'first call allowed');
SELECT is(public.consume_geocode_quota('f9333333-3333-4333-8333-333333333333'), true, 'second call allowed');
SELECT is(public.consume_geocode_quota('f9333333-3333-4333-8333-333333333333'), true, 'third call allowed');
SELECT is(public.consume_geocode_quota('f9333333-3333-4333-8333-333333333333'), false,
  'the fourth in the hour is refused');
SELECT is(public.consume_geocode_quota('f9444444-4444-4444-8444-444444444444'), true,
  'another account has its own allowance');
SELECT throws_ok($$SELECT public.consume_geocode_quota(NULL)$$, '22023', 'ERR_INVALID_ARGUMENT',
  'no account, no allowance');
RESET ROLE;

SELECT is((SELECT calls FROM private.geocode_usage
           WHERE user_id = 'f9333333-3333-4333-8333-333333333333'), 3,
  'a refused call is not counted');

SELECT is(has_function_privilege('authenticated', 'public.consume_geocode_quota(uuid)', 'EXECUTE'),
  false, 'a client cannot spend or probe the allowance');
SELECT is(has_table_privilege('service_role', 'private.geocode_usage', 'SELECT'), false,
  'the counts are read through the function only');

SELECT * FROM finish();
ROLLBACK;
