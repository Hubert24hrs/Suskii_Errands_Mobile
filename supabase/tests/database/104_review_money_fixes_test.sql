-- The money paths the 2026-12-08 review found wrong (migration 20261208120500). A chargeback after
-- a dispute decision or a cancellation is refused for a person, because the hold was released
-- already; a tip's chargeback reverses posting 2 whatever the job's money has done; a withdrawal to
-- an account the provider removed fails instead of waiting for ever; and the dashboard's held
-- figure is what `held_funds` holds.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(48);

-- A tip is refused more than `tip_window_days` after the job was confirmed (20261218160100); the
-- chargeback cases below tip a job confirmed a month ago.
INSERT INTO public.remote_config (key, value, client_visible) VALUES ('tip_window_days', '60', false);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
-- A back-office session that entered its TOTP code just now.
CREATE FUNCTION pg_temp.as_admin(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;
-- One account's postings on one job, as stored: debits positive, credits negative.
CREATE FUNCTION pg_temp.posted(p_request uuid, p_type ledger.account_type) RETURNS bigint
LANGUAGE sql STABLE AS $fn$
  SELECT coalesce(sum(e.amount_minor), 0)::bigint
  FROM ledger.entries e
  JOIN ledger.transactions t ON t.id = e.transaction_id
  JOIN ledger.accounts a ON a.id = e.account_id
  WHERE t.request_id = p_request AND a.account_type = p_type;
$fn$;
-- The entries of a payment's chargeback, account by account.
CREATE FUNCTION pg_temp.chargeback_entries(p_payment uuid) RETURNS text
LANGUAGE sql STABLE AS $fn$
  SELECT string_agg(a.account_type::text || ' ' || e.amount_minor, ', '
                    ORDER BY a.account_type::text)
  FROM ledger.transactions t
  JOIN ledger.entries e ON e.transaction_id = t.id
  JOIN ledger.accounts a ON a.id = e.account_id
  WHERE t.kind = 'chargeback' AND t.idempotency_key = 'chargeback:' || p_payment::text;
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('c6e00001-0000-4000-8000-000000000001', '2348000071001'),   -- customer
  ('c6e00002-0000-4000-8000-000000000002', '2348000071002'),   -- provider
  ('c6e00003-0000-4000-8000-000000000003', '2348000071003'),   -- finance officer
  ('c6e00004-0000-4000-8000-000000000004', '2348000071004'),   -- dispute officer
  ('c6e00005-0000-4000-8000-000000000005', '2348000071005');   -- provider who withdraws
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'c6e00001-0000-4000-8000-000000000001';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id IN ('c6e00002-0000-4000-8000-000000000002', 'c6e00005-0000-4000-8000-000000000005');
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('c6e00003-0000-4000-8000-000000000003', 'c6e00004-0000-4000-8000-000000000004');
INSERT INTO public.provider_profiles (user_id) VALUES
  ('c6e00002-0000-4000-8000-000000000002'), ('c6e00005-0000-4000-8000-000000000005');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('c6e00003-0000-4000-8000-000000000003', ARRAY['finance_officer']::public.admin_role[]),
  ('c6e00004-0000-4000-8000-000000000004', ARRAY['dispute_officer']::public.admin_role[]);
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code = 'NG';

CREATE TEMP TABLE rm (name text PRIMARY KEY, id uuid);
GRANT ALL ON rm TO authenticated, anon, service_role;

-- Request, offer, acceptance: a job agreed at p_price.
CREATE FUNCTION pg_temp.agreed_job(p_tag text, p_price bigint) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.as_user('c6e00001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-rm-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Take the parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-rm-pub-' || p_tag);
  PERFORM pg_temp.as_user('c6e00002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-rm-off-' || p_tag, v_request, p_price);
  PERFORM pg_temp.as_user('c6e00001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-rm-acc-' || p_tag, v_offer);
  RETURN v_request;
END $fn$;

-- The customer pays what `start_payment` asks and the gateway verifies it, keeping 1.4%.
CREATE FUNCTION pg_temp.pay(p_tag text, p_request uuid) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.as_user('c6e00001-0000-4000-8000-000000000001');
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-rm-pay-' || p_tag, p_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-rm-' || p_tag, NULL);
  IF private.capture_payment('flutterwave', 'suskii-rm-' || p_tag, v_amount, 'NGN',
       private.apply_bps(v_amount, 140), 'ch-rm-' || p_tag) <> 'held' THEN
    RAISE EXCEPTION 'payment % was not captured', p_tag;
  END IF;
  RETURN v_payment;
