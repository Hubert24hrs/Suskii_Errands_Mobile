-- Ordering at home from abroad (ADR-0074), what goes with the errand and with the account: the
-- person at the place (20261231110100, -110200, -110500), where new accounts come from (-110300), choosing
-- a country by hand, and which way to pay is ticked first (-110400).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(103);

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
-- The published apps leave an empty value out of a call.
SELECT is(public.set_request_business_details(p_idempotency_key => 'key-ab-office-000003',
  p_request_id => pg_temp.errand('office'), p_onsite_contact_name => 'Tunde'), NULL::uuid,
  'a call that names no business makes it a personal one too');
SELECT is((SELECT r.organization_id FROM public.requests r WHERE r.id = pg_temp.errand('office')), NULL::uuid,
  'and the errand is its customer''s alone');
SELECT is(public.set_request_business_details('key-ab-office-000004', pg_temp.errand('office'),
  pg_temp.errand('business'), 'PO-8', NULL, 'Tunde', '+2348013336666'), pg_temp.errand('business'),
  'for the business once more');
SELECT is(pg_temp.contact('office'), 'business|Tunde|+2348013336666|PO-8', 'as it was');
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

-- How long the person is kept. Errands of long ago, as the server leaves them: how many days since
-- the row changed, since the last step in its history, and since it was cancelled.
CREATE FUNCTION pg_temp.past(p_name text, p_status public.job_status, p_row numeric,
                             p_step numeric DEFAULT NULL, p_cancelled numeric DEFAULT NULL,
                             p_business boolean DEFAULT false) RETURNS void
LANGUAGE plpgsql AS $fn$
DECLARE
  v_id  uuid := gen_random_uuid();
  v_org uuid := CASE WHEN p_business THEN pg_temp.errand('business') END;
BEGIN
  INSERT INTO er VALUES (p_name, v_id);
  INSERT INTO public.requests (id, customer_id, country_code, category_id, description, status,
    pickup_label, currency, organization_id, created_at, updated_at, cancelled_at)
  SELECT v_id, '91922222-0002-4000-8000-000000000002', 'NG', sc.id, 'An errand of long ago', p_status,
         'The pharmacy', 'NGN', v_org, now() - interval '500 days',
         now() - p_row * interval '1 day', now() - p_cancelled * interval '1 day'
  FROM public.service_categories sc WHERE sc.key = 'personal_assistance';
  INSERT INTO public.job_events (request_id, to_status, actor_kind, created_at)
  SELECT v_id, p_status, 'system', now() - p_step * interval '1 day' WHERE p_step IS NOT NULL;
  INSERT INTO public.request_business_details (request_id, organization_id, po_reference,
    onsite_contact_name, onsite_contact_phone, set_by)
  VALUES (v_id, v_org, CASE WHEN p_business THEN 'PO-9' END, 'Mama Ngozi', '08013335555',
          '91922222-0002-4000-8000-000000000002');
END $fn$;
CREATE FUNCTION pg_temp.still_named() RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg(e.name, ' ' ORDER BY e.name)
  FROM er e
  JOIN public.requests r ON r.id = e.id AND r.customer_id = '91922222-0002-4000-8000-000000000002'
  JOIN public.request_business_details d ON d.request_id = e.id
  WHERE d.onsite_contact_name IS NOT NULL OR d.onsite_contact_phone IS NOT NULL;
