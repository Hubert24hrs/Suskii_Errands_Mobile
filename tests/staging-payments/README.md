# Staging payments end to end

`e2e.mjs` drives the deployed backend through a whole job in Nigeria (NGN) and Rwanda (RWF):
payout account, request, offer, accept, `start_payment`, `payments-client` checkout, a signed
gateway webhook, held, PIN, completion, confirmation, earnings recognised, payout sent and
confirmed, then a second job cancelled and refunded in full, and the ledger balanced.

It needs the countries switched to `payment_mode: in_app` with `payment_providers` and
`payout_providers` set to `["console"]` (staging only; the console provider refuses to run in
production). `SUPABASE_URL`, `SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` come from
`supabase projects api-keys --project-ref <ref>` at run time and are never written down.
`SQL_RUNNER` is a script that runs one SQL string on the target (`supabase db query --remote`).

First run, 2026-12-05 on suskii-staging: 50 of 52 checks passed, and the two payout checks passed
on the reconcile pass a few minutes later (NG 4,500.00 NGN and RW 4,500 RWF, 90% of each price).
It found one real defect, fixed by migration `20261205130000_console_gateway`.
