-- Security pass 2026-12-18: ratings stop describing who did business with whom (data brief
-- item 3).
--
-- Any signed-in user could list every published rating with both parties' ids and the request
-- id. Reputation already reaches customers through `get_provider_card` (an average and a count),
-- and both apps only ever read the caller's own rating. So:
-- * `ratings_read` keeps a person's own ratings, the ratings about them once published, and the
--   scoped staff read; the platform-wide read goes.
-- * `my_rating` returns the caller's rating on a request, without party ids.
-- * `provider_reviews` returns a provider's published reviews as stars, tags, comment and date:
--   no ids, no request, no moderation detail.
-- * Tags are the six keys both apps offer, at most six, checked when a rating is written.
-- The table's column grant is left as it is: both apps select `rater_id` today, so narrowing it
-- would break them. Once they move to `my_rating`, the grant can lose the id columns.

DROP POLICY ratings_read ON public.ratings;
CREATE POLICY ratings_read ON public.ratings FOR SELECT TO authenticated
  USING (rater_id = (SELECT auth.uid())
         OR (ratee_id = (SELECT auth.uid())
             AND visible_at IS NOT NULL AND visible_at <= now()
             AND moderation_status <> 'rejected')
         OR (SELECT private.admin_may_read_request(ratings.request_id,
               ARRAY['support_agent', 'dispute_officer']::public.admin_role[])));

CREATE FUNCTION public.my_rating(p_request_id uuid)
RETURNS TABLE (
  id                uuid,
  request_id        uuid,
  direction         public.rating_direction,
  stars             smallint,
  tags              text[],
  comment           text,
  moderation_status public.moderation_status,
  visible_at        timestamptz,
  created_at        timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  RETURN QUERY
  SELECT r.id, r.request_id, r.direction, r.stars, r.tags, r.comment, r.moderation_status,
         r.visible_at, r.created_at
  FROM public.ratings r
  WHERE r.request_id = p_request_id AND r.rater_id = v_uid;
END $$;

CREATE FUNCTION public.provider_reviews(p_provider_id uuid,
                                        p_limit integer DEFAULT 20,
                                        p_before timestamptz DEFAULT NULL)
RETURNS TABLE (
  stars      smallint,
  tags       text[],
  comment    text,
  visible_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_limit integer := least(greatest(coalesce(p_limit, 20), 1), 50);
BEGIN
  -- Published and not rejected, as the read policy always required, and only what customers
  -- said about the provider: nothing that names a customer or a job.
  RETURN QUERY
  SELECT r.stars, r.tags, r.comment, r.visible_at
  FROM public.ratings r
  WHERE r.ratee_id = p_provider_id
    AND r.direction = 'customer_to_provider'
    AND r.visible_at IS NOT NULL AND r.visible_at <= now()
    AND r.moderation_status <> 'rejected'
    AND (p_before IS NULL OR r.visible_at < p_before)
  ORDER BY r.visible_at DESC
  LIMIT v_limit;
END $$;

REVOKE ALL ON FUNCTION public.my_rating(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.provider_reviews(uuid, integer, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_rating(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.provider_reviews(uuid, integer, timestamptz) TO authenticated;

-- A trigger rather than a CHECK: a CHECK would also fire when the reveal job sets `visible_at`
-- on an older row, and one old row would stop that whole batch.
CREATE FUNCTION private.ratings_tags_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF (TG_OP = 'INSERT' OR NEW.tags IS DISTINCT FROM OLD.tags)
     AND NEW.tags IS NOT NULL
     AND (cardinality(NEW.tags) > 6
          OR NOT (NEW.tags <@ ARRAY['ratingTagPunctual', 'ratingTagCareful',
                                    'ratingTagCommunicative', 'ratingTagProfessional',
                                    'ratingTagSlow', 'ratingTagRude'])) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.ratings_tags_guard() FROM PUBLIC;

CREATE TRIGGER ratings_tags_guard BEFORE INSERT OR UPDATE OF tags ON public.ratings
  FOR EACH ROW EXECUTE FUNCTION private.ratings_tags_guard();
