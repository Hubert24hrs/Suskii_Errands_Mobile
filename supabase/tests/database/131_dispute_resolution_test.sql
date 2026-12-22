-- Dispute resolution (migration 20261219150100, ADR-0058). The parties read a reason written for
-- them and never the officer's own note; a decision that takes money off the price corrects the
-- job row, so the provider's wallet, home, job earnings and payout all say what was paid.
--
-- The staging case of 2026-12-19: a 5,000.00 job at 10%, half refunded with no finding. The ledger
-- posted 2,250.00 to the provider and 250.00 commission; the job row still said 4,500.00 and 500.00.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(36);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
CREATE FUNCTION pg_temp.as_admin(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;
CREATE FUNCTION pg_temp.posted(p_request uuid, p_type ledger.account_type) RETURNS bigint
LANGUAGE sql STABLE AS $fn$
  SELECT coalesce(sum(e.amount_minor), 0)::bigint
  FROM ledger.entries e
  JOIN ledger.transactions t ON t.id = e.transaction_id
  JOIN ledger.accounts a ON a.id = e.account_id
  WHERE t.request_id = p_request AND a.account_type = p_type;
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('d1310001-0000-4000-8000-000000000001', '2348000131001'),   -- customer
  ('d1310002-0000-4000-8000-000000000002', '2348000131002'),   -- provider
  ('d1310003-0000-4000-8000-000000000003', '2348000131003'),   -- dispute officer, Nigeria
  ('d1310004-0000-4000-8000-000000000004', '2348000131004');   -- the worker a business sent
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'd13100%';
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'd1310001-0000-4000-8000-000000000001';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = 'd1310002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('d1310002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('d1310003-0000-4000-8000-000000000003', ARRAY['dispute_officer']::public.admin_role[],
   ARRAY['NG']::char(2)[]);

CREATE TEMP TABLE dr (name text PRIMARY KEY, id uuid);
GRANT ALL ON dr TO authenticated, service_role;

-- A 5,000.00 job, paid (5,250.00 with the 5% service charge), done today and disputed.
CREATE FUNCTION pg_temp.disputed_job(p_tag text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.as_user('d1310001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-dr-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Clean the flat',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-dr-pub-' || p_tag);
  PERFORM pg_temp.as_user('d1310002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-dr-off-' || p_tag, v_request, 500000);
  PERFORM pg_temp.as_user('d1310001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-dr-acc-' || p_tag, v_offer);
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-dr-pay-' || p_tag, v_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-dr-' || p_tag, NULL);
  PERFORM private.capture_payment('flutterwave', 'suskii-dr-' || p_tag, v_amount, 'NGN',
    private.apply_bps(v_amount, 140), 'ch-' || p_tag);
  UPDATE public.requests SET status = 'confirmed' WHERE id = v_request;
  UPDATE public.jobs SET completed_at = now(), confirmed_at = now() - interval '1 hour'
  WHERE request_id = v_request;
  INSERT INTO dr VALUES ('d_' || p_tag, public.open_dispute('key-dr-open-' || p_tag, v_request,
    'not_completed', 'Half the rooms were never cleaned.'));
  RETURN v_request;
END $fn$;

INSERT INTO dr VALUES ('a', pg_temp.disputed_job('a0000001'));
SELECT is((SELECT amount_minor FROM public.payments WHERE request_id = (SELECT id FROM dr WHERE name = 'a')),
  525000::bigint, 'the customer paid 5,250.00: the price and the 5% service charge');

-- ---------------------------------------------------------------------------
-- Half back, no finding: the staging case.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_admin('d1310003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.resolve_dispute('key-dr-res-nonote-0001', %L, 'partial_refund', 250000,
      NULL, NULL, 'Half the work was done.')$$, (SELECT id FROM dr WHERE name = 'd_a0000001')),
  '22023', 'ERR_INVALID_ARGUMENT',
  'the officer''s own note is still required: a reason for the parties does not replace it');
SELECT is(public.resolve_dispute('key-dr-res-a-0000001', (SELECT id FROM dr WHERE name = 'd_a0000001'),
            'partial_refund', 250000, 'Photos show four of eight rooms; the chat agrees.', NULL,
            'Half the work was done, so half the price comes back.'),
  'resolved'::public.dispute_status, 'the officer sends half the price back');
RESET ROLE;

SELECT is(-pg_temp.posted((SELECT id FROM dr WHERE name = 'a'), 'provider_earnings'),
  225000::bigint, 'the ledger pays the provider 2,250.00');
SELECT is(-pg_temp.posted((SELECT id FROM dr WHERE name = 'a'), 'platform_revenue'),
  25000::bigint, 'and takes 250.00 commission on the half kept');
SELECT results_eq(
  format($$SELECT dispute_adjustment_minor, commission_minor, net_minor FROM public.jobs
           WHERE request_id = %L$$, (SELECT id FROM dr WHERE name = 'a')),
  $$VALUES (250000::bigint, 25000::bigint, 225000::bigint)$$,
  'and the job row now says the same: 2,500.00 off the price, 250.00 commission, 2,250.00 net');

