-- Dev seed: placeholder price guardrails for Nigeria. The service catalogue and its proof
-- rules are reference data, created by migration 20261024150000 in every environment.

-- Price guardrails for Nigeria, as the country pack carries them (`pricing.guardrails`). The soft
-- band is the hint of migration 20261223180000, the caps are still placeholders to calibrate with
-- pilot data (OD-23). `repairs_trades` in the
-- pack is `repairs` in the app's catalogue. A category with no row here has no hard cap, so the
-- remaining seven are unbounded until the client sets them.
INSERT INTO public.pricing_guardrails (country_code, category_id, soft_min_minor, soft_max_minor, hard_max_minor)
SELECT 'NG', sc.id, g.soft_min, g.soft_max, g.hard_max
FROM (VALUES
  ('errands_delivery', 150000::bigint,  400000::bigint, 50000000::bigint),
  ('shopping',         200000,          600000,         50000000),
  ('cleaning_laundry', 1000000,        3000000,        100000000),
  ('moving',          3000000,        15000000,        500000000),
  ('repairs',          500000,         3000000,        200000000)
) AS g(key, soft_min, soft_max, hard_max)
JOIN public.service_categories sc ON sc.key = g.key
ON CONFLICT DO NOTHING;

-- Rwanda, in francs (RWF has exponent 0). The soft band is the hint of migration 20261223180000; the
-- caps are Nigeria's scaled by the exchange rate [A]: at roughly RWF 1,480 and NGN 1,500 to the
-- dollar (late 2026) NG minor units / 100 is the RWF amount. Calibrate with pilot data (OD-23).
INSERT INTO public.pricing_guardrails (country_code, category_id, soft_min_minor, soft_max_minor, hard_max_minor)
SELECT 'RW', sc.id, g.soft_min, g.soft_max, g.hard_max
FROM (VALUES
  ('errands_delivery',  1000::bigint,   3000::bigint,  500000::bigint),
  ('shopping',          1500,           5000,          500000),
  ('cleaning_laundry',  5000,          20000,         1000000),
  ('moving',           20000,         100000,         5000000),
  ('repairs',           5000,          25000,         2000000)
) AS g(key, soft_min, soft_max, hard_max)
JOIN public.service_categories sc ON sc.key = g.key
ON CONFLICT DO NOTHING;

-- Ghana, Kenya, Uganda, South Africa and Côte d'Ivoire: Nigeria's placeholders scaled by rough
-- late-2026 exchange rates [A].
-- NGN 1,000 is about GHS 10, KES 100, UGX 2,500, ZAR 10 and XOF 400, so in minor units (100,000
-- kobo against 1,000 pesewas, 10,000 cents, 2,500 shillings, 1,000 cents and 400 francs) a kobo
-- multiplies by 0.01, 0.1, 0.025, 0.01 and 0.004.
-- Calibrate with pilot data (OD-23).
INSERT INTO public.pricing_guardrails (country_code, category_id, soft_min_minor, soft_max_minor, hard_max_minor)
SELECT f.code, g.category_id,
       round(g.soft_min_minor * f.factor)::bigint,
       round(g.soft_max_minor * f.factor)::bigint,
       round(g.hard_max_minor * f.factor)::bigint
FROM public.pricing_guardrails g
CROSS JOIN (VALUES ('GH', 0.01), ('KE', 0.1), ('UG', 0.025), ('ZA', 0.01), ('CI', 0.004))
  AS f (code, factor)
WHERE g.country_code = 'NG'
ON CONFLICT DO NOTHING;
