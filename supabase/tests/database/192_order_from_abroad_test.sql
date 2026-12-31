-- Ordering at home from abroad (ADR-0074), what goes with the errand and with the account: the
-- person at the place (20261231110100, -110200) and choosing a country by hand.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(65);

UPDATE public.countries SET status = 'beta' WHERE code IN ('NG', 'RW') AND status = 'disabled';
UPDATE public.countries SET status = 'disabled' WHERE code = 'KE';

INSERT INTO auth.users (id, phone) VALUES
  ('91922222-0001-4000-8000-000000000001', '2348000019201'),   -- the customer
  ('91922222-0002-4000-8000-000000000002', '2348000019202'),   -- another customer
  ('91922222-0003-4000-8000-000000000003', '2348000019203'),   -- the provider who gets the errand
  ('91922222-0004-4000-8000-000000000004', '2348000019204'),   -- a provider who only bids
  ('91922222-0005-4000-8000-000000000005', '2348000019205'),   -- owner of a business
  ('91922222-0006-4000-8000-000000000006', '2348000019206'),   -- support, Nigeria
  ('91922222-0007-4000-8000-000000000007', '2348000019207'),   -- support, Rwanda
  ('91922222-0008-4000-8000-000000000008', '2348000019208'),   -- finance, Rwanda
  ('91922222-0009-4000-8000-000000000009', '2348000019209');   -- super admin
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id::text LIKE '91922222-%';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id IN ('91922222-0003-4000-8000-000000000003', '91922222-0004-4000-8000-000000000004');
INSERT INTO public.provider_profiles (user_id) VALUES
  ('91922222-0003-4000-8000-000000000003'), ('91922222-0004-4000-8000-000000000004');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('91922222-0006-4000-8000-000000000006', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('91922222-0007-4000-8000-000000000007', ARRAY['support_agent']::public.admin_role[], ARRAY['RW']::char(2)[]),
  ('91922222-0008-4000-8000-000000000008', ARRAY['finance_officer']::public.admin_role[], ARRAY['RW']::char(2)[]),
  ('91922222-0009-4000-8000-000000000009', ARRAY['super_admin']::public.admin_role[], NULL);

CREATE TEMP TABLE er (name text PRIMARY KEY, id uuid);
GRANT ALL ON er TO authenticated;

CREATE FUNCTION pg_temp.act(p_user integer, p_aal text DEFAULT 'aal1') RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims', jsonb_build_object(
    'sub', format('91922222-%s-4000-8000-%s', lpad(p_user::text, 4, '0'), lpad(p_user::text, 12, '0')),
    'role', 'authenticated', 'aal', p_aal)::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.errand(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT e.id FROM er e WHERE e.name = p_name;
$fn$;
CREATE FUNCTION pg_temp.draft(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  INSERT INTO er VALUES (p_name, public.create_request('key-ab-create-' || p_name,
    'personal_assistance', 'Take the medicine to her', 'The pharmacy', 'standard', false, NULL,
    NULL, 6.45, 3.40)) RETURNING id;
$fn$;
-- Names the person at the place of a personal errand: `kept`, or the refusal.
CREATE FUNCTION pg_temp.name_contact(p_key text, p_errand text, p_name text DEFAULT NULL,
                                     p_phone text DEFAULT NULL) RETURNS text
LANGUAGE plpgsql AS $fn$
BEGIN
  RETURN coalesce(public.set_request_business_details('key-ab-contact-' || p_key,
    pg_temp.errand(p_errand), NULL, p_onsite_contact_name => p_name,
    p_onsite_contact_phone => p_phone)::text, 'kept');
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;
-- What the caller can read of it: whose errand, name, number, purchase order. NULL: nothing.
CREATE FUNCTION pg_temp.contact(p_errand text) RETURNS text LANGUAGE sql AS $fn$
  SELECT concat_ws('|', CASE WHEN d.organization_id IS NULL THEN 'personal' ELSE 'business' END,
                   coalesce(d.onsite_contact_name, '-'), coalesce(d.onsite_contact_phone, '-'),
                   coalesce(d.po_reference, '-'))
  FROM public.request_business_details d WHERE d.request_id = pg_temp.errand(p_errand);
$fn$;

-- ---------------------------------------------------------------------------
-- Somebody else at the place.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act(1);
SET LOCAL ROLE authenticated;
SELECT ok(pg_temp.draft('mother') IS NOT NULL, 'somebody abroad writes an errand for their mother');
SELECT is(pg_temp.name_contact('00001', 'mother', ' Mama Ngozi ', '+234 (801) 333-4444'), 'kept',
  'and says that she will be there');
SELECT is(pg_temp.contact('mother'), 'personal|Mama Ngozi|+2348013334444|-',
  'her name and number are on the errand, tidied, and it belongs to no business');
SELECT is(pg_temp.name_contact('00001', 'mother', ' Mama Ngozi ', '+234 (801) 333-4444'), 'kept',
  'a retry gets the same answer');
SELECT is(pg_temp.name_contact('00001', 'mother', ' Mama Ngozi ', '+234 801 333 5555'),
  'ERR_IDEMPOTENCY_KEY_REUSED', 'the same key with another number is not taken for a retry');
SELECT is(pg_temp.name_contact('00002', 'mother', 'Mama Ngozi', '0801 333 5555'), 'kept',
  'the number can be corrected');
SELECT is(pg_temp.contact('mother'), 'personal|Mama Ngozi|08013335555|-', 'and is');
SELECT is(pg_temp.name_contact('00003', 'mother', 'Mama Ngozi'), 'kept', 'a name alone will do');
SELECT is(pg_temp.contact('mother'), 'personal|Mama Ngozi|-|-', 'without a number');
SELECT is(pg_temp.name_contact('00004', 'mother', NULL, '08013335555'), 'kept', 'and so will a number');
SELECT is(pg_temp.contact('mother'), 'personal|-|08013335555|-', 'without a name');

SELECT is((SELECT string_agg(pg_temp.name_contact('bad-' || i, 'mother', 'Mama Ngozi', v), ' ')
           FROM (VALUES (1, '12'), (2, '0801333555512345'), (3, '0801+3335555'), (4, '++2348013335555')) b(i, v)),
  'ERR_INVALID_ARGUMENT ERR_INVALID_ARGUMENT ERR_INVALID_ARGUMENT ERR_INVALID_ARGUMENT',
  'a number that is none is refused, as it is on a business errand');
SELECT is(pg_temp.name_contact('bad-5', 'mother', repeat('a', 81)), 'ERR_INVALID_ARGUMENT',
  'and a name of more than 80 characters');
SELECT is(pg_temp.name_contact('00005', 'mother', repeat('a', 80)), 'kept', '80 are fine');
SELECT is(pg_temp.contact('mother'), 'personal|' || repeat('a', 80) || '|-|-',
  'and what was refused changed nothing');
SELECT is(pg_temp.name_contact('00006', 'mother', '   ', ' - '), 'kept', 'taking the person off again');
SELECT is(pg_temp.contact('mother'), NULL, 'leaves no row behind');

SELECT is(public.set_request_business_details('key-ab-contact-00007', pg_temp.errand('mother'), NULL,
  'PO-1', 'Kitchen', 'Mama Ngozi', '08013335555', true), NULL,
  'a purchase order on a personal errand is not an error');
SELECT is((SELECT concat_ws('|', d.onsite_contact_name, coalesce(d.po_reference, d.cost_center, 'nothing'),
                            d.invoice_required::text)
           FROM public.request_business_details d WHERE d.request_id = pg_temp.errand('mother')),
  'Mama Ngozi|nothing|false', 'and is not kept either: only a business has those');
SELECT throws_ok($$UPDATE public.request_business_details SET onsite_contact_name = 'X'$$, '42501', NULL,
  'no app writes to the table itself');
RESET ROLE;
SELECT throws_ok(format($$UPDATE public.request_business_details SET po_reference = 'PO-1'
  WHERE request_id = %L$$, pg_temp.errand('mother')), '23514', NULL,
  'and the table itself refuses a personal errand with a purchase order');
SELECT throws_ok(format($$UPDATE public.request_business_details
  SET onsite_contact_name = NULL, onsite_contact_phone = NULL WHERE request_id = %L$$,
  pg_temp.errand('mother')), '23514', NULL, 'or one that names nobody');

SELECT pg_temp.act(2);
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.name_contact('00001', 'mother', 'Somebody', '08013330000'), 'ERR_REQUEST_NOT_FOUND',
  'nobody names a person on somebody else''s errand');
SELECT is(pg_temp.contact('mother'), NULL, 'or reads who was named');
RESET ROLE;

-- A business errand and back.
SELECT pg_temp.act(5);
SET LOCAL ROLE authenticated;
INSERT INTO er VALUES ('business', public.register_business('key-ab-register-00001', 'customer',
  'Abroad Test Ltd', 'RC191192', 'limited_company'));
SELECT ok(pg_temp.draft('office') IS NOT NULL, 'a business owner writes an errand');
SELECT is(public.set_request_business_details('key-ab-office-000001', pg_temp.errand('office'),
  pg_temp.errand('business'), 'PO-7', 'Stores', 'Tunde', '+2348013336666', true),
  pg_temp.errand('business'), 'for the business');
SELECT is(pg_temp.contact('office'), 'business|Tunde|+2348013336666|PO-7', 'with all its details');
SELECT is(pg_temp.name_contact('00001', 'office', 'Tunde', '+2348013336666'), 'kept',
  'then makes it a personal one, with the same person at the place');
SELECT is(pg_temp.contact('office') || ' ' || coalesce((SELECT r.organization_id::text FROM public.requests r
                                                       WHERE r.id = pg_temp.errand('office')), 'personal'),
  'personal|Tunde|+2348013336666|- personal', 'and what belonged to the business is gone');
SELECT is(public.set_request_business_details('key-ab-office-000002', pg_temp.errand('office'),
  pg_temp.errand('business'), 'PO-8', NULL, 'Tunde', '+2348013336666'), pg_temp.errand('business'),
  'and back');
SELECT is(pg_temp.contact('office'), 'business|Tunde|+2348013336666|PO-8', 'a business errand again');
RESET ROLE;

-- A call for a business errand that was answered before this change, and whose answer got lost.
INSERT INTO private.idempotency_keys (user_id, key, operation, request_hash, response)
SELECT '91922222-0005-4000-8000-000000000005', 'key-ab-office-before', 'set_request_business_details',
       sha256(convert_to(jsonb_build_object('request_id', pg_temp.errand('office'),
         'organization_id', pg_temp.errand('business'), 'po', 'PO-8', 'cost_center', NULL,
         'contact', 'Tunde', 'invoice', false)::text, 'UTF8')),
       jsonb_build_object('organization_id', pg_temp.errand('business'));
SELECT pg_temp.act(5);
SET LOCAL ROLE authenticated;
SELECT is(public.set_request_business_details('key-ab-office-before', pg_temp.errand('office'),
  pg_temp.errand('business'), 'PO-8', NULL, 'Tunde', '+2348013336666'), pg_temp.errand('business'),
  'a retry that crosses the change is still known for a retry');
RESET ROLE;

-- Posted, bid on, agreed, paid.
SELECT pg_temp.act(1);
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.name_contact('00008', 'mother', 'Mama Ngozi', '08013335555'), 'kept',
  'the errand is ready');
