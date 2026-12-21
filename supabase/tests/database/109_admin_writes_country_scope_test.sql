-- Audit 2026-12-14 B.1 (20261214120000): a country admin's writes stay inside their countries.
-- A Kenyan country admin cannot decide a Nigerian's KYC step, open their documents or close
-- their SOS incident by passing the id directly; the Nigerian country admin and a super admin can.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(6);

UPDATE public.countries SET status = 'beta' WHERE code IN ('NG', 'KE') AND status = 'disabled';

INSERT INTO auth.users (id, phone) VALUES
  ('c9111111-1111-4111-8111-109109109109', '2348000109101'),   -- Nigerian subject
  ('c9222222-2222-4222-8222-109109109109', '2348000109102'),   -- country admin, NG
  ('c9333333-3333-4333-8333-109109109109', '2348000109103');   -- country admin, KE
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('c9111111-1111-4111-8111-109109109109', 'c9222222-2222-4222-8222-109109109109');
UPDATE public.profiles SET country_code = 'KE'
WHERE user_id = 'c9333333-3333-4333-8333-109109109109';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('c9222222-2222-4222-8222-109109109109', ARRAY['country_admin']::public.admin_role[],
   ARRAY['NG']::char(2)[]),
  ('c9333333-3333-4333-8333-109109109109', ARRAY['country_admin']::public.admin_role[],
   ARRAY['KE']::char(2)[]);

-- The photo of an ID: an ID number is approved only with its number on file (20261221110000), and
-- what this file tests is the country, not the number.
INSERT INTO kyc.kyc_steps (id, user_id, kind, status, submitted_at) VALUES
  ('c9444444-4444-4444-8444-109109109109', 'c9111111-1111-4111-8111-109109109109',
   'id_document_capture', 'in_review', now());
INSERT INTO public.sos_incidents (id, raised_by) VALUES
  ('c9555555-5555-4555-8555-109109109109', 'c9111111-1111-4111-8111-109109109109');

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object('method', 'totp',
        'timestamp', extract(epoch FROM now())::bigint)))::text, true);
  SELECT NULL::void;
$fn$;

-- Kenya's admin, Nigerian subject: refused on all three paths.
SELECT pg_temp.act('c9333333-3333-4333-8333-109109109109');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.decide_kyc_step('key-109-kyc-ke-0000001',
  'c9444444-4444-4444-8444-109109109109', 'approved', NULL)$$,
  '42501', 'ERR_PERMISSION_DENIED', 'another country''s admin cannot decide a KYC step');
SELECT throws_ok($$SELECT public.request_document_access(
  'c9111111-1111-4111-8111-109109109109/id-front.jpg', 'review')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'another country''s admin cannot open the documents');
SELECT throws_ok($$SELECT public.update_sos_incident('key-109-sos-ke-0000001',
  'c9555555-5555-4555-8555-109109109109', 'acknowledged', NULL)$$,
  '42501', 'ERR_PERMISSION_DENIED', 'another country''s admin cannot touch the SOS incident');
RESET ROLE;

-- Nigeria's admin: allowed.
SELECT pg_temp.act('c9222222-2222-4222-8222-109109109109');
SET LOCAL ROLE authenticated;
SELECT is(public.decide_kyc_step('key-109-kyc-ng-0000001',
  'c9444444-4444-4444-8444-109109109109', 'approved', NULL)::text, 'verified',
  'the subject''s own country admin decides the step');
SELECT is(public.request_document_access(
  'c9111111-1111-4111-8111-109109109109/id-front.jpg', 'review'),
  'c9111111-1111-4111-8111-109109109109/id-front.jpg',
  'the subject''s own country admin opens the documents');
SELECT is(public.update_sos_incident('key-109-sos-ng-0000001',
  'c9555555-5555-4555-8555-109109109109', 'acknowledged', NULL)::text, 'acknowledged',
  'the subject''s own country admin works the SOS incident');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