$fn$;
-- The monthly parts of the history begin with this month.
CREATE TABLE public.job_events_before PARTITION OF public.job_events DEFAULT;
-- A moderator looked at these yesterday. They ended when they ended.
SELECT pg_temp.past('cancelled-400', 'cancelled', 1, NULL, 400);
SELECT pg_temp.past('cancelled-91', 'cancelled', 1, NULL, 91);
SELECT pg_temp.past('cancelled-89', 'cancelled', 1, NULL, 89);
SELECT pg_temp.past('settled-91', 'settled', 1, 91, NULL, true);
SELECT pg_temp.past('settled-89', 'settled', 1, 89, NULL, true);
-- Confirmed long ago, and its provider has not been paid out.
SELECT pg_temp.past('payout-91', 'settlement_pending', 1, 91);
SELECT pg_temp.past('payout-89', 'settlement_pending', 1, 89);
SELECT pg_temp.past('refunded-91', 'refunded', 1, 91);
-- Expiring leaves no step: the last one is from a price that was agreed and fell through.
SELECT pg_temp.past('expired-91', 'expired', 91, 95);
SELECT pg_temp.past('expired-89', 'expired', 89, 95);
SELECT pg_temp.past('today', 'cancelled', 0.1, NULL, 0.1);
SELECT pg_temp.past('disputed', 'disputed', 200, 200);
SELECT pg_temp.past('dispute-over', 'settled', 10, 10);
INSERT INTO public.job_events (request_id, to_status, actor_kind, created_at)
VALUES (pg_temp.errand('dispute-over'), 'disputed', 'customer', now() - interval '200 days');
SELECT pg_temp.past('under-way', 'assigned', 200, 200);
SELECT pg_temp.past('unposted', 'draft', 200);

SELECT is((SELECT rc.value::text || ' ' || rc.client_visible::text FROM public.remote_config rc
           WHERE rc.key = 'requests.onsite_contact_retention_days'), '90 false',
  'the person at the place is kept for ninety days, one setting for all, which no app is sent');
UPDATE public.remote_config SET value = '99999' WHERE key = 'requests.onsite_contact_retention_days';
SELECT is(private.purge_onsite_contacts(), 1, 'for a year at the most, whatever the setting says');
UPDATE public.remote_config SET value = '"soon"' WHERE key = 'requests.onsite_contact_retention_days';
SELECT is(private.purge_onsite_contacts(), 5,
  'and for ninety days after the end of the errand when it holds no number');
SELECT is(pg_temp.still_named(),
  'cancelled-89 dispute-over disputed expired-89 payout-89 settled-89 today under-way unposted', 'no day sooner');
SELECT is(pg_temp.contact('cancelled-91'), NULL, 'nothing is left of it on a personal errand');
SELECT is(pg_temp.contact('payout-91'), NULL, 'nor when its provider still waits to be paid out');
SELECT is(pg_temp.contact('settled-91'), 'business|-|-|PO-9', 'a business errand keeps its purchase order');
UPDATE public.remote_config SET value = '0' WHERE key = 'requests.onsite_contact_retention_days';
SELECT is(private.purge_onsite_contacts(), 5, 'a shorter setting is followed');
SELECT is(pg_temp.still_named(), 'disputed today under-way unposted',
  'for a day at the least, and never during a dispute, on an errand under way or on a draft');
SELECT is((SELECT string_agg(x, ',') FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) x
           WHERE has_function_privilege(x, 'private.purge_onsite_contacts()', 'EXECUTE')), NULL,
  'nobody can start it');
SELECT CASE WHEN to_regclass('cron.job') IS NULL THEN skip('pg_cron is not installed here', 1)
  ELSE results_eq(
    $$SELECT schedule, command FROM cron.job WHERE jobname = 'onsite-contact-retention'$$,
    $$VALUES ('53 3 * * *'::text, 'SELECT private.purge_onsite_contacts()'::text)$$,
    'it runs every night')
  END;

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

-- ---------------------------------------------------------------------------
-- Where new accounts come from.
-- ---------------------------------------------------------------------------
INSERT INTO auth.users (id, email, raw_user_meta_data, created_at) VALUES
  ('91922222-0021-4000-8000-000000000021', 'a@example.test', '{"country_code": "NG"}', now()),
  ('91922222-0022-4000-8000-000000000022', 'b@example.test', '{}', now()),
  ('91922222-0023-4000-8000-000000000023', 'c@example.test', '{"country_code": "NG"}', now()),
  ('91922222-0024-4000-8000-000000000024', 'd@example.test', '{"country_code": "NG"}', now() - interval '8 days'),
  ('91922222-0025-4000-8000-000000000025', 'e@example.test', '{}', now() - interval '8 days'),
  ('91922222-0026-4000-8000-000000000026', 'f@example.test', '{}', now());
CREATE FUNCTION pg_temp.choose(p_user integer, p_key text, p_country text, p_phone text DEFAULT NULL,
                               p_language text DEFAULT NULL)
RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_user);
  RETURN public.set_first_country('key-ab-first-000' || p_key, p_country, p_phone, p_language);
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;
CREATE FUNCTION pg_temp.counted() RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce(string_agg(c.phone_country || '>' || c.country_code || '=' || c.accounts, ' '
                             ORDER BY c.phone_country, c.country_code), 'nobody')
  FROM private.first_country_counts c;
$fn$;

SET LOCAL ROLE authenticated;
SELECT is(pg_temp.choose(21, '1', 'NG', 'AE'), 'NG',
  'an account made by email has its country from the form, and confirms it from the Emirates');
SELECT is(pg_temp.choose(21, '1', 'NG', 'GB') || pg_temp.choose(21, '2', 'NG', 'GB'), 'NGNG',
  'again with the same key, which says nothing of the phone and so is a retry, and with another key');
SELECT is(pg_temp.choose(22, '1', 'rw', ' ae '), 'RW', 'an account made with Google gets its country here');
SELECT is(pg_temp.choose(23, '1', 'RW', 'GB'), 'ERR_COUNTRY_ALREADY_SET', 'one that has another keeps it');
SELECT is(pg_temp.choose(26, '1', 'KE', 'GB') || ' ' || pg_temp.choose(26, '2', 'ZZ', 'GB'),
  'ERR_COUNTRY_NOT_SUPPORTED ERR_COUNTRY_NOT_SUPPORTED', 'a country that is not open is refused');
SELECT is(pg_temp.choose(24, '1', 'NG', 'GB'), 'NG', 'an old account that has its country is told so');
SELECT is(pg_temp.choose(25, '1', 'NG', 'Atlantis'), 'NG', 'an old one without a country gets it');
RESET ROLE;
SELECT is(pg_temp.counted(), 'AE>NG=1 AE>RW=1 other>NG=1',
  'three accounts are counted, once each; the refused, the old and the repeated are not');
SELECT is((SELECT country_code FROM public.profiles WHERE user_id = '91922222-0026-4000-8000-000000000026'), NULL,
  'the account that was refused has no country yet');
SELECT pg_temp.act(26);
SET LOCAL ROLE authenticated;
SELECT is(public.set_initial_country('NG'), 'NG'::char(2), 'the call of the older apps still sets it');
RESET ROLE;
SELECT is(pg_temp.counted(), 'AE>NG=1 AE>RW=1 other>NG=1', 'and counts nothing');

-- Six days later, in an account's first week still, with the hourly clean-up of old keys behind it.
UPDATE auth.users SET created_at = created_at - interval '6 days'
WHERE id = '91922222-0021-4000-8000-000000000021';
UPDATE private.idempotency_keys
SET created_at = created_at - interval '6 days', expires_at = expires_at - interval '6 days'
WHERE user_id = '91922222-0021-4000-8000-000000000021';
DELETE FROM private.idempotency_keys WHERE expires_at < now();
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.choose(21, '1', 'NG', 'GB') || ' ' || pg_temp.choose(21, '4', 'NG', 'GB'), 'NG NG',
  'the first account answers the same six days later');
RESET ROLE;
SELECT is(pg_temp.counted(), 'AE>NG=1 AE>RW=1 other>NG=1', 'and is not counted a second time');
SELECT is((SELECT bool_or(x.kind = 'audit') || ' ' || bool_or(x.kind = 'key') || ' '
                  || count(*) FILTER (WHERE x.t ~* '\m(ae|gb|atlantis)\M|phone')
           FROM (SELECT 'audit' AS kind, to_jsonb(l)::text AS t FROM audit.log l
                 WHERE l.target_id LIKE '91922222-002%'
                 UNION ALL
                 SELECT 'key', to_jsonb(k)::text FROM private.idempotency_keys k
                 WHERE k.user_id::text LIKE '91922222-002%') x), 'true true 0',
  'of the rows that name an account, in the audit log and among the keys, none says where its phone was');
