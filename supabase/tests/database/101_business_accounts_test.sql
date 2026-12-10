-- Business accounts and country admins (20261210170100, owner brief 2026-12-10): a business
-- registers with its company details for either purpose, orders services with its own
-- request details, cannot bid until verified (BU-01), and a country admin verifies and onboards
-- only inside their own countries.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(35);

UPDATE public.countries SET status = 'beta' WHERE code IN ('NG', 'KE') AND status = 'disabled';

INSERT INTO auth.users (id, phone) VALUES
  ('b1111111-1111-4111-8111-101010101010', '2348000010101'),   -- business customer (owner)
  ('b2222222-2222-4222-8222-101010101010', '2348000010102'),   -- another customer
  ('b3333333-3333-4333-8333-101010101010', '2348000010103'),   -- business provider (owner)
  ('b4444444-4444-4444-8444-101010101010', '2348000010104'),   -- country admin, NG
  ('b5555555-5555-4555-8555-101010101010', '2348000010105'),   -- country admin, KE
  ('b6666666-6666-4666-8666-101010101010', '2348000010106');   -- super admin
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('b7777777-7777-4777-8777-101010101010', 'onboarded@example.test', '{"country_code": "NG"}');
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id IN ('b1111111-1111-4111-8111-101010101010', 'b2222222-2222-4222-8222-101010101010',
                  'b4444444-4444-4444-8444-101010101010', 'b5555555-5555-4555-8555-101010101010',
                  'b6666666-6666-4666-8666-101010101010');
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'b3333333-3333-4333-8333-101010101010';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('b4444444-4444-4444-8444-101010101010', ARRAY['country_admin']::public.admin_role[],
   ARRAY['NG']::char(2)[]),
  ('b5555555-5555-4555-8555-101010101010', ARRAY['country_admin']::public.admin_role[],
   ARRAY['KE']::char(2)[]),
  ('b6666666-6666-4666-8666-101010101010', ARRAY['super_admin']::public.admin_role[], NULL);

CREATE TEMP TABLE ba (name text PRIMARY KEY, val text);
GRANT ALL ON ba TO authenticated, service_role;

CREATE FUNCTION pg_temp.act(p_user text, p_aal text DEFAULT 'aal1') RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal)::text, true);
  SELECT NULL::void;
$fn$;

-- ---------------------------------------------------------------------------
-- Registration
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b1111111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
INSERT INTO ba VALUES ('org', public.register_business('key-ba-reg-000000001', 'customer',
  'Obi Logistics Ltd', 'RC 123-456', 'limited_company', '12345678-0001', 'Logistics',
  '12 Marina Road', 'Lagos', 'Lagos', 'Accounts@Obi.example', '+2348011112222')::text);
SELECT is(public.register_business('key-ba-reg-000000001', 'customer',
  'Obi Logistics Ltd', 'RC 123-456', 'limited_company', '12345678-0001', 'Logistics',
  '12 Marina Road', 'Lagos', 'Lagos', 'Accounts@Obi.example', '+2348011112222')::text,
  (SELECT val FROM ba WHERE name = 'org'), 'a retried registration returns the same business');
SELECT is((SELECT count(*)::int FROM public.my_business_accounts()), 1,
  'the owner sees their business');
SELECT is((SELECT role::text || '|' || is_customer || '|' || is_provider || '|' ||
                  business_type::text || '|' || tax_id_masked || '|' || contact_email
           FROM public.my_business_accounts()),
  'owner|true|false|limited_company|••••••••0001|accounts@obi.example',
  'registered to order, with its type, a masked tax ID and a lower-cased email');
RESET ROLE;
SELECT ok((SELECT tax_id_ciphertext IS NOT NULL AND registration_number_ciphertext IS NOT NULL
           FROM public.organizations WHERE id = (SELECT val FROM ba WHERE name = 'org')::uuid),
  'both identifiers are sealed');

SELECT pg_temp.act('b2222222-2222-4222-8222-101010101010');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.register_business('key-ba-reg-000000002', 'customer',
  'Someone Else Ltd', 'RC123456', 'limited_company')$$,
  'P0001', 'ERR_ORGANIZATION_ALREADY_REGISTERED', 'one registration number, one business');
SELECT throws_ok($$SELECT public.register_business('key-ba-reg-000000003', 'customer',
  'Bad Mail Ltd', 'RC999999', 'limited_company', NULL, NULL, NULL, NULL, NULL, 'not-an-email')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a malformed company email is refused');
RESET ROLE;

SELECT pg_temp.act('b1111111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is(public.register_business('key-ba-reg-000000004', 'provider',
  'Obi Logistics Ltd', 'RC123456', 'limited_company')::text,
  (SELECT val FROM ba WHERE name = 'org'), 'the same business can also register to provide');
