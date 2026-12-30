-- The provider's ID in one form (ADR-0070), part 6: the kinds of ID Nigeria takes.
--
-- The owner, 2026-12-30: the National Identification Number, the international passport and the
-- driver's licence, in this order. The BVN and the voter's card leave the list.
--
-- The list says what can be sent from now on. What is on file under a kind that left it stays as
-- it is: its owner sees it, an officer decides it, and an approval keeps standing. Somebody whose
-- BVN or voter's card is refused sends one of the three.
--
-- Only the list is written. A change of the pack replaces the whole `client` object, and the
-- emergency numbers, the ways to sign in and the ways to pay sit beside it. And only where the
-- list still is the one it replaces, in whatever order: a list that was changed by hand is
-- somebody's decision and stays.
DO $$
DECLARE
  v_old constant jsonb := '["nin", "bvn", "voters_card", "drivers_licence", "passport"]';
BEGIN
  UPDATE public.countries c
  SET config = jsonb_set(c.config, '{client,accepted_id_types}',
                         '["nin", "passport", "drivers_licence"]')
  WHERE c.code = 'NG'
    AND c.config #> '{client,accepted_id_types}' @> v_old
    AND c.config #> '{client,accepted_id_types}' <@ v_old;
  IF NOT FOUND THEN
    RAISE NOTICE 'the kinds of ID in the Nigerian pack are not the ones this replaces, and stay';
  END IF;
END $$;
