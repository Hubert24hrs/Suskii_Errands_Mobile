-- The `meet-subscription` sync throttle is claimed before RevenueCat is asked (review, 2026-12-08).
--
-- The throttle read the newest `meet_subscriptions.checked_at`. A row exists only for an entitlement
-- RevenueCat has listed, so a member who never subscribed, which is most of them, had nothing to
-- read, and every sync of theirs called RevenueCat. The project has one v2 key, and the webhook's
-- re-read uses it too. One signed-in account in a loop could spend the key's per-minute limit, and
-- while it did, paying members' syncs answered 503 and the webhook's re-reads failed. The check
-- also ran before the call and the write after it, so parallel requests all got through.
--
-- The slot is now on the billing customer row, which every caller has or is given. It is taken
-- first, whatever RevenueCat then answers, so an empty or failed sync spends it like any other.
-- The row lock orders concurrent claims, so of several requests inside the window exactly one
-- goes through. Many accounts together can still reach the key's limit, as with `geocode`'s
-- per-account quota.

ALTER TABLE public.meet_billing_customers ADD COLUMN last_sync_at timestamptz;

-- The caller's customer id, minted on first use, when a sync may go ahead; NULL within ten seconds
-- of the last claim. Only `service_role` may claim, for the user whose session the function has
-- verified, so a client can neither take another person's slot nor reset its own.
CREATE FUNCTION public.gateway_meet_claim_sync(p_user uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_ref uuid;
BEGIN
  IF p_user IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.meet_billing_customers (user_id) VALUES (p_user)
  ON CONFLICT (user_id) DO NOTHING;
  UPDATE public.meet_billing_customers c SET last_sync_at = now()
  WHERE c.user_id = p_user
    AND (c.last_sync_at IS NULL OR c.last_sync_at <= now() - interval '10 seconds')
  RETURNING c.customer_ref INTO v_ref;
  RETURN v_ref;
END $$;
REVOKE ALL ON FUNCTION public.gateway_meet_claim_sync(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_meet_claim_sync(uuid) TO service_role;
