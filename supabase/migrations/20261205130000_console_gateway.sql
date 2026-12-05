-- The console provider (`_shared/payments/provider.ts`) is the stand-in gateway for development
-- and staging: it signs its own webhooks and refuses to run when SUSKII_ENV is production. Every
-- table that names a gateway allowed only the three real ones, so the first time the console
-- provider met a real database (the staging end-to-end run, 2026-12-05) its checkout, its webhook
-- and its payouts all failed on a CHECK. Unit tests use fake databases and never saw it.
--
-- Allowing the name in production costs nothing: the provider refuses to act there, so no row can
-- carry it, and a country routed to it fails loudly at checkout.

ALTER TABLE public.payments DROP CONSTRAINT payments_gateway_check;
ALTER TABLE public.payments ADD CONSTRAINT payments_gateway_check
  CHECK (gateway IS NULL OR gateway IN ('flutterwave', 'paystack', 'stripe', 'console'));

ALTER TABLE public.payouts DROP CONSTRAINT payouts_gateway_check;
ALTER TABLE public.payouts ADD CONSTRAINT payouts_gateway_check
  CHECK (gateway IS NULL OR gateway IN ('flutterwave', 'paystack', 'stripe', 'console'));

-- Partitioned: the parent's constraint is every partition's.
ALTER TABLE public.webhook_events DROP CONSTRAINT webhook_events_gateway_check;
ALTER TABLE public.webhook_events ADD CONSTRAINT webhook_events_gateway_check
  CHECK (gateway IN ('flutterwave', 'paystack', 'stripe', 'console'));
