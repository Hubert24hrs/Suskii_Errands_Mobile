-- The customer's home address (owner brief 2026-12-01): right after sign-in the app asks for the
-- device's position, turns it into an address the customer confirms or corrects, and keeps it as
-- the default pickup for new requests.
--
-- It is a saved place, not a new table: `saved_places` already holds a customer's own addresses
-- under the matrix's R:own rule, with the access note sealed beside it. What it lacked was a way to
-- say which one is home. `is_home` marks it, a partial unique index keeps it to one per account,
-- and `set_home_place` is the only way to set it, so a client cannot mark two.
--
-- Setting it again moves the same row rather than adding another: the place keeps its id, its
-- landmark and its access note, and the saved places limit is not spent on a correction.

ALTER TABLE public.saved_places
  ADD COLUMN is_home boolean NOT NULL DEFAULT false;
CREATE UNIQUE INDEX saved_places_one_home ON public.saved_places (user_id) WHERE is_home;

-- Readable like the rest of the row; never client-writable (the UPDATE grant is unchanged).
GRANT SELECT (is_home) ON public.saved_places TO authenticated;

CREATE FUNCTION public.set_home_place(
  p_idempotency_key text,
  p_label text,
  p_lat double precision,
  p_lng double precision)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_claim jsonb;
  v_id    uuid;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'set_home_place',
    jsonb_build_object('label', p_label, 'lat', p_lat, 'lng', p_lng));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'place_id')::uuid;
  END IF;
  IF p_label IS NULL OR length(btrim(p_label)) NOT BETWEEN 2 AND 200
     OR p_lat IS NULL OR p_lng IS NULL
     OR p_lat NOT BETWEEN -90 AND 90 OR p_lng NOT BETWEEN -180 AND 180 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  UPDATE public.saved_places p
  SET label = btrim(p_label),
      point = extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)::extensions.geography
  WHERE p.user_id = v_uid AND p.is_home
  RETURNING p.id INTO v_id;

  IF v_id IS NULL THEN
    INSERT INTO public.saved_places (user_id, label, point, is_home)
    VALUES (v_uid, btrim(p_label),
            extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)::extensions.geography,
            true)
    RETURNING id INTO v_id;
  END IF;

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('place_id', v_id));
  RETURN v_id;
END $$;

REVOKE ALL ON FUNCTION public.set_home_place(text, text, double precision, double precision)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_home_place(text, text, double precision, double precision)
  TO authenticated;

-- The home place as coordinates, which is what a client needs to prefill a request. No row when
-- none is set.
CREATE FUNCTION public.my_home_place()
RETURNS TABLE (place_id uuid, label text, lat double precision, lng double precision)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT p.id, p.label,
         extensions.ST_Y(p.point::extensions.geometry),
         extensions.ST_X(p.point::extensions.geometry)
  FROM public.saved_places p
  WHERE p.user_id = private.require_user() AND p.is_home;
$$;

REVOKE ALL ON FUNCTION public.my_home_place() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_home_place() TO authenticated;
