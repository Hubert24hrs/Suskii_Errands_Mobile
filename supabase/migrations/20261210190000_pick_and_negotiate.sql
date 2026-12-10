-- Pick, then negotiate (owner brief and decisions, 2026-12-10).
--
--   * Publishing tells every verified provider of the service, or of a related one, within the
--     country's widest search radius, online or not. Before this only providers online in the
--     last two minutes heard, at most twenty, and the search stopped at the first ring with
--     anybody in it.
--   * The customer picks one bid by countering it. From then the request is that provider's
--     alone: it leaves every other provider's feed, and nobody else may bid or counter
--     (ERR_REQUEST_ON_HOLD). The other bids are frozen, not lost.
--   * Accepting any bid still ends everything, as before.
--   * A pick that fails (the picked side declines or withdraws, a turn runs out, or the customer
--     chooses another) is released: the request is visible again, the frozen bids come back with
--     a fresh clock, and the providers who bid are told.
--   * A turn keeps each service's own length (owner, 2026-12-10: the existing 10/15/30-minute
--     mix stays), five rounds as before.
--   * Related services are a list per service, kept by a super admin.

-- ---------------------------------------------------------------------------
-- Related services. Stored both ways, so "is B related to A" is one lookup.
-- ---------------------------------------------------------------------------
CREATE TABLE public.service_category_related (
  category_id uuid NOT NULL REFERENCES public.service_categories (id) ON DELETE CASCADE,
  related_id  uuid NOT NULL REFERENCES public.service_categories (id) ON DELETE CASCADE,
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (category_id, related_id),
  CHECK (category_id <> related_id)
);
CREATE INDEX service_category_related_related ON public.service_category_related (related_id);
ALTER TABLE public.service_category_related ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.service_category_related FORCE ROW LEVEL SECURITY;
GRANT SELECT ON public.service_category_related TO authenticated;
GRANT ALL ON public.service_category_related TO service_role;
CREATE POLICY service_category_related_read ON public.service_category_related
  FOR SELECT TO authenticated USING (true);

INSERT INTO public.service_category_related (category_id, related_id)
SELECT a.id, b.id
FROM (VALUES
  ('errands_delivery', 'shopping'), ('errands_delivery', 'document_delivery'),
  ('errands_delivery', 'food_pickup'), ('errands_delivery', 'personal_assistance'),
  ('shopping', 'food_pickup'), ('shopping', 'personal_assistance'),
  ('moving', 'transportation'),
  ('repairs', 'plumbing'), ('repairs', 'electrical'), ('repairs', 'carpentry'),
  ('event_assistance', 'catering'), ('event_assistance', 'photography')
) AS pair(a_key, b_key)
JOIN public.service_categories a ON a.key = pair.a_key
JOIN public.service_categories b ON b.key = pair.b_key
ON CONFLICT DO NOTHING;
-- The join above writes a -> b; the reverse direction:
INSERT INTO public.service_category_related (category_id, related_id)
SELECT related_id, category_id FROM public.service_category_related
ON CONFLICT DO NOTHING;

-- The service and everything related to it.
CREATE FUNCTION private.category_family(p_category_id uuid)
RETURNS uuid[]
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT array_append(coalesce(array_agg(r.related_id), '{}'::uuid[]), p_category_id)
  FROM public.service_category_related r
  WHERE r.category_id = p_category_id;
$$;

-- A super admin replaces a service's related list. Both directions are kept in step.
CREATE FUNCTION public.set_related_categories(
  p_idempotency_key text, p_category_key text, p_related_keys text[])
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_category uuid;
  v_related  uuid[];
  v_count    integer;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'set_related_categories',
    jsonb_build_object('category', p_category_key, 'related', p_related_keys));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'count')::integer;
  END IF;

  SELECT c.id INTO v_category FROM public.service_categories c WHERE c.key = p_category_key;
  IF v_category IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT coalesce(array_agg(c.id), '{}'::uuid[]) INTO v_related
  FROM public.service_categories c
  WHERE c.key = ANY (coalesce(p_related_keys, '{}'::text[])) AND c.id <> v_category;
  IF cardinality(v_related) <> cardinality(ARRAY(
       SELECT DISTINCT k FROM unnest(coalesce(p_related_keys, '{}'::text[])) k
       WHERE k <> p_category_key)) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  DELETE FROM public.service_category_related r
  WHERE r.category_id = v_category OR r.related_id = v_category;
  INSERT INTO public.service_category_related (category_id, related_id)
  SELECT v_category, x FROM unnest(v_related) x
  UNION ALL
  SELECT x, v_category FROM unnest(v_related) x
  ON CONFLICT DO NOTHING;
  v_count := cardinality(v_related);

  PERFORM private.audit_write('admin.set_related_categories', 'public.service_category_related',
    v_category::text, NULL, jsonb_build_object('related', p_related_keys));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('count', v_count));
  RETURN v_count;