SELECT is(public.publish_request(pg_temp.errand('mother'), 'key-ab-publish-mother'),
  'published'::public.job_status, 'and posted');
SELECT is(pg_temp.name_contact('00008', 'mother', 'Mama Ngozi', '08013335555'), 'kept',
  'a retry whose answer got lost before posting does no harm after it');
SELECT is(pg_temp.name_contact('00009', 'mother', 'Papa Ngozi'), 'ERR_ILLEGAL_TRANSITION',
  'but nobody else can be named any more');
-- The same number in the description is what a moderator looks at.
INSERT INTO er VALUES ('loud', public.create_request('key-ab-create-loud', 'personal_assistance',
  'Take the medicine to her. Call her on 08013335555', 'The pharmacy', 'standard', false, NULL, NULL,
  6.45, 3.40));
SELECT is(public.publish_request(pg_temp.errand('loud'), 'key-ab-publish-loud'),
  'published'::public.job_status, 'an errand with a number in its description is posted too');
RESET ROLE;
SELECT is((SELECT string_agg(e.name, ',') FROM public.moderation_cases mc JOIN er e ON e.id::text = mc.subject_id),
  'loud', 'a number at the place opens no moderation case, one in the description does');

SELECT pg_temp.act(3);
SET LOCAL ROLE authenticated;
INSERT INTO er VALUES ('offer', public.create_offer('key-ab-offer-3-000001', pg_temp.errand('mother'), 500000, NULL));
SELECT is(pg_temp.contact('mother'), NULL, 'a provider who bids reads nothing of the person');
RESET ROLE;
SELECT pg_temp.act(4);
SET LOCAL ROLE authenticated;
INSERT INTO er VALUES ('offer4', public.create_offer('key-ab-offer-4-000001', pg_temp.errand('mother'), 600000, NULL));
RESET ROLE;
SELECT pg_temp.act(1);
SET LOCAL ROLE authenticated;
SELECT public.accept_offer('key-ab-accept-000001', pg_temp.errand('offer'));
RESET ROLE;
SELECT pg_temp.act(3);
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.contact('mother'), NULL, 'nor when the price is agreed and nothing is paid');
RESET ROLE;
SELECT is(private.mark_paid_held(pg_temp.errand('mother')), 'assigned'::public.job_status,
  'the errand is paid for');
