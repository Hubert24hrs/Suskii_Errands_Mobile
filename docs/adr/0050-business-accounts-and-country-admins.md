# ADR-0050: Businesses order as well as provide, and each country has its own admins

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-10 |
| Deciders | Owner (brief 2026-12-10: business requests, business providers with company details, super admin plus per-country admins who onboard people and businesses); Claude Code (technical lead) |
| Supersedes | Nothing. Extends PRD `business.md` (BU-01 is now enforced) and `admin.md` (a fifth staff role) |
| Related | `supabase/migrations/20261210170000_country_admin_role.sql`, `…170100_business_accounts.sql`, `supabase/functions/admin-onboard`, RLS matrix §3, ADR-0018 (sealed identifiers) |

## Context

Organisations existed only as providers: `register_organization` took a name and a number and
turned the caller into a business provider. Nothing let a business **order** a service, the
"Business" choice on the app's Become-a-provider page registered nothing, `private.org_can_bid`
(BU-01) was written in Phase 3 and never called, and business verification checked the officer's
role but not their country. Staff roles were four specialists plus `super_admin`; no role meant
"this country's administrator", and nothing could open an account for somebody else.

## Decision

1. **One registration path for a business**, `register_business(purpose)`, shared by the app, the
   website and admin onboarding (`private.upsert_business`). Company details: legal name,
   registration number (sealed + blind index, one per country, as before), business type, tax ID
   (sealed, `organization_tax_id` key, masked tail kept), industry, address, city, state/region,
   company email and phone. `is_customer` / `is_provider` say what it registered for; registering
   the same number again adds the other purpose. One person owns one business.
2. **A request may be placed for a business.** `requests.organization_id` names it;
   `request_business_details` holds PO reference, cost centre, on-site contact and whether an
   invoice is needed. It is a separate table because bidding providers read `requests`, and the
   on-site contact is for the provider who is funded, not for every bidder. Owners and dispatchers
   order; the details are set while the request is a draft (`set_request_business_details`).
3. **BU-01 is enforced**: opening an offer thread for an unverified organisation raises
   `ERR_ORGANIZATION_NOT_VERIFIED`. Existing unverified business providers on staging stop being
   able to bid until an admin verifies them; that is the PRD's rule, not a regression.
4. **`country_admin`** is a staff role that must carry a `country_scope`. It holds the
   verification officer's and support agent's powers (through `private.has_admin_role`, so every
   existing scoped policy confines it to its countries) and onboarding. Money, disputes and
   platform configuration stay with their specialist roles and `super_admin`, which is the owner's
   unscoped role. Granting staff roles stays four-eyes between super admins.
5. **Onboarding** creates a confirmed, passwordless sign-in through the `admin-onboard` Edge
   Function: the admin's own token is checked first (aal2, role, country), then the service role
   creates the account, then `gateway_complete_onboarding` names it and sets up the provider
   profile or business. A refusal at the last step deletes the sign-in. Nothing is emailed; the
   person signs in with the usual code.

## Consequences

- Business verification is now country-scoped, closing a gap the 2026-09 scope audits missed.
- KYC decisions for individual providers remain whatever their functions check today; a country
  admin inherits exactly the verification officer's reach there.
- Invoices are a flag on the request, not a document; producing one is future work.
- Business payouts to the organisation's own account (BU-10) remain unbuilt.
