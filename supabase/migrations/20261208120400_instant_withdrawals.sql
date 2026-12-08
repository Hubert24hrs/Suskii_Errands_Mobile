-- A withdrawal leaves when it is approved, not at the next hourly sweep (owner, 2026-12-08:
-- "once the service provider clicks withdraw to bank or others, it should go to his/her bank or
-- others immediately").
--
-- Before this, `request_withdrawal` approved a withdrawal below the single-approver threshold on
-- the spot, and nothing else happened until `dispatch-withdrawals` ran at minute 43 of the hour.
-- The transfer it then started was asked about every five minutes. A provider waited up to an
-- hour and five minutes for money nobody had to decide about.
--
-- 1. **A withdrawal becomes a payout the moment it is approved.** That is either at
--    `request_withdrawal`, below the threshold, or at the last signature in `approve_withdrawal`
--    above it. A trigger on the table does it, so every path that approves a withdrawal is
--    covered, including any added later. The trigger also wakes the payments worker, which starts
--    the transfer as soon as the transaction commits.
-- 2. **A dispatch that fails leaves the withdrawal `approved`, never refused.** The trigger
--    catches the error and records it. The sweep, now every five minutes, retries. The
--    thresholds are unchanged: a large withdrawal still waits for its approvers, and leaves the
--    moment the last one signs.
-- 3. **A payout goes to the account the withdrawal names.** `create_payout` paid the default
--    account whatever the withdrawal said, so a provider who chose their mobile money wallet over
--    their default bank account was paid to the bank.
-- 4. **A transfer under half an hour old is asked about every minute** rather than every five.
--    After that it goes back to every five, so a slow bank is not polled all day.

CREATE OR REPLACE FUNCTION private.create_payout(
  p_beneficiary uuid, p_source ledger.account_type, p_amount_minor bigint, p_currency char(3),
  p_request_id uuid DEFAULT NULL, p_withdrawal_id uuid DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_account uuid;
  v_id      uuid;
BEGIN
  IF p_withdrawal_id IS NOT NULL THEN
    -- The account the person chose when they asked, if it is still theirs and still verified.
    SELECT pa.id INTO v_account
    FROM public.withdrawals w
    JOIN public.payout_accounts pa ON pa.id = w.payout_account_id
    WHERE w.id = p_withdrawal_id AND pa.user_id = p_beneficiary AND pa.verified_at IS NOT NULL;
  ELSE
    SELECT pa.id INTO v_account FROM public.payout_accounts pa
    WHERE pa.user_id = p_beneficiary AND pa.verified_at IS NOT NULL
    ORDER BY pa.is_default DESC, pa.created_at
    LIMIT 1;
  END IF;
  IF v_account IS NULL THEN
    -- Not an assertion that they have no account: an unverified one is not somewhere money may
    -- be sent, and saying so is what stops a typo becoming a stranger's windfall.
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_NOT_FOUND' USING ERRCODE = 'P0001',
      DETAIL = 'no verified payout account';
  END IF;

  INSERT INTO public.payouts (beneficiary_id, payout_account_id, request_id, withdrawal_id,
                              source_account, amount_minor, currency)
  VALUES (p_beneficiary, v_account, p_request_id, p_withdrawal_id, p_source, p_amount_minor,
          p_currency)
  RETURNING id INTO v_id;

  PERFORM private.emit_event('payout', v_id::text, 'payout.requested',
    jsonb_build_object('payout_id', v_id, 'beneficiary_id', p_beneficiary,
                       'payout_account_id', v_account, 'amount_minor', p_amount_minor,
                       'currency', p_currency, 'source_account', p_source));
  RETURN v_id;
END $$;

-- One approved withdrawal becomes its payout; true if it did. The trigger and the sweep share it.
-- A failure is recorded and swallowed so the approval that called it still stands.
CREATE FUNCTION private.dispatch_withdrawal(p_withdrawal_id uuid)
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
REVOKE ALL ON FUNCTION private.dispatch_withdrawal(uuid) FROM PUBLIC, anon, authenticated;

CREATE FUNCTION private.dispatch_withdrawal_on_approval()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF private.dispatch_withdrawal(NEW.id) THEN
    -- The request is sent after the commit, when the payout's event is there to be claimed. A
    -- failure to wake the worker must not refuse a withdrawal: the per-minute schedule wakes it.
    BEGIN
      PERFORM private.invoke_edge_worker('payments-worker');
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.dispatch_withdrawal_on_approval() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER withdrawals_dispatch_on_insert
AFTER INSERT ON public.withdrawals
FOR EACH ROW WHEN (NEW.status = 'approved')
EXECUTE FUNCTION private.dispatch_withdrawal_on_approval();

CREATE TRIGGER withdrawals_dispatch_on_approval
AFTER UPDATE OF status ON public.withdrawals
FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status = 'approved')
EXECUTE FUNCTION private.dispatch_withdrawal_on_approval();

-- The sweep is now the retry, for a dispatch that failed when the withdrawal was approved.
CREATE OR REPLACE FUNCTION private.dispatch_approved_withdrawals(p_limit integer DEFAULT 100)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer := 0;
  v_id    uuid;
BEGIN
  FOR v_id IN
    SELECT w.id FROM public.withdrawals w
    WHERE w.status = 'approved'
      AND NOT EXISTS (SELECT 1 FROM public.payouts p WHERE p.withdrawal_id = w.id
                        AND p.status <> 'failed')
    ORDER BY w.created_at
    LIMIT least(greatest(coalesce(p_limit, 100), 1), 500)
  LOOP
    IF private.dispatch_withdrawal(v_id) THEN
      v_count := v_count + 1;
    END IF;
  END LOOP;
  RETURN v_count;
END $$;

-- What the worker asks the gateway about. Payments are unchanged: still pending two minutes after
-- the checkout, asked every five. A payout is asked about every minute for its first half hour,
-- when a fast transfer finishes, and every five after that. 45 seconds rather than a minute,
-- because the worker marks a payout asked a few seconds after the minute it ran in.
CREATE OR REPLACE FUNCTION public.gateway_reconcile_candidates(p_limit integer DEFAULT 50)
RETURNS TABLE (kind text, id uuid, gateway text, reference text, external_id text,
               country_code char(2))
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  (SELECT 'payment', p.id, p.gateway, p.gateway_reference, p.gateway_charge_id, r.country_code
   FROM public.payments p JOIN public.requests r ON r.id = p.request_id
   WHERE p.status = 'pending' AND p.gateway_reference IS NOT NULL
     AND p.created_at < now() - interval '2 minutes'
     AND coalesce(p.last_reconciled_at, p.created_at) < now() - interval '5 minutes'
   ORDER BY p.created_at
   LIMIT least(greatest(coalesce(p_limit, 50), 1), 200))
  UNION ALL
  (SELECT 'payout', o.id, o.gateway, o.gateway_reference, o.gateway_transfer_id, pa.country_code
   FROM public.payouts o JOIN public.payout_accounts pa ON pa.id = o.payout_account_id
   WHERE o.status IN ('submitted', 'pending') AND o.gateway IS NOT NULL
     AND coalesce(o.last_reconciled_at, o.created_at)
           < now() - CASE WHEN o.created_at > now() - interval '30 minutes'
                          THEN interval '45 seconds' ELSE interval '5 minutes' END
   ORDER BY o.created_at
   LIMIT least(greatest(coalesce(p_limit, 50), 1), 200));
$$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('dispatch-withdrawals', '*/5 * * * *',
      $cron$SELECT private.dispatch_approved_withdrawals()$cron$);
    -- The predicate restated from 20261205120000, with a young payout now enough on its own.
    PERFORM cron.schedule('payments-dispatch', '* * * * *',
      $cron$SELECT private.invoke_edge_worker('payments-worker')
            WHERE EXISTS (SELECT 1 FROM private.outbox o
                          WHERE o.aggregate IN ('payment', 'payout') AND o.dispatched_at IS NULL
                            AND o.attempts < 8
                            AND (o.claimed_at IS NULL
                                 OR o.claimed_at < now() - interval '5 minutes'))
               OR EXISTS (SELECT 1 FROM public.payouts o
                          WHERE o.status IN ('submitted', 'pending')
                            AND o.created_at > now() - interval '30 minutes')
               OR (extract(minute FROM now())::integer % 5 = 0
                   AND (EXISTS (SELECT 1 FROM public.payments p
                                WHERE p.status = 'pending' AND p.gateway_reference IS NOT NULL)
                        OR EXISTS (SELECT 1 FROM public.payouts o
                                   WHERE o.status IN ('submitted', 'pending'))))$cron$);
  END IF;
END $$;
