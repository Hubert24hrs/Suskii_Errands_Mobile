-- Small points found when the server parts of version 1.7 were tried against the apps that are out.
--
--   * `public.set_request_business_details`: the business may be left out of the call, which means that there
--     is none. The published apps leave an empty value out, so there was no function for them to call, and an
--     errand could not be made a personal one again after it had been for a business.
--   * Ask Suskii may read 5,000 tokens a round instead of 4,000. Its instructions take about 3,400 of them, so
--     only the last few messages of a conversation fitted beside them. The money for everybody together
--     (`ai.budget`) stays as it is.

-- Restated from 20261231110100 for the default of `p_organization_id`; the body is the same.
CREATE OR REPLACE FUNCTION public.set_request_business_details(
  p_idempotency_key text, p_request_id uuid, p_organization_id uuid DEFAULT NULL,
  p_po_reference text DEFAULT NULL, p_cost_center text DEFAULT NULL,
  p_onsite_contact_name text DEFAULT NULL, p_onsite_contact_phone text DEFAULT NULL,
  p_invoice_required boolean DEFAULT false)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_claim jsonb;
  v_req   public.requests%ROWTYPE;
  v_org   public.organizations%ROWTYPE;
  v_name  text := nullif(btrim(p_onsite_contact_name), '');
  v_phone text := nullif(regexp_replace(coalesce(p_onsite_contact_phone, ''), '[^0-9+]', '', 'g'), '');
BEGIN
  -- The number is part of the claim for a personal errand only. A call for a business errand is
  -- hashed as it always was, so that a retry under way while this is deployed is still known.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'set_request_business_details',
    jsonb_build_object('request_id', p_request_id, 'organization_id', p_organization_id,
                       'po', p_po_reference, 'cost_center', p_cost_center,
                       'contact', p_onsite_contact_name, 'invoice', p_invoice_required)
    || CASE WHEN p_organization_id IS NULL AND v_phone IS NOT NULL
            THEN jsonb_build_object('contact_phone', v_phone) ELSE '{}'::jsonb END);
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'organization_id')::uuid;
  END IF;

  SELECT * INTO v_req FROM public.requests r WHERE r.id = p_request_id FOR UPDATE;
  IF NOT FOUND OR v_req.customer_id <> v_uid THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_req.status <> 'draft' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  IF p_organization_id IS NULL THEN
    IF length(coalesce(p_onsite_contact_name, '')) > 80
       OR (v_phone IS NOT NULL AND v_phone !~ '^\+?[0-9]{7,15}$') THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
    END IF;

    DELETE FROM public.request_business_details d WHERE d.request_id = p_request_id;
    IF v_name IS NOT NULL OR v_phone IS NOT NULL THEN
      INSERT INTO public.request_business_details (
        request_id, organization_id, onsite_contact_name, onsite_contact_phone, set_by)
      VALUES (p_request_id, NULL, v_name, v_phone, v_uid);
    END IF;
    UPDATE public.requests r SET organization_id = NULL WHERE r.id = p_request_id;
  ELSE
    SELECT * INTO v_org FROM public.organizations o WHERE o.id = p_organization_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'ERR_ORGANIZATION_NOT_FOUND' USING ERRCODE = 'P0001';
    END IF;
    IF coalesce(private.org_role(p_organization_id, v_uid)::text, '')
         NOT IN ('owner', 'dispatcher') THEN
      RAISE EXCEPTION 'ERR_ORG_ROLE_REQUIRED' USING ERRCODE = 'P0001';
    END IF;
    IF v_org.suspended_until IS NOT NULL AND v_org.suspended_until > now() THEN
      RAISE EXCEPTION 'ERR_ORGANIZATION_SUSPENDED' USING ERRCODE = 'P0001';
    END IF;
    IF v_org.country_code <> v_req.country_code
       OR length(coalesce(p_po_reference, '')) > 60
       OR length(coalesce(p_cost_center, '')) > 60
       OR length(coalesce(p_onsite_contact_name, '')) > 80
       OR (v_phone IS NOT NULL AND v_phone !~ '^\+?[0-9]{7,15}$') THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.request_business_details (
      request_id, organization_id, po_reference, cost_center, onsite_contact_name,
      onsite_contact_phone, invoice_required, set_by)
    VALUES (p_request_id, p_organization_id, nullif(btrim(p_po_reference), ''),
            nullif(btrim(p_cost_center), ''), v_name,
            v_phone, coalesce(p_invoice_required, false), v_uid)
    ON CONFLICT (request_id) DO UPDATE SET
      organization_id      = EXCLUDED.organization_id,
      po_reference         = EXCLUDED.po_reference,
      cost_center          = EXCLUDED.cost_center,
      onsite_contact_name  = EXCLUDED.onsite_contact_name,
      onsite_contact_phone = EXCLUDED.onsite_contact_phone,
      invoice_required     = EXCLUDED.invoice_required,
      set_by               = EXCLUDED.set_by;
    UPDATE public.requests r SET organization_id = p_organization_id WHERE r.id = p_request_id;
    UPDATE public.organizations o SET is_customer = true
    WHERE o.id = p_organization_id AND NOT o.is_customer;
  END IF;

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('organization_id', p_organization_id));
  RETURN p_organization_id;
END $$;

UPDATE public.remote_config
SET value = jsonb_set(value, '{max_input_tokens_per_call}', '5000'::jsonb), updated_at = now()
WHERE key = 'ai.limits.concierge' AND (value ->> 'max_input_tokens_per_call')::integer = 4000;
