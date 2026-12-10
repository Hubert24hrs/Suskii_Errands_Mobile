-- Ghana, Kenya, Uganda, South Africa and Côte d'Ivoire (owner, 2026-12-09: open all four, then
-- Côte d'Ivoire the same day; data-protection and regulatory risk accepted in writing, as for
-- Rwanda). ADR-0048 extends ADR-0029 to these five. Built the way Rwanda was
-- (20261201120000, 20261201120100, 20261206130000, 20261208120200), with one difference the
-- owner asked for: they open taking payment in the app through Flutterwave (ADR-0034), which
-- Rwanda reached by configuration later.
--
-- Reference data and configuration only. Every country stays `disabled`: `beta` and `live` are
-- the admins' four-eyes approval (`propose_config_change`, RB-08), exactly as for Rwanda. What
-- this migration guarantees is that `private.country_pack_gaps` comes out empty for all five.
--
--   * XOF, exponent 0 [V: ISO 4217 list one, SIX, 2026-09-17, CcyMnrUnts 0]. CI is new; GH, KE,
--     UG and ZA have existed since 20261024150000 and are updated, not inserted.
--   * Sign-in by email and Google, as in Nigeria and Rwanda: no SMS vendor is contracted in any of
--     them, so there is nothing to put in `sms_providers`.
--   * Payment: `in_app`, `payment_providers` and `payout_providers` ["flutterwave"]. Methods are
--     only what Flutterwave's v3 documentation names without contradiction
--     (developer.flutterwave.com /docs/collections-inflow/payment-methods and
--     /docs/collections-inflow/mobile-money, read 2026-12-09, "last updated 13 September 2026"):
--       KE  M-Pesa and card, `mpesa,card` [V]
--       UG  MTN and Airtel mobile money and card, `mobilemoneyuganda,card` [V]
--       GH  card only. Flutterwave collects Ghanaian mobile money [V], but the same page spells the
--           checkout value two ways (`mobilemoneyghana` and `ghanamobilemoney`) and names the
--           networks three ways. VERIFY-IN-RESEARCH; card until a sandbox checkout settles it.
--       ZA  card only. `account` (a bank-account charge) and `1voucher` each need Flutterwave to enable
--           them on the account and bank-account refunds are "not supported" [V].
--       CI  card only. The page lists `mobilemoneyxof` and `mobilemoneyxaf` with the currencies
--           swapped between its own two tables. VERIFY-IN-RESEARCH.
--   * Payouts: Flutterwave transfers support GHS, KES, UGX, ZAR and XOF [V,
--     /docs/payout-outflow/bank-account-transfer]. Only Kenya's mobile money code is documented
--     (`MPS`, M-Pesa [V, /docs/payout-outflow/mobile-money-transfer]); the Ghanaian, Ugandan and
--     Ivorian network codes are display labels or appear only in sample payloads, so no operator
--     is configured for them and `add_payout_account` refuses a mobile money rail there until the
--     codes are settled (RB-04). Kenyan local numbers 07…/01… are normalised to 254… the way
--     Rwanda's are, so `add_payout_account` is restated whole for that one change.
--   * Withdrawal limits per country: the research packs' own figures for GH, KE, UG and ZA (their
--     `payments` block, set against each rail's transfer fee) and, for CI, which has no research
--     pack, Nigeria's converted and rounded as Rwanda's were (OD-63). All [A].
--   * Terms, privacy, the Meet guidelines and the child-safety page: the same suskiierrand.com
--     pages as Nigeria and Rwanda (owner, 2026-12-09). They are global drafts; OD-68 tracks the
--     per-country text.
--   * The SOS numbers, each sourced in docs/research/country-packs/<CC>.yaml. Only numbers read
--     on an official page, or confirmed by more than one reliable secondary source, are here.
--   * Meet follows the global rollout, as Rwanda's does (ADR-0030): no `meet.v5` country row, the
--     two Meet pages, and automatic photo approval, which is what `private.meet_country_ready`
--     asks of a country before the global row admits it.
--   * Côte d'Ivoire's service areas: Abidjan and nine other cities, Africa/Abidjan [V: tz
--     zone.tab "CI +0519-00402 Africa/Abidjan"], centres approximate [S: Wikipedia infoboxes].
--     Its app language is English (ADR-0032); French is OD-69, not a locale.
--
-- Price guardrails stay out, as everywhere (OD-23): the dev seed carries placeholders.
--
-- Replays never undo an approved change: a pack is filled only while it has no sign-in methods
-- (the mark of an untouched research pack), rows are ON CONFLICT DO NOTHING, and a legal row is
-- only rewritten while it still holds a `.invalid` placeholder.

