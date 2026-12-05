# Audit 2026-12-05: payments, before and after Flutterwave

| | |
|---|---|
| Scope | Every money path a gateway touches: `start_payment` → checkout → capture → hold → recognition → payout → withdrawal → refund, plus the payout-account store, the webhook intake and the outbox worker. Read against `docs/plan/money-flows.md`, the RLS matrix and Flutterwave's v3 documentation |
| Trigger | The owner's brief to restore in-app payments through Flutterwave (ADR-0034) |
| Evidence | `supabase/migrations/20261205120000_flutterwave_payments.sql`, `supabase/tests/database/98_flutterwave_payments_test.sql` (57 assertions), Deno tests for the adapter, worker, webhook and client function |

## Defects found in the existing system, all fixed in the migration

| # | Severity | Finding | Fix |
|---|---|---|---|
| P.1 | High | **A provider could withdraw money already on its way to them.** `available_minor` subtracted withdrawals in flight but not settled-job payouts in flight, so between the sweep creating a payout and Flutterwave answering, the same balance could be withdrawn as well | Payouts with no withdrawal in `requested`/`submitted`/`pending` are subtracted. Test 43 |
| P.2 | High | **The settled-job sweep paid the whole balance on each job.** With two jobs settling in one run, the first payout took everything and the second paid it again | Each job pays `net_minor − actual_gateway_fee_minor`, capped by what is available, under a per-person advisory lock; a job whose money already left by withdrawal is settled without a payout. Tests 40–42 |
| P.3 | High | **Two withdrawals for one balance could both pass.** `request_withdrawal` checked the balance before inserting, with nothing serialising two concurrent calls | A `BEFORE INSERT` trigger takes the same per-person lock and re-checks |
| P.4 | High | **A webhook that failed on our side was lost.** The handler answered 500 to ask for a retry, but `ingest_webhook` treated the retry as a duplicate, and nothing ever marked a valid event processed | An unprocessed valid event is handed back on retry; the handler marks events processed. Tests 55–57 and `webhook_test.ts` |
| P.5 | High | **The payments worker was never scheduled.** The outbox had payment work and nothing invoked the worker | cron `payments-dispatch`, every minute there is work and every five minutes while something awaits the gateway |
| P.6 | Medium | **No app could add a payout account.** `add_payout_account` took ciphertext and a blind index a phone cannot produce | The number arrives over TLS and is sealed in the database (ADR-0018); old signature dropped (contract MAJOR note in HANDOFF) |
| P.7 | Medium | **The name enquiry would have opened the wrong row.** The worker passed a payout *account* id to the function that opens a *payout's* account | Separate `gateway_payout_account_target`; worker test asserts the right door |
| P.8 | Medium | **A capture that did not match raised**, so the webhook retried for ever over money that needed a person | `capture_payment` records a `payment_exceptions` row (late, short, wrong currency, unknown reference) and returns |
| P.9 | Low | Re-adding an archived account hit the `UNIQUE (user_id, account_blind_index)` constraint as a raw error; switching the default in one `UPDATE` could trip the one-default index | The archived row is reactivated and re-verified; defaults switch in two statements. Tests 24–27 |

## Controls the brief asked for, and where each lives

| Control | Where |
|---|---|
| No secret in code, apps, logs or responses | Secrets only via `supabase secrets set` (`FLW_SECRET_KEY`, `FLW_SECRET_HASH`); `.env.example` has placeholders; `.gitignore` covers `.env` and `.env.*`. The adapter returns `gateway_http_<status>` reason codes and never logs Flutterwave's `message`, which can carry a name or account number |
| Test mode only | `registry.ts` refuses a live key without `FLW_ALLOW_LIVE=true` and a test key in production without `FLW_ALLOW_TEST_IN_PRODUCTION=true`; tested |
| Every payment verified server-side | Webhook, return-from-checkout and the reconcile pass all call `verify_by_reference`; only the verified amount and currency reach the database, which compares them to the payment |
| Webhook signature | `verif-hash` compared in constant time with `FLW_SECRET_HASH`; no hash configured means every webhook is refused |
| Idempotency and replay | Raw event stored first; de-duplicated on `event:id:status`; capture returns `already_held`; `record_payout_result` returns early on a repeated status; ledger postings keyed by payment and payout id |
| Client input never trusted | `payments-client` takes a payment id and an action; amount, reference and status come from the database and Flutterwave. Checked against the caller's own payment (404 otherwise) |
| No card data | Hosted checkout only; no card number, CVV or encryption key touches our servers |
| HTTPS | Flutterwave base URL is `https://api.flutterwave.com`; a checkout link that is not `https://` is refused |
| Payout account numbers | Sealed per row, readable by no client role, opened only by `service_role` with an audit row per open |

## Open, not fixed here

- **IP allowlisting for live transfers** (RB-04): Edge Functions have no fixed IP. Needs a relay before live payouts.
- **Airtel's operator code in Rwanda** (`MPS`) is VERIFY-IN-RESEARCH until a test transfer confirms it.
- **Rwanda has no name enquiry**: a mistyped MoMo number pays a stranger. The app warns; nothing more can be done without an operator lookup Flutterwave does not document.
- **Overpayments** are recorded as `amount_mismatch` and refunded by a person, not automatically.
