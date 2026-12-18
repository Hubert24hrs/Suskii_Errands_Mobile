-- Security pass 2026-12-18 (20261218160000): staff powers need a live session and a recent
-- second factor, and staff read and act only inside their countries (M2, A2-A5).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(31);

UPDATE public.countries SET status = 'beta' WHERE code IN ('NG', 'KE') AND status = 'disabled';

INSERT INTO auth.users (id, phone) VALUES
  ('e1200000-0000-4000-8000-000000000001', '2348000120001'),   -- customer, NG
  ('e1200000-0000-4000-8000-000000000002', '2548000120002'),   -- customer, KE
  ('e1200000-0000-4000-8000-000000000003', '2348000120003'),   -- country admin, NG
  ('e1200000-0000-4000-8000-000000000004', '2548000120004'),   -- support agent, KE
  ('e1200000-0000-4000-8000-000000000005', '2348000120005'),   -- super admin
  ('e1200000-0000-4000-8000-000000000006', '2548000120006'),   -- finance officer, KE
  ('e1200000-0000-4000-8000-000000000007', '2348000120007'),   -- finance officer, NG
  ('e1200000-0000-4000-8000-000000000008', '2348000120008'),   -- support agent, NG, disabled
  ('e1200000-0000-4000-8000-000000000009', '2348000120009'),   -- support agent, NG
  ('e1200000-0000-4000-8000-00000000000a', '2348000120010');   -- verification officer
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id::text ~ '^e1200000-0000-4000-8000-00000000000[135789a]$';
UPDATE public.profiles SET country_code = 'KE'
WHERE user_id::text ~ '^e1200000-0000-4000-8000-00000000000[246]$';
INSERT INTO public.admin_users (user_id, roles, country_scope, disabled_at) VALUES
  ('e1200000-0000-4000-8000-000000000003', ARRAY['country_admin']::public.admin_role[], ARRAY['NG']::char(2)[], NULL),
  ('e1200000-0000-4000-8000-000000000004', ARRAY['support_agent']::public.admin_role[], ARRAY['KE']::char(2)[], NULL),
  ('e1200000-0000-4000-8000-000000000005', ARRAY['super_admin']::public.admin_role[], NULL, NULL),
  ('e1200000-0000-4000-8000-000000000006', ARRAY['finance_officer']::public.admin_role[], ARRAY['KE']::char(2)[], NULL),
  ('e1200000-0000-4000-8000-000000000007', ARRAY['finance_officer']::public.admin_role[], ARRAY['NG']::char(2)[], NULL),
  ('e1200000-0000-4000-8000-000000000008', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[], now()),
  ('e1200000-0000-4000-8000-000000000009', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[], NULL),
  ('e1200000-0000-4000-8000-00000000000a', ARRAY['verification_officer']::public.admin_role[], NULL, NULL);

INSERT INTO auth.sessions (id, user_id, created_at, updated_at, aal, not_after) VALUES
  ('e12a0000-0000-4000-8000-000000000001', 'e1200000-0000-4000-8000-000000000005',
   now() - interval '1 hour', now(), 'aal2', NULL),
  ('e12a0000-0000-4000-8000-000000000002', 'e1200000-0000-4000-8000-000000000005',
   now() - interval '2 days', now(), 'aal2', now() - interval '1 minute');

INSERT INTO public.support_tickets (id, user_id, category) VALUES
  ('e12b0000-0000-4000-8000-000000000001', 'e1200000-0000-4000-8000-000000000001', 'payment'),
  ('e12b0000-0000-4000-8000-000000000002', 'e1200000-0000-4000-8000-000000000002', 'payment');
INSERT INTO public.ticket_messages (ticket_id, author_id, body, internal) VALUES
  ('e12b0000-0000-4000-8000-000000000001', 'e1200000-0000-4000-8000-000000000005', 'note-ng', true),
  ('e12b0000-0000-4000-8000-000000000002', 'e1200000-0000-4000-8000-000000000005', 'note-ke', true),
  ('e12b0000-0000-4000-8000-000000000002', 'e1200000-0000-4000-8000-000000000004', 'reply-ke', false);
INSERT INTO public.sos_incidents (id, raised_by) VALUES
  ('e12c0000-0000-4000-8000-000000000001', 'e1200000-0000-4000-8000-000000000001'),
  ('e12c0000-0000-4000-8000-000000000002', 'e1200000-0000-4000-8000-000000000002');
INSERT INTO public.sos_partners (country_code, name) VALUES ('NG', 'partner-ng'), ('KE', 'partner-ke');

INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name,
                                    is_default, verified_at)
VALUES ('e12d0000-0000-4000-8000-000000000001', 'e1200000-0000-4000-8000-000000000001', 'NG',
        'bank', '\x01', '\x12', '058', 'Test Holder', true, now());
INSERT INTO public.withdrawals (id, user_id, source_account, payout_account_id, amount_minor,
                                currency, status, approvals_required)
