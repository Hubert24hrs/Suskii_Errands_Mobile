-- Four fixes to the money paths, from the review of the platform branch (2026-12-08).
--
--   * **A chargeback after a dispute decision or a cancellation is refused for a person to decide.**
--     Both of those release the hold themselves: `resolve_dispute` posts `refund` and `cancel_job`
--     posts `cancellation`. A decision that refunds nothing writes no refund row, and a refund that
--     the gateway then refused is `failed`, which the check against refunded payments skips. So the
--     chargeback released the same hold a second time, and nothing reversed what the first release
--     booked: the provider's earnings, the commission and the service charge after a decision, or
--     `refunds_payable` after a cancellation.
--   * **A chargeback on a tip reverses posting 2.** It was treated as a job payment. A tip's job
--     columns are zero, so before the job settled the hold entry was empty, and after it the entries
--     reversed the job and did not balance. `ledger.post` refused both, and the gateway's debit was
--     never booked.
--   * **A withdrawal whose account the provider has removed fails.** Since 20261208120400,
--     `create_payout` pays only the account a withdrawal names. Once that account was archived the
--     dispatch raised on every sweep, `available_minor` kept the amount reserved, and no function
--     can reject a withdrawal that is already approved. A live account that is only unverified is
--     still retried, because its bank check can come back.
--   * **The dashboard's held figure is what `held_funds` holds.** That is the price and the service
--     charge (ADR-0040), for jobs whose outcome is not known yet, the same set `admin_finance_summary`
--     counts. It summed the price alone over every job payment still marked `held`. Settling a job
--     does not change its payment's status, so every settled job stayed in the figure.

-- -----------------------------------------------------------------------------------------------
-- record_chargeback, restated whole from 20261208120100.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.record_chargeback(
  p_payment_id uuid, p_chargeback_fee_minor bigint, p_reason_key text DEFAULT NULL)
RETURNS bigint
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payment    public.payments%ROWTYPE;
  v_job        public.jobs%ROWTYPE;
  v_fee        bigint := greatest(coalesce(p_chargeback_fee_minor, 0), 0);
  v_net        bigint;
  v_provider   uuid;
  v_entries    jsonb;
  v_recognised boolean;
