-- Business accounts (owner brief 2026-12-10).
--
-- 1. A business can **order** services, not only provide them: a request may name the
--    organisation it is placed for, with the details a business needs on the job (purchase
--    order, cost centre, who meets the provider on site, whether an invoice is needed).
-- 2. A business registers with its full company details, for either purpose, through one
--    function the app, the website and an admin's onboarding all share.
-- 3. BU-01 is enforced at last: an organisation cannot bid until it is verified.
--    `private.org_can_bid` has existed since Phase 3 and nothing called it.
-- 4. Admin: `country_admin` is a per-country administrator — verification and support within
--    their own countries, plus onboarding people and businesses. `super_admin` stays the
--    unscoped owner role. Business verification is scoped by country, which it never was.

-- ---------------------------------------------------------------------------
-- Company details
-- ---------------------------------------------------------------------------
SELECT private.create_field_data_key('organization_tax_id');

CREATE TYPE public.business_type AS ENUM (
  'limited_company', 'public_company', 'sole_proprietorship', 'partnership',
  'ngo', 'government', 'other');

ALTER TABLE public.organizations
  ADD COLUMN business_type     public.business_type,
  ADD COLUMN tax_id_ciphertext bytea,
  ADD COLUMN tax_id_masked     text,
  ADD COLUMN industry          text CHECK (length(industry) <= 80),
  ADD COLUMN address_line      text CHECK (length(address_line) <= 200),
  ADD COLUMN city              text CHECK (length(city) <= 80),
  ADD COLUMN state_region      text CHECK (length(state_region) <= 80),
  ADD COLUMN contact_email     text CHECK (contact_email IS NULL
                                 OR contact_email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),
  ADD COLUMN contact_phone     text CHECK (contact_phone IS NULL OR contact_phone ~ '^\+?[0-9]{7,15}$'),
  ADD COLUMN is_customer       boolean NOT NULL DEFAULT false,
  ADD COLUMN is_provider       boolean NOT NULL DEFAULT false,
  ADD COLUMN onboarded_by      uuid REFERENCES auth.users (id);

COMMENT ON COLUMN public.organizations.tax_id_ciphertext IS
  'Sealed with the organization_tax_id key, context organization:<id> (ADR-0018).';

-- Every organisation before today was registered to provide.
UPDATE public.organizations SET is_provider = true;

