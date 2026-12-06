-- Withdrawal limits per country (migration 20261206130000): Rwanda's franc has no minor unit, so
-- the global 100000 would be RWF 100,000. A country row wins; the global row is the fallback.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(4);
SELECT is(private.withdrawal_limit_minor('min_withdrawal_minor', 'RW'), 1000::bigint, 'Rwanda''s minimum is RWF 1,000');
SELECT is(private.withdrawal_limit_minor('min_withdrawal_minor', 'NG'), 100000::bigint, 'Nigeria keeps NGN 1,000 (global row)');
SELECT is(private.withdrawal_limit_minor('withdrawal_single_approver_minor', 'RW'), 500000::bigint, 'one approver from RWF 500,000');
SELECT ok(pg_get_functiondef('public.request_withdrawal(text, text, bigint, uuid)'::regprocedure)
  LIKE '%withdrawal_limit_minor(''min_withdrawal_minor'', v_account.country_code)%', 'request_withdrawal reads the account''s country');
SELECT * FROM finish();
ROLLBACK;
