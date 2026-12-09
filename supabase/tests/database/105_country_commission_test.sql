-- Migration 20261208120700: the country's commission matches the rate payments charge.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(2);

SELECT is((SELECT count(*)::int FROM public.countries WHERE commission_rate_bps <> 1000), 0,
  'every country pack says 10%');
SELECT is((SELECT commission_rate_bps FROM public.countries WHERE code = 'NG'),
  private.remote_config_int('commission_rate_bps'),
  'and that is the rate a payment is charged');

SELECT * FROM finish();
ROLLBACK;