END $fn$;

-- The customer tips after the work, and the gateway verifies it, keeping 1.4%.
CREATE FUNCTION pg_temp.tip(p_tag text, p_request uuid, p_amount bigint) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_payment uuid;
BEGIN
  PERFORM pg_temp.as_user('c6e00001-0000-4000-8000-000000000001');
  v_payment := public.add_tip('key-rm-tip-' || p_tag, p_request, p_amount);
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-rm-tip-' || p_tag,
    NULL);
  IF private.capture_payment('flutterwave', 'suskii-rm-tip-' || p_tag, p_amount, 'NGN',
       private.apply_bps(p_amount, 140), 'ch-rm-tip-' || p_tag) <> 'held' THEN
    RAISE EXCEPTION 'tip % was not captured', p_tag;
  END IF;
  RETURN v_payment;
END $fn$;

-- ---------------------------------------------------------------------------
-- The dashboard's held figure.
-- ---------------------------------------------------------------------------
INSERT INTO rm VALUES ('ov', pg_temp.agreed_job('ov000001', 1000000));
INSERT INTO rm VALUES ('ov_pay', pg_temp.pay('ov000001', (SELECT id FROM rm WHERE name = 'ov')));

SELECT pg_temp.as_admin('c6e00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is((SELECT held_minor FROM public.admin_overview() WHERE country_code = 'NG'),
  1050000::bigint,
  'a live job is held at its price and its service charge: 10,000.00 + 500.00');
SELECT is((SELECT held_minor FROM public.admin_overview() WHERE country_code = 'NG'),
  (SELECT held_now_minor FROM public.admin_finance_summary(current_date - 1, current_date, 'NG')
   WHERE currency = 'NGN'),
  'the dashboard and the finance summary give the same figure');
RESET ROLE;
SELECT is(-pg_temp.posted((SELECT id FROM rm WHERE name = 'ov'), 'held_funds'), 1050000::bigint,
  'and it is what held_funds holds');

UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM rm WHERE name = 'ov');
UPDATE public.jobs SET confirmed_at = now() - interval '30 days'
WHERE request_id = (SELECT id FROM rm WHERE name = 'ov');
SELECT is(private.recognise_due_earnings(), 1, 'past the dispute window, the job settles');
SELECT is((SELECT status::text FROM public.payments WHERE id = (SELECT id FROM rm WHERE name = 'ov_pay')),
  'held', 'and its payment is still marked held, so that status alone cannot say what is held');
SELECT pg_temp.as_admin('c6e00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is((SELECT held_minor FROM public.admin_overview() WHERE country_code = 'NG'), 0::bigint,
  'the settled job leaves the dashboard''s held figure, as it left held_funds');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- A chargeback after a dispute decision that refunded nothing.
-- ---------------------------------------------------------------------------
INSERT INTO rm VALUES ('dz', pg_temp.agreed_job('dz000001', 1000000));
INSERT INTO rm VALUES ('dz_pay', pg_temp.pay('dz000001', (SELECT id FROM rm WHERE name = 'dz')));
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM rm WHERE name = 'dz');
UPDATE public.jobs SET confirmed_at = now() - interval '1 hour'
WHERE request_id = (SELECT id FROM rm WHERE name = 'dz');
SELECT pg_temp.as_user('c6e00001-0000-4000-8000-000000000001');
INSERT INTO rm VALUES ('dz_dsp', public.open_dispute('key-rm-dsp-dz000001',
  (SELECT id FROM rm WHERE name = 'dz'), 'never_arrived', 'Nothing came.'));
SELECT pg_temp.as_admin('c6e00004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_dispute('key-rm-res-dz000001', (SELECT id FROM rm WHERE name = 'dz_dsp'),
            'in_favour_of_provider', 0, 'The parcel was signed for at the door.'),
  'resolved'::public.dispute_status, 'a dispute is decided for the provider, refunding nothing');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.refunds
           WHERE request_id = (SELECT id FROM rm WHERE name = 'dz')), 0,
  'which writes no refund, so a check on refunds alone cannot see the decision');

SELECT throws_ok(
  format($$SELECT private.record_chargeback(%L, 2500, 'fraud')$$,
    (SELECT id FROM rm WHERE name = 'dz_pay')),
  'P0001', 'ERR_CHARGEBACK_NEEDS_REVIEW',
  'the customer''s bank then charges it back: refused, for a person to decide');