VALUES ('e12e0000-0000-4000-8000-000000000001', 'e1200000-0000-4000-8000-000000000001',
        'provider_earnings', 'e12d0000-0000-4000-8000-000000000001', 100000, 'NGN',
        'awaiting_approval', 1);
INSERT INTO public.payment_exceptions (gateway, reference, kind)
VALUES ('flutterwave', 'ref-120-no-payment', 'late_capture');

-- Hand-built claims, as most suites write them: no `iss`.
CREATE FUNCTION pg_temp.act(p_user text, p_ago interval DEFAULT '0 seconds') RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object('method', 'totp',
        'timestamp', extract(epoch FROM now() - p_ago)::bigint)))::text, true);
  SELECT NULL::void;
$fn$;
-- A token as GoTrue issues it: `iss`, `session_id` and `amr` are always there.
CREATE FUNCTION pg_temp.act_real(p_user text, p_session text, p_amr jsonb) RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    (jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
                        'iss', 'http://127.0.0.1:54321/auth/v1')
     || CASE WHEN p_session IS NULL THEN '{}'::jsonb
             ELSE jsonb_build_object('session_id', p_session) END
     || CASE WHEN p_amr IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('amr', p_amr) END)::text,
    true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.totp(p_ago interval) RETURNS jsonb LANGUAGE sql STABLE AS $fn$
  SELECT jsonb_build_array(jsonb_build_object('method', 'totp',
    'timestamp', extract(epoch FROM now() - p_ago)::bigint));
$fn$;

-- ---------------------------------------------------------------------------------------------
-- 1. A live session and a TOTP under 12 hours old
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.act_real('e1200000-0000-4000-8000-000000000005', 'e12a0000-0000-4000-8000-000000000001', pg_temp.totp('1 minute'));
SET LOCAL ROLE authenticated;
SELECT ok(private.has_admin_role(ARRAY['super_admin']::public.admin_role[]),
  'a live session with a recent code holds staff powers');
SELECT is((SELECT count(*)::int FROM public.support_tickets), 2,
  'and reads through the policies');
RESET ROLE;

SELECT pg_temp.act_real('e1200000-0000-4000-8000-000000000005', 'e12a0000-0000-4000-8000-0000000000ff', pg_temp.totp('1 minute'));
SET LOCAL ROLE authenticated;
SELECT ok(NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]),
  'a session that no longer exists holds none');
RESET ROLE;

SELECT pg_temp.act_real('e1200000-0000-4000-8000-000000000005', 'e12a0000-0000-4000-8000-000000000002', pg_temp.totp('1 minute'));
SET LOCAL ROLE authenticated;
SELECT ok(NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]),
  'a session past its not_after holds none');
RESET ROLE;

SELECT pg_temp.act_real('e1200000-0000-4000-8000-000000000005', 'e12a0000-0000-4000-8000-000000000001', pg_temp.totp('13 hours'));
SET LOCAL ROLE authenticated;
SELECT ok(NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]),
  'a code entered 13 hours ago holds none');
SELECT is((SELECT count(*)::int FROM public.support_tickets), 0,
  'and the policies show nothing that is not the admin''s own');
RESET ROLE;

SELECT pg_temp.act_real('e1200000-0000-4000-8000-000000000005', 'e12a0000-0000-4000-8000-000000000001', pg_temp.totp('11 hours'));
SET LOCAL ROLE authenticated;
SELECT ok(private.has_admin_role(ARRAY['super_admin']::public.admin_role[]),
  'a code entered 11 hours ago still does');
RESET ROLE;

SELECT pg_temp.act_real('e1200000-0000-4000-8000-000000000005', 'e12a0000-0000-4000-8000-000000000001',
  jsonb_build_array(jsonb_build_object('method', 'password', 'timestamp', extract(epoch FROM now())::bigint)));
SET LOCAL ROLE authenticated;
SELECT ok(NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]),
  'a GoTrue token with no TOTP in it holds none');
RESET ROLE;

SELECT pg_temp.act_real('e1200000-0000-4000-8000-000000000005', NULL, pg_temp.totp('1 minute'));
SET LOCAL ROLE authenticated;
SELECT ok(NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]),
  'a GoTrue token with no session id holds none');
RESET ROLE;

SELECT set_config('request.jwt.claims', jsonb_build_object(
  'sub', 'e1200000-0000-4000-8000-000000000005', 'role', 'authenticated', 'aal', 'aal2',
  'session_id', 'e12a0000-0000-4000-8000-0000000000ff')::text, true);
SET LOCAL ROLE authenticated;
SELECT ok(NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]),
  'a session id is checked even in hand-built claims');
RESET ROLE;

-- Revoking the session ends the powers at once, not when the access token expires.
DELETE FROM auth.sessions WHERE id = 'e12a0000-0000-4000-8000-000000000001';
SELECT pg_temp.act_real('e1200000-0000-4000-8000-000000000005', 'e12a0000-0000-4000-8000-000000000001', pg_temp.totp('1 minute'));
SET LOCAL ROLE authenticated;
SELECT ok(NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]),
  'a revoked session loses staff powers on the next call');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- 2. Reads inside the agent's countries (M2)
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.act('e1200000-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT set_eq($$SELECT id FROM public.support_tickets$$,
  ARRAY['e12b0000-0000-4000-8000-000000000001']::uuid[], 'a country admin reads only their country''s tickets');
