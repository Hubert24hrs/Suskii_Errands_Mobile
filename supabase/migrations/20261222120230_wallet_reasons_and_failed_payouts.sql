-- B18 and the wallet's half of V10 (fix round 2026-12-22).
--
--   * Staff must choose a reason when they refuse a withdrawal, and it was stored and sent with the
--     alert, but the list the apps read did not carry it. A provider saw a failed withdrawal and
--     asked again with the same wrong account.
--   * An automatic payout that failed was in no list at all: it is neither a ledger line nor a
--     withdrawal. The provider was alerted and found nothing that explained it.

-- The refusals that say nothing about the provider's account: the platform's own balance, settings
-- or key, or its relay (`gateway_relay_*`). One place for the list, because what a provider is told
-- and what may be sent again both depend on it. The keys are the adapter's
-- (`_shared/payments/flutterwave.ts`); in test mode an http key can carry the gateway's words after it.
CREATE FUNCTION private.payout_refusal_is_ours(p_reason_key text)
RETURNS boolean
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT coalesce(p_reason_key IN ('gateway_insufficient_balance', 'gateway_not_enabled',
                                   'gateway_ip_not_allowed')
                  OR p_reason_key ~ '^gateway_(http_401|relay_)', false);
$$;
REVOKE ALL ON FUNCTION private.payout_refusal_is_ours(text) FROM PUBLIC, anon, authenticated;

-- Dropped rather than replaced: a new column in the result. Otherwise the 20261012130200 definition.
DROP FUNCTION public.my_wallet_transactions(text, timestamptz, integer);
CREATE FUNCTION public.my_wallet_transactions(
  p_source text, p_cursor timestamptz DEFAULT NULL, p_limit integer DEFAULT 20)
RETURNS TABLE (
  id                   text,
  kind                 text,
  status               text,
  amount_minor         bigint,
  currency             char(3),
  reference_id         uuid,
  description_key      text,
  created_at           timestamptz,
  rejection_reason_key text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_limit integer := least(greatest(coalesce(p_limit, 20), 1), 100);
BEGIN
  IF p_source IS NULL
     OR p_source NOT IN ('provider_earnings', 'referral_earnings', 'customer_wallet') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  SELECT f.id, f.kind, f.status, f.amount_minor, f.currency, f.reference_id, f.description_key,
         f.created_at, f.rejection_reason_key
  FROM (
    -- Posted movements. The user's accounts are liabilities, so a credit to them is money owed
    -- to the user: negate the entry, as `my_balances` does.
    SELECT 'ledger:' || e.id AS id,
           CASE
             WHEN t.kind = 'earnings_recognised' AND p_source = 'referral_earnings' THEN 'referral'
             WHEN t.kind = 'earnings_recognised' THEN 'credit'
             WHEN t.kind = 'tip_captured' THEN 'tip'
             WHEN t.kind = 'float_released' THEN 'item_float'
             WHEN t.kind = 'payout_paid' THEN 'payout'
             WHEN t.kind = 'refund' AND -e.amount_minor > 0 THEN 'refund'
             WHEN -e.amount_minor > 0 THEN 'credit'
             ELSE 'debit' END AS kind,
           'completed' AS status,
           -e.amount_minor AS amount_minor,
           e.currency,
           t.request_id AS reference_id,
           CASE
             WHEN t.kind = 'earnings_recognised' AND p_source = 'referral_earnings' THEN 'txnReferral'
             WHEN t.kind = 'earnings_recognised' THEN 'txnJobEarnings'
             WHEN t.kind = 'tip_captured' THEN 'txnTip'
             WHEN t.kind = 'float_released' THEN 'txnFloatReimbursed'
             WHEN t.kind = 'payout_paid' AND p_source = 'referral_earnings' THEN 'txnReferralWithdrawal'
             WHEN t.kind = 'payout_paid' THEN 'txnWithdrawal'
             WHEN t.kind = 'chargeback' THEN 'txnChargeback'
             ELSE 'txnAdjustment' END AS description_key,
           t.created_at,
           NULL::text AS rejection_reason_key
    FROM ledger.entries e
    JOIN ledger.accounts a ON a.id = e.account_id
    JOIN ledger.transactions t ON t.id = e.transaction_id
    WHERE a.owner_kind = 'user' AND a.owner_id = v_uid
      AND a.account_type = p_source::ledger.account_type
    UNION ALL
    -- Withdrawals that have not reached the ledger: asked for, waiting on approval, in flight, or
    -- refused. A paid one is already above as `payout_paid`. The reason is one of the four the
    -- console offers; anything else staff stored is their note, and reads as `other`. A `failed` one
    -- has a reason only when it was refused before it left (an account since removed).
    SELECT 'withdrawal:' || w.id,
           'payout',
           CASE WHEN w.status IN ('rejected', 'failed') THEN 'failed' ELSE 'pending' END,
           -w.amount_minor,
           w.currency,
           w.id,
           CASE WHEN w.status = 'awaiting_approval' THEN 'txnWithdrawalAwaitingApproval'
                WHEN p_source = 'referral_earnings' THEN 'txnReferralWithdrawal'
                ELSE 'txnWithdrawal' END,
           w.created_at,
           CASE WHEN w.status = 'rejected'
                     OR (w.status = 'failed' AND w.rejection_reason_key IS NOT NULL)
                THEN CASE WHEN w.rejection_reason_key IN ('withdrawal_name_mismatch',
                                 'withdrawal_suspected_fraud', 'withdrawal_account_invalid')
                          THEN w.rejection_reason_key
                          ELSE 'withdrawal_rejected_other' END END
    FROM public.withdrawals w
    WHERE w.user_id = v_uid AND w.source_account = p_source AND w.status <> 'paid'
    UNION ALL
    -- Automatic payouts for a job that failed. The hourly run can try one again, so one line for
    -- each job, account and reason, and it is the first try, whose id and date never move. A refusal
    -- of the platform's own is ours to fix and is not shown as the provider's failure. Nor is one that
    -- ended because the job was charged back: that is a line of the ledger, and the apps would ask for
    -- another account and say that the money is back.
    SELECT 'payout:' || d.id, 'payout', 'failed', -d.amount_minor, d.currency, d.request_id,
           CASE WHEN p_source = 'referral_earnings' THEN 'txnReferralWithdrawal'
                ELSE 'txnWithdrawal' END,
           d.created_at, NULL::text
    FROM (
      SELECT DISTINCT ON (p.request_id, p.payout_account_id, p.failure_reason_key)
             p.id, p.amount_minor, p.currency, p.request_id, p.created_at
      FROM public.payouts p
      WHERE p.beneficiary_id = v_uid AND p.source_account = p_source
        AND p.withdrawal_id IS NULL AND p.status = 'failed'
        AND NOT private.payout_refusal_is_ours(p.failure_reason_key)
        AND p.failure_reason_key IS DISTINCT FROM 'charged_back'
      ORDER BY p.request_id, p.payout_account_id, p.failure_reason_key, p.created_at, p.id
    ) d
  ) f
  WHERE p_cursor IS NULL OR f.created_at < p_cursor
  ORDER BY f.created_at DESC, f.id DESC
  LIMIT v_limit;
END $$;
REVOKE ALL ON FUNCTION public.my_wallet_transactions(text, timestamptz, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.my_wallet_transactions(text, timestamptz, integer) TO authenticated;
