-- A payment that never went through gives its promo back (2026-12-08). `start_payment` writes the
-- redemption when it opens an attempt, and nothing released it when the attempt failed or its
-- window closed. The redemption kept counting against `per_user_limit`, which is 1 by default, so
-- a customer whose card was declined could not use the code on the retry, or ever again, and the
-- promo's budget stayed spent on a discount nobody received. Found reviewing the website checkout.
--
-- The release is a trigger on the payment, not a line in each function that fails one
-- (`expire_payments`, `fail_gateway_payment` and whatever comes next), for the reason T.2's refund
-- emit is a trigger: a step every caller has to remember is a step one of them forgets.
--
-- Only an attempt that never took money releases anything. A job payment that was held and later
-- refunded keeps its redemption: the discount was given on a real payment, and whether a cancelled
-- job hands its promo back is a policy the client has not set.

CREATE FUNCTION private.release_failed_payment_promo()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- A redemption is one row per promo and request, so it is never released while another job
  -- payment on the request is open or has taken money. `payments_one_live` makes that
  -- unreachable today; the check keeps it true if that index ever changes.
  IF EXISTS (SELECT 1 FROM public.payments p
             WHERE p.request_id = NEW.request_id AND p.kind = 'job' AND p.id <> NEW.id
               AND p.status IN ('pending', 'held', 'refunded', 'partially_refunded')) THEN
    RETURN NULL;
  END IF;
  WITH released AS (
    DELETE FROM public.promo_redemptions r
    WHERE r.request_id = NEW.request_id
    RETURNING r.promo_id, r.discount_minor
  )
  UPDATE public.promo_codes c
  SET spent_minor = greatest(c.spent_minor - s.discount_minor, 0)
  FROM (SELECT promo_id, sum(discount_minor) AS discount_minor
        FROM released GROUP BY promo_id) s
  WHERE c.id = s.promo_id;
  RETURN NULL;
END $$;

CREATE TRIGGER payments_release_promo
AFTER UPDATE OF status ON public.payments
FOR EACH ROW
WHEN (OLD.status = 'pending' AND NEW.status = 'failed' AND NEW.kind = 'job')
EXECUTE FUNCTION private.release_failed_payment_promo();

REVOKE ALL ON FUNCTION private.release_failed_payment_promo() FROM PUBLIC, anon, authenticated;

-- Redemptions already stranded by attempts that failed before this migration.
WITH stranded AS (
  DELETE FROM public.promo_redemptions r
  WHERE NOT EXISTS (SELECT 1 FROM public.payments p
                    WHERE p.request_id = r.request_id AND p.kind = 'job'
                      AND p.status IN ('pending', 'held', 'refunded', 'partially_refunded'))
  RETURNING r.promo_id, r.discount_minor
)
UPDATE public.promo_codes c
SET spent_minor = greatest(c.spent_minor - s.discount_minor, 0)
FROM (SELECT promo_id, sum(discount_minor) AS discount_minor
      FROM stranded GROUP BY promo_id) s
WHERE c.id = s.promo_id;
