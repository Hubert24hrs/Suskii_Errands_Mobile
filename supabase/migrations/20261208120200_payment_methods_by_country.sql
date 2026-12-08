-- How each country's customers pay (owner, 2026-12-08). Nigeria: card, bank transfer and USSD,
-- and never mobile money ("Nigeria doesn't use it"). Rwanda: mobile money on MTN MoMo and Airtel
-- Money, and card. A country that opens later names its own.
--
--   * `config.client.payment_methods` is the ordered list an app offers. `start_payment` refuses a
--     method the list does not name, so an app showing the wrong list still cannot charge by it.
--   * `config.client.mobile_money_networks` names the networks an app shows under mobile money.
--   * `config.server.payment_options` is the same list in Flutterwave's words, sent with every
--     hosted checkout. Whether the page honours it also depends on a dashboard setting
--     (docs/research/flutterwave-api.md, row `payment_options`).
--   * A country cannot go live taking payments in the app until its pack names its methods, and
--     only methods the apps know.
--
-- What Flutterwave collects, and where. Pay With Bank Transfer covers Nigeria, Ghana, Egypt and
-- Kenya [V: Flutterwave support, "Pay With Bank Transfer (PWBT)", read 2026-12-08]. USSD is for
-- naira only [S]. Rwanda's checkout takes card and `mobilemoneyrwanda` [S, VERIFY-IN-RESEARCH for
-- this merchant account]. So Rwanda has neither a bank transfer nor a bank USSD code through
-- Flutterwave: a mobile money payment is approved on the customer's own phone, and a Rwandan bank
-- transfer needs a gateway that offers one (OD-66).
--
-- Payouts are unchanged. A Nigerian provider is paid into a bank account, and Nigeria's directory
-- is the gateway's own list (`payments-client` `institutions`), which carries the digital banks as
-- well as the traditional ones; Nigeria names no mobile money operator, so `add_payout_account`
-- already refuses a mobile money rail there. A Rwandan provider is paid by MTN MoMo, Airtel Money
-- or a bank.

-- The methods an app may offer. Kept in one place so a pack, the gap check and `start_payment`
-- agree on the spelling.
CREATE FUNCTION private.known_payment_methods()
RETURNS text[]
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT ARRAY['card', 'bank_transfer', 'ussd', 'mobile_money'];
$$;

-- Whether a country lets its customers pay by a method. A pack with no list yet restricts nothing
-- but the spelling, so a test country or an older pack keeps working; a country cannot go live in
-- the app without one (`country_pack_gaps`).
CREATE FUNCTION private.country_offers_payment_method(p_country char(2), p_method text)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p_method = ANY (private.known_payment_methods())
     AND coalesce((SELECT CASE WHEN jsonb_typeof(c.config -> 'client' -> 'payment_methods') = 'array'
                               THEN c.config -> 'client' -> 'payment_methods' ? p_method
                               ELSE true END
                   FROM public.countries c WHERE c.code = p_country), false);
$$;

-- ---------------------------------------------------------------------------------------------
-- The two packs. Only where the pack has no list yet, so an approved change is never undone by a
-- replay.
-- ---------------------------------------------------------------------------------------------
UPDATE public.countries c
SET config = coalesce(c.config, '{}'::jsonb)
             || jsonb_build_object('client', coalesce(c.config -> 'client', '{}'::jsonb)
                  || '{"payment_methods": ["card", "bank_transfer", "ussd"]}'::jsonb)
WHERE c.code = 'NG'
  AND NOT coalesce(c.config -> 'client' ? 'payment_methods', false);

UPDATE public.countries c
SET config = coalesce(c.config, '{}'::jsonb)
             || jsonb_build_object('server', coalesce(c.config -> 'server', '{}'::jsonb)
                  || '{"payment_options": "card,banktransfer,ussd"}'::jsonb)
WHERE c.code = 'NG'
  AND NOT coalesce(c.config -> 'server' ? 'payment_options', false);

UPDATE public.countries c
SET config = coalesce(c.config, '{}'::jsonb)
             || jsonb_build_object('client', coalesce(c.config -> 'client', '{}'::jsonb)
                  || '{"payment_methods": ["mobile_money", "card"],
                       "mobile_money_networks": ["MTN MoMo", "Airtel Money"]}'::jsonb)
WHERE c.code = 'RW'
  AND NOT coalesce(c.config -> 'client' ? 'payment_methods', false);

