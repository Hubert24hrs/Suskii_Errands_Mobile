-- The provider's ID in one form (ADR-0070), part 1: the legal name and the birth date as the ID
-- shows them, and the switch that says whether the apps ask for them.
--
-- An officer checks the number against a photo of the ID. With the name and the birth date beside
-- them, the officer checks the person as well. Both sit on the number's own row and are sealed the
-- way the number is (ADR-0007), so whatever happens to the number happens to them too: a refusal
-- takes all of it off file, and nobody reads one without the other being written down.
--
-- The apps ask only while `kyc.id_details` is on. It starts off, and while it is off nothing that
-- is sent for these answers is kept (`submit_identity`, 20261230210100).

ALTER TABLE kyc.identity_documents
  ADD COLUMN first_name_ciphertext    bytea,
  ADD COLUMN last_name_ciphertext     bytea,
  ADD COLUMN date_of_birth_ciphertext bytea,
  -- One form, one answer: all three or none.
  ADD CONSTRAINT identity_documents_details_whole CHECK (
    num_nulls(first_name_ciphertext, last_name_ciphertext, date_of_birth_ciphertext) IN (0, 3));

-- The index key makes the keyed fingerprint by which a repeated request is recognised. No column
-- holds it: nobody can be looked up by a name or a birth date.
SELECT private.create_field_data_key(c)
FROM unnest(ARRAY['identity_details', 'bidx_identity_details']) AS c;

INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible) VALUES
  ('kyc.id_details', NULL, false, 100, true)
ON CONFLICT DO NOTHING;

-- Whether this person is asked. Read the way `get_bootstrap` reads a flag for the apps: were the
-- two to differ, the form would leave out what the server then insists on.
CREATE FUNCTION private.id_details_asked(p_user uuid, p_country char(2))
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce((
    SELECT f.enabled AND private.flag_on_for(f.key, f.rollout_pct, p_user)
    FROM public.feature_flags f
    WHERE f.key = 'kyc.id_details' AND f.client_visible
      AND (f.country_code IS NULL OR f.country_code = p_country)
    ORDER BY f.country_code NULLS LAST
    LIMIT 1), false);
$$;
REVOKE ALL ON FUNCTION private.id_details_asked(uuid, char)
  FROM PUBLIC, anon, authenticated, service_role;

-- A text without the characters that show nothing. They come along with a keyboard or a copied
-- text. They go, so that what is kept and compared is what can be read.
CREATE FUNCTION private.without_invisible(p_value text)
RETURNS text
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT regexp_replace(p_value,
    '[\u00AD\u034F\u061C\u115F\u1160\u17B4\u17B5\u180B-\u180F\u200B-\u200F\u202A-\u202E'
    '\u2060-\u206F\u3164\uFE00-\uFE0F\uFEFF\uFFA0]', '', 'g');
$$;
REVOKE ALL ON FUNCTION private.without_invisible(text)
  FROM PUBLIC, anon, authenticated, service_role;

-- A name as it is kept, or NULL when it is none: 1 to 80 characters, letters of any language with
-- their marks, spaces, hyphens and apostrophes. The collation is named, because which characters
-- are letters would otherwise depend on the computer.
CREATE FUNCTION private.legal_name(p_value text)
RETURNS text
LANGUAGE plpgsql IMMUTABLE
SET search_path = ''
AS $$
DECLARE
  v_name text COLLATE pg_catalog."und-x-icu";
BEGIN
  -- A name made of nothing that can be read is no name.
  v_name := private.without_invisible(normalize(p_value, NFC));
  -- The printed apostrophe and hyphen are the typed ones.
  v_name := translate(v_name, U&'\2018\2019\02BC\FF07\2010\2011', '''''''''--');
  v_name := btrim(regexp_replace(v_name, '[[:space:]]+', ' ', 'g'));

  IF v_name IS NULL OR length(v_name) NOT BETWEEN 1 AND 80
     OR v_name !~ '[[:alpha:]]'
     -- The range holds the marks of the scripts that write vowels and tones as signs of their
     -- own. The digits and punctuation in it are refused with the rest.
     OR v_name !~ '^[[:alpha:]\u0300-\u1FFF '' -]+$'
     OR translate(v_name, ' ''-', '') ~ '[[:digit:][:punct:]]' THEN
    RETURN NULL;
  END IF;
  RETURN v_name;
END $$;
REVOKE ALL ON FUNCTION private.legal_name(text) FROM PUBLIC, anon, authenticated, service_role;

-- The three answers, cleaned, or a refusal whose DETAIL names the answer and never repeats it.
CREATE FUNCTION private.check_id_details(
  p_user uuid, p_first_name text, p_last_name text, p_date_of_birth date)
RETURNS TABLE (first_name text, last_name text, date_of_birth date)
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
BEGIN
  first_name := private.legal_name(p_first_name);
  IF first_name IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'first_name';
  END IF;
  last_name := private.legal_name(p_last_name);
  IF last_name IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'last_name';
  END IF;
  -- A provider is an adult, on the calendar of the place they live in. `infinity` is a date to
  -- PostgreSQL and has no age.
  IF isfinite(p_date_of_birth) THEN
    IF private.meet_age_on(p_date_of_birth, private.meet_local_today(p_user))
         BETWEEN 18 AND 100 THEN
      date_of_birth := p_date_of_birth;
    END IF;
  END IF;
  IF date_of_birth IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'date_of_birth';
  END IF;
  RETURN NEXT;
END $$;
REVOKE ALL ON FUNCTION private.check_id_details(uuid, text, text, date)
  FROM PUBLIC, anon, authenticated, service_role;