SELECT throws_ok($$SELECT public.register_business('key-ba-reg-000000005', 'customer',
  'Second Venture Ltd', 'RC777777', 'partnership')$$,
  'P0001', 'ERR_ALREADY_IN_ORGANIZATION', 'a second business for the same owner is refused');
RESET ROLE;
SELECT is((SELECT o.is_customer AND o.is_provider AND o.industry = 'Logistics'
           FROM public.organizations o WHERE o.id = (SELECT val FROM ba WHERE name = 'org')::uuid),
  true, 'both purposes, and a detail left out the second time is kept');
SELECT is((SELECT kind::text FROM public.provider_profiles
           WHERE user_id = 'b1111111-1111-4111-8111-101010101010'),
  'business', 'registering to provide makes the owner a business provider');

-- ---------------------------------------------------------------------------
-- A request placed for the business
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b1111111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
INSERT INTO ba VALUES ('req', public.create_request('key-ba-req-000000001', 'personal_assistance',
  'Deliver office supplies', 'Marina', 'standard', false, NULL, 'Blue gate', 6.45, 3.39)::text);
SELECT is(public.set_request_business_details('key-ba-det-000000001',
  (SELECT val FROM ba WHERE name = 'req')::uuid, (SELECT val FROM ba WHERE name = 'org')::uuid,
  'PO-2026-118', 'Facilities', 'Tunde (reception)', '+234 801 333 4444', true)::text,
  (SELECT val FROM ba WHERE name = 'org'), 'the owner orders for the business');
SELECT is((SELECT organization_id::text FROM public.requests
           WHERE id = (SELECT val FROM ba WHERE name = 'req')::uuid),
  (SELECT val FROM ba WHERE name = 'org'), 'the request names the business');
SELECT is((SELECT po_reference || '|' || cost_center || '|' || onsite_contact_phone || '|'
                  || invoice_required
           FROM public.request_business_details
           WHERE request_id = (SELECT val FROM ba WHERE name = 'req')::uuid),
  'PO-2026-118|Facilities|+2348013334444|true', 'and the business details are kept with it');
