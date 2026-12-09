-- ADR-0040: the customer's service charge is a revenue stream of its own, beside the provider
-- commission in `platform_revenue`, so the books and the finance console can tell the two apart.
-- Its own migration because a new enum value cannot be used in the transaction that adds it, and
-- the next migration's functions post to it.
ALTER TYPE ledger.account_type ADD VALUE IF NOT EXISTS 'service_charge_revenue';