INSERT INTO public.currencies (code, exponent, name) VALUES
  ('XOF', 0, 'West African CFA franc')
ON CONFLICT (code) DO NOTHING;

INSERT INTO public.countries
  (code, name, status, currency_code, calling_code, default_language, supported_languages,
   commission_rate_bps, config)
VALUES
  -- +225: ten-digit national numbers since 31 Jan 2021, the leading 0 kept after the country
  -- code [V: ITU-T Operational Bulletin notice for +225, reproducing ARTCI's communications].
  -- Commission at the owner's 10% (ADR-0034) rather than the column default.
  ('CI', 'Côte d''Ivoire', 'disabled', 'XOF', '225', 'en', ARRAY['en'], 1000,
   '{"client": {"accepted_id_types": ["national_id", "passport"]}, "server": {}}')
ON CONFLICT (code) DO NOTHING;

INSERT INTO public.cities (country_code, code, name, timezone, center) VALUES
  ('CI', 'abidjan',      'Abidjan',      'Africa/Abidjan', extensions.ST_GeogFromText('POINT(-4.0333 5.3167)')),
  ('CI', 'yamoussoukro', 'Yamoussoukro', 'Africa/Abidjan', extensions.ST_GeogFromText('POINT(-5.2742 6.8161)')),
  ('CI', 'bouake',       'Bouaké',       'Africa/Abidjan', extensions.ST_GeogFromText('POINT(-5.0167 7.6833)')),
  ('CI', 'daloa',        'Daloa',        'Africa/Abidjan', extensions.ST_GeogFromText('POINT(-6.4500 6.8833)')),
  ('CI', 'san-pedro',    'San-Pédro',    'Africa/Abidjan', extensions.ST_GeogFromText('POINT(-6.6333 4.7500)')),
  ('CI', 'korhogo',      'Korhogo',      'Africa/Abidjan', extensions.ST_GeogFromText('POINT(-5.6167 9.4167)')),
  ('CI', 'man',          'Man',          'Africa/Abidjan', extensions.ST_GeogFromText('POINT(-7.5500 7.4000)')),
  ('CI', 'gagnoa',       'Gagnoa',       'Africa/Abidjan', extensions.ST_GeogFromText('POINT(-5.9333 6.1333)')),
  ('CI', 'divo',         'Divo',         'Africa/Abidjan', extensions.ST_GeogFromText('POINT(-5.3667 5.8333)')),
  ('CI', 'abengourou',   'Abengourou',   'Africa/Abidjan', extensions.ST_GeogFromText('POINT(-3.4833 6.7333)'))
ON CONFLICT (country_code, code) DO NOTHING;

-- ---------------------------------------------------------------------------------------------
-- The packs. Each merges into whatever the row holds (accepted ID types since 20261024150000).
-- ---------------------------------------------------------------------------------------------
UPDATE public.countries c
SET config = coalesce(c.config, '{}'::jsonb)
             || jsonb_build_object(
                  'client', coalesce(c.config -> 'client', '{}'::jsonb)
                            || '{"payment_mode": "in_app", "sign_in_methods": ["email", "google"]}'::jsonb
                            || p.client,
                  'server', coalesce(c.config -> 'server', '{}'::jsonb)
                            || '{"payment_providers": ["flutterwave"], "payout_providers": ["flutterwave"]}'::jsonb
                            || p.server)
FROM (VALUES
-- Ghana. 112 is the single emergency number since January 2020 [S: ITU workshop, April 2026;
-- GNFS page]; police 191 and fire 192 still run alongside it [S: Ministry of the Interior and
-- GNFS pages, read via search index]; DOVVSU's helpline [V: police.gov.gh].
  ('GH', '{"payment_methods": ["card"],
    "emergency_numbers": [
      {"label_key": "emergencyGeneral", "number": "112"},
      {"label_key": "emergencyPolice",  "number": "191"},
      {"label_key": "emergencyFire",    "number": "192"},
      {"label_key": "emergencyGbv",     "number": "0551000900"}
    ]}'::jsonb,
   '{"payment_options": "card"}'::jsonb),
-- Kenya [V: Communications Authority numbering plan, April 2026]: 999 and 112, the Red Cross's
-- 1199, the GBV line 1195 and the child helpline 116.
  ('KE', '{"payment_methods": ["mobile_money", "card"],
    "mobile_money_networks": ["M-Pesa"],
    "emergency_numbers": [
      {"label_key": "emergencyGeneral",       "number": "999"},
      {"label_key": "emergencyGeneral",       "number": "112"},
      {"label_key": "emergencyAmbulance",     "number": "1199"},
      {"label_key": "emergencyGbv",           "number": "1195"},
      {"label_key": "emergencyChildHelpline", "number": "116"}
    ]}'::jsonb,
   '{"payment_options": "mpesa,card",
    "mobile_money_operators": [{"id": "mpesa", "name": "M-Pesa", "code": "MPS"}]}'::jsonb),