-- ---------------------------------------------------------------------------
-- One registration path for a business, whoever starts it
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.upsert_business(
  p_owner uuid, p_actor uuid, p_purpose text, p_legal_name text, p_registration_number text,
  p_business_type public.business_type, p_tax_id text, p_industry text, p_address_line text,
  p_city text, p_state_region text, p_contact_email text, p_contact_phone text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_number  text := private.normalise_identifier(p_registration_number);
  v_tax     text := private.normalise_identifier(p_tax_id);
  v_email   text := nullif(lower(btrim(coalesce(p_contact_email, ''))), '');
  v_phone   text := nullif(regexp_replace(coalesce(p_contact_phone, ''), '[^0-9+]', '', 'g'), '');
  v_index   bytea;
  v_country char(2);
  v_id      uuid;
  v_owned   public.organizations%ROWTYPE;
  v_linked  uuid;
BEGIN
  IF p_purpose IS NULL OR p_purpose NOT IN ('customer', 'provider')
     OR p_legal_name IS NULL OR length(btrim(p_legal_name)) NOT BETWEEN 2 AND 160
     OR v_number IS NULL OR length(v_number) NOT BETWEEN 3 AND 40
     OR p_business_type IS NULL
     OR (v_tax IS NOT NULL AND length(v_tax) NOT BETWEEN 3 AND 40)
     OR (v_email IS NOT NULL AND v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$')
     OR (v_phone IS NOT NULL AND v_phone !~ '^\+?[0-9]{7,15}$')
     OR length(coalesce(p_address_line, '')) > 200
     OR length(coalesce(p_city, '')) > 80
     OR length(coalesce(p_state_region, '')) > 80
     OR length(coalesce(p_industry, '')) > 80 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_index := private.blind_index('organization_registration', v_number);

  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = p_owner;
  IF v_country IS NULL THEN
    RAISE EXCEPTION 'ERR_COUNTRY_NOT_SET' USING ERRCODE = 'P0001';
  END IF;

  SELECT o.* INTO v_owned
  FROM public.organizations o
  JOIN public.organization_members m ON m.organization_id = o.id
  WHERE m.user_id = p_owner AND m.role = 'owner' AND m.status = 'active'
  ORDER BY o.created_at
  LIMIT 1;

  IF FOUND THEN
    -- One person owns one business. Registering the same one again adds the other purpose
    -- and fills in details; a different number is a second business, which is refused.
    IF v_owned.registration_blind_index <> v_index THEN
      RAISE EXCEPTION 'ERR_ALREADY_IN_ORGANIZATION' USING ERRCODE = 'P0001';
    END IF;
    v_id := v_owned.id;
    UPDATE public.organizations o SET
      -- The registered name is what was verified; it is fixed from then on (RLS matrix §4).
      legal_name    = CASE WHEN o.verification_status = 'verified' THEN o.legal_name
                           ELSE btrim(p_legal_name) END,
      business_type = p_business_type,
      tax_id_ciphertext = coalesce(private.seal('organization_tax_id', v_tax, 'organization:' || o.id),
                                   o.tax_id_ciphertext),
      tax_id_masked = coalesce(private.mask_tail(v_tax, 4), o.tax_id_masked),
      industry      = coalesce(nullif(btrim(p_industry), ''), o.industry),
      address_line  = coalesce(nullif(btrim(p_address_line), ''), o.address_line),
      city          = coalesce(nullif(btrim(p_city), ''), o.city),
      state_region  = coalesce(nullif(btrim(p_state_region), ''), o.state_region),
      contact_email = coalesce(v_email, o.contact_email),
      contact_phone = coalesce(v_phone, o.contact_phone),
      is_customer   = o.is_customer OR p_purpose = 'customer',
      is_provider   = o.is_provider OR p_purpose = 'provider'
    WHERE o.id = v_id;
  ELSE
    -- A worker or dispatcher of another business is that business's, not a new one's.
    IF EXISTS (SELECT 1 FROM public.organization_members m
               WHERE m.user_id = p_owner AND m.status = 'active') THEN
      RAISE EXCEPTION 'ERR_ALREADY_IN_ORGANIZATION' USING ERRCODE = 'P0001';
    END IF;
    IF EXISTS (SELECT 1 FROM public.organizations o
               WHERE o.country_code = v_country AND o.registration_blind_index = v_index) THEN
      RAISE EXCEPTION 'ERR_ORGANIZATION_ALREADY_REGISTERED' USING ERRCODE = 'P0001';
    END IF;
    v_id := gen_random_uuid();
    INSERT INTO public.organizations (
      id, legal_name, country_code, registration_number_ciphertext, registration_blind_index,
      registration_masked, created_by, business_type, tax_id_ciphertext, tax_id_masked,
      industry, address_line, city, state_region, contact_email, contact_phone,
      is_customer, is_provider, onboarded_by)
    VALUES (
      v_id, btrim(p_legal_name), v_country,
      private.seal('organization_registration', v_number, 'organization:' || v_id),
      v_index, private.mask_tail(v_number, 4), p_owner, p_business_type,
      private.seal('organization_tax_id', v_tax, 'organization:' || v_id),
      private.mask_tail(v_tax, 4),
      nullif(btrim(p_industry), ''), nullif(btrim(p_address_line), ''),
      nullif(btrim(p_city), ''), nullif(btrim(p_state_region), ''), v_email, v_phone,
      p_purpose = 'customer', p_purpose = 'provider',
      CASE WHEN p_actor <> p_owner THEN p_actor END);
    INSERT INTO public.organization_members (organization_id, user_id, role, status, joined_at)
    VALUES (v_id, p_owner, 'owner', 'active', now());
    PERFORM private.emit_event('organization', v_id::text, 'organization.registered',
      jsonb_build_object('created_by', p_owner, 'country_code', v_country,
                         'purpose', p_purpose, 'onboarded_by',
                         CASE WHEN p_actor <> p_owner THEN p_actor END));
  END IF;

  IF p_purpose = 'provider' THEN
    PERFORM private.ensure_provider_profile(p_owner);
    SELECT pp.organization_id INTO v_linked FROM public.provider_profiles pp
    WHERE pp.user_id = p_owner;
    IF v_linked IS NOT NULL AND v_linked <> v_id THEN
      RAISE EXCEPTION 'ERR_ALREADY_IN_ORGANIZATION' USING ERRCODE = 'P0001';
    END IF;
    UPDATE public.provider_profiles pp
    SET organization_id = v_id, kind = 'business',
        business_name = (SELECT o.legal_name FROM public.organizations o WHERE o.id = v_id)
    WHERE pp.user_id = p_owner;
  END IF;
  RETURN v_id;
END $$;

CREATE FUNCTION public.register_business(
  p_idempotency_key text, p_purpose text, p_legal_name text, p_registration_number text,
  p_business_type public.business_type, p_tax_id text DEFAULT NULL,
  p_industry text DEFAULT NULL, p_address_line text DEFAULT NULL, p_city text DEFAULT NULL,
  p_state_region text DEFAULT NULL, p_contact_email text DEFAULT NULL,
  p_contact_phone text DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_number text := private.normalise_identifier(p_registration_number);
  v_claim  jsonb;
  v_id     uuid;
BEGIN
  IF v_number IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- The blind index, never the number, goes into the idempotency record.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'register_business',
    jsonb_build_object('purpose', p_purpose, 'legal_name', p_legal_name,
      'blind_index', encode(private.blind_index('organization_registration', v_number), 'hex')));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'organization_id')::uuid;
  END IF;

  v_id := private.upsert_business(v_uid, v_uid, p_purpose, p_legal_name, p_registration_number,
    p_business_type, p_tax_id, p_industry, p_address_line, p_city, p_state_region,
    p_contact_email, p_contact_phone);

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('organization_id', v_id));
  RETURN v_id;
