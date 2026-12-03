-- A Meet profile is shown the first time it becomes active (found on a phone, 2026-12-03, B13).
--
-- Finishing onboarding makes a profile visible only when it is already active at that moment
-- (meet_onboarding_page `_finish`). A profile still waiting on a photo, or on its area, finished
-- hidden, and when it turned active later nothing showed it and nothing told the person: they sat
-- in nobody's deck. Activation is also the only moment that is the same for everybody, whether the
-- photo was approved by the worker (ADR-0031) or by a person.
--
-- So the first activation (newcomer_until still NULL, which this function sets exactly once) turns
-- `discoverable` on. Every later activation keeps whatever the person chose: somebody who hid
-- their profile and then changed a photo stays hidden. Leaving `active` still turns it off, as
-- before. Restated whole from 20261126120200_meet_v5_identity; only the `discoverable` line is new.
CREATE OR REPLACE FUNCTION private.meet_refresh_profile(p_profile_id uuid)
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_profile  public.meet_profiles%ROWTYPE;
  v_approved integer;
  v_any      integer;
  v_status   text;
BEGIN
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.id = p_profile_id FOR UPDATE;
  IF NOT FOUND OR v_profile.status = 'removed' THEN
    RETURN v_profile.status;
  END IF;
  SELECT (count(*) FILTER (WHERE ph.status = 'approved'))::integer,
         (count(*) FILTER (WHERE ph.status IN ('processing', 'pending_review', 'approved')))::integer
  INTO v_approved, v_any
  FROM public.meet_photos ph WHERE ph.profile_id = p_profile_id;
  v_status := CASE
    WHEN v_profile.text_moderation = 'clean' AND v_approved > 0
         AND v_profile.area_geohash IS NOT NULL THEN 'active'
    WHEN v_any > 0 THEN 'pending_review'
    ELSE 'draft' END;
  IF v_status IS DISTINCT FROM v_profile.status
     OR (v_profile.discoverable AND v_status <> 'active')
     OR (v_status = 'active' AND v_profile.newcomer_until IS NULL) THEN
    UPDATE public.meet_profiles mp
    SET status = v_status,
        discoverable = CASE
          WHEN v_status <> 'active' THEN false
          WHEN mp.newcomer_until IS NULL THEN true
          ELSE mp.discoverable END,
        newcomer_until = CASE WHEN v_status = 'active'
                              THEN coalesce(mp.newcomer_until, now() + interval '24 hours')
                              ELSE mp.newcomer_until END
    WHERE mp.id = p_profile_id;
  END IF;
  RETURN v_status;
END $$;