END $$;

-- ---------------------------------------------------------------------------
-- The pick.
-- ---------------------------------------------------------------------------
ALTER TABLE public.requests
  ADD COLUMN picked_thread_id uuid REFERENCES public.offer_threads (id) ON DELETE SET NULL,
  ADD COLUMN picked_at timestamptz;

-- Every offer passes here, whichever function writes it. A customer's counter is the pick; a
-- provider other than the picked one cannot bid or answer while the pick stands.
CREATE FUNCTION private.offers_pick_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_picked uuid;
BEGIN
  SELECT r.picked_thread_id INTO v_picked FROM public.requests r WHERE r.id = NEW.request_id;
  IF NEW.author_side = 'customer' THEN
    IF v_picked IS NULL THEN
      UPDATE public.requests r SET picked_thread_id = NEW.thread_id, picked_at = now()
      WHERE r.id = NEW.request_id;
      PERFORM private.emit_event('request', NEW.request_id::text, 'request.picked',
        jsonb_build_object('thread_id', NEW.thread_id, 'provider_id', NEW.provider_id));
    ELSIF v_picked <> NEW.thread_id THEN
      RAISE EXCEPTION 'ERR_PICK_ACTIVE' USING ERRCODE = 'P0001';
    END IF;
  ELSIF v_picked IS NOT NULL AND v_picked <> NEW.thread_id THEN
    RAISE EXCEPTION 'ERR_REQUEST_ON_HOLD' USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER offers_pick_guard BEFORE INSERT ON public.offers
  FOR EACH ROW EXECUTE FUNCTION private.offers_pick_guard();

-- Undo a pick: the request is open again, frozen bids get a fresh clock, the bidders are told,
-- and anybody not yet told about the request is.
CREATE FUNCTION private.release_pick(p_request_id uuid, p_reason text)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_thread uuid;
  v_ttl    integer;
  v_row    record;
BEGIN
  SELECT r.picked_thread_id INTO v_thread FROM public.requests r
  WHERE r.id = p_request_id AND r.picked_thread_id IS NOT NULL
    AND r.status IN ('published', 'offers_received', 'negotiating');
  IF v_thread IS NULL THEN
    RETURN false;
  END IF;
  UPDATE public.requests r SET picked_thread_id = NULL, picked_at = NULL
  WHERE r.id = p_request_id;

  SELECT sc.offer_ttl_seconds INTO v_ttl
  FROM public.requests r JOIN public.service_categories sc ON sc.id = r.category_id
  WHERE r.id = p_request_id;
  UPDATE public.offers o
  SET expires_at = greatest(o.expires_at, now() + make_interval(secs => coalesce(v_ttl, 600)))
  WHERE o.request_id = p_request_id AND o.status = 'pending';
  PERFORM private.reopen_request_if_idle(p_request_id);

  FOR v_row IN
    SELECT DISTINCT t.provider_id FROM public.offer_threads t
    WHERE t.request_id = p_request_id AND t.status = 'open'
  LOOP
    PERFORM private.notify(v_row.provider_id, 'request_matched',
      'notifRequestReopenedTitle', 'notifRequestReopenedBody',
      jsonb_build_object('request_id', p_request_id),
      '/provider/requests/' || p_request_id::text);
  END LOOP;

  PERFORM private.emit_event('request', p_request_id::text, 'request.pick_released',
    jsonb_build_object('reason', p_reason));
  PERFORM private.fan_out_request(p_request_id);
  RETURN true;
END $$;

-- A pick fails when its live offer stops being live for any reason but agreement or a closed
-- request: declined, withdrawn, or its turn ran out.
CREATE FUNCTION private.offers_release_pick()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF OLD.status = 'pending'
     AND NEW.status IN ('declined', 'withdrawn', 'expired')
     AND coalesce(NEW.status_reason, '') NOT LIKE 'request\_%'
     AND coalesce(NEW.status_reason, '') <> 'sibling_accepted'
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

CREATE TRIGGER offers_release_pick AFTER UPDATE OF status ON public.offers
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status)
  EXECUTE FUNCTION private.offers_release_pick();

