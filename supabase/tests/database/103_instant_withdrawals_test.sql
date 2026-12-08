-- A withdrawal leaves when it is approved (owner, 2026-12-08; 20261208120400). Below the
-- single-approver threshold that is the moment the provider asks; above it, the moment the last
-- approver signs. It goes to the account the provider chose, and a dispatch that fails leaves the
-- withdrawal approved for the sweep to retry.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(24);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
-- An admin who entered their TOTP code just now (audit Z.11).
CREATE FUNCTION pg_temp.as_admin(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('c5f00001-0000-4000-8000-000000000001', '2348000061001'),   -- provider
  ('c5f00002-0000-4000-8000-000000000002', '2348000061002');   -- finance officer
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'c5f00001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id = 'c5f00002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('c5f00001-0000-4000-8000-000000000001');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('c5f00002-0000-4000-8000-000000000002', ARRAY['finance_officer']::public.admin_role[]);

-- Two verified accounts: the default at a traditional bank, and a second at a digital one.
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name,
                                    is_default, verified_at)
VALUES
  ('c5fa0000-0000-4000-8000-000000000001', 'c5f00001-0000-4000-8000-000000000001', 'NG', 'bank',
   '\x01', '\x11', '058', 'Chidi Okafor', true, now()),
  ('c5fa0000-0000-4000-8000-000000000002', 'c5f00001-0000-4000-8000-000000000001', 'NG', 'bank',
   '\x02', '\x12', '50211', 'Chidi Okafor', false, now());

SELECT ok(ledger.post('adjustment', 'NGN', 'key-iw-seed-earnings-1', jsonb_build_array(
    jsonb_build_object('owner_kind', 'user', 'owner_id', 'c5f00001-0000-4000-8000-000000000001',
                       'account_type', 'provider_earnings', 'amount_minor', -70000000),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', 70000000))) > 0,
  'the provider has 700,000.00 of recognised earnings');

-- ---------------------------------------------------------------------------
-- Below the threshold: sent when asked, to the account chosen.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('c5f00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(public.request_withdrawal('key-iw-small-00000001', 'provider_earnings', 9000000,
            'c5fa0000-0000-4000-8000-000000000002'),
  'approved'::public.withdrawal_status,
  '90,000.00 needs nobody''s signature');
RESET ROLE;

SELECT is((SELECT status::text FROM public.withdrawals WHERE amount_minor = 9000000),
  'processing', 'and it is on its way at once, with no sweep');
SELECT is((SELECT count(*)::int FROM public.payouts p JOIN public.withdrawals w
             ON w.id = p.withdrawal_id WHERE w.amount_minor = 9000000), 1,
  'one payout');
SELECT is((SELECT p.status::text || '|' || p.amount_minor FROM public.payouts p
           JOIN public.withdrawals w ON w.id = p.withdrawal_id WHERE w.amount_minor = 9000000),
  'requested|9000000', 'for the whole amount, waiting for the worker');
SELECT is((SELECT p.payout_account_id FROM public.payouts p
           JOIN public.withdrawals w ON w.id = p.withdrawal_id WHERE w.amount_minor = 9000000),
  'c5fa0000-0000-4000-8000-000000000002'::uuid,
  'to the account the provider chose, not their default');
SELECT is((SELECT count(*)::int FROM private.outbox o
           WHERE o.event_type = 'payout.requested' AND o.dispatched_at IS NULL
             AND o.payload ->> 'payout_account_id' = 'c5fa0000-0000-4000-8000-000000000002'),
  1, 'and the transfer is waiting in the outbox for the worker this commit wakes');
SELECT is(private.dispatch_approved_withdrawals(), 0, 'leaving the sweep nothing to do');

SELECT pg_temp.as_user('c5f00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(public.available_balance('provider_earnings', 'NGN'), 61000000::bigint,
  'the money in flight is not available again');
SELECT is(public.request_withdrawal('key-iw-small-00000001', 'provider_earnings', 9000000,
            'c5fa0000-0000-4000-8000-000000000002'),
  'approved'::public.withdrawal_status, 'a retried request replays');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.payouts), 1, 'and sends nothing twice');

-- ---------------------------------------------------------------------------
-- Above the threshold: sent when the last approver signs.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('c5f00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(public.request_withdrawal('key-iw-large-00000001', 'provider_earnings', 55000000,
            'c5fa0000-0000-4000-8000-000000000001'),
  'awaiting_approval'::public.withdrawal_status,
  '550,000.00 is over the single-approver threshold, so it waits for a person');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.payouts p JOIN public.withdrawals w
             ON w.id = p.withdrawal_id WHERE w.amount_minor = 55000000), 0,
  'and nothing is sent before they sign');