SELECT pg_temp.act(3);
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.contact('mother'), 'personal|Mama Ngozi|08013335555|-',
  'now the provider who does it reads whom to ask for, as on a business errand');
RESET ROLE;
SELECT pg_temp.act(4);
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.contact('mother'), NULL, 'the provider who did not get it never does');
RESET ROLE;
SELECT pg_temp.act(5);
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.contact('mother'), NULL, 'nor the owner of some business');
SELECT is(pg_temp.contact('office'), 'business|Tunde|+2348013336666|PO-8', 'who still reads their own errand''s');
RESET ROLE;
SELECT pg_temp.act(6, 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.contact('mother'), 'personal|Mama Ngozi|08013335555|-', 'support in Nigeria reads it');
RESET ROLE;
SELECT pg_temp.act(7, 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.contact('mother'), NULL, 'support in Rwanda does not');
RESET ROLE;
SELECT ok(NOT has_table_privilege('anon', 'public.request_business_details', 'SELECT'),
  'and nobody reads it signed out');

-- The customer's copy of their data, and the end of the account.
SELECT is((SELECT string_agg(e.name || '=' || (r ->> 'onsite_contact'), ' ')
           FROM jsonb_array_elements(private.collect_personal_data('91922222-0001-4000-8000-000000000001')
                                     -> 'requests') r
           JOIN er e ON e.id = (r ->> 'id')::uuid
           WHERE r -> 'onsite_contact' <> 'null'::jsonb),
  'mother={"name": "Mama Ngozi", "phone": "08013335555"}',
  'the customer''s copy of their data has the person at the place, on the errand that named one');
