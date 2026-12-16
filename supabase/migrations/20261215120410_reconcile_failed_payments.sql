-- Audit 2026-12-14, A.4, second half: reconcile asks again about an attempt that failed.
--
-- 20261215120400 makes `capture_payment` act on a verified success for a failed or expired
-- payment. That only helps if the success reaches it. The webhook is one door; reconcile is the
-- other, and it asked only about `pending` payments. So a declined card (or an expiry) followed by
-- a paid retry whose webhook never arrived was money nobody would ever look at again. Whether
-- Flutterwave redelivers a webhook it could not hand over is not something this relies on [A].
--
-- A failed payment is now a candidate while nothing has been seen to succeed on it
-- (`gateway_charge_id` is written only by a success), for a day after it was created, asked at
-- most every fifteen minutes. Reconcile asks by reference: if the gateway's answer is the declined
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
     AND coalesce(p.last_reconciled_at, p.created_at) < now() - interval '15 minutes'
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