SELECT pg_temp.as_admin('c5f00002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.approve_withdrawal('key-iw-approve-0000001',
            (SELECT id FROM public.withdrawals WHERE amount_minor = 55000000), true),
  'approved'::public.withdrawal_status, 'the finance officer signs');
RESET ROLE;
SELECT is((SELECT status::text FROM public.withdrawals WHERE amount_minor = 55000000),
  'processing', 'and it leaves on the signature');
SELECT is((SELECT p.payout_account_id FROM public.payouts p
           JOIN public.withdrawals w ON w.id = p.withdrawal_id WHERE w.amount_minor = 55000000),
  'c5fa0000-0000-4000-8000-000000000001'::uuid, 'to the default account, which it named');

-- ---------------------------------------------------------------------------
-- A dispatch that fails leaves the withdrawal approved, and the sweep retries it.
-- ---------------------------------------------------------------------------
SELECT ok(ledger.post('adjustment', 'NGN', 'key-iw-seed-earnings-2', jsonb_build_array(
    jsonb_build_object('owner_kind', 'user', 'owner_id', 'c5f00001-0000-4000-8000-000000000001',
                       'account_type', 'provider_earnings', 'amount_minor', -60000000),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', 60000000))) > 0,
  'more earnings arrive');
SELECT pg_temp.as_user('c5f00001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(public.request_withdrawal('key-iw-retry-00000001', 'provider_earnings', 52000000,
            'c5fa0000-0000-4000-8000-000000000002'),
  'awaiting_approval'::public.withdrawal_status, 'another large one waits');
RESET ROLE;
-- The bank asks for the account to be checked again before it is approved.
UPDATE public.payout_accounts SET verified_at = NULL
WHERE id = 'c5fa0000-0000-4000-8000-000000000002';
SELECT pg_temp.as_admin('c5f00002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.approve_withdrawal('key-iw-approve-0000002',
            (SELECT id FROM public.withdrawals WHERE amount_minor = 52000000), true),
  'approved'::public.withdrawal_status,
  'the approval stands though nothing can be sent to an unverified account');
RESET ROLE;
SELECT is((SELECT status::text FROM public.withdrawals WHERE amount_minor = 52000000),
  'approved', 'so it waits, approved, with no payout');
SELECT is((SELECT o.payload ->> 'reason_key' FROM private.outbox o
           WHERE o.event_type = 'withdrawal.dispatch_failed'
             AND o.aggregate_id = (SELECT id::text FROM public.withdrawals
                                   WHERE amount_minor = 52000000)),
  'ERR_PAYOUT_ACCOUNT_NOT_FOUND', 'and why is recorded');
UPDATE public.payout_accounts SET verified_at = now()
WHERE id = 'c5fa0000-0000-4000-8000-000000000002';
SELECT is(private.dispatch_approved_withdrawals(), 1, 'once the account checks out, the sweep sends it');
SELECT is((SELECT status::text FROM public.withdrawals WHERE amount_minor = 52000000),
  'processing', 'and it is on its way');

-- ---------------------------------------------------------------------------
-- A young transfer is asked about every minute, an old one every five.
-- ---------------------------------------------------------------------------
UPDATE public.payouts p
SET status = 'pending', gateway = 'console', gateway_reference = 'console-payout-' || p.id,
    gateway_transfer_id = 'console-transfer-' || p.id,
    created_at = CASE WHEN w.amount_minor = 9000000 THEN now() - interval '3 minutes'
                      ELSE now() - interval '2 hours' END,
    last_reconciled_at = now() - interval '1 minute'
FROM public.withdrawals w
WHERE w.id = p.withdrawal_id AND w.amount_minor IN (9000000, 55000000);
SELECT is((SELECT array_agg(c.id ORDER BY c.id) FROM public.gateway_reconcile_candidates() c
           WHERE c.kind = 'payout'),
  (SELECT array_agg(p.id ORDER BY p.id) FROM public.payouts p
   JOIN public.withdrawals w ON w.id = p.withdrawal_id WHERE w.amount_minor = 9000000),
  'asked a minute ago: the three-minute-old transfer is asked again, the two-hour-old one is not');

SELECT * FROM finish();
ROLLBACK;
