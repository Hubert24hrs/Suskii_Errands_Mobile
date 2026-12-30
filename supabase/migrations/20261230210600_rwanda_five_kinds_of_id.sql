-- The provider's ID in one form (ADR-0070), part 8: the kinds of ID Rwanda takes.
--
-- The card of a foreign resident and the card of a refugee join the three the list holds, at its
-- end. All three cards of the national register count as one identity (20261230210050).
--
-- No length is asked of their numbers beyond the 4 to 40 characters every ID has. The new digital
-- ID has another number than the cards it replaces, and its holder may show a token in its place.
--
-- Written as for Nigeria: the list alone, and only where it still is the one this replaces.
DO $$
DECLARE
  v_old constant jsonb := '["national_id", "passport", "drivers_licence"]';
BEGIN
  UPDATE public.countries c
  SET config = jsonb_set(c.config, '{client,accepted_id_types}',
                         '["national_id", "passport", "drivers_licence", "resident_id", "refugee_id"]')
  WHERE c.code = 'RW'
    AND c.config #> '{client,accepted_id_types}' @> v_old
    AND c.config #> '{client,accepted_id_types}' <@ v_old;
  IF NOT FOUND THEN
    RAISE NOTICE 'the kinds of ID in the Rwandan pack are not the ones this replaces, and stay';
  END IF;
END $$;