SELECT ok((SELECT bool_and(r ? 'onsite_contact' AND r ? 'id' AND r ? 'status' AND r ? 'created_at')
           FROM jsonb_array_elements(private.collect_personal_data('91922222-0001-4000-8000-000000000001')
                                     -> 'requests') r),
  'every errand in it says whether there was one, next to what it said before');
SELECT is((SELECT r -> 'onsite_contact' ->> 'name'
           FROM jsonb_array_elements(private.collect_personal_data('91922222-0005-4000-8000-000000000005')
                                     -> 'requests') r),
  'Tunde', 'a business errand''s contact is in its customer''s copy too');
SELECT private.erase_account('91922222-0001-4000-8000-000000000001');
SELECT is(pg_temp.contact('mother'), NULL, 'with the account, the person at the place goes');
SELECT ok(EXISTS (SELECT 1 FROM public.requests r WHERE r.id = pg_temp.errand('mother')),
  'while the errand and its payment stay');
SELECT is(pg_temp.contact('office'), 'business|Tunde|+2348013336666|PO-8',
  'and nobody else''s errand is touched');
SELECT private.erase_account('91922222-0005-4000-8000-000000000005');
SELECT is(pg_temp.contact('office'), 'business|-|-|PO-8',
  'a business errand loses the person and keeps the purchase order, which is the business''s');

-- ---------------------------------------------------------------------------
-- Choosing the country by hand, from wherever the phone is.
-- ---------------------------------------------------------------------------
INSERT INTO auth.users (id, email, created_at) VALUES
  ('91922222-0011-4000-8000-000000000011', 'eleven@example.test', now() - interval '60 days');
CREATE FUNCTION pg_temp.move(p_key text, p_country text) RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  RETURN public.change_my_country('key-ab-move-0000' || p_key, p_country)::text;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;
SELECT pg_temp.act(11);
SET LOCAL ROLE authenticated;
SELECT is((SELECT p.country_code FROM public.profiles p), NULL, 'an account without a country');
SELECT is(pg_temp.move('1', 'AE') || ' ' || pg_temp.move('2', 'KE'),
  'ERR_COUNTRY_NOT_SUPPORTED ERR_COUNTRY_NOT_SUPPORTED',
  'cannot choose one Suskii does not know, nor one that is not open');
SELECT is(pg_temp.move('3', 'ng'), '{"changed": true, "country_code": "NG"}', 'it chooses Nigeria');
SELECT is(pg_temp.move('4', 'NG'), '{"changed": false, "country_code": "NG"}', 'which it then has');
SELECT ok(pg_temp.draft('eleven') IS NOT NULL, 'writes an errand');
SELECT is(pg_temp.move('5', 'RW'), '{"changed": true, "country_code": "RW"}',
  'and can still change to Rwanda, because a draft holds nobody');
SELECT is(public.publish_request(pg_temp.errand('eleven'), 'key-ab-publish-eleven'),
  'published'::public.job_status,
  'the errand stays a Nigerian one: its place is measured in its own country, not the account''s');
SELECT is(pg_temp.move('6', 'NG'), 'ERR_COUNTRY_CHANGE_BLOCKED',
  'once it is posted, the country cannot change');
SELECT public.cancel_request(pg_temp.errand('eleven'), 'key-ab-cancel-eleven');
SELECT is(pg_temp.move('7', 'NG'), '{"changed": true, "country_code": "NG"}', 'and can when it is over');
RESET ROLE;
INSERT INTO public.organization_members (organization_id, user_id, role, status, joined_at)
VALUES (pg_temp.errand('business'), '91922222-0011-4000-8000-000000000011', 'dispatcher', 'active', now());
SELECT pg_temp.act(11);
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.move('8', 'RW'), 'ERR_COUNTRY_CHANGE_BLOCKED',
  'and a member of a Nigerian business stays with it');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
