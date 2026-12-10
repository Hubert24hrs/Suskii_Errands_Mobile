-- Pricing guardrails are loaded by migration 20261210140000, not only by the dev seed. Before it,
-- staging and production had an empty table and therefore no hard cap on any offer or counter.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(4);

SELECT is((SELECT count(*)::int FROM public.pricing_guardrails WHERE country_code = 'NG'), 5,
  'Nigeria has a guardrail for each of its five pack categories');
SELECT is((SELECT g.hard_max_minor FROM public.pricing_guardrails g
           JOIN public.service_categories c ON c.id = g.category_id
           WHERE g.country_code = 'NG' AND c.key = 'shopping'), 50000000::bigint,
  'NG shopping is capped at NGN 500,000');
SELECT is((SELECT g.hard_max_minor FROM public.pricing_guardrails g
           JOIN public.service_categories c ON c.id = g.category_id
           WHERE g.country_code = 'RW' AND c.key = 'shopping'), 500000::bigint,
  'RW shopping is capped at RWF 500,000 (exponent 0)');
SELECT is_empty($$
  SELECT co.code FROM public.countries co
  WHERE co.status IN ('beta', 'live')
    AND NOT EXISTS (SELECT 1 FROM public.pricing_guardrails g WHERE g.country_code = co.code)
$$, 'every beta or live country has at least one price cap');

SELECT * FROM finish();
