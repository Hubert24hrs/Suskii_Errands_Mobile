-- Audit 2026-12-14 B.6, the rows. 20261214120100 closed a request's photos to every provider but
-- the picked one while the customer's pick stands. The `request_media` rows describing them stayed
-- readable to every provider who had bid: `request_media_read_own` admits a matched provider
-- through `private.is_matched_provider`, and that helper only asked whether the provider had
-- opened a negotiation. The owner's rule (2026-12-10) is that a picked request is that provider's
-- alone until the pick is released; the matrix gives a provider the media "via feed card".
--
-- Copying the pick test into the helper would have made a third copy of the feed's rule, and the
-- two that existed (provider_feed, may_read_request_media) already disagreed:
--   * the photo check asked for the request's own service, while the feed has shown related
--     services since 20261210190000, so a related provider's card had photos it could not load;
--     nor did it ever learn the feed's blocks, vehicle zones or unswept expiry;
--   * and a test on `picked_thread_id` alone is not enough: nothing clears a pick when the request
--     closes during one (another bid accepted, a cancellation, an expiry), so the stale holder
--     would go on reading the rows of a closed request whose photos are refused to them.
--
-- So the card is one function, `private.feed_card_visible`, and both the photo check and the
-- matched-provider test ask it. The row and the object it describes agree by construction:
--   * a provider reads the photo while the card is theirs, and the row too once they have bid on
--     it. Never before: a row is a table select, and the market must not be enumerable (RLS
--     matrix §5);
--   * the card exists only while the request is open, so once it closes a provider who is not
--     on the job reads neither, whatever the pick was doing. 44_participant_reads asserted the
--     opposite for a losing bidder's row since V.1, whose own aim was that the table and the
--     bucket agree; the bucket never served that bidder. No client reads these rows without first
--     reading the request, which a losing bidder cannot.
-- Participants, super admin and ticket- and case-scoped staff keep their clauses; the policies are
-- unchanged. provider_feed keeps its own copy inline, because it ranks a whole country's open
-- requests by distance; 111_request_media_pick_test asserts card, photo and row together in every
-- state it walks through.
--
-- Found in review, in the same pick: decline_offer stores the caller's reason code, and
-- offers_release_pick skipped the two reasons the server writes when an acceptance or a closed
-- request ends a pick. A picked provider who declined with "sibling_accepted" kept the pick
-- standing with nothing live in it, hiding the request from every other provider until the
-- customer released it by hand or the request expired. The server writes those reasons only
-- together with `expired`, which no caller can set, so the skip now asks for both.
--
-- Signatures, volatility, SECURITY DEFINER, search_path and grants of the replaced functions are
-- unchanged.

-- Everything provider_feed asks of a request except distance, for the calling provider.
CREATE FUNCTION private.feed_card_visible(p_request_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.requests r
    JOIN public.profiles p ON p.user_id = (SELECT auth.uid())
    JOIN public.provider_profiles pp ON pp.user_id = p.user_id
    WHERE r.id = p_request_id
      AND r.status IN ('published', 'offers_received', 'negotiating')
      AND r.country_code = p.country_code
      AND r.customer_id <> p.user_id
      AND (r.expires_at IS NULL OR r.expires_at > now())
      AND r.pickup_point IS NOT NULL
      AND EXISTS (SELECT 1 FROM public.provider_services ps
                  WHERE ps.provider_id = p.user_id
                    AND ps.category_id = ANY (private.category_family(r.category_id)))
      -- Picked by the customer for somebody else: not there until the pick is released.
      AND (r.picked_thread_id IS NULL
           OR EXISTS (SELECT 1 FROM public.offer_threads t
                      WHERE t.id = r.picked_thread_id AND t.provider_id = p.user_id))
      AND NOT private.is_blocked_pair(r.customer_id, p.user_id)
      AND private.vehicle_allowed_at(r.pickup_point, pp.vehicle_type)
      AND private.is_active_provider(p.user_id));
$$;

-- Only ever called from the SECURITY DEFINER functions below, which run as its owner.
REVOKE ALL ON FUNCTION private.feed_card_visible(uuid) FROM PUBLIC, anon, authenticated;

-- "Matched": the provider has bid on the request and its card is still theirs to see.
CREATE OR REPLACE FUNCTION private.is_matched_provider(p_request_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.offer_threads t
                 WHERE t.request_id = p_request_id
                   AND t.provider_id = (SELECT auth.uid()))
     AND private.feed_card_visible(p_request_id);
$$;

-- Latest definition was in 20261214120100; the feed branch now asks the card.
CREATE OR REPLACE FUNCTION private.may_read_request_media(p_name text)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.request_media rm
    JOIN public.jobs j ON j.request_id = rm.request_id
    WHERE rm.storage_path = p_name
      AND (j.provider_id = (SELECT auth.uid()) OR j.worker_id = (SELECT auth.uid())))
      OR EXISTS (
    SELECT 1 FROM public.request_media rm
    WHERE rm.storage_path = p_name
      AND private.feed_card_visible(rm.request_id));
$$;

-- Latest definition was in 20261210190000; only the reason test changes.
CREATE OR REPLACE FUNCTION private.offers_release_pick()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF OLD.status = 'pending'
     AND NEW.status IN ('declined', 'withdrawn', 'expired')
     -- An acceptance or a closed request ends the pick another way. Only the server sets
     -- `expired`, and these reasons only with it; a decline's reason is the caller's own text.
     AND NOT (NEW.status = 'expired'
              AND (coalesce(NEW.status_reason, '') LIKE 'request\_%'
                   OR coalesce(NEW.status_reason, '') = 'sibling_accepted'))
     AND EXISTS (SELECT 1 FROM public.requests r
                 WHERE r.id = NEW.request_id AND r.picked_thread_id = NEW.thread_id)
     -- A thread that still has a live offer (the other side answered) is still negotiating.
     AND NOT EXISTS (SELECT 1 FROM public.offers o
                     WHERE o.thread_id = NEW.thread_id AND o.status = 'pending'
                       AND o.id <> NEW.id) THEN
    PERFORM private.release_pick(NEW.request_id, 'offer_' || NEW.status::text);
  END IF;
  RETURN NULL;
END $$;
