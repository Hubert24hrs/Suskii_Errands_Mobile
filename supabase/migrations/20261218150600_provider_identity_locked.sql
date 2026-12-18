-- Security pass 2026-12-18: a verified provider's vehicle and business name stay what was
-- verified (data brief item 6).
--
-- `provider_profiles.vehicle_type` decides which zones a provider is matched into (BU-09), and
-- `business_name` is what customers see on the offers board in place of the person's name. Both
-- are column-granted to the provider, and both apps write them during onboarding, so the grant
-- stays. What changes: once the provider is verified, a direct write that changes either value
-- is refused. Writes made inside SECURITY DEFINER functions run as the function's owner and are
-- unaffected, so `register_vehicle` still sets the vehicle type from a registered vehicle.

CREATE FUNCTION private.provider_profiles_identity_lock()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  -- Invoker rights on purpose: current_user is the client's role only for a direct write.
  IF current_user IN ('authenticated', 'anon')
     AND (NEW.vehicle_type IS DISTINCT FROM OLD.vehicle_type
          OR NEW.business_name IS DISTINCT FROM OLD.business_name)
     AND EXISTS (SELECT 1 FROM public.profiles p
                 WHERE p.user_id = NEW.user_id AND p.provider_verification = 'verified') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a verified provider changes this by registering a vehicle or through support';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.provider_profiles_identity_lock() FROM PUBLIC;

CREATE TRIGGER provider_profiles_identity_lock
  BEFORE UPDATE OF vehicle_type, business_name ON public.provider_profiles
  FOR EACH ROW EXECUTE FUNCTION private.provider_profiles_identity_lock();