BEGIN
  SELECT * INTO v_payment FROM public.payments p WHERE p.id = p_payment_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_payment.request_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_payment.float_minor > 0 THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'a chargeback on a job with an item float needs a person';
  END IF;
  -- Refunded already, and now charged back as well: the customer has been paid twice, and which
  -- of the two to unwind is not arithmetic. Refused rather than guessed at, exactly as the item
  -- float is.
  IF EXISTS (SELECT 1 FROM public.refunds r
             WHERE r.payment_id = p_payment_id AND r.status <> 'failed') THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'this payment has already been refunded';
  END IF;

  -- A tip is posting 2 reversed, whatever the job's own money has done: its capture went straight
  -- to the provider's earnings and never touched the hold. What the provider was credited is read
  -- back from that posting, because who bore the gateway's fee was configuration at the time. A
  -- tip carries no referral, so none is reversed.
  IF v_payment.kind = 'tip' THEN
    SELECT -e.amount_minor, a.owner_id INTO v_net, v_provider
    FROM ledger.transactions t
    JOIN ledger.entries e ON e.transaction_id = t.id
    JOIN ledger.accounts a ON a.id = e.account_id
    WHERE t.kind = 'tip_captured' AND t.idempotency_key = 'tip:' || p_payment_id::text
      AND a.account_type = 'provider_earnings';
    IF v_net IS NULL THEN
      RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
        DETAIL = 'this tip was never captured';
    END IF;

    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_provider,
                         'account_type', 'provider_earnings', 'amount_minor', v_net),
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                         'amount_minor', -(v_payment.amount_minor + v_fee)));
    IF v_payment.amount_minor > v_net THEN
      -- The provider bore the collection fee. With the tip gone there is nothing left to recover
      -- it from, so it is the platform's, as in posting 7.
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                           'amount_minor', v_payment.amount_minor - v_net));
    END IF;
    IF v_fee > 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'chargeback_losses',
                           'amount_minor', v_fee));
    END IF;

    UPDATE public.payments p SET status = 'refunded' WHERE p.id = p_payment_id;
    PERFORM private.raise_fraud_flag('user', v_payment.payer_id::text, 'payment_chargeback',
      80::smallint, jsonb_build_object('payment_id', p_payment_id, 'reason_key', p_reason_key));
    PERFORM private.emit_event('payment', p_payment_id::text, 'payment.charged_back',
      jsonb_build_object('payment_id', p_payment_id, 'request_id', v_payment.request_id,
                         'fee_minor', v_fee, 'reason_key', p_reason_key, 'kind', 'tip'));
    RETURN ledger.post('chargeback', v_payment.currency, 'chargeback:' || p_payment_id::text,
      v_entries, v_payment.request_id, NULL);
  END IF;
  -- Everything below reverses a job payment.
  IF v_payment.kind <> 'job' THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = format('a chargeback on a %s payment needs a person', v_payment.kind);
  END IF;

  -- A dispute decision (`refund`) or a cancellation (`cancellation`) has released the hold already,
  -- even one that refunded nothing or whose refund then failed, which the check above cannot see.
  -- Neither branch below undoes what that posting booked, and releasing the hold again would take
  -- it out of `held_funds` twice.
  IF EXISTS (SELECT 1 FROM ledger.transactions t
             WHERE t.request_id = v_payment.request_id
               AND t.kind IN ('refund', 'cancellation')) THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'the hold was already released by a dispute decision or a cancellation';
  END IF;

  -- **Which posting this is depends on whether there is anything to reverse.** money-flows 7 is
  -- written for a chargeback *after payout*; a customer can equally dispute with their bank on
  -- the first day, while the money is still held. Reversing commission, provider earnings and
  -- the referral then invents three debts out of postings that were never made - in particular
  -- it leaves the provider owing the platform 84.60 for money they never saw, and leaves
  -- `held_funds` saying the platform still owes a customer who has already been paid by their
  -- bank. The ledger is asked the question, because it is the only thing that knows the answer.
  v_recognised := EXISTS (SELECT 1 FROM ledger.transactions t
                          WHERE t.request_id = v_payment.request_id
                            AND t.kind = 'earnings_recognised');

  IF NOT v_recognised THEN
    -- The hold is released because the money is gone; the gateway takes the charge and its own
    -- fee; and the collection fee recorded at 1a simply stays a platform expense, because there
    -- was no settlement to recover it from and there never will be.
    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                         'amount_minor', v_payment.job_amount_minor
                                         + v_payment.service_charge_minor),
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                         'amount_minor', -(v_payment.job_amount_minor
                                         + v_payment.service_charge_minor + v_fee)));
    IF v_fee > 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'chargeback_losses',
                           'amount_minor', v_fee));
    END IF;
    -- Anticipated commissions are closed out even though none was posted, or they would mature
    -- against a job the platform was never paid for.
    v_entries := v_entries || private.reverse_referrals(v_payment.request_id,
                                                        coalesce(p_reason_key, 'chargeback'));

    UPDATE public.payments p SET status = 'refunded' WHERE p.id = p_payment_id;
    PERFORM private.raise_fraud_flag('user', v_payment.payer_id::text, 'payment_chargeback',
      80::smallint, jsonb_build_object('payment_id', p_payment_id, 'reason_key', p_reason_key));
    PERFORM private.emit_event('payment', p_payment_id::text, 'payment.charged_back',
      jsonb_build_object('payment_id', p_payment_id, 'request_id', v_payment.request_id,
                         'fee_minor', v_fee, 'reason_key', p_reason_key, 'settled', false));
    RETURN ledger.post('chargeback', v_payment.currency, 'chargeback:' || p_payment_id::text,
      v_entries, v_payment.request_id, NULL);
  END IF;

  v_net := v_job.net_minor - coalesce(v_job.actual_gateway_fee_minor, 0);

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_revenue',
                       'amount_minor', v_job.commission_minor),
    jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                       'account_type', 'provider_earnings', 'amount_minor', v_net),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                       'amount_minor', -(v_payment.job_amount_minor
                                         + v_payment.service_charge_minor + v_fee)));
  IF coalesce(v_job.actual_gateway_fee_minor, 0) > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', v_job.actual_gateway_fee_minor));
  END IF;
  IF v_payment.service_charge_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'service_charge_revenue',
                         'amount_minor', v_payment.service_charge_minor));
  END IF;
  IF v_payment.discount_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_promo_expense',
                         'amount_minor', -v_payment.discount_minor));
  END IF;
  IF v_fee > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'chargeback_losses',
                         'amount_minor', v_fee));
  END IF;
  v_entries := v_entries || private.reverse_referrals(v_payment.request_id,
                                                      coalesce(p_reason_key, 'chargeback'));

  UPDATE public.payments p SET status = 'refunded' WHERE p.id = p_payment_id;
  PERFORM private.raise_fraud_flag('user', v_payment.payer_id::text, 'payment_chargeback',
    80::smallint, jsonb_build_object('payment_id', p_payment_id, 'reason_key', p_reason_key));
  PERFORM private.emit_event('payment', p_payment_id::text, 'payment.charged_back',
    jsonb_build_object('payment_id', p_payment_id, 'request_id', v_payment.request_id,
                       'fee_minor', v_fee, 'reason_key', p_reason_key));

  RETURN ledger.post('chargeback', v_payment.currency, 'chargeback:' || p_payment_id::text,
    v_entries, v_payment.request_id, NULL);
