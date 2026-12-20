-- Before the 1.6.0 release (2026-12-20). Three things a production database built from these
-- migrations would have got wrong, each decided or reported earlier and never built, and two
-- switches the app reads from 1.6.0.
--
-- 1. No voice Ask Suskii. `voice_languages` has said {"en": true} since 20261026130000, and the
--    only voice adapter any app has is a mock that plays a pretend session. The owner asked for
--    that demo to go on 2026-12-15. Every language is switched off, so no build offers it; the
--    app also stops offering it on a real backend. Switching a language on again is a config
--    change, for the day a real voice service exists.
--
-- 2. A business's people stay in its country (audit 2026-12-14 B.3; owner 2026-12-15: "block
--    country switch while in a business"). A member changes country only into the business's
--    own, and nobody joins a business in another country: they switch to its country first.
--    Both halves are needed, because a block on changing alone still let an invited person
--    switch and then accept, and let a business take on somebody already elsewhere. Changing
--    refuses with the code the app already knows, ERR_COUNTRY_CHANGE_BLOCKED, with a detail
--    saying why; joining refuses with ERR_ORGANIZATION_COUNTRY_MISMATCH.
--
-- 3. The feed shows what the job alert rang for. Since 20261210190000 a request reaches every
--    eligible provider within the country's widest radius (30 km at launch), measured from their
--    last known position however old, and since 20261219160000 that arrives as a loud job alert
--    whose tap opens the feed. The feed still listed 5 km around a position ten minutes old at
--    most, so a provider 5 to 30 km away was rung for a job their feed did not show. Nothing new
--    becomes readable: the feed already takes a radius of up to 50 km from its caller.
--
-- 4. `promos` and `referrals`, the two switches app 1.6.0 reads from `get_bootstrap`. Off: the
--    owner asked for the Promos page to be hidden until a promotion runs (2026-12-15), and the
--    Referrals page offers a code to share while no reward is paid (ADR-0054 decision 6) and no
--    app can take a friend's code. The app treats a switch it is not sent as off; the rows are
--    here so the switch can be seen and flipped from the console (as 20261026130000 argues).
--
-- Signatures, volatility, SECURITY DEFINER, search_path and grants of the three replaced functions
-- are unchanged.

-- ---------------------------------------------------------------------------
-- 1. Voice
-- ---------------------------------------------------------------------------
UPDATE public.remote_config rc
SET value = (SELECT coalesce(jsonb_object_agg(l.key, false), '{}'::jsonb)
             FROM jsonb_each(rc.value) l)
WHERE rc.key = 'voice_languages' AND jsonb_typeof(rc.value) = 'object';

-- ---------------------------------------------------------------------------
-- 2a. Country change. Latest definition was in 20261214120100; only the membership test is new.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.change_my_country(p_idempotency_key text, p_country_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_profile  public.profiles%ROWTYPE;
  v_country  char(2);
  v_language text;
  v_claim    jsonb;
  v_result   jsonb;
  v_meet     public.meet_profiles%ROWTYPE;
BEGIN
  SELECT c.code INTO v_country FROM public.countries c
  WHERE c.code = upper(btrim(p_country_code)) AND c.status IN ('beta', 'live');
  IF v_country IS NULL THEN
    RAISE EXCEPTION 'ERR_COUNTRY_NOT_SUPPORTED' USING ERRCODE = 'P0001';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'change_my_country',
    jsonb_build_object('country_code', v_country));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_profile FROM public.profiles p WHERE p.user_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_profile.country_code IS DISTINCT FROM v_country THEN
    -- A business is verified in one country and its people work under that verification, so a
    -- member moves only into the business's country, which also brings back anybody already
    -- elsewhere; to go anywhere else they leave it first. An invitation not yet accepted, or a
    -- membership that has ended, holds nobody: accepting one checks the country itself.
    IF EXISTS (SELECT 1 FROM public.organization_members m
               JOIN public.organizations o ON o.id = m.organization_id
               WHERE m.user_id = v_uid AND m.status = 'active'
                 AND o.country_code <> v_country) THEN
      RAISE EXCEPTION 'ERR_COUNTRY_CHANGE_BLOCKED' USING ERRCODE = 'P0001',
        DETAIL = 'belongs to a business';
    END IF;

    -- Anything already under way stays in the country it began in.
    IF EXISTS (
         SELECT 1 FROM public.requests r
         WHERE r.customer_id = v_uid
           AND r.status NOT IN ('draft', 'confirmed', 'settlement_pending', 'settled', 'closed',
                                'cancelled', 'expired', 'refunded'))
       OR EXISTS (
         SELECT 1 FROM public.jobs j JOIN public.requests r ON r.id = j.request_id
         WHERE (j.provider_id = v_uid OR j.worker_id = v_uid)
           AND r.status NOT IN ('confirmed', 'settlement_pending', 'settled', 'closed',
                                'cancelled', 'expired', 'refunded'))
       OR EXISTS (
         SELECT 1 FROM public.offers o
         WHERE o.provider_id = v_uid AND o.status = 'pending') THEN
      RAISE EXCEPTION 'ERR_COUNTRY_CHANGE_BLOCKED' USING ERRCODE = 'P0001';
    END IF;

    SELECT l INTO v_language
    FROM public.countries c, unnest(c.supported_languages) AS l
    WHERE c.code = v_country AND l = v_profile.language;

    UPDATE public.profiles p
    SET country_code = v_country,
        language = coalesce(v_language,
                            (SELECT c.default_language FROM public.countries c
                             WHERE c.code = v_country),
                            'en'),
        version = p.version + 1
    WHERE p.user_id = v_uid;

    SELECT * INTO v_meet FROM public.meet_profiles mp WHERE mp.user_id = v_uid FOR UPDATE;
    IF FOUND THEN
      UPDATE public.meet_profiles mp
      SET country_code = v_country,
          area_geohash = NULL, area_point = NULL, area_set_at = NULL, area_city_code = NULL,
          -- A visible profile is shown again when it first activates in the new country
          -- (meet_refresh_profile); one its owner hid keeps its newcomer mark and stays hidden.
          newcomer_until = CASE WHEN mp.discoverable THEN NULL ELSE mp.newcomer_until END
      WHERE mp.id = v_meet.id;
      PERFORM private.meet_refresh_profile(v_meet.id);
      DELETE FROM public.meet_daily_sets ds WHERE ds.user_id = v_uid;
    END IF;

    PERFORM private.audit_write('profile.change_country', 'public.profiles', v_uid::text,
      jsonb_build_object('country_code', v_profile.country_code),
      jsonb_build_object('country_code', v_country), NULL);
  END IF;

  v_result := jsonb_build_object('country_code', v_country,
                                 'changed', v_profile.country_code IS DISTINCT FROM v_country);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- ---------------------------------------------------------------------------
