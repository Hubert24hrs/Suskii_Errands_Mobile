-- Load the placeholder pricing guardrails in every environment, not only the dev seed.
--
-- The table, its client read and the hard-cap check in create_offer/counter_offer
-- (private.offer_guardrail_check) have existed since 20260918120100, but the only writer was
-- supabase/seed/02_catalog.sql, which runs on local and dev databases and never on staging or
-- production. There the table was empty, and "no row, no cap" meant no cap at all: a
-- ₦160,000,000 counter on a ₦15,000 shopping errand was accepted on staging on 2026-12-09.
--
-- The values are exactly the seed's: NG from its country pack, RW at NG / 100, and GH, KE, UG, ZA
-- and CI scaled from NG by rough late-2026 exchange rates. All are placeholders to calibrate with
-- pilot data (OD-23) and are configuration, not fact: ON CONFLICT DO NOTHING keeps any value an
-- operator has already set, and a country or category the environment lacks is skipped by the joins.

INSERT INTO public.pricing_guardrails (country_code, category_id, soft_min_minor, soft_max_minor, hard_max_minor)
SELECT g.country_code, sc.id, g.soft_min, g.soft_max, g.hard_max
FROM (VALUES
  ('NG', 'errands_delivery', 100000::bigint, 5000000::bigint,  50000000::bigint),
  ('NG', 'shopping',         100000,         5000000,          50000000),
  ('NG', 'cleaning_laundry', 300000,        10000000,         100000000),
  ('NG', 'moving',          1000000,        50000000,         500000000),
  ('NG', 'repairs',          300000,        20000000,         200000000),
  ('RW', 'errands_delivery',   1000,           50000,            500000),
  ('RW', 'shopping',           1000,           50000,            500000),
  ('RW', 'cleaning_laundry',   3000,          100000,           1000000),
  ('RW', 'moving',            10000,          500000,           5000000),
  ('RW', 'repairs',            3000,          200000,           2000000)
) AS g (country_code, key, soft_min, soft_max, hard_max)
JOIN public.countries co ON co.code = g.country_code
JOIN public.service_categories sc ON sc.key = g.key
ON CONFLICT (country_code, category_id) DO NOTHING;

INSERT INTO public.pricing_guardrails (country_code, category_id, soft_min_minor, soft_max_minor, hard_max_minor)
SELECT f.code, g.category_id,
       round(g.soft_min_minor * f.factor)::bigint,
       round(g.soft_max_minor * f.factor)::bigint,
       round(g.hard_max_minor * f.factor)::bigint
FROM public.pricing_guardrails g
CROSS JOIN (VALUES ('GH', 0.01), ('KE', 0.1), ('UG', 0.025), ('ZA', 0.01), ('CI', 0.004))
  AS f (code, factor)
JOIN public.countries co ON co.code = f.code
WHERE g.country_code = 'NG'
ON CONFLICT (country_code, category_id) DO NOTHING;
