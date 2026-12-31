-- Where the people are who choose a country (the owner, 2026-12-30; ADR-0074).
--
-- People in countries Suskii does not work in open an account for an errand at home. How many, and
-- from where, says which country to prepare next. What is wanted is the demand and not the people,
-- so what is kept is a number: on this day, so many accounts chose this country from a phone that
-- was in that one. No row, here or in the audit log, holds an account and where its phone was.
--
-- `set_first_country` is `set_initial_country` with the phone's country beside it, and an account
-- counts once: when it had no country yet, or in its first week, since an account made by email
-- brings its country along from the sign-up form. The app asks the phone, which knows the country
-- of the network it is on; the address on the internet is never looked at. `set_initial_country`
-- stays as it is for the apps that call it.

CREATE TABLE private.first_country_counts (
  day           date    NOT NULL,
  -- Where the phone was: ISO 3166-1, or `other` for a phone that did not say or made no sense.
  phone_country text    NOT NULL CHECK (phone_country ~ '^[A-Z]{2}$' OR phone_country = 'other'),
  country_code  char(2) NOT NULL REFERENCES public.countries (code),
  accounts      bigint  NOT NULL CHECK (accounts > 0),
  PRIMARY KEY (day, phone_country, country_code)
);
ALTER TABLE private.first_country_counts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.first_country_counts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON private.first_country_counts FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE private.first_country_counts IS
  'How many accounts chose a country, by day (UTC) and by the country their phone was in. Names no account. Staff read it by the month, through analytics.first_countries_monthly.';

-- A country as the count keeps it: ISO 3166-1, and XK for Kosovo, which phones report; `other` for
-- everything else.
CREATE FUNCTION private.counted_phone_country(p_value text)
RETURNS text
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT coalesce((
    SELECT t.code
    FROM string_to_table(
      'AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ '
      'BR BS BT BV BW BY BZ CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM '
      'DO DZ EC EE EG EH ER ES ET FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS '
      'GT GU GW GY HK HM HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN '
      'KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ '
      'MR MS MT MU MV MW MX MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM '
      'PN PR PS PT PW PY QA RE RO RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV '
      'SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY UZ VA VC VE VG VI '
      'VN VU WF WS XK YE YT ZA ZM ZW', ' ') AS t(code)
    WHERE t.code = upper(btrim(p_value))), 'other');
$$;
REVOKE ALL ON FUNCTION private.counted_phone_country(text)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.set_first_country(
  p_idempotency_key text, p_country_code text, p_phone_country text DEFAULT NULL,
  p_language text DEFAULT NULL)
RETURNS char(2)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_none    boolean;
  v_country char(2);
BEGIN
  -- The claim leaves the phone's country out, so that no row about an account ever holds it.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'set_first_country',
    jsonb_build_object('country_code', upper(btrim(p_country_code)), 'language', p_language));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'country_code')::char(2);
  END IF;

  SELECT p.country_code IS NULL INTO v_none
  FROM public.profiles p WHERE p.user_id = v_uid FOR UPDATE;
  -- One rule for the country itself, with its refusals: ERR_PROFILE_NOT_FOUND,
  -- ERR_COUNTRY_NOT_SUPPORTED and ERR_COUNTRY_ALREADY_SET.
  v_country := public.set_initial_country(p_country_code, p_language);

  IF v_none OR EXISTS (SELECT 1 FROM auth.users u
                       WHERE u.id = v_uid AND u.created_at > now() - interval '7 days') THEN
    -- That this account has been counted, and not as what, for as long as it could count again.
    INSERT INTO private.idempotency_keys (user_id, key, operation, request_hash, expires_at)
    VALUES (v_uid, 'first-country-counted', 'first_country_counted', sha256(''::bytea),
            now() + interval '7 days')
    ON CONFLICT (user_id, key) DO NOTHING;
    IF FOUND THEN
      INSERT INTO private.first_country_counts AS c (day, phone_country, country_code, accounts)
      VALUES ((now() AT TIME ZONE 'UTC')::date, private.counted_phone_country(p_phone_country),
              v_country, 1)
      ON CONFLICT (day, phone_country, country_code) DO UPDATE SET accounts = c.accounts + 1;
    END IF;
  END IF;

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('country_code', v_country));
  RETURN v_country;
END $$;
REVOKE ALL ON FUNCTION public.set_first_country(text, text, text, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_first_country(text, text, text, text) TO authenticated;

-- For staff, through `analytics_report('first_countries_monthly')`. By the month, because a single
-- day would hardly ever reach the number below which a report shows nothing. That number is the one
-- every report goes by (`ai.kpi_min_cell`, `private.kpi_suppress`), read here in place: a view
-- calls functions with the rights of whoever reads it, and the exporter has none on `private`.
-- `accounts` is NULL below it, which is not the same as nobody.
--
-- `day` is the last day of the month, and today while the month is running. So a running month
-- shows in the report, and the exporter, which ships complete days, takes it once, when it is over.
CREATE VIEW analytics.first_countries_monthly AS
SELECT least((date_trunc('month', f.day::timestamp) + interval '1 month - 1 day')::date,
             (now() AT TIME ZONE 'UTC')::date) AS day,
       f.country_code,
       f.phone_country,
       CASE WHEN sum(f.accounts) >= coalesce((
              SELECT CASE WHEN jsonb_typeof(rc.value) = 'number' THEN (rc.value #>> '{}')::numeric END
              FROM public.remote_config rc
              WHERE rc.key = 'ai.kpi_min_cell' AND rc.country_code IS NULL), 10)
            THEN sum(f.accounts)::bigint END AS accounts
FROM private.first_country_counts f
GROUP BY 1, 2, 3;
GRANT SELECT ON analytics.first_countries_monthly TO service_role;
INSERT INTO analytics.exports (view_name) VALUES ('first_countries_monthly')
ON CONFLICT (view_name) DO NOTHING;