SELECT is(pg_temp.posted((SELECT id FROM rm WHERE name = 'dz'), 'held_funds')
          || ' ' || -pg_temp.posted((SELECT id FROM rm WHERE name = 'dz'), 'provider_earnings'),
  '0 900000', 'the hold was released once, by the decision, and the provider''s earnings stand');
SELECT is((SELECT status::text FROM public.payments WHERE id = (SELECT id FROM rm WHERE name = 'dz_pay')),
  'held', 'and the payment is untouched');

-- ---------------------------------------------------------------------------
-- A chargeback after a cancellation whose refund failed.
-- ---------------------------------------------------------------------------
INSERT INTO rm VALUES ('cz', pg_temp.agreed_job('cz000001', 1000000));
INSERT INTO rm VALUES ('cz_pay', pg_temp.pay('cz000001', (SELECT id FROM rm WHERE name = 'cz')));
SELECT pg_temp.as_user('c6e00001-0000-4000-8000-000000000001');
SELECT is((SELECT refund_minor FROM public.cancel_job('key-rm-cancel-cz000001',
             (SELECT id FROM rm WHERE name = 'cz'), 'changed_my_mind')), 1000000::bigint,
  'a job cancelled before the provider sets off refunds the 10,000.00; the customer keeps paying the charge');
SELECT ok(private.fail_refund((SELECT id FROM public.refunds
                               WHERE request_id = (SELECT id FROM rm WHERE name = 'cz')),
                              'bank_rejected'),
  'the gateway refuses the refund');

SELECT throws_ok(
  format($$SELECT private.record_chargeback(%L, 2500, 'fraud')$$,
    (SELECT id FROM rm WHERE name = 'cz_pay')),
  'P0001', 'ERR_CHARGEBACK_NEEDS_REVIEW',
  'a chargeback after it is refused, though the failed refund is not counted as paid');
SELECT is(pg_temp.posted((SELECT id FROM rm WHERE name = 'cz'), 'held_funds')
          || ' ' || pg_temp.posted((SELECT id FROM rm WHERE name = 'cz'), 'refunds_payable'),
  '0 -1000000', 'the hold was released once, and the 10,000.00 is still recorded as owed');

-- ---------------------------------------------------------------------------
-- A tip charged back while the job's money is still held.
-- ---------------------------------------------------------------------------
INSERT INTO rm VALUES ('tp', pg_temp.agreed_job('tp000001', 1000000));
INSERT INTO rm VALUES ('tp_pay', pg_temp.pay('tp000001', (SELECT id FROM rm WHERE name = 'tp')));
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM rm WHERE name = 'tp');
UPDATE public.jobs SET confirmed_at = now() WHERE request_id = (SELECT id FROM rm WHERE name = 'tp');
INSERT INTO rm VALUES ('tp_tip', pg_temp.tip('tp000001', (SELECT id FROM rm WHERE name = 'tp'), 50000));
SELECT is(-pg_temp.posted((SELECT id FROM rm WHERE name = 'tp'), 'provider_earnings'),
  50000::bigint, 'the provider is credited the whole 500.00 tip while the platform bears the fee');

SELECT ok(private.record_chargeback((SELECT id FROM rm WHERE name = 'tp_tip'), 500, 'fraud')
          IS NOT NULL, 'the tip is charged back before the job has settled');
SELECT is(pg_temp.chargeback_entries((SELECT id FROM rm WHERE name = 'tp_tip')),
  'chargeback_losses 500, gateway_available -50500, provider_earnings 50000',
  'posting 2 reversed: the tip leaves the provider, and the bank takes it with a 5.00 fee');
SELECT is(-pg_temp.posted((SELECT id FROM rm WHERE name = 'tp'), 'held_funds'), 1050000::bigint,
  'the job''s own hold is untouched');
SELECT is((SELECT string_agg(kind || ' ' || status::text, ', ' ORDER BY kind)
           FROM public.payments WHERE request_id = (SELECT id FROM rm WHERE name = 'tp')),
  'job held, tip refunded', 'only the tip is marked charged back');
SELECT is((SELECT payload ->> 'kind' FROM private.outbox
           WHERE event_type = 'payment.charged_back'
             AND aggregate_id = (SELECT id::text FROM rm WHERE name = 'tp_tip')),
  'tip', 'and the event says it was a tip');

