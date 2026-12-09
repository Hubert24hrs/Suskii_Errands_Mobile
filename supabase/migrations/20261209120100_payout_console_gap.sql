-- Payouts through the test gateway block go-live too (owner, 2026-12-09: payments and payouts go
-- through Flutterwave in Nigeria, Rwanda and every country added later, never the test gateway).
-- country_pack_gaps already refused a country whose only payment provider is `console`; a country
-- whose only payout provider is `console` now shows `config.server.payout_providers.console_only`.
-- The function is otherwise the 20261208120200 definition, unchanged.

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
    -- The same for payouts (owner, 2026-12-09: money goes through Flutterwave in every country,
    -- never the test gateway): a provider would be told they were paid when nobody paid them.
    SELECT 'config.server.payout_providers.console_only' WHERE EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND coalesce(c.config -> 'client' ->> 'payment_mode', 'in_app') <> 'direct'
        AND coalesce(c.config -> 'server' -> 'payout_providers', '[]'::jsonb) = '["console"]'::jsonb)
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