SELECT is((SELECT string_agg(coalesce(private.counted_phone_country(v), 'NULL'), ' ')
           FROM unnest(ARRAY['ng', ' GB ', 'XK', NULL, '', 'XX', 'UK', 'GBR', '12', 'other', E'N\nG']) v),
  'NG GB XK other other other other other other other other',
  'a phone''s country is one of the world''s, or `other`');
SELECT is((SELECT count(*)::int FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) r
           WHERE has_table_privilege(r, 'private.first_country_counts', 'SELECT, INSERT, UPDATE, DELETE')
              OR has_function_privilege(r, 'private.counted_phone_country(text)', 'EXECUTE')
              OR (r <> 'authenticated'
                  AND has_function_privilege(r, 'public.set_first_country(text, text, text, text)', 'EXECUTE'))), 0,
  'the numbers are open to no role, and only somebody signed in can add to them');

UPDATE public.countries SET supported_languages = ARRAY['en', 'fr'] WHERE code = 'RW';
INSERT INTO auth.users (id, email, created_at) VALUES
  ('91922222-0027-4000-8000-000000000027', 'g@example.test', now());
SET LOCAL ROLE authenticated;
SELECT pg_temp.choose(27, '1', 'RW', 'FR', 'FR');
RESET ROLE;
SELECT is((SELECT p.country_code || ' ' || p.language FROM public.profiles p
           WHERE p.user_id = '91922222-0027-4000-8000-000000000027'), 'RW fr',
  'the language somebody picked with the country is kept');

-- The report. Last month is complete, this one is running.
DELETE FROM private.first_country_counts;
CREATE TEMP TABLE m AS
SELECT (date_trunc('month', now() AT TIME ZONE 'UTC') - interval '1 day')::date AS last_day,
       (now() AT TIME ZONE 'UTC')::date AS today;
GRANT SELECT ON m TO authenticated, service_role;
INSERT INTO private.first_country_counts (day, phone_country, country_code, accounts)
SELECT v.day, v.phone, v.chosen, v.n FROM m, LATERAL (VALUES
  (m.last_day - 9, 'AE', 'NG', 4), (m.last_day, 'AE', 'NG', 6),   -- ten together
  (m.last_day - 3, 'GB', 'NG', 9),
  (m.last_day - 3, 'AE', 'RW', 30),
  (m.today, 'CA', 'RW', 12)) v(day, phone, chosen, n);
CREATE FUNCTION pg_temp.report() RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  RETURN (SELECT string_agg(
            CASE (r ->> 'day')::date WHEN m.last_day THEN 'last' WHEN m.today THEN 'now' ELSE 'other' END
            || ' ' || (r ->> 'phone_country') || '>' || (r ->> 'country_code') || '='
            || coalesce(r ->> 'accounts', 'few'), ', '
            ORDER BY r ->> 'day', r ->> 'country_code', r ->> 'phone_country')
          FROM m, public.analytics_report('first_countries_monthly', m.last_day, m.today) r);
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;
SELECT pg_temp.act(9, 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.report(), 'last AE>NG=10, last GB>NG=few, last AE>RW=30, now CA>RW=12',
  'staff read one line for each pair and month; nine are too few to show and ten are not');
RESET ROLE;
SELECT pg_temp.act(8, 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.report(), 'last AE>RW=30, now CA>RW=12', 'finance in Rwanda reads who chose Rwanda');
RESET ROLE;
SELECT pg_temp.act(6, 'aal2');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.report(), 'ERR_PERMISSION_DENIED', 'support does not read it');
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT is((SELECT count(*) FROM analytics.first_countries_monthly), 4::bigint,
  'and the exporter can, without any right to the numbers underneath');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Which way to pay is ticked first.
-- ---------------------------------------------------------------------------
SELECT is((public.get_bootstrap('NG', 'android') -> 'remote_config' -> 'payments.card_first_abroad'),
  'false'::jsonb, 'every app is told that a card is not ticked first abroad');
UPDATE public.remote_config SET value = 'true' WHERE key = 'payments.card_first_abroad';
SELECT is((public.get_bootstrap('RW', 'web') -> 'remote_config' -> 'payments.card_first_abroad'),
  'true'::jsonb, 'until the owner says otherwise');

SELECT * FROM finish();
ROLLBACK;