END $$;

-- The businesses the caller may act for: owners and dispatchers, the two roles that already
-- run a business's work (BU-06).
CREATE FUNCTION public.my_business_accounts()
RETURNS TABLE (
  organization_id uuid, legal_name text, role public.business_role,
  verification_status public.verification_status, business_type public.business_type,
  is_customer boolean, is_provider boolean, suspended boolean, registration_masked text,
  tax_id_masked text, industry text, address_line text, city text, state_region text,
  contact_email text, contact_phone text)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT o.id, o.legal_name, m.role, o.verification_status, o.business_type,
         o.is_customer, o.is_provider,
         o.suspended_until IS NOT NULL AND o.suspended_until > now(),
         o.registration_masked, o.tax_id_masked, o.industry, o.address_line, o.city,
         o.state_region, o.contact_email, o.contact_phone
  FROM public.organization_members m
  JOIN public.organizations o ON o.id = m.organization_id
  WHERE m.user_id = auth.uid() AND m.status = 'active' AND m.role IN ('owner', 'dispatcher')
  ORDER BY o.created_at;
$$;

-- ---------------------------------------------------------------------------
-- Requests placed for a business
-- ---------------------------------------------------------------------------
ALTER TABLE public.requests ADD COLUMN organization_id uuid REFERENCES public.organizations (id);
CREATE INDEX requests_organization ON public.requests (organization_id, created_at DESC)
  WHERE organization_id IS NOT NULL;

