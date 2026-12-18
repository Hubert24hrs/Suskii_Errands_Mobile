-- Security pass 2026-12-18: limits on values clients write (data brief item 5).
--
-- Two shapes, chosen per table:
-- * A trigger that checks a value only when it is written or changed, for tables whose rows are
--   updated for other reasons all the time (profiles, provider_profiles, requests, user_devices).
--   A CHECK constraint is evaluated on every update of a row, so one old row that breaks a new
--   rule would make every later update of that row fail, whoever made it.
-- * A NOT VALID CHECK for data whose old rows are rarely rewritten (calls, dispute_evidence,
--   organizations' contact email). NOT VALID leaves existing rows alone; VALIDATE CONSTRAINT can
--   follow once a scan shows they are clean.
-- The error is ERR_INVALID_ARGUMENT throughout.

-- Names people see: no control characters, no bidirectional overrides or isolates (which make a
-- name display as something other than what it is), and not spaces alone. The empty string stays
-- allowed: it is what the server writes for a name not yet given or erased.
CREATE FUNCTION private.is_displayable_name(p_value text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT (p_value = '' OR btrim(p_value) <> '')
     AND p_value !~ '[[:cntrl:]]'
     AND p_value !~ '[‪-‮⁦-⁩]';
$$;
REVOKE ALL ON FUNCTION private.is_displayable_name(text) FROM PUBLIC;

-- The two name guards run as their owner, so the helper above needs no grant to a client role.
CREATE FUNCTION private.profiles_input_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.display_name IS DISTINCT FROM OLD.display_name
     AND NEW.display_name IS NOT NULL
     AND NOT private.is_displayable_name(NEW.display_name) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- An avatar is an object in the owner's own `avatars` folder, named the way the apps name
  -- uploads; anything that signs it can then trust the path.
  IF NEW.avatar_path IS DISTINCT FROM OLD.avatar_path
     AND NEW.avatar_path IS NOT NULL
     AND NEW.avatar_path !~ ('^' || NEW.user_id::text
                             || '/[A-Za-z0-9-]{1,64}\.(jpg|jpeg|png|webp)$') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.profiles_input_guard() FROM PUBLIC;
-- Updates only: profiles are created by the sign-up path, which a client does not write.
CREATE TRIGGER profiles_input_guard BEFORE UPDATE OF display_name, avatar_path ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION private.profiles_input_guard();

CREATE FUNCTION private.provider_profiles_input_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF (TG_OP = 'INSERT' OR NEW.business_name IS DISTINCT FROM OLD.business_name)
     AND NEW.business_name IS NOT NULL
     AND NOT private.is_displayable_name(NEW.business_name) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.provider_profiles_input_guard() FROM PUBLIC;
CREATE TRIGGER provider_profiles_input_guard
  BEFORE INSERT OR UPDATE OF business_name ON public.provider_profiles
  FOR EACH ROW EXECUTE FUNCTION private.provider_profiles_input_guard();

-- A scheduled errand is at most about three months out: the app's date picker offers ninety
-- days, and two more absorb the time of day and a slow clock.
CREATE FUNCTION private.requests_schedule_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF (TG_OP = 'INSERT' OR NEW.scheduled_at IS DISTINCT FROM OLD.scheduled_at)
     AND NEW.scheduled_at IS NOT NULL
     AND NEW.scheduled_at > now() + interval '92 days' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.requests_schedule_guard() FROM PUBLIC;
CREATE TRIGGER requests_schedule_guard BEFORE INSERT OR UPDATE OF scheduled_at ON public.requests
  FOR EACH ROW EXECUTE FUNCTION private.requests_schedule_guard();

ALTER TABLE public.calls ADD CONSTRAINT calls_quality_bounded
  CHECK (quality IS NULL
         OR (jsonb_typeof(quality) = 'object' AND pg_column_size(quality) <= 2048)) NOT VALID;

ALTER TABLE public.dispute_evidence ADD CONSTRAINT dispute_evidence_reference_bounded
  CHECK (reference IS NULL
         OR (jsonb_typeof(reference) = 'object' AND pg_column_size(reference) <= 4096)) NOT VALID;

ALTER TABLE public.organizations ADD CONSTRAINT organizations_contact_email_length
  CHECK (contact_email IS NULL OR length(contact_email) <= 254) NOT VALID;

-- Device rows are rewritten for other reasons (a dead token is cleared, an account is closed), so
-- these two rules are checked only when the value itself is written. The original app_version
-- CHECK has no end anchor, so any suffix passed; the app sends exactly X.Y.Z.
CREATE FUNCTION private.user_devices_input_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF (TG_OP = 'INSERT' OR NEW.app_version IS DISTINCT FROM OLD.app_version)
     AND NEW.app_version IS NOT NULL
     AND NEW.app_version !~ '^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]{1,40})?$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF (TG_OP = 'INSERT' OR NEW.push_token IS DISTINCT FROM OLD.push_token
      OR NEW.voip_token IS DISTINCT FROM OLD.voip_token)
     AND (length(NEW.push_token) > 4096 OR length(NEW.voip_token) > 4096) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.user_devices_input_guard() FROM PUBLIC;
CREATE TRIGGER user_devices_input_guard
  BEFORE INSERT OR UPDATE OF app_version, push_token, voip_token ON public.user_devices
  FOR EACH ROW EXECUTE FUNCTION private.user_devices_input_guard();
