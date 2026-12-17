-- A card charge that took more from the customer than the price we asked for.
--
-- Flutterwave reports two amounts on a verified charge: `amount`, the price the checkout was opened
-- for, and `charged_amount`, what the customer's card actually paid [V, developer.flutterwave.com
-- /docs/transaction-verification, read 2026-12-16]. They differ when the gateway's fee is passed to
-- the customer, which is a dashboard setting and not something this code controls. The capture
-- checks `amount`, so the job is funded correctly either way, but a customer charged more than the
-- price they agreed to is something finance must see: the owner's answer is that Suskii bears the
-- fee, and a difference means the dashboard says otherwise.
--
-- This records it as an exception for a person; it never blocks the capture and never refunds the
-- difference by itself, because which side was misconfigured is a human call.

ALTER TABLE public.payment_exceptions DROP CONSTRAINT payment_exceptions_kind_check;
ALTER TABLE public.payment_exceptions ADD CONSTRAINT payment_exceptions_kind_check
  CHECK (kind IN ('late_capture', 'amount_mismatch', 'currency_mismatch', 'unknown_reference',
                  'customer_overcharged'));

CREATE FUNCTION public.gateway_record_overcharge(
  p_gateway text, p_gateway_reference text, p_charged_minor bigint, p_currency char(3),
  p_charge_id text DEFAULT NULL)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
BEGIN
  IF p_gateway IS NULL OR p_gateway_reference IS NULL OR p_charged_minor IS NULL
     OR p_currency IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.gateway = p_gateway AND p.gateway_reference = p_gateway_reference;
  -- An unknown reference or another currency is already the capture's exception to record.
  IF NOT FOUND OR upper(p_currency) <> v_payment.currency
     OR p_charged_minor <= v_payment.amount_minor THEN
    RETURN false;
  END IF;
  PERFORM private.record_payment_exception(v_payment.id, p_gateway, p_gateway_reference,
    'customer_overcharged', p_charged_minor, v_payment.currency,
    jsonb_build_object('expected', v_payment.amount_minor,
                       'excess', p_charged_minor - v_payment.amount_minor,
                       'charge_id', p_charge_id));
  RETURN true;
END $$;

REVOKE ALL ON FUNCTION public.gateway_record_overcharge(text, text, bigint, char, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_record_overcharge(text, text, bigint, char, text)
  TO service_role;