-- Uganda [V: Uganda Police Force homepage "Emergency: 999 / 112"; Sauti 116, Ministry of Gender,
-- child abuse and GBV, per masindi.go.ug].
  ('UG', '{"payment_methods": ["mobile_money", "card"],
    "mobile_money_networks": ["MTN MoMo", "Airtel Money"],
    "emergency_numbers": [
      {"label_key": "emergencyGeneral",       "number": "999"},
      {"label_key": "emergencyGeneral",       "number": "112"},
      {"label_key": "emergencyChildHelpline", "number": "116"}
    ]}'::jsonb,
   '{"payment_options": "mobilemoneyuganda,card"}'::jsonb),
-- South Africa [V: gov.za, Western Cape Government, justice.gov.za]: 112 from a mobile, SAPS
-- 10111, ambulance 10177, the GBV Command Centre and Childline 116.
  ('ZA', '{"payment_methods": ["card"],
    "emergency_numbers": [
      {"label_key": "emergencyGeneral",       "number": "112"},
      {"label_key": "emergencyPolice",        "number": "10111"},
      {"label_key": "emergencyAmbulance",     "number": "10177"},
      {"label_key": "emergencyGbv",           "number": "0800428428"},
      {"label_key": "emergencyChildHelpline", "number": "116"}
    ]}'::jsonb,
   '{"payment_options": "card"}'::jsonb),
-- Côte d'Ivoire [S: Government of Canada and French foreign ministry travel advice; the GSPM's
-- own "Alerte Pompier 180"; Agence Ivoirienne de Presse for 116]: police 170, fire 180, SAMU 185,
-- child helpline 116. No gouv.ci page listing them was found (VERIFY-IN-RESEARCH for a primary
-- source); 1308 for GBV is single-sourced and left out.
  ('CI', '{"payment_methods": ["card"],
    "emergency_numbers": [
      {"label_key": "emergencyPolice",        "number": "170"},
      {"label_key": "emergencyFire",          "number": "180"},
      {"label_key": "emergencyAmbulance",     "number": "185"},
      {"label_key": "emergencyChildHelpline", "number": "116"}
    ]}'::jsonb,
   '{"payment_options": "card"}'::jsonb)
) AS p (code, client, server)
WHERE c.code = p.code
  AND NOT coalesce(c.config -> 'client' ? 'sign_in_methods', false);

-- ---------------------------------------------------------------------------------------------
-- Legal pages: the same published pages as Nigeria and Rwanda, Meet's included.
-- ---------------------------------------------------------------------------------------------
INSERT INTO public.legal_documents (country_code, type, version, locale, url, published_at)
SELECT c.code, d.type, 1, 'en', d.url, now()
FROM (VALUES ('GH'), ('KE'), ('UG'), ('ZA'), ('CI')) AS c (code)
CROSS JOIN (VALUES
  ('terms',           'https://suskiierrand.com/en/legal/terms'),
  ('privacy',         'https://suskiierrand.com/en/legal/privacy'),
  ('meet_guidelines', 'https://suskiierrand.com/en/legal/meet-guidelines'),
  ('child_safety',    'https://suskiierrand.com/en/legal/child-safety')
) AS d (type, url)
ON CONFLICT (country_code, type, version, locale) DO UPDATE
  SET url = EXCLUDED.url,
      published_at = coalesce(public.legal_documents.published_at, EXCLUDED.published_at)
  WHERE public.legal_documents.url LIKE '%.invalid%';

