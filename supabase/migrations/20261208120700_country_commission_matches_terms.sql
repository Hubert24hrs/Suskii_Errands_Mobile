-- The country column still said 12.5% after the owner set the commission to 10% on 2026-12-05
-- (ADR-0034, migration 20261205120000, which changed remote_config only). Payments charge from
-- remote_config, but get_bootstrap hands the app countries.commission_rate_bps, so a provider
-- could be told 12.5% and paid on 10%. This applies the same recorded decision to the column;
-- countries_audit records the row change and the audit row below names the decision.
UPDATE public.countries SET commission_rate_bps = 1000 WHERE commission_rate_bps <> 1000;

SELECT private.audit_write('config.payment_terms', 'countries', 'commission_rate_bps', NULL,
  jsonb_build_object('commission_rate_bps', 1000, 'decided_by', 'owner', 'decided_on', '2026-12-05',
                     'adr', 'ADR-0034', 'applies', '20261205120000'),
  'owner_decision');
