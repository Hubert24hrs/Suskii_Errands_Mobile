-- A business provider is shown to the customer by its business name (owner test, 2026-12-10):
-- `rank_offers` ("Help me choose") named the owner, Chidi Okafor, for an offer from Okafor Swift
-- Logistics Ltd. Same function as 20261024130000_nearest_first, one column changed; CREATE OR
-- REPLACE keeps its grants.

CREATE OR REPLACE FUNCTION public.rank_offers(p_request_id uuid)
RETURNS TABLE (offer_id uuid, provider_id uuid, display_name text, amount_minor bigint,
               currency char(3), score numeric, rating_avg_milli integer, rating_count integer,
               completion_rate_bps integer, factors jsonb, distance_km numeric)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_min    bigint;
  v_max    bigint;
  v_pickup extensions.geography;
BEGIN
  SELECT r.pickup_point INTO v_pickup FROM public.requests r
  WHERE r.id = p_request_id AND r.customer_id = v_uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  SELECT min(o.amount_minor), max(o.amount_minor) INTO v_min, v_max
  FROM public.offers o
  WHERE o.request_id = p_request_id AND o.status IN ('pending', 'countered');

  RETURN QUERY
  SELECT o.id, o.provider_id, coalesce(nullif(btrim(pp.business_name), ''), p.display_name), o.amount_minor, o.currency,
         round(
           0.5 * CASE WHEN v_max = v_min THEN 1.0
                      ELSE (v_max - o.amount_minor)::numeric / (v_max - v_min) END
         + 0.3 * CASE WHEN pp.rating_count = 0 THEN 0.6
                      ELSE pp.rating_avg_milli / 5000.0 END
         + 0.2 * (pp.completion_rate_bps / 10000.0), 4),
         pp.rating_avg_milli, pp.rating_count, pp.completion_rate_bps,
         jsonb_build_object(
           'cheapest', o.amount_minor = v_min,
           'offers_compared', (SELECT count(*) FROM public.offers o2
                               WHERE o2.request_id = p_request_id
                                 AND o2.status IN ('pending', 'countered')),
           'new_provider', pp.rating_count = 0),
         -- From the provider's last fix in the past 30 minutes to the customer's own pickup, in
         -- half-kilometre steps and never below 0.5: how far, not where.
         (SELECT greatest(round((extensions.ST_Distance(l.pos, v_pickup) / 500)::numeric) * 0.5,
                          0.5)
          FROM public.provider_live_location l
          WHERE l.provider_id = o.provider_id AND v_pickup IS NOT NULL
            AND l.updated_at > now() - interval '30 minutes')
  FROM public.offers o
  JOIN public.profiles p ON p.user_id = o.provider_id
  JOIN public.provider_profiles pp ON pp.user_id = o.provider_id
  WHERE o.request_id = p_request_id AND o.status IN ('pending', 'countered')
  ORDER BY 6 DESC, o.amount_minor;
END $$;