-- One SELECT policy, not two (the advisor's multiple_permissive_policies): the owner and the
-- dispatchers of the business a request was placed for read it too.
DROP POLICY requests_read_own ON public.requests;
CREATE POLICY requests_read_own ON public.requests FOR SELECT TO authenticated
  USING (customer_id = (SELECT auth.uid())
         OR (SELECT private.is_assigned_job_provider(requests.id))
         OR (SELECT private.admin_may_read_country(requests.country_code,
               ARRAY['support_agent', 'dispute_officer']::public.admin_role[]))
         OR (organization_id IS NOT NULL
             AND private.org_role(organization_id, (SELECT auth.uid()))
                 IN ('owner'::public.business_role, 'dispatcher'::public.business_role)));

-- Kept apart from `requests` because the feed and the offers board read that table: a
-- provider bidding has no business knowing who meets them on site until they are funded.
CREATE TABLE public.request_business_details (
  request_id           uuid PRIMARY KEY REFERENCES public.requests (id) ON DELETE CASCADE,
  organization_id      uuid NOT NULL REFERENCES public.organizations (id),
  po_reference         text CHECK (length(po_reference) <= 60),
  cost_center          text CHECK (length(cost_center) <= 60),
  onsite_contact_name  text CHECK (length(onsite_contact_name) <= 80),
  onsite_contact_phone text CHECK (onsite_contact_phone IS NULL
                         OR onsite_contact_phone ~ '^\+?[0-9]{7,15}$'),
  invoice_required     boolean NOT NULL DEFAULT false,
  set_by               uuid NOT NULL REFERENCES auth.users (id),
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX request_business_details_org ON public.request_business_details (organization_id);

ALTER TABLE public.request_business_details ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.request_business_details FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.request_business_details FROM anon, authenticated;
GRANT SELECT ON public.request_business_details TO authenticated;
GRANT ALL ON public.request_business_details TO service_role;
CREATE POLICY request_business_details_read ON public.request_business_details
  FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.requests r
                 WHERE r.id = request_id AND r.customer_id = (SELECT auth.uid()))
         OR private.org_role(organization_id, (SELECT auth.uid()))
            IN ('owner'::public.business_role, 'dispatcher'::public.business_role)
         OR private.is_assigned_job_provider(request_id)
         OR private.admin_may_read_request(request_id,
              ARRAY['support_agent', 'dispute_officer', 'finance_officer']::public.admin_role[]));
CREATE TRIGGER request_business_details_touch BEFORE UPDATE ON public.request_business_details
  FOR EACH ROW EXECUTE FUNCTION private.touch_updated_at();

-- Called between create_request and publish_request, while the request is still a draft.
-- A NULL organisation turns the request back into a personal one.
CREATE FUNCTION public.set_request_business_details(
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
  v_phone text := nullif(regexp_replace(coalesce(p_onsite_contact_phone, ''), '[^0-9+]', '', 'g'), '');
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'set_request_business_details',
    jsonb_build_object('request_id', p_request_id, 'organization_id', p_organization_id,
                       'po', p_po_reference, 'cost_center', p_cost_center,
                       'contact', p_onsite_contact_name, 'invoice', p_invoice_required));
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
    DELETE FROM public.request_business_details d WHERE d.request_id = p_request_id;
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
            nullif(btrim(p_cost_center), ''), nullif(btrim(p_onsite_contact_name), ''),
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

-- ---------------------------------------------------------------------------
-- BU-01: a business bids only once it is verified
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.offer_threads_set_org()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NEW.organization_id IS NULL THEN
    SELECT pp.organization_id INTO NEW.organization_id
    FROM public.provider_profiles pp WHERE pp.user_id = NEW.provider_id;
  END IF;
  IF NEW.organization_id IS NOT NULL AND NOT private.org_can_bid(NEW.organization_id) THEN
    RAISE EXCEPTION 'ERR_ORGANIZATION_NOT_VERIFIED' USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END $$;

-- ---------------------------------------------------------------------------
-- Country admins
-- ---------------------------------------------------------------------------
-- A country admin carries the verification officer's and the support agent's powers, and the
-- existing scope helpers confine both to `country_scope`. Everything else they need
-- (onboarding) names `country_admin` itself.
CREATE OR REPLACE FUNCTION private.has_admin_role(p_roles public.admin_role[])
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce(auth.jwt() ->> 'aal', '') = 'aal2'
     AND EXISTS (
       SELECT 1 FROM public.admin_users a
       WHERE a.user_id = auth.uid()
         AND a.disabled_at IS NULL
         AND (a.roles && p_roles
              OR ('country_admin' = ANY (a.roles)
                  AND p_roles && ARRAY['verification_officer',
                                       'support_agent']::public.admin_role[])));
$$;

-- A country admin with no country would be a platform admin by accident: NULL scope means
-- every country.
CREATE FUNCTION private.admin_users_country_admin_scoped()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF 'country_admin' = ANY (NEW.roles)
     AND (NEW.country_scope IS NULL OR cardinality(NEW.country_scope) = 0) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a country admin needs at least one country';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER admin_users_country_admin_scoped BEFORE INSERT OR UPDATE ON public.admin_users
  FOR EACH ROW EXECUTE FUNCTION private.admin_users_country_admin_scoped();

