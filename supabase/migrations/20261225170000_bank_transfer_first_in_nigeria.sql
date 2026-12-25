-- Nigeria offers bank transfer first (OD-106; owner, 2026-12-25). The first way a pack names is the one the
-- app and the website have ticked when somebody comes to pay. The payment page can offer every other way
-- only when it opens on bank transfer (ADR-0068): whoever starts with card can change to USSD alone. Bank
-- transfer is also the one way that has been paid with real money. The three ways stay the same.
--
-- Only where the list is still the one 20261208120200 set, so an order somebody approved later stays.
UPDATE public.countries c
SET config = jsonb_set(c.config, '{client,payment_methods}',
                       '["bank_transfer", "card", "ussd"]'::jsonb)
WHERE c.code = 'NG'
  AND c.config #> '{client,payment_methods}' = '["card", "bank_transfer", "ussd"]'::jsonb;
