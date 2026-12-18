-- Security pass 2026-12-18: the provider feed no longer measures from the exact pickup (data
-- brief item 1).
--
-- The feed card has always shown the pickup rounded to two decimal places (about a kilometre),
-- because the exact address is revealed only once the job is paid (R-05, audit V.1). The distance,
-- the radius filter and the ordering were still computed from the exact point. All three now use
-- the rounded point, the radius is whole kilometres (1 to 50), and `distance_m` is returned in
-- 500 m bands with a 500 m floor, as `rank_offers` already bands distances for customers.
-- The signature and the column set are unchanged, so every client keeps working.

-- Replaced from 20261210190000_pick_and_negotiate.sql. Distance, radius and order are all
-- computed from the pickup snapped to the same two-decimal grid the card already shows, the
-- radius moves in whole kilometres, and the distance comes back in half-kilometre bands (audit
-- 2026-12-18). The exact pickup is the customer's to reveal at payment (R-05).
CREATE OR REPLACE FUNCTION public.provider_feed(p_limit integer DEFAULT 20,
                                                p_radius_m integer DEFAULT 5000)
RETURNS TABLE (
  request_id             uuid,
  category_key           text,
  is_custom_category     boolean,
  custom_category_label  text,
  description            text,
  urgency                public.urgency,
  pickup_area            text,
  pickup_approx_lat      double precision,
  pickup_approx_lng      double precision,
  has_destination        boolean,
  destination_approx_lat double precision,
  destination_approx_lng double precision,
  distance_m             integer,
  media_paths            text[],
  scheduled_at           timestamptz,
  preferred_price_minor  bigint,
  item_float_minor       bigint,
  currency               char(3),
  created_at             timestamptz,
  expires_at             timestamptz,
  already_offered        boolean
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_country char(2);
  v_origin  extensions.geography(Point, 4326);
  v_limit   integer := least(greatest(coalesce(p_limit, 20), 1), 100);
  v_radius  integer := least(greatest(ceil(coalesce(p_radius_m, 5000) / 1000.0)::integer * 1000,
                                       1000), 50000);
  v_vehicle public.vehicle_type;
BEGIN
  PERFORM private.require_active_provider(v_uid);
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  SELECT pp.vehicle_type INTO v_vehicle FROM public.provider_profiles pp WHERE pp.user_id = v_uid;

  SELECT l.pos INTO v_origin FROM public.provider_live_location l
  WHERE l.provider_id = v_uid AND l.updated_at > now() - interval '10 minutes';
  IF v_origin IS NULL THEN
    SELECT c.center INTO v_origin
    FROM public.provider_service_areas psa
    JOIN public.cities c ON c.id = psa.city_id
    WHERE psa.provider_id = v_uid AND c.center IS NOT NULL
    ORDER BY psa.created_at
    LIMIT 1;
  END IF;
  IF v_origin IS NULL THEN
    RAISE EXCEPTION 'ERR_LOCATION_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;

  RETURN QUERY
  SELECT r.id,
         sc.key,
         r.is_custom_category,
         r.custom_category_label,
         r.description,
         r.urgency,
         ci.name,
         round(extensions.ST_Y(r.pickup_point::extensions.geometry)::numeric, 2)::double precision,
         round(extensions.ST_X(r.pickup_point::extensions.geometry)::numeric, 2)::double precision,
         r.destination_point IS NOT NULL OR r.destination_label IS NOT NULL,
         round(extensions.ST_Y(r.destination_point::extensions.geometry)::numeric, 2)::double precision,
         round(extensions.ST_X(r.destination_point::extensions.geometry)::numeric, 2)::double precision,
         -- Half-kilometre bands from the snapped point, never less than one band.
         (greatest(round((extensions.ST_Distance(s.pt, v_origin) / 500)::numeric), 1) * 500)::integer,
         (SELECT coalesce(array_agg(rm.storage_path ORDER BY rm.created_at), '{}'::text[])
          FROM public.request_media rm WHERE rm.request_id = r.id),
         r.scheduled_at,
         r.preferred_price_minor,
         r.item_float_minor,
         r.currency,
         r.created_at,
         r.expires_at,
         EXISTS (SELECT 1 FROM public.offer_threads t
                 WHERE t.request_id = r.id AND t.provider_id = v_uid)
  FROM public.requests r
  -- The pickup as the card shows it. Nothing below reads the exact point except the index-friendly
  -- prefilter, whose wider radius cannot change which cards come back.
  CROSS JOIN LATERAL (SELECT extensions.ST_SetSRID(extensions.ST_MakePoint(
               round(extensions.ST_X(r.pickup_point::extensions.geometry)::numeric, 2)::double precision,
               round(extensions.ST_Y(r.pickup_point::extensions.geometry)::numeric, 2)::double precision),
             4326)::extensions.geography AS pt) s
  JOIN public.service_categories sc ON sc.id = r.category_id
  LEFT JOIN public.cities ci ON ci.id = r.city_id
  WHERE r.status IN ('published', 'offers_received', 'negotiating')
    AND r.country_code = v_country
    AND r.customer_id <> v_uid
    AND (r.expires_at IS NULL OR r.expires_at > now())
    AND r.pickup_point IS NOT NULL
    AND EXISTS (SELECT 1 FROM public.provider_services ps
                WHERE ps.provider_id = v_uid
                  AND ps.category_id = ANY (private.category_family(r.category_id)))
    -- Picked by the customer for somebody else: not there until the pick is released.
    AND (r.picked_thread_id IS NULL
         OR EXISTS (SELECT 1 FROM public.offer_threads t
                    WHERE t.id = r.picked_thread_id AND t.provider_id = v_uid))
    -- Blocked either way: the request is simply not there, rather than there and unbiddable.
    AND NOT private.is_blocked_pair(r.customer_id, v_uid)
    -- And nothing whose pickup sits in a zone this provider's vehicle may not enter (BU-09).
    AND private.vehicle_allowed_at(r.pickup_point, v_vehicle)
    -- Snapping moves a point at most ~790 m, so this superset keeps the spatial index in play.
    AND extensions.ST_DWithin(r.pickup_point, v_origin, v_radius + 1000)
    AND extensions.ST_DWithin(s.pt, v_origin, v_radius)
  ORDER BY extensions.ST_Distance(s.pt, v_origin), r.created_at
  LIMIT v_limit;
END $$;
