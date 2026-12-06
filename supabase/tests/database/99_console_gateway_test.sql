-- The console provider's name is a gateway every money table accepts (migration 20261205130000).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(3);

SELECT lives_ok($$SELECT public.gateway_ingest_webhook('console', 'console-probe-1', true, '{"probe": 1}'::jsonb)$$,
  'a console webhook is stored');
SELECT ok(pg_get_constraintdef((SELECT oid FROM pg_constraint WHERE conname = 'payments_gateway_check'))
  LIKE '%console%', 'a payment can name the console provider');
SELECT ok(pg_get_constraintdef((SELECT oid FROM pg_constraint WHERE conname = 'payouts_gateway_check'))
  LIKE '%console%', 'and so can a payout');

SELECT * FROM finish();
ROLLBACK;