END $$;

-- -----------------------------------------------------------------------------------------------
-- dispatch_withdrawal, restated whole from 20261208120400.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.dispatch_withdrawal(p_withdrawal_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_w public.withdrawals%ROWTYPE;
BEGIN
  SELECT * INTO v_w FROM public.withdrawals w WHERE w.id = p_withdrawal_id FOR UPDATE;
  IF NOT FOUND OR v_w.status <> 'approved'
     OR EXISTS (SELECT 1 FROM public.payouts p WHERE p.withdrawal_id = v_w.id
                  AND p.status <> 'failed') THEN
    RETURN false;
  END IF;
  -- The sweep's retry is for a failure that can clear, such as an account waiting on its bank
  -- check. An account the provider removed does not come back by itself, and while the withdrawal
  -- waited its amount stayed reserved. It fails as a failed payout does, the balance is available
  -- again when this commits, and the provider can ask again to an account they still have.
  IF EXISTS (SELECT 1 FROM public.payout_accounts pa
             WHERE pa.id = v_w.payout_account_id AND pa.archived_at IS NOT NULL) THEN
    UPDATE public.withdrawals w
    SET status = 'failed', rejection_reason_key = 'withdrawal_account_invalid'
    WHERE w.id = v_w.id;
    PERFORM private.notify(v_w.user_id, 'system',
      'notification.withdrawal.rejected.title', 'notification.withdrawal.rejected.body',
      jsonb_build_object('withdrawal_id', v_w.id, 'reason_key', 'withdrawal_account_invalid'),
      '/earnings');
    PERFORM private.emit_event('withdrawal', v_w.id::text, 'withdrawal.failed',
      jsonb_build_object('withdrawal_id', v_w.id, 'reason_key', 'withdrawal_account_invalid'));
    RETURN false;
  END IF;
  BEGIN
    PERFORM private.create_payout(v_w.user_id, v_w.source_account::ledger.account_type,
      v_w.amount_minor, v_w.currency, NULL, v_w.id);
    UPDATE public.withdrawals w SET status = 'processing' WHERE w.id = v_w.id;
    RETURN true;
  EXCEPTION WHEN OTHERS THEN
    PERFORM private.emit_event('withdrawal', v_w.id::text, 'withdrawal.dispatch_failed',
      jsonb_build_object('withdrawal_id', v_w.id,
                         'reason_key', CASE WHEN SQLERRM ~ '^ERR_[A-Z_]+$'
                                            THEN SQLERRM ELSE 'ERR_INTERNAL' END));
    RETURN false;
  END;
END $$;

-- -----------------------------------------------------------------------------------------------
-- admin_overview, restated whole from 20261126120000_meet_v5_enum_values, its latest definition;
-- only the held figure changed.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_overview()
RETURNS TABLE (
  country_code char(2), currency char(3), active_users integer, active_jobs integer,
  offers_per_request numeric, gmv_30d_minor bigint, held_minor bigint,
  open_disputes integer, open_sos integer)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_super boolean;
  v_money boolean;
BEGIN
  PERFORM private.require_user();
  IF NOT private.has_admin_role(ARRAY['super_admin', 'verification_officer', 'support_agent',
       'finance_officer', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  v_super := private.has_admin_role(ARRAY['super_admin']::public.admin_role[]);
  v_money := private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]);

  RETURN QUERY
  SELECT c.code, c.currency_code,
         (SELECT count(DISTINCT d.user_id)::integer
          FROM public.user_devices d
          JOIN public.profiles p ON p.user_id = d.user_id
          WHERE p.country_code = c.code AND d.last_seen_at >= now() - interval '24 hours'),
         (SELECT count(*)::integer FROM public.requests r
          WHERE r.country_code = c.code
            AND r.status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                             'completed_by_provider')),
         (SELECT round(avg(x.n), 1)
          FROM (SELECT count(o.id) AS n
                FROM public.requests r
                LEFT JOIN public.offers o ON o.request_id = r.id
                WHERE r.country_code = c.code AND r.published_at >= now() - interval '7 days'
                GROUP BY r.id) x),
         CASE WHEN v_money THEN
           (SELECT coalesce(sum(j.agreed_amount_minor), 0)::bigint
            FROM public.jobs j JOIN public.requests r ON r.id = j.request_id
            WHERE r.country_code = c.code AND j.currency = c.currency_code
              AND j.confirmed_at >= now() - interval '30 days')
         END,
         -- `admin_finance_summary`'s held figure: a settled job's payment is still `held`, so the
         -- request's status says whose money the platform is still holding.
         CASE WHEN v_money THEN
           (SELECT coalesce(sum(p.job_amount_minor + p.service_charge_minor), 0)::bigint
            FROM public.payments p JOIN public.requests r ON r.id = p.request_id
            WHERE r.country_code = c.code AND p.currency = c.currency_code
              AND p.kind = 'job' AND p.status = 'held'
              AND r.status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                               'completed_by_provider', 'confirmed', 'disputed'))
         END,
         (SELECT count(*)::integer FROM public.disputes d
          JOIN public.requests r ON r.id = d.request_id
          WHERE r.country_code = c.code AND d.status IN ('open', 'under_review')),
         (SELECT count(*)::integer FROM public.sos_incidents s
          LEFT JOIN public.requests r ON r.id = s.request_id
          LEFT JOIN public.profiles p ON p.user_id = s.raised_by
          WHERE coalesce(r.country_code, p.country_code) = c.code
            AND s.status IN ('open', 'acknowledged', 'dispatched'))
  FROM public.countries c
  WHERE c.status <> 'disabled'
    AND (v_super OR private.admin_scope_allows(c.code))
  ORDER BY c.code;
END $$;

-- ---------------------------------------------------------------------------------------------
-- Grants, as each function had them. CREATE OR REPLACE keeps them; restated so this file says so.
-- ---------------------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.record_chargeback(uuid, bigint, text),
  private.dispatch_withdrawal(uuid),
  public.admin_overview()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_overview() TO authenticated;