UPDATE public.countries c
SET config = coalesce(c.config, '{}'::jsonb)
             || jsonb_build_object('server', coalesce(c.config -> 'server', '{}'::jsonb)
                  || '{"payment_options": "mobilemoneyrwanda,card"}'::jsonb)
WHERE c.code = 'RW'
  AND NOT coalesce(c.config -> 'server' ? 'payment_options', false);

-- ---------------------------------------------------------------------------------------------
-- country_pack_gaps, replaced whole: two new gaps for a country that takes payments in the app,
-- everything else unchanged from 20261121120000_direct_payment_mode.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.country_pack_gaps(p_code char(2))
RETURNS text[]
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(array_agg(gap ORDER BY gap), '{}'::text[])
  FROM (
    SELECT 'cities' AS gap WHERE NOT EXISTS (
      SELECT 1 FROM public.cities c WHERE c.country_code = p_code)
    UNION ALL
    SELECT 'legal.terms' WHERE NOT EXISTS (
      SELECT 1 FROM public.legal_documents d
      WHERE d.country_code = p_code AND d.type = 'terms'
        AND d.published_at IS NOT NULL AND d.published_at <= now())
    UNION ALL
    SELECT 'legal.privacy' WHERE NOT EXISTS (
      SELECT 1 FROM public.legal_documents d
      WHERE d.country_code = p_code AND d.type = 'privacy'
        AND d.published_at IS NOT NULL AND d.published_at <= now())
    UNION ALL
    SELECT 'config.client.accepted_id_types' WHERE NOT EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND jsonb_array_length(coalesce(c.config -> 'client' -> 'accepted_id_types',
                                        '[]'::jsonb)) > 0)
    UNION ALL
    SELECT 'config.server.sms_providers' WHERE NOT EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND (NOT coalesce(c.config -> 'client' -> 'sign_in_methods' ? 'phone', true)
             OR jsonb_array_length(coalesce(c.config -> 'server' -> 'sms_providers',
                                            '[]'::jsonb)) > 0))
    UNION ALL
    SELECT 'config.server.payment_providers' WHERE NOT EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND (c.config -> 'client' ->> 'payment_mode' = 'direct'
             OR jsonb_array_length(coalesce(c.config -> 'server' -> 'payment_providers',
                                            '[]'::jsonb)) > 0))
    UNION ALL
    SELECT 'config.server.payout_providers' WHERE NOT EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND (c.config -> 'client' ->> 'payment_mode' = 'direct'
             OR jsonb_array_length(coalesce(c.config -> 'server' -> 'payout_providers',
                                            '[]'::jsonb)) > 0))
    UNION ALL
    -- A live country whose only payment provider is the development one would report a customer
    -- paid when nobody did. The Edge Function refuses it too; refusing it here means nobody has
    -- to find out that way.
    SELECT 'config.server.payment_providers.console_only' WHERE EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND coalesce(c.config -> 'client' ->> 'payment_mode', 'in_app') <> 'direct'
        AND coalesce(c.config -> 'server' -> 'payment_providers', '[]'::jsonb) = '["console"]'::jsonb)
    UNION ALL
    -- A country taking payments in the app says how its customers pay (2026-12-08): with no list
    -- the app could only guess, and Nigeria must not be offered mobile money.
    SELECT 'config.client.payment_methods' WHERE EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND coalesce(c.config -> 'client' ->> 'payment_mode', 'in_app') <> 'direct'
        AND CASE WHEN jsonb_typeof(c.config -> 'client' -> 'payment_methods') = 'array'
                 THEN jsonb_array_length(c.config -> 'client' -> 'payment_methods') = 0
                 ELSE true END)
    UNION ALL
    -- A method no app knows how to show would be offered nowhere and refused by `start_payment`.
    SELECT 'config.client.payment_methods.unknown' WHERE EXISTS (
      SELECT 1 FROM public.countries c
      CROSS JOIN LATERAL jsonb_array_elements(
        CASE WHEN jsonb_typeof(c.config -> 'client' -> 'payment_methods') = 'array'
             THEN c.config -> 'client' -> 'payment_methods' ELSE '[]'::jsonb END) m
      WHERE c.code = p_code
        AND (jsonb_typeof(m) <> 'string'
             OR NOT (m #>> '{}') = ANY (private.known_payment_methods())))
  ) gaps;
$$;

REVOKE ALL ON FUNCTION
  private.known_payment_methods(),
  private.country_offers_payment_method(char, text)
  FROM PUBLIC, anon, authenticated;