-- ---------------------------------------------------------------------------------------------
-- Remote config: withdrawal limits [A] and Meet's automatic photo approval.
-- Minimum / one approver from / two approvers from, in minor units with each currency's exponent:
--   GHS  20 / 5,000 / 20,000              (exponent 2; GH.yaml)
--   KES  200 / 50,000 / 200,000           (exponent 2; KE.yaml: the M-Pesa transfer fee is KES 100)
--   UGX  5,000 / 2,000,000 / 8,000,000    (exponent 0; UG.yaml)
--   ZAR  100 / 10,000 / 50,000            (exponent 2; ZA.yaml)
--   XOF  500 / 200,000 / 1,000,000        (exponent 0; Nigeria's NGN 1,000 / 500,000 / 2,000,000
--                                          at roughly XOF 0.4 to the naira, rounded)
-- ---------------------------------------------------------------------------------------------
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('min_withdrawal_minor',             'GH', '2000',     true),
  ('withdrawal_single_approver_minor', 'GH', '500000',   false),
  ('withdrawal_second_approver_minor', 'GH', '2000000',  false),
  ('min_withdrawal_minor',             'KE', '20000',    true),
  ('withdrawal_single_approver_minor', 'KE', '5000000',  false),
  ('withdrawal_second_approver_minor', 'KE', '20000000', false),
  ('min_withdrawal_minor',             'UG', '5000',     true),
  ('withdrawal_single_approver_minor', 'UG', '2000000',  false),
  ('withdrawal_second_approver_minor', 'UG', '8000000',  false),
  ('min_withdrawal_minor',             'ZA', '10000',    true),
  ('withdrawal_single_approver_minor', 'ZA', '1000000',  false),
  ('withdrawal_second_approver_minor', 'ZA', '5000000',  false),
  ('min_withdrawal_minor',             'CI', '500',      true),
  ('withdrawal_single_approver_minor', 'CI', '200000',   false),
  ('withdrawal_second_approver_minor', 'CI', '1000000',  false),
  ('meet.photos.auto_approve', 'GH', 'true', true),
  ('meet.photos.auto_approve', 'KE', 'true', true),
  ('meet.photos.auto_approve', 'UG', 'true', true),
  ('meet.photos.auto_approve', 'ZA', 'true', true),
  ('meet.photos.auto_approve', 'CI', 'true', true)
ON CONFLICT (key, country_code) DO NOTHING;

-- No `meet.v5` row for any of them, so they follow the global switch. Only an untouched
-- placeholder of the shape 20261201120000 used is removed; an admin's decision stays.
DELETE FROM public.feature_flags
WHERE key = 'meet.v5' AND country_code IN ('GH', 'KE', 'UG', 'ZA', 'CI')
  AND enabled = false AND rollout_pct = 0 AND payload = '{"testers_only": true}'::jsonb;