-- What the console needs to draw itself: the caller's roles and countries.
CREATE FUNCTION public.admin_me()
RETURNS TABLE (user_id uuid, roles public.admin_role[], country_scope text[],
               is_super_admin boolean, display_name text)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT a.user_id, a.roles, a.country_scope::text[], 'super_admin' = ANY (a.roles),
         p.display_name
  FROM public.admin_users a
  LEFT JOIN public.profiles p ON p.user_id = a.user_id
  WHERE a.user_id = auth.uid() AND a.disabled_at IS NULL;
$$;

-- Business verification, scoped by country (it was role-only).
CREATE OR REPLACE FUNCTION public.business_verification_queue(p_limit integer DEFAULT 100)
RETURNS TABLE (
  organization_id uuid, legal_name text, country_code char(2),
  verification_status public.verification_status, members integer, vehicles integer,
  created_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'verification_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT o.id, o.legal_name, o.country_code, o.verification_status,
         (SELECT count(*)::integer FROM public.organization_members m
          WHERE m.organization_id = o.id AND m.status = 'active'),
         (SELECT count(*)::integer FROM public.vehicles v WHERE v.organization_id = o.id),
         o.created_at
  FROM public.organizations o
  WHERE o.verification_status IN ('unverified', 'pending', 'in_review')
    AND private.admin_may_read_country(o.country_code,
          ARRAY['verification_officer']::public.admin_role[])
  ORDER BY o.created_at
  LIMIT least(greatest(coalesce(p_limit, 100), 1), 500);
END $$;

CREATE OR REPLACE FUNCTION public.decide_business_verification(
  p_idempotency_key text, p_organization_id uuid, p_approve boolean,
  p_reason_key text DEFAULT NULL)
RETURNS public.verification_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_org    public.organizations%ROWTYPE;
  v_status public.verification_status;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'verification_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF NOT p_approve AND (p_reason_key IS NULL OR p_reason_key !~ '^[a-z0-9_]{3,60}$') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a rejection needs a reason key';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'decide_business_verification',
    jsonb_build_object('organization_id', p_organization_id, 'approve', p_approve));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.verification_status;
  END IF;

  SELECT * INTO v_org FROM public.organizations o WHERE o.id = p_organization_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_ORGANIZATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- Another country's business is not this officer's to decide.
  IF NOT private.admin_may_read_country(v_org.country_code,
           ARRAY['verification_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- Nobody verifies a business they are part of, however senior they are.
  IF EXISTS (SELECT 1 FROM public.organization_members m
             WHERE m.organization_id = p_organization_id AND m.user_id = v_uid
               AND m.status <> 'removed')
     OR v_org.created_by = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you are part of this organisation';
  END IF;
  IF v_org.verification_status = 'verified' AND p_approve THEN
    RETURN 'verified'::public.verification_status;
  END IF;

  v_status := (CASE WHEN p_approve THEN 'verified' ELSE 'rejected' END)::public.verification_status;

  UPDATE public.organizations o
  SET verification_status = v_status,
      verification_note_key = p_reason_key,
      verified_at = CASE WHEN p_approve THEN now() END,
      reviewed_by = v_uid
  WHERE o.id = p_organization_id;

  PERFORM private.notify(v_org.created_by, 'system',
    CASE WHEN p_approve THEN 'notification.business.verified.title'
         ELSE 'notification.business.rejected.title' END,
    CASE WHEN p_approve THEN 'notification.business.verified.body'
         ELSE 'notification.business.rejected.body' END,
    jsonb_build_object('organization_id', p_organization_id, 'reason_key', p_reason_key),
    '/business');
  PERFORM private.audit_write('admin.decide_business_verification', 'public.organizations',
    p_organization_id::text,
    jsonb_build_object('verification_status', v_org.verification_status),
    jsonb_build_object('verification_status', v_status), p_reason_key);
  PERFORM private.emit_event('admin', p_organization_id::text, 'business.verification_decided',
    jsonb_build_object('organization_id', p_organization_id, 'status', v_status,
                       'reason_key', p_reason_key, 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;

-- The company details a reviewer needs, masked where they are identifiers.
CREATE FUNCTION public.admin_business_profile(p_organization_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_org public.organizations%ROWTYPE;
BEGIN
  SELECT * INTO v_org FROM public.organizations o WHERE o.id = p_organization_id;
  IF NOT FOUND OR NOT private.admin_may_read_country(v_org.country_code,
       ARRAY['verification_officer', 'support_agent', 'finance_officer',
             'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_ORGANIZATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  RETURN jsonb_build_object(
    'organization_id', v_org.id, 'legal_name', v_org.legal_name,
    'country_code', v_org.country_code, 'business_type', v_org.business_type,
    'registration_masked', v_org.registration_masked, 'tax_id_masked', v_org.tax_id_masked,
    'industry', v_org.industry, 'address_line', v_org.address_line, 'city', v_org.city,
    'state_region', v_org.state_region, 'contact_email', v_org.contact_email,
    'contact_phone', v_org.contact_phone, 'is_customer', v_org.is_customer,
    'is_provider', v_org.is_provider, 'verification_status', v_org.verification_status,
    'suspended_until', v_org.suspended_until, 'created_at', v_org.created_at,
    'onboarded_by_admin', v_org.onboarded_by IS NOT NULL,
    'owner', (SELECT jsonb_build_object('user_id', p.user_id, 'display_name', p.display_name)
              FROM public.organization_members m
              JOIN public.profiles p ON p.user_id = m.user_id
              WHERE m.organization_id = v_org.id AND m.role = 'owner' AND m.status = 'active'
              LIMIT 1),
    'members', (SELECT count(*) FROM public.organization_members m
                WHERE m.organization_id = v_org.id AND m.status = 'active'));
END $$;

-- ---------------------------------------------------------------------------
-- Onboarding: an admin opens an account for a person or a business
-- ---------------------------------------------------------------------------
-- The account itself is created by the `admin-onboard` Edge Function (only the Auth admin API
-- can create a sign-in); these functions authorise it and finish it.
CREATE TABLE public.admin_onboardings (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id         uuid NOT NULL REFERENCES auth.users (id),
  account_kind    text NOT NULL CHECK (account_kind IN ('individual', 'business')),
  purpose         text NOT NULL CHECK (purpose IN ('customer', 'provider')),
  organization_id uuid REFERENCES public.organizations (id),
  country_code    char(2) NOT NULL REFERENCES public.countries (code),
  onboarded_by    uuid NOT NULL REFERENCES auth.users (id),
  created_at      timestamptz NOT NULL DEFAULT now(),
  CHECK ((account_kind = 'business') = (organization_id IS NOT NULL))
);
CREATE INDEX admin_onboardings_country ON public.admin_onboardings (country_code, created_at DESC);

ALTER TABLE public.admin_onboardings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.admin_onboardings FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.admin_onboardings FROM anon, authenticated;
GRANT SELECT ON public.admin_onboardings TO authenticated;
GRANT ALL ON public.admin_onboardings TO service_role;
CREATE POLICY admin_onboardings_read ON public.admin_onboardings FOR SELECT TO authenticated
  USING (private.admin_may_read_country(country_code,
           ARRAY['country_admin']::public.admin_role[]));

CREATE FUNCTION private.may_onboard(p_actor uuid, p_country char(2))
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.admin_users a
    WHERE a.user_id = p_actor AND a.disabled_at IS NULL
      AND ('super_admin' = ANY (a.roles)
           OR ('country_admin' = ANY (a.roles)
               AND p_country = ANY (a.country_scope))));
$$;

-- Asked by the Edge Function with the admin's own token, so the second factor is checked.
CREATE FUNCTION public.admin_onboarding_authorise(p_country text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_country char(2) := upper(p_country);
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'country_admin']::public.admin_role[])
     OR NOT private.may_onboard(auth.uid(), v_country) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.countries c
                 WHERE c.code = v_country AND c.status IN ('beta', 'live')) THEN
    RAISE EXCEPTION 'ERR_COUNTRY_NOT_SUPPORTED' USING ERRCODE = 'P0001';
  END IF;
  RETURN true;
END $$;

-- Finishes an account the Edge Function has just created. service_role only.
CREATE FUNCTION public.gateway_complete_onboarding(p_actor uuid, p_user_id uuid, p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_country char(2) := upper(p_payload ->> 'country_code');
  v_kind    text := p_payload ->> 'account_kind';
  v_purpose text := p_payload ->> 'purpose';
  v_name    text := nullif(btrim(coalesce(p_payload ->> 'full_name', '')), '');
  v_org     uuid;
BEGIN
  IF NOT private.may_onboard(p_actor, v_country) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_kind NOT IN ('individual', 'business') OR v_purpose NOT IN ('customer', 'provider')
     OR v_name IS NULL OR length(v_name) > 80 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.user_id = p_user_id) THEN
    RAISE EXCEPTION 'ERR_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.profiles p
  SET display_name = v_name,
      country_code = coalesce(p.country_code, v_country)
  WHERE p.user_id = p_user_id;
  IF (SELECT p.country_code FROM public.profiles p WHERE p.user_id = p_user_id) <> v_country THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'the account belongs to another country';
  END IF;

  IF v_kind = 'business' THEN
    v_org := private.upsert_business(p_user_id, p_actor, v_purpose,
      p_payload ->> 'legal_name', p_payload ->> 'registration_number',
      (p_payload ->> 'business_type')::public.business_type, p_payload ->> 'tax_id',
      p_payload ->> 'industry', p_payload ->> 'address_line', p_payload ->> 'city',
      p_payload ->> 'state_region', p_payload ->> 'contact_email',
      p_payload ->> 'contact_phone');
  ELSIF v_purpose = 'provider' THEN
    PERFORM private.ensure_provider_profile(p_user_id);
  END IF;

  INSERT INTO public.admin_onboardings (user_id, account_kind, purpose, organization_id,
                                        country_code, onboarded_by)
  VALUES (p_user_id, v_kind, v_purpose, v_org, v_country, p_actor);

  PERFORM private.audit_write('admin.onboard_account', 'auth.users', p_user_id::text, NULL,
    jsonb_build_object('account_kind', v_kind, 'purpose', v_purpose, 'country_code', v_country,
                       'organization_id', v_org, 'onboarded_by', p_actor));
  RETURN jsonb_build_object('user_id', p_user_id, 'organization_id', v_org);
END $$;

CREATE FUNCTION public.admin_onboardings_list(p_limit integer DEFAULT 50)
RETURNS TABLE (id uuid, user_id uuid, display_name text, email text, phone text,
               account_kind text, purpose text, organization_id uuid, legal_name text,
               country_code char(2), onboarded_by_name text, created_at timestamptz)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'country_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT a.id, a.user_id, p.display_name, u.email::text, u.phone::text, a.account_kind,
         a.purpose, a.organization_id, o.legal_name, a.country_code, ap.display_name,
         a.created_at
  FROM public.admin_onboardings a
  JOIN auth.users u ON u.id = a.user_id
  LEFT JOIN public.profiles p ON p.user_id = a.user_id
  LEFT JOIN public.profiles ap ON ap.user_id = a.onboarded_by
  LEFT JOIN public.organizations o ON o.id = a.organization_id
  WHERE private.admin_may_read_country(a.country_code,
          ARRAY['country_admin']::public.admin_role[])
  ORDER BY a.created_at DESC
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.upsert_business(uuid, uuid, text, text, text, public.business_type, text, text, text,
                          text, text, text, text),
  private.admin_users_country_admin_scoped(),
  private.may_onboard(uuid, char),
  public.register_business(text, text, text, text, public.business_type, text, text, text,
                           text, text, text, text),
  public.my_business_accounts(),
  public.set_request_business_details(text, uuid, uuid, text, text, text, text, boolean),
  public.admin_me(),
  public.admin_business_profile(uuid),
  public.admin_onboarding_authorise(text),
  public.gateway_complete_onboarding(uuid, uuid, jsonb),
  public.admin_onboardings_list(integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.register_business(text, text, text, text, public.business_type, text, text, text,
                           text, text, text, text),
  public.my_business_accounts(),
  public.set_request_business_details(text, uuid, uuid, text, text, text, text, boolean),
  public.admin_me(),
  public.admin_business_profile(uuid),
  public.admin_onboarding_authorise(text),
  public.admin_onboardings_list(integer)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_complete_onboarding(uuid, uuid, jsonb) TO service_role;