-- The customer chooses another. Their own counter, if it is the live one, is withdrawn (which
-- releases through the trigger); a provider's live offer stays a bid like any other.
CREATE FUNCTION public.release_pick(p_idempotency_key text, p_request_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_request public.requests%ROWTYPE;
  v_done    boolean;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'release_pick',
    jsonb_build_object('request_id', p_request_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'released')::boolean;
  END IF;

  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id FOR UPDATE;
  IF NOT FOUND OR v_request.customer_id <> v_uid THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_request.status NOT IN ('published', 'offers_received', 'negotiating') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  IF v_request.picked_thread_id IS NULL THEN
    v_done := false;
  ELSE
    UPDATE public.offers o SET status = 'withdrawn', status_reason = 'customer_chose_another',
                               status_changed_at = now()
    WHERE o.thread_id = v_request.picked_thread_id AND o.status = 'pending'
      AND o.author_side = 'customer';
    -- No customer counter was live (it was the provider's turn): release directly.
    v_done := private.release_pick(p_request_id, 'customer_chose_another')
              OR NOT EXISTS (SELECT 1 FROM public.requests r
                             WHERE r.id = p_request_id AND r.picked_thread_id IS NOT NULL);
  END IF;

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('released', v_done));
  RETURN v_done;
END $$;

-- Frozen bids do not age while the customer is talking to someone else. Replaced from
-- 20260918120100 with one change: the NOT EXISTS in `due`.
CREATE OR REPLACE FUNCTION private.expire_offers(p_limit integer DEFAULT 500)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_requests uuid[];
  v_count    integer;
BEGIN
  WITH due AS (
    SELECT o.id FROM public.offers o
    WHERE o.status = 'pending' AND o.expires_at <= now()
      AND NOT EXISTS (SELECT 1 FROM public.requests r
                      WHERE r.id = o.request_id AND r.picked_thread_id IS NOT NULL
                        AND r.picked_thread_id <> o.thread_id)
    ORDER BY o.expires_at
    LIMIT p_limit
    FOR UPDATE SKIP LOCKED
  ), expired AS (
    UPDATE public.offers o
    SET status = 'expired', status_reason = 'ttl', status_changed_at = now()
    FROM due WHERE o.id = due.id
    RETURNING o.id, o.request_id, o.provider_id
  ), events AS (
    INSERT INTO private.outbox (aggregate, aggregate_id, event_type, payload)
    SELECT 'request', e.request_id::text, 'offer.expired',
           jsonb_build_object('offer_id', e.id, 'provider_id', e.provider_id, 'reason', 'ttl')
    FROM expired e
    RETURNING 1
  )
  SELECT count(*)::int, coalesce(array_agg(DISTINCT e.request_id), '{}'::uuid[])
  INTO v_count, v_requests
  FROM expired e;

  -- A separate statement: the CTE above cannot see its own updates.
  UPDATE public.requests r
  SET status = 'published', version = r.version + 1
  WHERE r.id = ANY (v_requests)
    AND r.status IN ('offers_received', 'negotiating')
    AND NOT EXISTS (SELECT 1 FROM public.offers o
                    WHERE o.request_id = r.id AND o.status = 'pending');
  RETURN v_count;
END $$;

-- ---------------------------------------------------------------------------
-- Who hears about a request: every eligible provider of the service or a related one within the
-- widest rung of the country's radius ladder, online or not. Where a provider is: their last
-- known fix however old, else the centre of their first service area. Nearest first.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.match_providers_all(p_request_id uuid, p_radius_m integer,
                                            p_limit integer)
RETURNS TABLE (provider_id uuid, distance_m integer)
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_request public.requests%ROWTYPE;
  v_family  uuid[];
BEGIN
  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id;
  IF NOT FOUND OR v_request.pickup_point IS NULL THEN
    RETURN;
  END IF;
  v_family := private.category_family(v_request.category_id);

  RETURN QUERY
  WITH candidate AS (
    SELECT pp.user_id,
           coalesce(
             (SELECT l.pos FROM public.provider_live_location l WHERE l.provider_id = pp.user_id),
             (SELECT c.center FROM public.provider_service_areas psa
              JOIN public.cities c ON c.id = psa.city_id
              WHERE psa.provider_id = pp.user_id AND c.center IS NOT NULL
              ORDER BY psa.created_at LIMIT 1)) AS pos,
           pp.vehicle_type
    FROM public.provider_profiles pp
    JOIN public.profiles p ON p.user_id = pp.user_id
    WHERE (pp.suspended_until IS NULL OR pp.suspended_until <= now())
      AND p.provider_verification = 'verified'
      AND p.country_code = v_request.country_code
      AND pp.user_id <> v_request.customer_id
      AND EXISTS (SELECT 1 FROM public.provider_services ps
                  WHERE ps.provider_id = pp.user_id AND ps.category_id = ANY (v_family))
      AND NOT EXISTS (
            SELECT 1 FROM public.organization_members m
            JOIN public.organizations o ON o.id = m.organization_id
            WHERE m.user_id = pp.user_id AND m.status = 'active'
              AND o.suspended_until IS NOT NULL AND o.suspended_until > now())
      AND NOT private.is_blocked_pair(v_request.customer_id, pp.user_id)
      AND NOT EXISTS (SELECT 1 FROM public.offer_threads t
                      WHERE t.request_id = v_request.id AND t.provider_id = pp.user_id)
  )
  SELECT c.user_id, extensions.ST_Distance(c.pos, v_request.pickup_point)::integer
  FROM candidate c
  WHERE c.pos IS NOT NULL
    AND extensions.ST_DWithin(c.pos, v_request.pickup_point, p_radius_m)
    AND private.vehicle_allowed_at(v_request.pickup_point, c.vehicle_type)
  ORDER BY 2
  LIMIT p_limit;
END $$;

-- Replaced from 20261024130000: one pass at the widest radius over `match_providers_all`, and
-- nothing while a pick stands. The signature is kept, so every caller is unchanged; `p_limit`
-- is now a floor under `fanout_max_recipients` rather than the cap.
CREATE OR REPLACE FUNCTION private.fan_out_request(p_request_id uuid, p_limit integer DEFAULT 20,
                                                   p_radius_m integer DEFAULT 5000)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_request public.requests%ROWTYPE;
  v_row     record;
  v_count   integer := 0;
  v_ladder  jsonb;
  v_radius  integer := coalesce(p_radius_m, 5000);
  v_limit   integer;
BEGIN
  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id;
  IF NOT FOUND OR v_request.status NOT IN ('published', 'offers_received', 'negotiating')
     OR v_request.picked_thread_id IS NOT NULL THEN
    RETURN 0;
  END IF;

  v_ladder := private.remote_config_json('matching_radius_ladder_m', v_request.country_code);
  IF v_ladder IS NOT NULL AND jsonb_typeof(v_ladder) = 'array' THEN
    SELECT greatest(v_radius, coalesce(max((e #>> '{}')::integer), 0)) INTO v_radius
    FROM jsonb_array_elements(v_ladder) e WHERE jsonb_typeof(e) = 'number';
  END IF;
  v_radius := least(greatest(v_radius, 100), 100000);
  v_limit := least(greatest(coalesce(private.remote_config_int('fanout_max_recipients'), 1000),
                            coalesce(p_limit, 20), 1), 5000);

  FOR v_row IN
    SELECT m.provider_id, m.distance_m
    FROM private.match_providers_all(p_request_id, v_radius, v_limit) m
  LOOP
    -- Once per provider per request. Someone who saw it and did not bid is not told twice.
    INSERT INTO private.request_fanouts (request_id, provider_id)
    VALUES (p_request_id, v_row.provider_id)
    ON CONFLICT (request_id, provider_id) DO NOTHING;
    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    PERFORM private.notify(v_row.provider_id, 'request_matched',
      'notifRequestMatchedTitle', 'notifRequestMatchedBody',
      jsonb_build_object('request_id', p_request_id, 'distance_m', v_row.distance_m,
                         'category_id', v_request.category_id, 'urgency', v_request.urgency),
      '/provider/requests/' || p_request_id::text);
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END $$;

-- Replaced from 20260918120800 with two changes: related services count, and a request picked
-- by somebody else is not there.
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
  v_radius  integer := least(greatest(coalesce(p_radius_m, 5000), 100), 50000);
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
         extensions.ST_Distance(r.pickup_point, v_origin)::integer,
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
    AND extensions.ST_DWithin(r.pickup_point, v_origin, v_radius)
  ORDER BY extensions.ST_Distance(r.pickup_point, v_origin)
  LIMIT v_limit;
END $$;

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('fanout_max_recipients', NULL, '1000', false)
ON CONFLICT DO NOTHING;

REVOKE ALL ON FUNCTION
  private.category_family(uuid),
  public.set_related_categories(text, text, text[]),
  private.offers_pick_guard(),
  private.release_pick(uuid, text),
  private.offers_release_pick(),
  public.release_pick(text, uuid),
  private.match_providers_all(uuid, integer, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.set_related_categories(text, text, text[]),
  public.release_pick(text, uuid)
  TO authenticated;
