-- Security pass 2026-12-18: business tools apply the rules their siblings already apply (data
-- brief item 8).
--
-- * `register_vehicle` accepted any user as the vehicle's worker. It now requires an active
--   worker of the same business, exactly as `assign_vehicle` does.
-- * `invite_member` accepted `owner` as a role. It now refuses it, as `invite_member_by_phone`
--   does: ownership is not something an invitation hands out.

-- Replaced from 20261012130000_sealed_pii.sql. A vehicle can be handed only to an active worker
-- of the same business, the rule `assign_vehicle` already applies (audit 2026-12-18).
CREATE OR REPLACE FUNCTION public.register_vehicle(
  p_idempotency_key text,
  p_type public.vehicle_type,
  p_plate text,
  p_organization_id uuid DEFAULT NULL,
  p_assigned_worker_id uuid DEFAULT NULL,
  p_documents_expire_on date DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_plate text := private.normalise_identifier(p_plate);
  v_index bytea;
  v_claim jsonb;
  v_id    uuid := gen_random_uuid();
BEGIN
  IF p_type IS NULL OR v_plate IS NULL OR length(v_plate) NOT BETWEEN 2 AND 15 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_index := private.blind_index('vehicle_plate', v_plate);

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'register_vehicle',
    jsonb_build_object('type', p_type, 'blind_index', encode(v_index, 'hex'),
                       'organization_id', p_organization_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'vehicle_id')::uuid;
  END IF;

  IF p_organization_id IS NOT NULL
     AND coalesce(private.org_role(p_organization_id, v_uid)::text, '')
         NOT IN ('owner', 'dispatcher') THEN
    RAISE EXCEPTION 'ERR_ORG_ROLE_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
  IF p_assigned_worker_id IS NOT NULL
     AND (p_organization_id IS NULL
          OR private.org_role(p_organization_id, p_assigned_worker_id) IS DISTINCT FROM 'worker') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a vehicle goes to an active worker of the same business';
  END IF;
  INSERT INTO public.vehicles (id, organization_id, owner_user_id, type, plate_ciphertext,
                               plate_blind_index, plate_masked, assigned_worker_id,
                               documents_expire_on)
  VALUES (v_id, p_organization_id,
          CASE WHEN p_organization_id IS NULL THEN v_uid END,
          p_type, private.seal('vehicle_plate', v_plate, 'vehicle:' || v_id), v_index,
          private.mask_tail(v_plate, 3), p_assigned_worker_id, p_documents_expire_on);

  -- An individual provider's own vehicle is the one their profile advertises.
  IF p_organization_id IS NULL THEN
    PERFORM private.ensure_provider_profile(v_uid);
    UPDATE public.provider_profiles pp SET vehicle_type = p_type WHERE pp.user_id = v_uid;
  END IF;

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('vehicle_id', v_id));
  RETURN v_id;
END $$;

-- Replaced from 20260922120800_provider_card_and_keys.sql. Nobody is invited as an owner, the
-- rule `invite_member_by_phone` already applies (audit 2026-12-18).
CREATE OR REPLACE FUNCTION public.invite_member(
  p_idempotency_key text, p_organization_id uuid, p_user_id uuid, p_role public.business_role)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_claim jsonb;
BEGIN
  IF private.org_role(p_organization_id, v_uid) IS DISTINCT FROM 'owner' THEN
    RAISE EXCEPTION 'ERR_ORG_ROLE_REQUIRED' USING ERRCODE = 'P0001';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'invite_member',
    jsonb_build_object('organization_id', p_organization_id, 'user_id', p_user_id,
                       'role', p_role));
  IF v_claim IS NOT NULL THEN
    RETURN true;
  END IF;

  IF p_user_id IS NULL OR p_role IS NULL OR p_role = 'owner' OR p_user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.user_id = p_user_id) THEN
    RAISE EXCEPTION 'ERR_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.organization_members (organization_id, user_id, role, invited_by)
  VALUES (p_organization_id, p_user_id, p_role, v_uid)
  ON CONFLICT (organization_id, user_id) DO UPDATE
  SET role = excluded.role,
      status = CASE WHEN public.organization_members.status = 'removed' THEN 'invited'
                    ELSE public.organization_members.status END;

  PERFORM private.emit_event('organization', p_organization_id::text, 'organization.member_invited',
    jsonb_build_object('user_id', p_user_id, 'role', p_role, 'invited_by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, jsonb_build_object('ok', true));
  RETURN true;
END $$;