-- 2b. Joining a business. Latest definition was in 20260922120800; only the country test is new.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.accept_organization_invite(
  p_idempotency_key text, p_organization_id uuid)
RETURNS public.business_role
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_role    public.business_role;
  v_country char(2);
BEGIN
  -- The replay matters most here: the UPDATE matches on `status = 'invited'`, so a client
  -- retrying after a lost response used to be told the organisation did not exist.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'accept_organization_invite',
    jsonb_build_object('organization_id', p_organization_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'role')::public.business_role;
  END IF;

  -- Somebody in another country switches to the business's before joining, since a member
  -- cannot switch away after. The lock keeps change_my_country, which locks the same row, from
  -- moving them between this test and the membership it allows. Only the caller's own
  -- invitation is compared, so a business that has not invited them stays ERR_ORG_NOT_FOUND
  -- below and its country is not given away.
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid FOR SHARE;
  IF EXISTS (SELECT 1 FROM public.organization_members m
             JOIN public.organizations o ON o.id = m.organization_id
             WHERE m.organization_id = p_organization_id AND m.user_id = v_uid
               AND m.status = 'invited' AND o.country_code IS DISTINCT FROM v_country) THEN
    RAISE EXCEPTION 'ERR_ORGANIZATION_COUNTRY_MISMATCH' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.organization_members m
  SET status = 'active', joined_at = now()
  WHERE m.organization_id = p_organization_id AND m.user_id = v_uid AND m.status = 'invited'
  RETURNING m.role INTO v_role;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_ORG_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  PERFORM private.ensure_provider_profile(v_uid);
  UPDATE public.provider_profiles pp SET organization_id = p_organization_id
  WHERE pp.user_id = v_uid;

  PERFORM private.emit_event('organization', p_organization_id::text,
    'organization.member_joined', jsonb_build_object('user_id', v_uid, 'role', v_role));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('role', v_role));
  RETURN v_role;
END $$;

-- ---------------------------------------------------------------------------
-- 3. The feed. Latest definition was in 20261218150000; only the distance test changes.
-- ---------------------------------------------------------------------------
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
  -- The pickup as the card shows it. Nothing below reads the exact point except the radius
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
    AND (
      -- Snapping moves a point at most ~790 m, so the exact point within radius + 1 km is a
      -- superset of the card's. It no longer lets the spatial index drive the query: an OR is
      -- served by an index only when every arm is, and the alerted arm below is a subquery on
      -- another table, so every open request in the country is tested here row by row.
      -- Accepted at launch volumes. The fix when it is not: a UNION ALL of this radius branch,
      -- index-driven again, and a branch driven from private.request_fanouts by provider_id,
      -- with an index on (provider_id, request_id) because the primary key leads with
      -- request_id; then ORDER BY and LIMIT over the union.
      (extensions.ST_DWithin(r.pickup_point, v_origin, v_radius + 1000)
       AND extensions.ST_DWithin(s.pt, v_origin, v_radius))
      -- Or this provider was told about it. The alert reaches the country's widest radius from
      -- their last known position however old; the list above is a few kilometres around a
      -- position ten minutes old at most. Every other test above still applies.
      OR EXISTS (SELECT 1 FROM private.request_fanouts f
                 WHERE f.request_id = r.id AND f.provider_id = v_uid)
    )
  ORDER BY extensions.ST_Distance(s.pt, v_origin), r.created_at
  LIMIT v_limit;
END $$;

-- ---------------------------------------------------------------------------
-- 4. The switches for the Promos and Referrals pages. Off, and present.
-- ---------------------------------------------------------------------------
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible) VALUES
  ('promos', NULL, false, 100, true),
  ('referrals', NULL, false, 100, true)
ON CONFLICT DO NOTHING;
