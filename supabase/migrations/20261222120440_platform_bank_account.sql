-- D17 (ADR-0066): money a person sends to a provider from the company's own bank account or mobile
-- money, which never was in the gateway's balance. An asset account; below zero is what the company
-- has advanced and may take back out of the gateway.
-- Its own migration because a new enum value cannot be used in the transaction that adds it.
ALTER TYPE ledger.account_type ADD VALUE IF NOT EXISTS 'platform_bank';