SELECT ok(private.record_chargeback((SELECT id FROM rm WHERE name = 'tp_pay'), 2500, 'fraud')
          IS NOT NULL, 'the job''s own payment can still be charged back after it');
SELECT is(pg_temp.posted((SELECT id FROM rm WHERE name = 'tp'), 'held_funds'), 0::bigint,
  'which releases the job''s hold, once');

-- ---------------------------------------------------------------------------
-- A tip charged back after the job settled, the provider having borne its fee.
-- ---------------------------------------------------------------------------
INSERT INTO rm VALUES ('tq', pg_temp.agreed_job('tq000001', 1000000));
INSERT INTO rm VALUES ('tq_pay', pg_temp.pay('tq000001', (SELECT id FROM rm WHERE name = 'tq')));
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM rm WHERE name = 'tq');
UPDATE public.jobs SET confirmed_at = now() - interval '30 days'
WHERE request_id = (SELECT id FROM rm WHERE name = 'tq');
SELECT is(private.recognise_due_earnings(), 1, 'a job settles');
UPDATE public.remote_config SET value = '"provider"'
WHERE key = 'gateway_fee_bearer' AND country_code IS NULL;
INSERT INTO rm VALUES ('tq_tip', pg_temp.tip('tq000001', (SELECT id FROM rm WHERE name = 'tq'), 50000));
UPDATE public.remote_config SET value = '"platform"'
WHERE key = 'gateway_fee_bearer' AND country_code IS NULL;
SELECT is(-pg_temp.posted((SELECT id FROM rm WHERE name = 'tq'), 'provider_earnings'),
  949300::bigint, 'the provider is owed 9,000.00 for the job and 493.00 of a tip whose fee they bore');

SELECT ok(private.record_chargeback((SELECT id FROM rm WHERE name = 'tq_tip'), 500, 'fraud')
          IS NOT NULL,
  'the tip is charged back after the job settled, and after the platform took the fees back');
SELECT is(pg_temp.chargeback_entries((SELECT id FROM rm WHERE name = 'tq_tip')),
  'chargeback_losses 500, gateway_available -50500, gateway_fees 700, provider_earnings 49300',
  'the provider gives back the 493.00 they were credited, read from the posting, and the fee they '
  'bore becomes the platform''s');
SELECT is(-pg_temp.posted((SELECT id FROM rm WHERE name = 'tq'), 'provider_earnings'),
  900000::bigint, 'the provider keeps the job''s 9,000.00');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0,
  'every posting balances');

SELECT pg_temp.as_user('c6e00001-0000-4000-8000-000000000001');
INSERT INTO rm VALUES ('tu_tip', public.add_tip('key-rm-tip-tu000001',
  (SELECT id FROM rm WHERE name = 'tq'), 20000));
SELECT throws_ok(
  format($$SELECT private.record_chargeback(%L, 0, 'fraud')$$,
    (SELECT id FROM rm WHERE name = 'tu_tip')),
  'P0001', 'ERR_CHARGEBACK_NEEDS_REVIEW', 'a tip that was never captured has nothing to reverse');

-- ---------------------------------------------------------------------------
-- A withdrawal whose account the provider removed while it waited.
-- ---------------------------------------------------------------------------
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, institution_code, holder_name,
                                    is_default, verified_at)
VALUES
  ('c6ea0000-0000-4000-8000-000000000001', 'c6e00005-0000-4000-8000-000000000005', 'NG', 'bank',
   '\x01', '\x21', '058', 'Ngozi Eze', true, now()),
  ('c6ea0000-0000-4000-8000-000000000002', 'c6e00005-0000-4000-8000-000000000005', 'NG', 'bank',
   '\x02', '\x22', '50211', 'Ngozi Eze', false, now()),
  ('c6ea0000-0000-4000-8000-000000000003', 'c6e00005-0000-4000-8000-000000000005', 'NG', 'bank',
   '\x03', '\x23', '044', 'Ngozi Eze', false, now());