-- ---------------------------------------------------------------------------------------------
-- add_payout_account, restated whole from 20261205120000 with one change, marked: a Kenyan
-- M-Pesa number. Flutterwave addresses it with the country code, 2547… or 2541… [V,
-- /docs/payout-outflow/mobile-money-transfer: "254700000000 or 0700000000"]; Kenyan mobiles
-- are 07… and 01… at home [S: libphonenumber KE metadata].
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.add_payout_account(
  p_idempotency_key text, p_rail public.payout_rail, p_institution_code text,
  p_institution_name text, p_account_number text, p_holder_name text,
  p_make_default boolean DEFAULT true)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_country char(2);
  v_number  text := regexp_replace(coalesce(p_account_number, ''), '[[:space:]+-]', '', 'g');
  v_bidx    bytea;
  v_shared  integer;
  v_id      uuid := gen_random_uuid();
  v_old     public.payout_accounts%ROWTYPE;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'add_payout_account',
    jsonb_build_object('rail', p_rail, 'institution_code', p_institution_code));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'payout_account_id')::uuid;
  END IF;

  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  IF v_country IS NULL THEN
    RAISE EXCEPTION 'ERR_COUNTRY_NOT_SUPPORTED' USING ERRCODE = 'P0001';
  END IF;

  -- A Nigerian account is a ten-digit NUBAN. A mobile money number is the phone number with the
  -- country's calling code, which is how Flutterwave addresses it (a Rwandan MoMo number is
  -- 2507xxxxxxxx). A leading 0 is the local form of the same number.
  IF p_rail = 'mobile_money' AND v_country = 'RW' AND v_number ~ '^0?7[0-9]{8}$' THEN
    v_number := '250' || right(v_number, 9);
  END IF;
  -- Changed (20261210130000): a Kenyan M-Pesa number at home, 07… or 01…, is 254 and nine digits.
  IF p_rail = 'mobile_money' AND v_country = 'KE' AND v_number ~ '^0?[17][0-9]{8}$' THEN
    v_number := '254' || right(v_number, 9);
  END IF;
  IF v_number !~ '^[0-9]{6,20}$'
     OR (p_rail = 'bank' AND v_country = 'NG' AND v_number !~ '^[0-9]{10}$')
     OR (p_rail = 'mobile_money' AND v_country = 'RW' AND v_number !~ '^2507[0-9]{8}$')
     OR (p_rail = 'mobile_money' AND v_country = 'KE' AND v_number !~ '^254[17][0-9]{8}$')
     OR (p_rail = 'mobile_money' AND v_number !~ '^[1-9][0-9]{8,14}$')
     OR p_institution_code IS NULL OR p_institution_code !~ '^[A-Za-z0-9]{2,20}$'
     OR p_holder_name IS NULL OR length(btrim(p_holder_name)) NOT BETWEEN 2 AND 120 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- The institution must be one this country pays out to: a bank code from the gateway's list is
  -- checked by the gateway itself, but a mobile money operator is ours to name.
  IF p_rail = 'mobile_money' AND NOT EXISTS (
       SELECT 1 FROM public.countries c,
              jsonb_array_elements(coalesce(c.config -> 'server' -> 'mobile_money_operators',
                                            '[]'::jsonb)) o
       WHERE c.code = v_country AND upper(o ->> 'code') = upper(p_institution_code)) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'mobile money operator not offered in this country';
  END IF;

  -- Five live accounts, three new ones a day: enough for anybody changing banks, too few to use
  -- this as an account-number oracle.
  IF (SELECT count(*) FROM public.payout_accounts pa
      WHERE pa.user_id = v_uid AND pa.archived_at IS NULL) >= 5
     OR (SELECT count(*) FROM public.payout_accounts pa
         WHERE pa.user_id = v_uid AND pa.created_at > now() - interval '1 day') >= 3 THEN
    RAISE EXCEPTION 'ERR_RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;

  v_bidx := private.blind_index('payout_account',
              v_country || '|' || upper(p_institution_code) || '|' || v_number);
  SELECT * INTO v_old FROM public.payout_accounts pa
  WHERE pa.user_id = v_uid AND pa.account_blind_index = v_bidx;
  IF FOUND AND v_old.archived_at IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'this account is already registered';
  END IF;
  SELECT count(DISTINCT pa.user_id)::integer INTO v_shared FROM public.payout_accounts pa
  WHERE pa.account_blind_index = v_bidx AND pa.user_id <> v_uid;

  IF v_old.id IS NOT NULL THEN
    -- The same account, archived earlier and added again: brought back rather than duplicated
    -- (one row per person and account is a constraint), and checked again from the start.
    v_id := v_old.id;
    UPDATE public.payout_accounts pa
    SET archived_at = NULL, verified_at = NULL, name_check = NULL,
        institution_name = nullif(btrim(coalesce(p_institution_name, '')), ''),
        holder_name = btrim(p_holder_name)
    WHERE pa.id = v_id;
  ELSE
    INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                        account_blind_index, account_masked, institution_code,
                                        institution_name, holder_name)
    VALUES (v_id, v_uid, v_country, p_rail,
            private.seal('payout_account', v_number, v_id::text), v_bidx,
            private.mask_tail(v_number, 4), upper(p_institution_code),
            nullif(btrim(coalesce(p_institution_name, '')), ''), btrim(p_holder_name));
  END IF;

  IF p_make_default OR NOT EXISTS (SELECT 1 FROM public.payout_accounts pa
                                   WHERE pa.user_id = v_uid AND pa.is_default) THEN
    -- Two statements: the one-default index is checked row by row, so flipping both in one
    -- UPDATE can meet the new default before the old one is cleared.
    UPDATE public.payout_accounts pa SET is_default = false
    WHERE pa.user_id = v_uid AND pa.is_default AND pa.id <> v_id;
    UPDATE public.payout_accounts pa SET is_default = true WHERE pa.id = v_id;
  END IF;

  IF v_shared > 0 THEN
    PERFORM private.raise_fraud_flag('user', v_uid::text, 'payout_account_reuse', 65::smallint,
      jsonb_build_object('other_accounts', v_shared, 'payout_account_id', v_id));
  END IF;

  -- The gateway's name enquiry confirms the account exists and whose it is. Until it answers,
  -- `verified_at` stays NULL and no payout can use it.
  PERFORM private.emit_event('payout', v_id::text, 'payout_account.registered',
    jsonb_build_object('payout_account_id', v_id, 'user_id', v_uid, 'rail', p_rail,
                       'institution_code', upper(p_institution_code), 'country_code', v_country));
  PERFORM private.audit_write('payout_account.added', 'payout_accounts', v_id::text, NULL,
    jsonb_build_object('rail', p_rail, 'institution_code', upper(p_institution_code),
                       'account_masked', private.mask_tail(v_number, 4)), NULL);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('payout_account_id', v_id));
  RETURN v_id;
END $$;