SELECT pg_temp.as_user('d1310002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  format($$SELECT commission_minor, net_minor, dispute_adjustment_minor
           FROM public.get_job_earnings(ARRAY[%L]::uuid[])$$, (SELECT id FROM dr WHERE name = 'a')),
  $$VALUES (25000::bigint, 225000::bigint, 250000::bigint)$$,
  'the provider''s job earnings say 2,250.00 and show what came off');
SELECT is((SELECT today_earnings_minor FROM public.provider_home_summary()), 225000::bigint,
  'their home screen says 2,250.00 today, not 4,500.00');
SELECT is(public.my_pending_balance('provider_earnings', 'NGN'), 0::bigint,
  'nothing is pending: the decision posted the share, so it is available instead');
RESET ROLE;
SELECT is(private.available_minor('d1310002-0000-4000-8000-000000000002', 'provider_earnings',
            'NGN'), 225000::bigint, 'where it is, once');

-- What each side reads about the outcome.
SELECT is((SELECT resolution_note FROM public.disputes WHERE id = (SELECT id FROM dr WHERE name = 'd_a0000001')),
  'Half the work was done, so half the price comes back.',
  'the reason the parties read is the one written for them');
SELECT results_eq(
  format($$SELECT note, author_id::text FROM public.dispute_notes WHERE dispute_id = %L$$,
    (SELECT id FROM dr WHERE name = 'd_a0000001')),
  $$VALUES ('Photos show four of eight rooms; the chat agrees.'::text,
            'd1310003-0000-4000-8000-000000000003'::text)$$,
  'and the officer''s own note is kept apart, with its author');

SELECT pg_temp.as_user('d1310001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.dispute_notes), 0,
  'the customer cannot read the officer''s note');
SELECT is((SELECT count(*)::int FROM public.disputes
           WHERE resolution_note LIKE '%four of eight%'), 0, 'nor find it on the dispute');
CREATE TEMP TABLE c_out AS
SELECT public.get_my_dispute((SELECT id FROM dr WHERE name = 'd_a0000001')) -> 'outcome' AS o;
SELECT results_eq(
  $$SELECT (o ->> 'refund_on_job_minor')::bigint, (o ->> 'service_charge_returned_minor')::bigint,
           (o ->> 'customer_returned_minor')::bigint FROM c_out$$,
  $$VALUES (250000::bigint, 25000::bigint, 275000::bigint)$$,
  'the customer reads 2,500.00 of the price and the whole 250.00 charge: 2,750.00 back');
SELECT ok((SELECT NOT (o ? 'provider_received_minor') FROM c_out),
  'and nothing of what the provider received');
SELECT is((SELECT o ->> 'party_reason' FROM c_out),
  'Half the work was done, so half the price comes back.', 'with the reason written for them');
RESET ROLE;

SELECT pg_temp.as_user('d1310002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is((public.get_my_dispute((SELECT id FROM dr WHERE name = 'd_a0000001')) -> 'outcome'
             ->> 'provider_received_minor')::bigint, 225000::bigint,
  'the provider reads the 2,250.00 they received');
SELECT ok(NOT (public.get_my_dispute((SELECT id FROM dr WHERE name = 'd_a0000001')) -> 'outcome'
                 ?| ARRAY['customer_returned_minor', 'service_charge_returned_minor']),
  'and nothing of the customer''s service charge');
SELECT is(public.my_disputes() -> 0 -> 'outcome' ->> 'resolution_key', 'partial_refund',
  'my_disputes carries the outcome too');
RESET ROLE;

-- Somebody a business sent reads the decision, and none of the business's money (20261222150200).
UPDATE public.jobs SET worker_id = 'd1310004-0000-4000-8000-000000000004'
WHERE request_id = (SELECT id FROM dr WHERE name = 'a');
SELECT pg_temp.as_user('d1310004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is(public.my_disputes() -> 0 -> 'outcome' ->> 'party_reason',
  'Half the work was done, so half the price comes back.', 'a worker reads what was decided and why');
SELECT ok(NOT (public.my_disputes() -> 0 -> 'outcome'
                 ?| ARRAY['provider_received_minor', 'refund_on_job_minor']), 'without an amount');
SELECT ok(NOT (public.get_my_dispute((SELECT id FROM dr WHERE name = 'd_a0000001')) -> 'outcome'
                 ?| ARRAY['provider_received_minor', 'refund_on_job_minor']), 'on the page as well');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The payout sweep pays the job its own share, whatever else the provider has available.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('d1310002-0000-4000-8000-000000000002');
INSERT INTO dr VALUES ('acct', public.add_payout_account('key-dr-acct-0000001', 'bank', '058',
  'GTBank', '0123456789', 'Chidi Okafor'));
