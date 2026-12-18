-- Security pass 2026-12-18: sealed values stay inside the database (data brief item 4).
--
-- ADR-0007 seals registration numbers, tax ids, plates and contact phones, and serves clients
-- only the masked form. Three tables still granted SELECT on every column, so the ciphertext and
-- the blind index left the database with each read; `payout_accounts` already shows the right
-- shape. Every client reads the `*_masked` columns and none of these (web-admin, web-customer
-- and the app each name their columns), so the grants become column lists without them.

REVOKE SELECT ON public.organizations FROM authenticated;
GRANT SELECT (id, legal_name, country_code, verification_status, created_by, created_at,
              updated_at, suspended_until, suspension_reason_key, verification_note_key,
              verified_at, reviewed_by, registration_masked, business_type, tax_id_masked,
              industry, address_line, city, state_region, contact_email, contact_phone,
              is_customer, is_provider, onboarded_by)
  ON public.organizations TO authenticated;

REVOKE SELECT ON public.vehicles FROM authenticated;
GRANT SELECT (id, organization_id, owner_user_id, type, assigned_worker_id, documents_status,
              documents_expire_on, created_at, updated_at, plate_masked)
  ON public.vehicles TO authenticated;

REVOKE SELECT ON public.trusted_contacts FROM authenticated;
GRANT SELECT (id, user_id, name, relationship_key, created_at, phone_masked)
  ON public.trusted_contacts TO authenticated;
