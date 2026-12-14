-- Audit 2026-12-14, second half: four smaller defects found reading the December changes.
--
-- B.2  change_my_country refused anyone with a `countered` offer, but `countered` is final —
--      counter_offer sets it and nothing moves it on — so a provider who had ever been countered
--      could never change country. Only a live (`pending`) offer blocks now.
-- B.6  A request's photos stayed readable to every matched provider after the customer picked
--      someone else, against the owner's rule (2026-12-10) that a picked request is that
--      provider's alone. The storage check now applies provider_feed's own pick test.
-- B.7  "Help me choose" ranked superseded (`countered`) prices and the customer's own counters
--      under the provider's name. It ranks live provider offers only.
-- M.1  meet_nearby appended to `meet_daily_sets.nearby` without the 500 bound every other
--      appender uses; past the CHECK the deck failed until midnight.
-- Signatures and grants are unchanged.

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
    JOIN public.requests r ON r.id = rm.request_id
    JOIN public.provider_services ps
      ON ps.provider_id = (SELECT auth.uid()) AND ps.category_id = r.category_id
    JOIN public.profiles p ON p.user_id = (SELECT auth.uid())
    WHERE rm.storage_path = p_name
      AND r.status IN ('published', 'offers_received', 'negotiating')
      AND r.country_code = p.country_code
      AND r.customer_id <> (SELECT auth.uid())
      -- Picked by the customer for somebody else: as in provider_feed, not visible until the
      -- pick is released.
      AND (r.picked_thread_id IS NULL
           OR EXISTS (SELECT 1 FROM public.offer_threads t
                      WHERE t.id = r.picked_thread_id AND t.provider_id = (SELECT auth.uid())))
      AND private.is_active_provider((SELECT auth.uid())));
$$;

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
  WHERE o.request_id = p_request_id AND o.status = 'pending' AND o.author_side = 'provider';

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
                                 AND o2.status = 'pending' AND o2.author_side = 'provider'),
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
  WHERE o.request_id = p_request_id AND o.status = 'pending' AND o.author_side = 'provider'
  ORDER BY 6 DESC, o.amount_minor;
END $$;

CREATE OR REPLACE FUNCTION public.meet_nearby(p_band text DEFAULT NULL, p_limit integer DEFAULT 24)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_me      uuid;
  v_hide    boolean;
  v_bands   integer[] := private.meet_distance_bands();
  v_day     date;
  v_set     public.meet_daily_sets%ROWTYPE;
  v_counter public.meet_daily_counters%ROWTYPE;
  v_room    integer;
  v_take    integer;
  v_ids     uuid[];
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.nearby', true);
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
     OR (p_band IS NOT NULL AND NOT (p_band = ANY (private.meet_band_labels(v_bands)))) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id, mp.hide_from_errand_contacts INTO v_me, v_hide
  FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_day := private.meet_local_today(v_uid);
  PERFORM private.meet_ensure_daily_set(v_uid);
  SELECT * INTO v_set FROM public.meet_daily_sets s
  WHERE s.user_id = v_uid AND s.set_date = v_day
  FOR UPDATE;
  v_counter := private.meet_lock_counters(v_uid, v_day);
  -- At most 500: `meet_daily_sets.nearby` holds no more, and past it the append would fail.
  v_room := least(500, greatest(0, coalesce(private.remote_config_int('meet.nearby.max_per_day'), 72)))
            - v_counter.nearby_seen;
  IF v_room <= 0 THEN
    RETURN NEXT jsonb_build_object('refreshes_at', private.meet_next_local_midnight(v_uid));
    RETURN;
  END IF;
  v_take := least(p_limit, greatest(1, coalesce(private.remote_config_int('meet.nearby.page_size'), 24)),
                  v_room);

  WITH ranked AS (
    SELECT p.profile_id, p.user_id, p.hide_errands,
           row_number() OVER (ORDER BY private.meet_band_rank(p.km, v_bands),
                                       (p.profile_id = ANY ((SELECT private.meet_boosted_profiles())::uuid[])) DESC,
                                       (p.user_id = ANY ((SELECT private.meet_priority_users())::uuid[])) DESC,
                                       p.last_active_on DESC NULLS LAST, p.shuffle) AS ord
    FROM private.meet_pool(v_uid, v_day - 6) p
    WHERE NOT (p.profile_id = ANY (v_set.nearby))
      AND (p_band IS NULL OR private.meet_band_label(p.km, v_bands) = p_band)
    ORDER BY ord
    LIMIT v_take * 3),
  admitted AS (
    SELECT a.profile_id, a.ord FROM ranked a
    WHERE private.meet_pool_admits(v_uid, v_hide, a.user_id, a.hide_errands)
    ORDER BY a.ord
    LIMIT v_take)
  SELECT coalesce(array_agg(ad.profile_id ORDER BY ad.ord), '{}'::uuid[]) INTO v_ids
  FROM admitted ad;

  -- Nobody new: start again from the beginning. Passed and already-shown people come back, the
  -- one seen longest ago first, so the deck cycles through everyone before repeating anybody.
  -- Liked, matched and blocked people never do (meet_pool_loop), and the daily room above is
  -- unchanged, so a plan's limits still apply.
  IF cardinality(v_ids) = 0 THEN
    WITH seen AS (
      SELECT x.id, max(x.k) AS last_k
      FROM unnest(v_set.nearby) WITH ORDINALITY x (id, k)
      GROUP BY x.id),
    ranked AS (
      SELECT p.profile_id, p.user_id, p.hide_errands,
             row_number() OVER (ORDER BY coalesce(se.last_k, 0), p.shuffle) AS ord
      FROM private.meet_pool_loop(v_uid, v_day - 6) p
      LEFT JOIN seen se ON se.id = p.profile_id
      WHERE (p_band IS NULL OR private.meet_band_label(p.km, v_bands) = p_band)
      ORDER BY ord
      LIMIT v_take * 3),
    admitted AS (
      SELECT a.profile_id, a.ord FROM ranked a
      WHERE private.meet_pool_admits(v_uid, v_hide, a.user_id, a.hide_errands)
      ORDER BY a.ord
      LIMIT v_take)
    SELECT coalesce(array_agg(ad.profile_id ORDER BY ad.ord), '{}'::uuid[]) INTO v_ids
    FROM admitted ad;
  END IF;

  -- Bounded and de-duplicated like every other appender: the column is CHECKed at 500, and a
  -- looped card is already in the list (audit 2026-12-14, M.1).
  UPDATE public.meet_daily_sets s
  SET nearby = s.nearby || ARRAY(
    SELECT i FROM unnest(v_ids) WITH ORDINALITY x (i, k)
    WHERE NOT (i = ANY (s.nearby)) GROUP BY i ORDER BY min(k)
    LIMIT greatest(0, 500 - cardinality(s.nearby)))
  WHERE s.user_id = v_uid AND s.set_date = v_day;
  UPDATE public.meet_daily_counters c SET nearby_seen = c.nearby_seen + cardinality(v_ids)
  WHERE c.user_id = v_uid AND c.day = v_day;

  RETURN QUERY
  SELECT private.meet_card(v_me, n.id, 'nearby')
  FROM unnest(v_ids) WITH ORDINALITY n (id, k)
  ORDER BY n.k;
END $$;
