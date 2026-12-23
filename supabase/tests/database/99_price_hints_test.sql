-- The price hints of 20261223180000. Before it a customer in Lagos with a small parcel was told that
-- ₦25,500 is typical: the middle of a placeholder band from ₦1,000 to ₦50,000.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(5);

INSERT INTO auth.users (id, phone) VALUES
  ('d7111111-1111-4111-8111-aaaaaaaaaaaa', '2348000007101'),
  ('d7222222-2222-4222-8222-aaaaaaaaaaaa', '250780000711');
UPDATE public.profiles SET country_code = 'NG' WHERE user_id = 'd7111111-1111-4111-8111-aaaaaaaaaaaa';
UPDATE public.profiles SET country_code = 'RW' WHERE user_id = 'd7222222-2222-4222-8222-aaaaaaaaaaaa';
CREATE TEMP TABLE hint AS SELECT id FROM public.service_categories WHERE key = 'errands_delivery';
GRANT SELECT ON hint TO authenticated;

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  SELECT NULL::void;
$fn$;

SELECT pg_temp.act('d7111111-1111-4111-8111-aaaaaaaaaaaa');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT p25_minor, p50_minor, p75_minor, basis FROM public.get_price_band((SELECT id FROM hint))$$,
  $$VALUES (150000::bigint, 275000::bigint, 400000::bigint, 'rules')$$,
  'a small errand in Nigeria: ₦1,500, typically ₦2,750, up to ₦4,000');
RESET ROLE;
SELECT pg_temp.act('d7222222-2222-4222-8222-aaaaaaaaaaaa');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT p25_minor, p50_minor, p75_minor, basis FROM public.get_price_band((SELECT id FROM hint))$$,
  $$VALUES (1000::bigint, 2000::bigint, 3000::bigint, 'rules')$$,
  'a small errand in Rwanda: RWF 1,000, typically 2,000, up to 3,000');
RESET ROLE;

SELECT is_empty($$
  SELECT g.country_code, c.key FROM public.pricing_guardrails g
  JOIN public.service_categories c ON c.id = g.category_id
  WHERE g.soft_max_minor > 10 * g.soft_min_minor
$$, 'no hint is so wide that its middle means nothing (the placeholders were 33 to 67 times)');
SELECT results_eq($$
  SELECT g.country_code::text, g.hard_max_minor FROM public.pricing_guardrails g
  WHERE g.category_id = (SELECT id FROM hint) AND g.country_code IN ('NG', 'RW') ORDER BY 1
$$, $$VALUES ('NG', 50000000::bigint), ('RW', 500000::bigint)$$,
  'the hard caps, which do refuse an offer, are what they were');
SELECT is((SELECT count(*)::int FROM public.pricing_guardrails WHERE country_code IN ('NG', 'RW')), 10,
  'no row was lost: a service without one has no hint, and only the highest cap');

SELECT * FROM finish();
ROLLBACK;
