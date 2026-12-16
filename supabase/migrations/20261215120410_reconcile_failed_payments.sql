-- Audit 2026-12-14, A.4, second half: reconcile asks again about an attempt that failed.
--
-- 20261215120400 makes `capture_payment` act on a verified success for a failed or expired
-- payment. That only helps if the success reaches it. The webhook is one door; reconcile is the
-- other, and it asked only about `pending` payments. So a declined card (or an expiry) followed by
-- a paid retry whose webhook never arrived was money nobody would ever look at again. Whether
-- Flutterwave redelivers a webhook it could not hand over is not something this relies on [A].
--
-- A failed payment is now a candidate while nothing has been seen to succeed on it
-- (`gateway_charge_id` is written only by a success), for a day after it was created: every
-- fifteen minutes for the first two hours, when a retry is likeliest, then hourly. Most failed
-- payments are abandoned or expired checkouts nobody paid, so this is about thirty lookups for
-- each at most, not the ninety-odd a flat fifteen minutes would cost. Reconcile asks by reference: if the gateway's answer is the declined
-- attempt, `fail_gateway_payment` returns false on a payment that is not pending and nothing
-- changes; if it is the paid one, `capture_payment` funds the job or refunds the customer. After a
-- day, a late success that never reported itself is finance's, as before.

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
  (SELECT 'payment', p.id, p.gateway, p.gateway_reference, p.gateway_charge_id, r.country_code
   FROM public.payments p JOIN public.requests r ON r.id = p.request_id
   WHERE p.status = 'failed' AND p.gateway_reference IS NOT NULL
     AND p.gateway_charge_id IS NULL
     AND p.created_at > now() - interval '1 day'
     AND p.created_at < now() - interval '2 minutes'
     AND coalesce(p.last_reconciled_at, p.created_at)
           < now() - CASE WHEN p.created_at > now() - interval '2 hours'
                          THEN interval '15 minutes' ELSE interval '1 hour' END
     AND NOT EXISTS (SELECT 1 FROM public.refunds f WHERE f.payment_id = p.id)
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

-- -----------------------------------------------------------------------------------------------
-- The finance summary counted every succeeded refund but collections only from held or refunded
-- payments, so a `paid_after_close` refund showed money going back that never came in, and the
-- gateway fee the platform absorbed on it was in no processing figure. Same result type, so a
-- plain replace; only the `pay` CTE changes.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_finance_summary(p_from date, p_to date, p_country char(2) DEFAULT NULL)
RETURNS TABLE (country_code char(2), currency char(3),
               payments_count bigint, collected_minor bigint, gateway_fees_minor bigint,
               commission_minor bigint, provider_share_minor bigint,
               refunded_minor bigint,
               payouts_succeeded_count bigint, payouts_succeeded_minor bigint,
               payouts_failed_count bigint, payouts_in_flight_minor bigint,
               held_now_minor bigint, open_exceptions bigint,
               service_charge_minor bigint, commission_revenue_minor bigint,
               service_charge_revenue_minor bigint, processing_fees_minor bigint,
               net_revenue_minor bigint)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_scope char(2)[] := private.kpi_guard(
    ARRAY['super_admin', 'finance_officer']::public.admin_role[], p_country);
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from OR p_to - p_from > 366 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  RETURN QUERY
  WITH pay AS (
    SELECT r.country_code AS cc, p.currency AS cur, count(*)::bigint AS n,
           sum(p.amount_minor)::bigint AS amt, sum(p.fee_minor)::bigint AS fee,
           sum(p.service_charge_minor)::bigint AS sc
    FROM public.payments p JOIN public.requests r ON r.id = p.request_id
    WHERE ((p.confirmed_at >= p_from AND p.confirmed_at < p_to + 1
            AND p.status IN ('held', 'refunded', 'partially_refunded'))
           -- Paid after its attempt had closed (20261215120400): collected, its fee spent, and
           -- refunded in full. The attempt stays `failed` and has no `confirmed_at`, so it is
           -- dated by its refund, which `ref` counts too.
           OR (p.status = 'failed'
               AND EXISTS (SELECT 1 FROM public.refunds f
                           WHERE f.payment_id = p.id AND f.reason_code = 'paid_after_close'
                             AND f.created_at >= p_from AND f.created_at < p_to + 1)))
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  job AS (
    SELECT r.country_code AS cc, j.currency AS cur,
           sum(coalesce(j.commission_minor, 0))::bigint AS comm,
           sum(coalesce(j.net_minor, 0) - coalesce(j.actual_gateway_fee_minor, 0))::bigint AS share,
           -- The collection fee a provider bore, under the legacy terms: recovered, so not the
           -- platform's processing cost.
           sum(coalesce(j.actual_gateway_fee_minor, 0))::bigint AS borne
    FROM public.jobs j JOIN public.requests r ON r.id = j.request_id
    JOIN public.payments p ON p.request_id = j.request_id AND p.kind = 'job'
      AND p.status IN ('held', 'refunded', 'partially_refunded')
    WHERE p.confirmed_at >= p_from AND p.confirmed_at < p_to + 1
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  ref AS (
    SELECT r.country_code AS cc, f.currency AS cur, sum(f.amount_minor)::bigint AS amt
    FROM public.refunds f JOIN public.requests r ON r.id = f.request_id
    WHERE f.status = 'succeeded' AND f.created_at >= p_from AND f.created_at < p_to + 1
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  pout AS (
    SELECT pa.country_code AS cc, o.currency AS cur,
           count(*) FILTER (WHERE o.status = 'succeeded')::bigint AS ok_n,
           coalesce(sum(o.amount_minor) FILTER (WHERE o.status = 'succeeded'), 0)::bigint AS ok_amt,
           count(*) FILTER (WHERE o.status = 'failed')::bigint AS bad_n,
           coalesce(sum(o.fee_minor) FILTER (WHERE o.status = 'succeeded'), 0)::bigint AS fees,
           coalesce(sum(o.amount_minor) FILTER (WHERE o.status IN ('requested', 'submitted',
                                                                   'pending')), 0)::bigint AS fly
    FROM public.payouts o JOIN public.payout_accounts pa ON pa.id = o.payout_account_id
    WHERE o.created_at >= p_from AND o.created_at < p_to + 1
      AND (v_scope IS NULL OR pa.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  held AS (
    -- The service charge is held with the price until the outcome is known (ADR-0040).
    SELECT r.country_code AS cc, p.currency AS cur,
           sum(p.job_amount_minor + p.service_charge_minor)::bigint AS amt
    FROM public.payments p JOIN public.requests r ON r.id = p.request_id
    WHERE p.status = 'held' AND p.kind = 'job'
      AND r.status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                       'completed_by_provider', 'confirmed', 'disputed')
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  -- Revenue as the books recognise it, so a refund, a cancellation fee or a dispute counts for
  -- exactly what the platform kept: the provider commission and the customer service charge,
  -- each in its own account (ADR-0040).
  rev AS (
    SELECT r.country_code AS cc, t.currency AS cur,
           coalesce(-sum(e.amount_minor) FILTER (WHERE a.account_type = 'platform_revenue'),
                    0)::bigint AS comm,
           coalesce(-sum(e.amount_minor) FILTER (WHERE a.account_type = 'service_charge_revenue'),
                    0)::bigint AS sc
    FROM ledger.transactions t
    JOIN ledger.entries e ON e.transaction_id = t.id
    JOIN ledger.accounts a ON a.id = e.account_id
    JOIN public.requests r ON r.id = t.request_id
    WHERE t.created_at >= p_from AND t.created_at < p_to + 1
      AND a.owner_kind = 'platform'
      AND a.account_type IN ('platform_revenue', 'service_charge_revenue')
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  keys AS (
    SELECT cc, cur FROM pay UNION SELECT cc, cur FROM pout UNION SELECT cc, cur FROM held
    UNION SELECT cc, cur FROM rev)
  SELECT k.cc, k.cur, coalesce(pay.n, 0), coalesce(pay.amt, 0), coalesce(pay.fee, 0),
         coalesce(job.comm, 0), coalesce(job.share, 0), coalesce(ref.amt, 0),
         coalesce(pout.ok_n, 0), coalesce(pout.ok_amt, 0), coalesce(pout.bad_n, 0),
         coalesce(pout.fly, 0), coalesce(held.amt, 0),
         (SELECT count(*) FROM public.payment_exceptions e
          WHERE e.resolved_at IS NULL AND (e.currency IS NULL OR e.currency = k.cur))::bigint,
         coalesce(pay.sc, 0), coalesce(rev.comm, 0), coalesce(rev.sc, 0),
         -- What the platform pays to process money, collection and transfer alike.
         coalesce(pay.fee, 0) - coalesce(job.borne, 0) + coalesce(pout.fees, 0),
         coalesce(rev.comm, 0) + coalesce(rev.sc, 0)
           - (coalesce(pay.fee, 0) - coalesce(job.borne, 0) + coalesce(pout.fees, 0))
  FROM keys k
  LEFT JOIN pay ON pay.cc = k.cc AND pay.cur = k.cur
  LEFT JOIN job ON job.cc = k.cc AND job.cur = k.cur
  LEFT JOIN ref ON ref.cc = k.cc AND ref.cur = k.cur
  LEFT JOIN pout ON pout.cc = k.cc AND pout.cur = k.cur
  LEFT JOIN held ON held.cc = k.cc AND held.cur = k.cur
  LEFT JOIN rev ON rev.cc = k.cc AND rev.cur = k.cur
  ORDER BY 1, 2;
END $$;
REVOKE ALL ON FUNCTION public.admin_finance_summary(date, date, char) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_finance_summary(date, date, char) TO authenticated;
