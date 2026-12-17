-- Rewind across midnight (staging end-to-end run, 2026-12-17).
--
-- `meet_rewind` brings back any pass from the last `meet.rewind.window_hours` (24 by default), but
-- `meet_swipe` only accepts someone from today's set, today's Nearby list, or the likes list. A
-- pass made yesterday came back as a card that could be neither liked nor passed: every swipe on
-- it answered ERR_MEET_PROFILE_NOT_FOUND ("This profile isn't available"), to a member who had
-- just paid for Gold to get exactly that card back.
--
-- Rewind now puts the person back into today's set when they are not already in it, the same way
-- an undone pass from today returns to the deck. `private.meet_ensure_daily_set` builds today's
-- set if the member has not opened the deck yet and holds its lock for the transaction.
-- Otherwise the 20261206160000 definition.

CREATE OR REPLACE FUNCTION public.meet_rewind(p_idempotency_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_me     uuid;
  v_target uuid;
  v_set    public.meet_daily_sets%ROWTYPE;
  v_result jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  PERFORM private.meet_require_perk(v_uid, 'rewind');
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_rewind', '{}'::jsonb);
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT s.to_profile_id INTO v_target
  FROM public.meet_swipes s
  WHERE s.from_profile_id = v_me AND s.action = 'pass' AND s.pass_until <> 'infinity'
    AND s.pass_until > now()
    AND s.created_at > now() - make_interval(hours => private.meet_cfg_int(
          'meet.rewind', 'window_hours', 24, 1, 168))
  ORDER BY s.created_at DESC
  LIMIT 1
  FOR UPDATE;
  IF v_target IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_NOTHING_TO_REWIND' USING ERRCODE = 'P0001';
  END IF;
  DELETE FROM public.meet_swipes s WHERE s.from_profile_id = v_me AND s.to_profile_id = v_target;

  v_set := private.meet_ensure_daily_set(v_uid);
  UPDATE public.meet_daily_sets s
  SET acted = array_remove(s.acted, v_target),
      -- A pass from an earlier day: today's set never held them, and meet_swipe would refuse.
      -- Candidates first, as the deck shows them; Nearby (cap 500) only if the deck is full.
      candidates = CASE
        WHEN v_target = ANY (s.candidates || s.spotlight || s.nearby) THEN s.candidates
        WHEN cardinality(s.candidates) < 40 THEN s.candidates || v_target
        ELSE s.candidates END,
      nearby = CASE
        WHEN v_target = ANY (s.candidates || s.spotlight || s.nearby) THEN s.nearby
        WHEN cardinality(s.candidates) < 40 THEN s.nearby
        ELSE s.nearby || v_target END
  WHERE s.user_id = v_uid AND s.set_date = v_set.set_date;

  v_result := jsonb_build_object(
    'profile_id', v_target,
    'card', CASE WHEN private.meet_may_view(v_me, v_target) THEN private.meet_card(v_me, v_target, 'full') END);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;
REVOKE ALL ON FUNCTION public.meet_rewind(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.meet_rewind(text) TO authenticated;
