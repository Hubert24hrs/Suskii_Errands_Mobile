-- Somebody else at the place, for any errand (the owner, 2026-12-30; ADR-0074).
--
-- A business errand names who meets the provider on site (20261210170100). Somebody who orders from
-- abroad for a parent at home needs the same thing, so a personal errand can now carry that name
-- and phone number too: both optional, held to the same lengths and digits, and set while the
-- errand is a draft.
--
-- They live in the same table, because the rule for reading them is the same one and must stay
-- the same one: the customer, the provider once the errand is paid for and theirs, and staff who
-- may read the errand. A provider who only looks at the errand or bids on it never sees them. The
-- owners and dispatchers of a business are the readers a personal errand has none of. Apps that
-- show the contact of a business errand to its provider show this one without an update.
--
-- The two fields are for one reader and not a text that everybody sees, so the rules for
-- descriptions (20260921120200) do not look at them and a number typed here opens no case.

ALTER TABLE public.request_business_details
  ALTER COLUMN organization_id DROP NOT NULL,
  -- Without a business the row is the person at the place and nothing else.
  ADD CONSTRAINT request_business_details_personal CHECK (
    organization_id IS NOT NULL
    OR (po_reference IS NULL AND cost_center IS NULL AND NOT invoice_required
        AND (onsite_contact_name IS NOT NULL OR onsite_contact_phone IS NOT NULL)));
COMMENT ON TABLE public.request_business_details IS
  'What a business adds to its errand, and who meets the provider on site, for a business errand and a personal one alike. A personal errand has no organisation here, and a row only when somebody was named.';

-- Replaced whole. Otherwise the 20261210170100 definition.
--
-- Called between create_request and publish_request, while the request is still a draft. A NULL
-- organisation makes it a personal one, which keeps the contact and nothing else of a business
-- errand's details. With no contact either, there is nothing to keep.
CREATE OR REPLACE FUNCTION public.set_request_business_details(
  p_idempotency_key text, p_request_id uuid, p_organization_id uuid,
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
