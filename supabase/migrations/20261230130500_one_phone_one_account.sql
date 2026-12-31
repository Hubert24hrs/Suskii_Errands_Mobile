-- An alert address names one installation of the app, so it stands on one registration only: the last
-- one that named it. The app gives its address up at sign-out, which needs a connection; registering
-- settles it on this side as well, and takes the address off every other row, somebody else's
-- included. The registration alone decides, because it is all the database hears of a phone. The app
-- registers whenever it starts and whenever somebody signs in, so an installation has its address
-- back the next time its app starts. Somebody's other phones have addresses of their own and keep
-- them.

-- By hash, because an address may be 4,096 characters long (20261218150500) and an ordinary index
-- takes no more than about 2,700. Calls to an iPhone have an address of their own, `voip_token`,
-- which no app sends yet, so it has no index.
CREATE INDEX user_devices_push_token ON public.user_devices USING hash (push_token)
  WHERE push_token IS NOT NULL;

-- Replaced whole: the address is taken from the other rows. Otherwise the 20260916120600
-- definition.
CREATE OR REPLACE FUNCTION public.register_device(
  p_platform public.device_platform,
  p_fingerprint text,
  p_app_version text DEFAULT NULL,
  p_push_token text DEFAULT NULL,
  p_voip_token text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_id  uuid;
BEGIN
  IF p_platform IS NULL OR p_fingerprint IS NULL OR length(p_fingerprint) NOT BETWEEN 16 AND 512 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- VoIP push tokens exist only on iOS (PushKit); refusing them elsewhere keeps call
  -- routing honest (spec: VoIP push only for calls).
  IF p_voip_token IS NOT NULL AND p_platform <> 'ios' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  -- Before anything is written: two people who register one address at the same moment take turns.
  IF p_push_token IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('push_token:' || p_push_token, 0));
  END IF;
  IF p_voip_token IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('voip_token:' || p_voip_token, 0));
  END IF;

  INSERT INTO public.user_devices AS d
    (user_id, platform, device_fingerprint_hash, app_version, push_token, voip_token)
  VALUES (v_uid, p_platform, sha256(convert_to(p_fingerprint, 'UTF8')), p_app_version,
          p_push_token, p_voip_token)
  ON CONFLICT (user_id, device_fingerprint_hash) DO UPDATE
    SET app_version  = coalesce(EXCLUDED.app_version, d.app_version),
        push_token   = coalesce(EXCLUDED.push_token, d.push_token),
        voip_token   = coalesce(EXCLUDED.voip_token, d.voip_token),
        last_seen_at = now()
  RETURNING d.id INTO v_id;

  IF p_push_token IS NOT NULL THEN
    UPDATE public.user_devices d SET push_token = NULL
    WHERE d.push_token = p_push_token AND d.id <> v_id;
  END IF;
  IF p_voip_token IS NOT NULL THEN
    UPDATE public.user_devices d SET voip_token = NULL
    WHERE d.voip_token = p_voip_token AND d.id <> v_id;
  END IF;
  RETURN v_id;
END $$;
