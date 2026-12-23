-- A payment the gateway took and never told us about (walk on staging, 2026-12-23). The webhook is one
-- door for it and the worker's own question is the other, and on a quiet system the second one closed
-- with the payment's half hour: a customer paid in the last minutes, the page was closed, no webhook
-- came, the payment ran out, and nothing woke the worker for it any more. It was found ten minutes
-- later only because old transfers happened to keep the worker awake. Without them it would have
-- waited for the next customer's payment, and after a day nobody would have asked at all.
--
--   * A payment that ran out is asked about once more straight away: its `payment.expired` event wakes
--     the worker within a minute, and it only had to be a candidate by then.
--   * While a failed payment is still a candidate the worker is woken for it, every five minutes as
--     for a pending one.
--
-- What follows is as before (20261215120400): money that did arrive funds the job if it still waits
-- for a payment, and goes back to the customer if it does not.

CREATE INDEX payments_failed_unanswered ON public.payments (created_at)
  WHERE status = 'failed' AND gateway_reference IS NOT NULL AND gateway_charge_id IS NULL;

-- When a failed payment is due for its next question: at once if nobody has asked since it ran out,
-- then every fifteen minutes for two hours, then every hour until it is a day old.
CREATE FUNCTION private.failed_payment_due(
  p_created_at timestamptz, p_expires_at timestamptz, p_asked_at timestamptz)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p_created_at > now() - interval '1 day'
     AND p_created_at < now() - interval '2 minutes'
     AND (coalesce(p_asked_at, p_created_at)
            < now() - CASE WHEN p_created_at > now() - interval '2 hours'
                           THEN interval '15 minutes' ELSE interval '1 hour' END
          OR coalesce(p_expires_at <= now()
                      AND coalesce(p_asked_at, p_created_at) < p_expires_at, false));
$$;
REVOKE ALL ON FUNCTION private.failed_payment_due(timestamptz, timestamptz, timestamptz)
  FROM PUBLIC, anon, authenticated;

-- Replaced whole. The second branch asks `failed_payment_due`; otherwise the 20261222120450 definition.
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
     AND private.failed_payment_due(p.created_at, p.expires_at, p.last_reconciled_at)
     AND NOT EXISTS (SELECT 1 FROM public.refunds f WHERE f.payment_id = p.id)
   ORDER BY p.created_at
   LIMIT least(greatest(coalesce(p_limit, 50), 1), 200))
  UNION ALL
  (SELECT 'payout', o.id, o.gateway, o.gateway_reference, o.gateway_transfer_id, pa.country_code
   FROM public.payouts o JOIN public.payout_accounts pa ON pa.id = o.payout_account_id
   WHERE o.status IN ('submitted', 'pending') AND o.gateway <> 'manual'
     AND coalesce(o.last_reconciled_at, o.created_at)
           < now() - CASE WHEN o.created_at > now() - interval '30 minutes'
                          THEN interval '45 seconds' ELSE interval '5 minutes' END
   ORDER BY o.created_at
   LIMIT least(greatest(coalesce(p_limit, 50), 1), 200));
$$;

-- Something only the gateway can say: how a payment that is open or lately failed ended, or a transfer
-- on its way. What the worker is woken for every five minutes when nothing waits in the outbox.
CREATE FUNCTION private.gateway_answer_awaited()
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.payments p
                 WHERE p.status = 'pending' AND p.gateway_reference IS NOT NULL)
      OR EXISTS (SELECT 1 FROM public.payments p
                 WHERE p.status = 'failed' AND p.gateway_reference IS NOT NULL
                   AND p.gateway_charge_id IS NULL
                   AND p.created_at > now() - interval '1 day'
                   AND private.failed_payment_due(p.created_at, p.expires_at, p.last_reconciled_at)
                   AND NOT EXISTS (SELECT 1 FROM public.refunds f WHERE f.payment_id = p.id))
      OR EXISTS (SELECT 1 FROM public.payouts o
                 WHERE o.status IN ('submitted', 'pending')
                   AND o.gateway IS DISTINCT FROM 'manual');
$$;
REVOKE ALL ON FUNCTION private.gateway_answer_awaited() FROM PUBLIC, anon, authenticated;

-- Replaced whole. The five-minute question moved to `gateway_answer_awaited`, which adds the failed
-- payments; otherwise the 20261222120490 definition.
CREATE OR REPLACE FUNCTION private.payments_worker_due()
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM private.outbox o
                 WHERE o.aggregate IN ('payment', 'payout') AND o.dispatched_at IS NULL
                   AND o.attempts < 8
                   AND (o.not_before IS NULL OR o.not_before <= now())
                   AND (o.claimed_at IS NULL OR o.claimed_at < now() - interval '5 minutes'))
      OR EXISTS (SELECT 1 FROM public.payouts o
                 WHERE o.status IN ('submitted', 'pending') AND o.gateway IS DISTINCT FROM 'manual'
                   AND o.created_at > now() - interval '30 minutes')
      OR (extract(minute FROM now())::integer % 5 = 0 AND private.gateway_answer_awaited());
$$;