SELECT throws_ok($$SELECT public.set_request_business_details('key-ba-det-000000002',
  (SELECT val FROM ba WHERE name = 'req')::uuid, (SELECT val FROM ba WHERE name = 'org')::uuid,
  NULL, NULL, NULL, '12')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a malformed on-site phone is refused');
SELECT ok(public.publish_request((SELECT val FROM ba WHERE name = 'req')::uuid,
  'key-ba-pub-000000001') IS NOT NULL, 'the business request publishes like any other');
SELECT throws_ok($$SELECT public.set_request_business_details('key-ba-det-000000003',
  (SELECT val FROM ba WHERE name = 'req')::uuid, NULL)$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'the details are fixed once the request is published');
RESET ROLE;

SELECT pg_temp.act('b2222222-2222-4222-8222-101010101010');
SET LOCAL ROLE authenticated;
INSERT INTO ba VALUES ('req2', public.create_request('key-ba-req-000000002', 'personal_assistance',
  'Pick up a parcel', 'Yaba', 'standard', false, NULL, NULL, 6.50, 3.37)::text);
SELECT throws_ok($$SELECT public.set_request_business_details('key-ba-det-000000004',
  (SELECT val FROM ba WHERE name = 'req2')::uuid, (SELECT val FROM ba WHERE name = 'org')::uuid)$$,
  'P0001', 'ERR_ORG_ROLE_REQUIRED', 'nobody orders for a business they do not run');
SELECT is((SELECT count(*)::int FROM public.request_business_details), 0,
  'and they cannot read another business''s request details');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- BU-01: no bids until verified
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('b3333333-3333-4333-8333-101010101010');
SET LOCAL ROLE authenticated;
INSERT INTO ba VALUES ('porg', public.register_business('key-ba-reg-000000006', 'provider',
  'Swift Couriers Ltd', 'BN 445566', 'sole_proprietorship')::text);
RESET ROLE;
SELECT throws_ok(format($$INSERT INTO public.offer_threads (request_id, provider_id)
  VALUES (%L, 'b3333333-3333-4333-8333-101010101010')$$, (SELECT val FROM ba WHERE name = 'req')),
  'P0001', 'ERR_ORGANIZATION_NOT_VERIFIED', 'an unverified business cannot open an offer');

-- ---------------------------------------------------------------------------
-- Country admins
-- ---------------------------------------------------------------------------
SELECT throws_ok($$INSERT INTO public.admin_users (user_id, roles, country_scope)
  VALUES ('b2222222-2222-4222-8222-101010101010', ARRAY['country_admin']::public.admin_role[], NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a country admin without a country is refused');

SELECT pg_temp.act('b4444444-4444-4444-8444-101010101010', 'aal2');
SET LOCAL ROLE authenticated;
SELECT ok(private.has_admin_role(ARRAY['verification_officer']::public.admin_role[])
          AND NOT private.has_admin_role(ARRAY['finance_officer']::public.admin_role[]),
  'a country admin verifies and supports, and does not hold the money roles');
SELECT is((SELECT country_scope FROM public.admin_me()), ARRAY['NG'],
  'the console learns which countries are theirs');
SELECT ok((SELECT val FROM ba WHERE name = 'porg')::uuid IN
          (SELECT organization_id FROM public.business_verification_queue()),
  'the Nigerian admin sees the Nigerian business waiting');
RESET ROLE;

SELECT pg_temp.act('b5555555-5555-4555-8555-101010101010', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.business_verification_queue()
           WHERE country_code = 'NG'), 0, 'the Kenyan admin does not');
SELECT throws_ok(format($$SELECT public.decide_business_verification('key-ba-dec-000000001',
  %L, true)$$, (SELECT val FROM ba WHERE name = 'porg')),
  '42501', 'ERR_PERMISSION_DENIED', 'and cannot decide it');
RESET ROLE;

SELECT pg_temp.act('b4444444-4444-4444-8444-101010101010', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(public.decide_business_verification('key-ba-dec-000000002',
  (SELECT val FROM ba WHERE name = 'porg')::uuid, true)::text, 'verified',
  'the Nigerian admin verifies it');
SELECT is(public.admin_onboarding_authorise('ng'), true, 'and may onboard in Nigeria');
SELECT throws_ok($$SELECT public.admin_onboarding_authorise('KE')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'but not in Kenya');
RESET ROLE;
SELECT lives_ok(format($$INSERT INTO public.offer_threads (request_id, provider_id)
  VALUES (%L, 'b3333333-3333-4333-8333-101010101010')$$, (SELECT val FROM ba WHERE name = 'req')),
  'verified, the business can bid');

-- The customer sees the offer under the business's name, not its owner's (2026-12-10).
INSERT INTO public.offers (thread_id, request_id, provider_id, author_side, amount_minor, currency,
                           round, expires_at)
SELECT t.id, t.request_id, t.provider_id, 'provider', 500000, 'NGN', 1, now() + interval '1 hour'
FROM public.offer_threads t
WHERE t.request_id = (SELECT val FROM ba WHERE name = 'req')::uuid
  AND t.provider_id = 'b3333333-3333-4333-8333-101010101010';
SELECT pg_temp.act('b1111111-1111-4111-8111-101010101010');
SET LOCAL ROLE authenticated;
SELECT is((SELECT display_name FROM public.rank_offers((SELECT val FROM ba WHERE name = 'req')::uuid)
           WHERE provider_id = 'b3333333-3333-4333-8333-101010101010'),
  'Swift Couriers Ltd', '"Help me choose" names the business, not its owner');
RESET ROLE;

SELECT pg_temp.act('b4444444-4444-4444-8444-101010101010', 'aal1');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.admin_onboarding_authorise('NG')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'onboarding needs the second factor');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Onboarding, finished by the Edge Function as the service role
-- ---------------------------------------------------------------------------
SET LOCAL ROLE service_role;
SELECT throws_ok($$SELECT public.gateway_complete_onboarding('b5555555-5555-4555-8555-101010101010',
  'b7777777-7777-4777-8777-101010101010', '{"account_kind": "individual", "purpose": "customer",
  "country_code": "NG", "full_name": "Kemi Ade"}')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'a Kenyan admin cannot open a Nigerian account');
INSERT INTO ba SELECT 'onb', public.gateway_complete_onboarding(
  'b4444444-4444-4444-8444-101010101010', 'b7777777-7777-4777-8777-101010101010',
  '{"account_kind": "business", "purpose": "provider", "country_code": "NG",
    "full_name": "Kemi Ade", "legal_name": "Ade Movers Ltd", "registration_number": "RC 778899",
    "business_type": "limited_company", "city": "Ibadan"}')::text;
RESET ROLE;
SELECT is((SELECT o.onboarded_by::text || '|' || o.is_provider || '|' || p.display_name
           FROM public.organizations o
           JOIN public.profiles p ON p.user_id = o.created_by
           WHERE o.created_by = 'b7777777-7777-4777-8777-101010101010'),
  'b4444444-4444-4444-8444-101010101010|true|Kemi Ade',
  'the business is opened in the person''s name and records who onboarded it');

SELECT pg_temp.act('b4444444-4444-4444-8444-101010101010', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.admin_onboardings_list()), 1,
  'the Nigerian admin sees the onboarding');
RESET ROLE;
SELECT pg_temp.act('b5555555-5555-4555-8555-101010101010', 'aal2');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.admin_onboardings_list()), 0,
  'the Kenyan admin does not');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