SELECT set_eq($$SELECT body FROM public.ticket_messages$$, ARRAY['note-ng'],
  'and only those tickets'' messages and notes');
SELECT set_eq($$SELECT id FROM public.sos_incidents$$,
  ARRAY['e12c0000-0000-4000-8000-000000000001']::uuid[], 'and only their country''s SOS incidents');
SELECT set_eq($$SELECT name FROM public.sos_partners$$, ARRAY['partner-ng'],
  'and only their country''s SOS partners');
SELECT set_eq($$SELECT id FROM public.ticket_queue(50)$$,
  ARRAY['e12b0000-0000-4000-8000-000000000001']::uuid[], 'the ticket queue is scoped the same way');
SELECT throws_ok($$SELECT public.reply_to_ticket('key-120-reply-ke-000001',
  'e12b0000-0000-4000-8000-000000000002', 'hello', false)$$,
  'P0001', 'ERR_TICKET_NOT_FOUND', 'another country''s ticket cannot be answered');
SELECT throws_ok($$SELECT public.update_ticket('key-120-update-ke-00001',
  'e12b0000-0000-4000-8000-000000000002', 'closed', NULL, NULL)$$,
  'P0001', 'ERR_TICKET_NOT_FOUND', 'or closed');
RESET ROLE;

SELECT pg_temp.act('e1200000-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT set_eq($$SELECT id FROM public.support_tickets$$,
  ARRAY['e12b0000-0000-4000-8000-000000000002']::uuid[], 'a support agent scoped to Kenya reads Kenya''s tickets');
RESET ROLE;

SELECT pg_temp.act('e1200000-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.sos_incidents), 2, 'a super admin reads every country');
SELECT throws_ok($$SELECT public.update_ticket('key-120-assign-ke-00001',
  'e12b0000-0000-4000-8000-000000000001', NULL, 'e1200000-0000-4000-8000-000000000004', NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a ticket is not assigned to an agent outside its country');
SELECT throws_ok($$SELECT public.update_ticket('key-120-assign-off-0001',
  'e12b0000-0000-4000-8000-000000000001', NULL, 'e1200000-0000-4000-8000-000000000008', NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'nor to a disabled agent');
SELECT lives_ok($$SELECT public.update_ticket('key-120-assign-ng-00001',
  'e12b0000-0000-4000-8000-000000000001', NULL, 'e1200000-0000-4000-8000-000000000009', NULL)$$,
  'an enabled agent in the ticket''s country can take it');
RESET ROLE;

SELECT pg_temp.act('e1200000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT set_eq($$SELECT body FROM public.ticket_messages$$, ARRAY['reply-ke'],
  'a customer reads replies on their own ticket and never the staff notes');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- 3. Withdrawals, payment exceptions and dispute evidence (A2, A4)
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.act('e1200000-0000-4000-8000-000000000006');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.approve_withdrawal('key-120-approve-ke-0001',
  'e12e0000-0000-4000-8000-000000000001', true, NULL)$$,
  '42501', 'ERR_PERMISSION_DENIED', 'a finance officer cannot decide another country''s withdrawal');
SELECT throws_ok($$SELECT public.resolve_payment_exception(
  (SELECT max(id) FROM public.payment_exceptions), 'checked by hand')$$,
  'P0001', 'ERR_PAYMENT_NOT_FOUND', 'nor close an exception outside their countries');
RESET ROLE;

SELECT pg_temp.act('e1200000-0000-4000-8000-000000000007');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.approve_withdrawal('key-120-approve-ng-0001',
  'e12e0000-0000-4000-8000-000000000001', true, NULL)$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'the country''s own officer gets past the scope check');
RESET ROLE;

SELECT pg_temp.act('e1200000-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_payment_exception(
  (SELECT max(id) FROM public.payment_exceptions), 'checked by hand'), true,
  'a super admin closes an exception that has no payment');
RESET ROLE;

SELECT ok(pg_get_functiondef('public.submit_dispute_evidence'::regproc) LIKE '%private.dispute_scope(v_dispute.request_id)%',
  'staff evidence on a dispute goes through the dispute officer''s country scope');

-- ---------------------------------------------------------------------------------------------
-- 4. Decrypted KYC data asks for a recent second factor (A5)
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.act('e1200000-0000-4000-8000-00000000000a', '6 minutes');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.get_kyc_step_payload('e12f0000-0000-4000-8000-000000000001', 'review')$$,
  'P0001', 'ERR_REAUTH_REQUIRED', 'a code from six minutes ago is not enough to read KYC data');
RESET ROLE;

SELECT pg_temp.act('e1200000-0000-4000-8000-00000000000a');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.get_kyc_step_payload('e12f0000-0000-4000-8000-000000000001', 'review')$$,
  'P0001', 'ERR_KYC_STEP_INVALID', 'a fresh code gets through to the step lookup');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
