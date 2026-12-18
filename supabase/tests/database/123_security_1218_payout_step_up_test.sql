-- Security pass 2026-12-18 (20261218160400): money leaving the platform is checked again on the
-- server. A hold keeps a new payout account from receiving money, a re-check asks for a recent
-- sign-in, both are off until configured, and adding an account tells its owner.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(18);

-- A signed-in person; p_method NULL means a session whose claims carry no sign-in record.
CREATE FUNCTION pg_temp.as_user(p_user text, p_method text DEFAULT NULL,
                                p_age interval DEFAULT interval '0') RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    (jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')
     || CASE WHEN p_method IS NULL THEN '{}'::jsonb
             ELSE jsonb_build_object('amr', jsonb_build_array(jsonb_build_object(
                    'method', p_method,
                    'timestamp', extract(epoch FROM now() - p_age)::bigint))) END)::text,
    true);
$fn$;
CREATE FUNCTION pg_temp.as_nobody() RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims', '', true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('e1230000-0000-4000-8000-000000000001', '2348000123001'),
  ('e1230000-0000-4000-8000-000000000002', '2348000123002'),
  ('e1230000-0000-4000-8000-000000000003', '2348000123003');   -- a customer
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id IN ('e1230000-0000-4000-8000-000000000001', 'e1230000-0000-4000-8000-000000000002');
INSERT INTO public.provider_profiles (user_id) VALUES
  ('e1230000-0000-4000-8000-000000000001'), ('e1230000-0000-4000-8000-000000000002');

-- Account 1 is three days old; account 2 is the default and was added just now.
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name,
                                    is_default, verified_at, created_at)
VALUES
  ('e123a000-0000-4000-8000-000000000001', 'e1230000-0000-4000-8000-000000000001', 'NG', 'bank',
   '\x01', '\x1231', '058', 'Test Provider', false, now(), now() - interval '3 days'),
  ('e123a000-0000-4000-8000-000000000002', 'e1230000-0000-4000-8000-000000000001', 'NG', 'bank',
   '\x02', '\x1232', '50211', 'Test Provider', true, now(), now()),
  ('e123a000-0000-4000-8000-000000000003', 'e1230000-0000-4000-8000-000000000002', 'NG', 'bank',
   '\x03', '\x1233', '058', 'Second Provider', true, now(), now());

-- A job the automatic payout can name.
INSERT INTO public.requests (id, customer_id, country_code, category_id, description, pickup_label,
                             currency)
VALUES ('e123bbbb-0000-4000-8000-000000000001', 'e1230000-0000-4000-8000-000000000003', 'NG',
        (SELECT id FROM public.service_categories WHERE active ORDER BY key LIMIT 1),
        'Collect a parcel', 'Yaba', 'NGN');

SELECT ok(ledger.post('adjustment', 'NGN', 'key-su-seed-earnings-1', jsonb_build_array(
    jsonb_build_object('owner_kind', 'user', 'owner_id', 'e1230000-0000-4000-8000-000000000001',
                       'account_type', 'provider_earnings', 'amount_minor', -10000000),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', 10000000))) > 0,
  'the provider has 100,000.00 of recognised earnings');

-- ---------------------------------------------------------------------------------------------
-- 1. Off by default: nothing changes until the owner sets it
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.as_user('e1230000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(public.request_withdrawal('key-su-default-00000001', 'provider_earnings', 200000,
            'e123a000-0000-4000-8000-000000000002'),
  'approved'::public.withdrawal_status,
  'with no settings, a withdrawal to a new account goes as before, with no fresh sign-in');
RESET ROLE;

-- ---------------------------------------------------------------------------------------------
-- 2. The hold on new accounts
-- ---------------------------------------------------------------------------------------------
INSERT INTO public.remote_config (key, value, client_visible)
VALUES ('payouts.new_account_hold_hours', '24', false);

SELECT pg_temp.as_user('e1230000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.request_withdrawal('key-su-hold-0000000001', 'provider_earnings',
                     200000, 'e123a000-0000-4000-8000-000000000002')$$,
  'P0001', 'ERR_PAYOUT_ACCOUNT_ON_HOLD', 'a withdrawal to an account added today is held');
SELECT is(public.request_withdrawal('key-su-hold-0000000002', 'provider_earnings', 200000,
            'e123a000-0000-4000-8000-000000000001'),
  'approved'::public.withdrawal_status, 'one to an account older than the hold is not');
RESET ROLE;

SELECT pg_temp.as_nobody();
CREATE TEMP TABLE auto_payout AS
  SELECT private.create_payout('e1230000-0000-4000-8000-000000000001', 'provider_earnings',
           100000, 'NGN', 'e123bbbb-0000-4000-8000-000000000001', NULL) AS id;
SELECT is((SELECT p.payout_account_id FROM public.payouts p
           WHERE p.id = (SELECT id FROM auto_payout)),
  'e123a000-0000-4000-8000-000000000001'::uuid,
  'a job''s automatic payout passes over a default account still on hold for an older one');
