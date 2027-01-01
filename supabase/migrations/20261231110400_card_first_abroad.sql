-- Which way to pay is ticked first for somebody who orders from abroad (ADR-0074).
--
-- While this is true, an app whose phone is outside the errand's country ticks "Card" first. It
-- starts false: the order everybody has today, which is the owner's (OD-106). It changes which
-- way is ticked and nothing else; every way to pay stays on offer.
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('payments.card_first_abroad', NULL, 'false', true)
ON CONFLICT DO NOTHING;
