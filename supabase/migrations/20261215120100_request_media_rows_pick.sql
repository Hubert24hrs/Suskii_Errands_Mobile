-- Audit 2026-12-14 B.6, the rows. 20261214120100 closed a request's photos to every provider but
-- the picked one while the customer's pick stands. The `request_media` rows describing them stayed
-- readable to every provider who had bid: `request_media_read_own` admits a matched provider
-- through `private.is_matched_provider`, and that helper only asked whether the provider had
-- opened a negotiation. The owner's rule (2026-12-10) is that a picked request is that provider's
-- alone until the pick is released.
--
-- "Matched" still means the feed card the matrix promises, and that card leaves a provider's feed
-- while somebody else is picked. So the helper now applies the same pick test as provider_feed and
-- may_read_request_media, and the policy is unchanged; nothing else calls the helper. A pick that
-- ends in agreement is never released (release_pick only acts on an open request), so the rows
-- stay the agreed provider's, who reads them as a job participant as well.
-- Signature, volatility and grants are unchanged.

CREATE OR REPLACE FUNCTION private.is_matched_provider(p_request_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.offer_threads t
                 JOIN public.requests r ON r.id = t.request_id
                 WHERE t.request_id = p_request_id
                   AND t.provider_id = (SELECT auth.uid())
                   -- Picked by the customer for somebody else: as in provider_feed, not visible
                   -- until the pick is released.
                   AND (r.picked_thread_id IS NULL
                        OR EXISTS (SELECT 1 FROM public.offer_threads pt
                                   WHERE pt.id = r.picked_thread_id
                                     AND pt.provider_id = (SELECT auth.uid()))));
$$;