SELECT throws_ok($$SELECT private.create_payout('e1230000-0000-4000-8000-000000000002',
                     'provider_earnings', 100000, 'NGN', 'e123bbbb-0000-4000-8000-000000000001', NULL)$$,
  'P0001', 'ERR_PAYOUT_ACCOUNT_ON_HOLD', 'and waits when every verified account is on hold');
DELETE FROM public.remote_config WHERE key = 'payouts.new_account_hold_hours';
INSERT INTO public.remote_config (key, value, client_visible)
VALUES ('payouts.new_account_hold_hours', '"forever"', false);
SELECT is(private.payout_account_hold(), interval '0', 'a hold that is not a whole number is no hold');
DELETE FROM public.remote_config WHERE key = 'payouts.new_account_hold_hours';

-- ---------------------------------------------------------------------------------------------
-- 3. The re-check: a sign-in in the last five minutes, by any method
-- ---------------------------------------------------------------------------------------------
INSERT INTO public.remote_config (key, value, client_visible)
VALUES ('payouts.require_recent_auth', 'true', false);

SELECT pg_temp.as_user('e1230000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.request_withdrawal('key-su-auth-0000000001', 'provider_earnings',
                     200000, 'e123a000-0000-4000-8000-000000000001')$$,
  'P0001', 'ERR_REAUTH_REQUIRED', 'a withdrawal needs a recent sign-in once the re-check is on');
RESET ROLE;
SELECT pg_temp.as_user('e1230000-0000-4000-8000-000000000001', 'otp', interval '10 minutes');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.request_withdrawal('key-su-auth-0000000002', 'provider_earnings',
                     200000, 'e123a000-0000-4000-8000-000000000001')$$,
  'P0001', 'ERR_REAUTH_REQUIRED', 'ten minutes ago is not recent');
RESET ROLE;
SELECT pg_temp.as_user('e1230000-0000-4000-8000-000000000001', 'anonymous');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.request_withdrawal('key-su-auth-0000000003', 'provider_earnings',
                     200000, 'e123a000-0000-4000-8000-000000000001')$$,
  'P0001', 'ERR_REAUTH_REQUIRED', 'an anonymous session proves nobody');
RESET ROLE;
SELECT pg_temp.as_user('e1230000-0000-4000-8000-000000000001', 'password');
SET LOCAL ROLE authenticated;
SELECT is(public.request_withdrawal('key-su-auth-0000000004', 'provider_earnings', 200000,
            'e123a000-0000-4000-8000-000000000001'),
  'approved'::public.withdrawal_status, 'a password entered just now is enough');
RESET ROLE;

-- Changing where money goes: checked for the person, never for the platform's own jobs.
SELECT pg_temp.as_user('e1230000-0000-4000-8000-000000000001', 'otp', interval '1 hour');
SELECT throws_ok($$INSERT INTO public.payout_accounts (user_id, country_code, rail,
                     account_ciphertext, account_blind_index, institution_code, holder_name)
                   VALUES ('e1230000-0000-4000-8000-000000000001', 'NG', 'bank', '\x04', '\x1234',
                     '058', 'Test Provider')$$,
  'P0001', 'ERR_REAUTH_REQUIRED', 'adding a payout account needs a recent sign-in');
SELECT throws_ok($$UPDATE public.payout_accounts SET is_default = true
                   WHERE id = 'e123a000-0000-4000-8000-000000000001'$$,
  'P0001', 'ERR_REAUTH_REQUIRED', 'so does making one the default');
SELECT lives_ok($$UPDATE public.payout_accounts SET is_default = false
                  WHERE id = 'e123a000-0000-4000-8000-000000000002'$$,
  'but no longer being the default is not a change of where money goes');
SELECT pg_temp.as_nobody();
SELECT lives_ok($$INSERT INTO public.payout_accounts (id, user_id, country_code, rail,
                    account_ciphertext, account_blind_index, institution_code, holder_name)
                  VALUES ('e123a000-0000-4000-8000-000000000005',
                    'e1230000-0000-4000-8000-000000000002', 'NG', 'bank', '\x05', '\x1235',
                    '50211', 'Second Provider')$$,
  'the platform''s own writes are not asked to sign in');

-- ---------------------------------------------------------------------------------------------
-- 4. The owner hears about a new account
-- ---------------------------------------------------------------------------------------------
SELECT ok(EXISTS (SELECT 1 FROM public.notifications n
                  WHERE n.user_id = 'e1230000-0000-4000-8000-000000000002'
                    AND n.title_key = 'notification.payout_account.added.title'
                    AND n.params ->> 'payout_account_id' = 'e123a000-0000-4000-8000-000000000005'),
  'adding a payout account tells its owner');

SELECT has_trigger('public', 'withdrawals', 'withdrawals_step_up', 'every withdrawal passes the check');
SELECT has_trigger('public', 'payout_accounts', 'payout_accounts_step_up',
  'and every change of payout account');

SELECT * FROM finish();
ROLLBACK;
