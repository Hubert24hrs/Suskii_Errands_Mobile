-- The provider's ID in one form (ADR-0070), part 2: when two IDs are one.
--
-- One identity, one account: a document whose country, kind and number are on file already belongs
-- to somebody. Two things that rule could not know:
--
--   * Which country issued it. A passport and a driver's licence go abroad with their holder, and
--     every document was filed under the country of the account. The person can now name the
--     country (`submit_identity`, in the next migration). What is on file from before keeps the
--     account's, and says that nobody was asked. The account's country is kept beside the one
--     that was named, because the holder can move.
--   * That Rwanda numbers the cards of its citizens, of foreign residents and of refugees in one
--     register. The same number on another of these three cards is the same identity.

-- The two letters of a country, or NULL when there is no such country: ISO 3166-1, and XK, under
-- which Kosovo issues passports. `public.countries` holds only the countries Suskii has a pack for.
CREATE FUNCTION private.iso_country_code(p_value text)
RETURNS char(2)
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT t.code::char(2)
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
  WHERE t.code = upper(btrim(p_value));
$$;
REVOKE ALL ON FUNCTION private.iso_country_code(text)
  FROM PUBLIC, anon, authenticated, service_role;

-- The register a kind of ID takes its number from, by the name of the kind that stands for it.
-- For every kind but Rwanda's three that is the kind itself. The kind on file stays the one the
-- person chose, because an officer compares it with the photo. A change of this function reaches
-- the documents that are on file only when their rows are written again.
CREATE FUNCTION private.id_register(p_country char(2), p_id_type text)
RETURNS text
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN p_country = 'RW' AND p_id_type IN ('national_id', 'resident_id', 'refugee_id')
              THEN 'national_id' ELSE p_id_type END;
$$;
REVOKE ALL ON FUNCTION private.id_register(char, text)
  FROM PUBLIC, anon, authenticated, service_role;

ALTER TABLE kyc.identity_documents
  DROP CONSTRAINT identity_documents_issuing_country_fkey,
  ADD CONSTRAINT identity_documents_issuing_country_check CHECK (issuing_country ~ '^[A-Z]{2}$'),
  ADD COLUMN issuing_country_given boolean NOT NULL DEFAULT false,
  -- The country of the account when the ID was sent. NULL on what is on file from before, where
  -- it is the issuing country.
  ADD COLUMN account_country char(2),
  ADD COLUMN register text NOT NULL
    GENERATED ALWAYS AS (private.id_register(issuing_country, id_type)) STORED,
  DROP CONSTRAINT identity_documents_issuing_country_id_type_id_number_blind__key,
  -- The number first: a document is looked for by its number.
  ADD CONSTRAINT identity_documents_one_account
    UNIQUE (id_number_blind_index, register, issuing_country);
