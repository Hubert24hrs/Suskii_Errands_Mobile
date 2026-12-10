-- A per-country administrator (owner brief 2026-12-10). Added on its own because a new enum
-- value cannot be used in the transaction that adds it.
ALTER TYPE public.admin_role ADD VALUE IF NOT EXISTS 'country_admin';
