-- Price hints a customer can use, in place of the placeholders of 20261210140000.
--
-- Until a service has fifty completed jobs in a city, get_price_band answers from this table: Low is
-- soft_min, High is soft_max and Typical the middle of the two. With the placeholders the live app
-- told somebody with a parcel for one kilometre that ₦25,500 is typical (2026-12-23), so an honest
-- customer would overpay or go away.
--
-- The owner chose the values below on 2026-12-23 (OD-23, OD-56). They are hints [A]: no offer is
-- refused because of them. The hard caps, which do refuse, stay as they are.
--
-- A row changes only while it still holds its placeholder, so an operator's own value stays. On
-- production the ten rows of Nigeria and Rwanda were set by hand the same day, which leaves the
-- countries that are not open yet; those follow Nigeria by the factors of 20261210140000.

WITH nigeria (key, old_min, old_max, new_min, new_max) AS (VALUES
  ('errands_delivery',  100000::bigint,  5000000::bigint,  150000::bigint,   400000::bigint),
  ('shopping',          100000,          5000000,          200000,           600000),
  ('cleaning_laundry',  300000,         10000000,         1000000,          3000000),
  ('moving',           1000000,         50000000,         3000000,         15000000),
  ('repairs',           300000,         20000000,          500000,          3000000)
), hint (country_code, key, old_min, old_max, new_min, new_max) AS (
  SELECT f.code, n.key,
         round(n.old_min * f.factor)::bigint, round(n.old_max * f.factor)::bigint,
         round(n.new_min * f.factor)::bigint, round(n.new_max * f.factor)::bigint
  FROM nigeria n
  CROSS JOIN (VALUES ('NG', 1), ('GH', 0.01), ('KE', 0.1), ('UG', 0.025), ('ZA', 0.01), ('CI', 0.004))
    AS f (code, factor)
  UNION ALL
  VALUES
    ('RW', 'errands_delivery',  1000::bigint,  50000::bigint,  1000::bigint,   3000::bigint),
    ('RW', 'shopping',          1000,          50000,          1500,           5000),
    ('RW', 'cleaning_laundry',  3000,         100000,          5000,          20000),
    ('RW', 'moving',           10000,         500000,         20000,         100000),
    ('RW', 'repairs',           3000,         200000,          5000,          25000)
)
UPDATE public.pricing_guardrails g
SET soft_min_minor = h.new_min, soft_max_minor = h.new_max
FROM hint h
JOIN public.service_categories sc ON sc.key = h.key
WHERE g.country_code = h.country_code
  AND g.category_id = sc.id
  AND g.soft_min_minor = h.old_min
  AND g.soft_max_minor = h.old_max;