SELECT ok(ledger.post('adjustment', 'NGN', 'key-rm-seed-earnings-1', jsonb_build_array(
    jsonb_build_object('owner_kind', 'user', 'owner_id', 'c6e00005-0000-4000-8000-000000000005',
                       'account_type', 'provider_earnings', 'amount_minor', -70000000),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', 70000000))) > 0,
  'the provider has 700,000.00 of recognised earnings');

SELECT pg_temp.as_user('c6e00005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is(public.request_withdrawal('key-rm-wd-big-0000001', 'provider_earnings', 60000000,
            'c6ea0000-0000-4000-8000-000000000001'),
  'awaiting_approval'::public.withdrawal_status, '600,000.00 to the first account waits for finance');
SELECT ok(public.archive_payout_account('c6ea0000-0000-4000-8000-000000000001'),
  'and the provider removes that account while it waits');
RESET ROLE;
INSERT INTO rm SELECT 'wd_big', w.id FROM public.withdrawals w WHERE w.amount_minor = 60000000;

SELECT pg_temp.as_admin('c6e00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is(public.approve_withdrawal('key-rm-wd-approve-00001',
            (SELECT id FROM rm WHERE name = 'wd_big'), true),
  'approved'::public.withdrawal_status, 'finance approves it');
RESET ROLE;
SELECT is((SELECT status::text || ' ' || rejection_reason_key FROM public.withdrawals
           WHERE id = (SELECT id FROM rm WHERE name = 'wd_big')),
  'failed withdrawal_account_invalid',
  'it fails at once, saying why, rather than waiting on an account that will not come back');
SELECT is((SELECT count(*)::int FROM public.payouts
           WHERE withdrawal_id = (SELECT id FROM rm WHERE name = 'wd_big')), 0,
  'nothing is sent');
SELECT is((SELECT params ->> 'reason_key' FROM public.notifications
           WHERE user_id = 'c6e00005-0000-4000-8000-000000000005'
             AND title_key = 'notification.withdrawal.rejected.title'
             AND params ->> 'withdrawal_id' = (SELECT id::text FROM rm WHERE name = 'wd_big')),
  'withdrawal_account_invalid', 'the provider is told');
SELECT is((SELECT string_agg(event_type, ', ') FROM private.outbox
           WHERE aggregate_id = (SELECT id::text FROM rm WHERE name = 'wd_big')
             AND event_type LIKE 'withdrawal.%fail%'),
  'withdrawal.failed', 'it is recorded as failed, not as a dispatch to retry');
SELECT is(private.dispatch_approved_withdrawals(), 0, 'so the sweep has nothing to retry');

SELECT pg_temp.as_user('c6e00005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is(public.available_balance('provider_earnings', 'NGN'), 70000000::bigint,
  'the 600,000.00 is available again');
SELECT is(public.request_withdrawal('key-rm-wd-again-000001', 'provider_earnings', 9000000,
            'c6ea0000-0000-4000-8000-000000000002'),
  'approved'::public.withdrawal_status, 'and the provider can ask again, to an account they have');
RESET ROLE;
SELECT is((SELECT status::text FROM public.withdrawals WHERE amount_minor = 9000000), 'processing',
  'which leaves at once');

-- Approved before this fix, to an account removed since: the sweep clears it.
SELECT pg_temp.as_user('c6e00005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is(public.request_withdrawal('key-rm-wd-stuck-000001', 'provider_earnings', 55000000,
            'c6ea0000-0000-4000-8000-000000000003'),
  'awaiting_approval'::public.withdrawal_status, 'another large withdrawal waits');
SELECT ok(public.archive_payout_account('c6ea0000-0000-4000-8000-000000000003'),
  'its account is removed too');
RESET ROLE;
INSERT INTO rm SELECT 'wd_stuck', w.id FROM public.withdrawals w WHERE w.amount_minor = 55000000;
ALTER TABLE public.withdrawals DISABLE TRIGGER withdrawals_dispatch_on_approval;
SELECT pg_temp.as_admin('c6e00003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is(public.approve_withdrawal('key-rm-wd-approve-00002',
            (SELECT id FROM rm WHERE name = 'wd_stuck'), true),
  'approved'::public.withdrawal_status,
  'approved with the dispatch switched off: what a failed dispatch left before this fix');
RESET ROLE;
ALTER TABLE public.withdrawals ENABLE TRIGGER withdrawals_dispatch_on_approval;
SELECT is(private.dispatch_approved_withdrawals(), 0, 'the sweep sends nothing to it');
SELECT is((SELECT status::text || ' ' || rejection_reason_key FROM public.withdrawals
           WHERE id = (SELECT id FROM rm WHERE name = 'wd_stuck')),
  'failed withdrawal_account_invalid', 'and fails it');
SELECT pg_temp.as_user('c6e00005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT is(public.available_balance('provider_earnings', 'NGN'), 61000000::bigint,
  'so its 550,000.00 is no longer held back');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