SELECT private.record_payout_account_check((SELECT id FROM dr WHERE name = 'acct'), true,
  'CHIDI OKAFOR', 'matched');
SELECT ledger.post('adjustment', 'NGN', 'test-131-other-earnings', jsonb_build_array(
  jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_revenue',
                     'amount_minor', 100000),
  jsonb_build_object('owner_kind', 'user', 'owner_id', 'd1310002-0000-4000-8000-000000000002',
                     'account_type', 'provider_earnings', 'amount_minor', -100000)));
SELECT is(private.pay_out_settled_jobs(), 1, 'the decided job is paid out');
SELECT is((SELECT amount_minor FROM public.payouts
           WHERE request_id = (SELECT id FROM dr WHERE name = 'a')), 225000::bigint,
  'for 2,250.00, its own share, though 3,250.00 was available');

-- ---------------------------------------------------------------------------
-- All of it back, and none of it.
-- ---------------------------------------------------------------------------
INSERT INTO dr VALUES ('b', pg_temp.disputed_job('b0000001'));
INSERT INTO dr VALUES ('c', pg_temp.disputed_job('c0000001'));
SELECT pg_temp.as_admin('d1310003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT public.resolve_dispute('key-dr-res-b-0000001', (SELECT id FROM dr WHERE name = 'd_b0000001'),
  'full_refund', 500000, 'Nothing was done.', 'provider');
SELECT public.resolve_dispute('key-dr-res-c-0000001', (SELECT id FROM dr WHERE name = 'd_c0000001'),
  'released_to_provider', 0, 'The work was done; the photos show it.', 'customer');
RESET ROLE;
SELECT results_eq(
  format($$SELECT dispute_adjustment_minor, commission_minor, net_minor FROM public.jobs
           WHERE request_id = %L$$, (SELECT id FROM dr WHERE name = 'b')),
  $$VALUES (500000::bigint, 0::bigint, 0::bigint)$$,
  'a full refund leaves the provider nothing and the platform no commission');
SELECT results_eq(
  format($$SELECT dispute_adjustment_minor, commission_minor, net_minor FROM public.jobs
           WHERE request_id = %L$$, (SELECT id FROM dr WHERE name = 'c')),
  $$VALUES (NULL::bigint, 50000::bigint, 450000::bigint)$$,
  'a release leaves the job row exactly as it was');
SELECT is((SELECT resolution_note FROM public.disputes WHERE id = (SELECT id FROM dr WHERE name = 'd_c0000001')),
  NULL, 'with no reason written for the parties, they see the stock sentence for the decision');

-- ---------------------------------------------------------------------------
-- The repairs the migration ran, run again on rows made to look old.
-- ---------------------------------------------------------------------------
UPDATE public.jobs SET dispute_adjustment_minor = NULL, commission_minor = 50000, net_minor = 450000
WHERE request_id = (SELECT id FROM dr WHERE name = 'a');
SELECT is(private.backfill_dispute_adjustments(), 1, 'the backfill finds the old row');
SELECT results_eq(
  format($$SELECT dispute_adjustment_minor, commission_minor, net_minor FROM public.jobs
           WHERE request_id = %L$$, (SELECT id FROM dr WHERE name = 'a')),
  $$VALUES (250000::bigint, 25000::bigint, 225000::bigint)$$,
  'and corrects it to what the ledger posted');
UPDATE public.jobs SET dispute_adjustment_minor = NULL, commission_minor = 50000, net_minor = 450000,
                       commission_rate_bps = 1250
WHERE request_id = (SELECT id FROM dr WHERE name = 'a');
SELECT is(private.backfill_dispute_adjustments(), 0,
  'a row whose arithmetic disagrees with the ledger is left for a person');

UPDATE public.disputes SET resolution_note = 'Typed as a note in the old console.',
                           resolved_at = now() - interval '2 days'
WHERE id = (SELECT id FROM dr WHERE name = 'd_b0000001');
SELECT is(private.move_dispute_notes_to_staff(now() - interval '1 hour'), 1,
  'a note written before the split moves to the officer''s side');
SELECT is((SELECT resolution_note FROM public.disputes WHERE id = (SELECT id FROM dr WHERE name = 'd_b0000001')),
  NULL, 'so the parties never see it');
SELECT is((SELECT author_id::text FROM public.dispute_notes
           WHERE dispute_id = (SELECT id FROM dr WHERE name = 'd_b0000001')
             AND note = 'Typed as a note in the old console.'),
  'd1310003-0000-4000-8000-000000000003', 'credited to the officer who posted the decision');
SELECT is((SELECT resolution_note FROM public.disputes WHERE id = (SELECT id FROM dr WHERE name = 'd_a0000001')),
  'Half the work was done, so half the price comes back.',
  'and a reason written for the parties since is left alone');

SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'everything balances');

SELECT * FROM finish();
ROLLBACK;
