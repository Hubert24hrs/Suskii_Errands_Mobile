# ADR-0055: A chargeback while the money is held ends the job, and the money sweeps hold a failing job for a person

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-18 |
| Deciders | Owner (decision 4 of 2026-12-18: a provider is not paid for a job charged back while its money is held unless Suskii wins the chargeback, which Suskii contests with the job record); Claude Code for the design |
| Supersedes | Nothing. Restates `private.record_chargeback` (from `20261208120500`), `public.gateway_record_chargeback` (from `20260921121700`), `private.recognise_due_earnings` (from `20260921121000`) and `private.auto_approve_float_receipts` (from `20261215130000`) |
| Related | ADR-0054 (the service charge and disputes; its migration must be applied first), audit T.3 (2026-09-22, the held branch of `record_chargeback`), money-flows 7 and 7a, job transition 34, RB-02, OD-74, OD-75, `20261218200000_chargebacks_and_sweep_backoff.sql`, `127_chargebacks_and_sweep_backoff_test.sql` |

## Context

Since audit T.3, `record_chargeback` asks the ledger whether a job's earnings were recognised and
posts accordingly: after recognition it is money-flows 7, and before it the hold goes back to the
gateway with the gateway's fee as a platform loss. The books were right. **The job was not.** The
function never touched the job's status, so:

- A job charged back while `en_route` or `in_progress` carried on as if it were funded, and
  nothing told the provider the money had gone.
- A job charged back while `confirmed` stayed `confirmed`. `recognise_due_earnings` offered it to
  `recognise_earnings` every hour, which looks for a `held` payment, found a `refunded` one and
  raised `ERR_PAYMENT_NOT_FOUND`: an outbox event and a worker warning every hour, for ever.

The hourly sweeps share a second problem: a job they could not settle was tried again every
hour, with an event and a warning each time, and nothing asked a person to look at it.

A chargeback that `record_chargeback` refuses (after a refund, a dispute decision or a
cancellation, or on goods money, where which repayment to unwind is a judgment) failed the webhook.
The gateway then retried it until somebody noticed in the logs.

The owner decided on 2026-12-18 that the provider is not paid for a job charged back while its
money is held, unless Suskii wins the chargeback, and that Suskii contests chargebacks with the
job record.

## Decision

1. **The job ends.** A chargeback booked while the money is held moves the job from any working
   state (`paid_held`, `assigned`, `en_route`, `arrived`, `in_progress`,
   `completed_by_provider`, `confirmed`, `disputed`) to `refunded` by the system, reason
   `charged_back` (job transition 34). An open dispute on it is closed as `resolved` with
   `resolution_key = 'charged_back'`, no refund and no finding, and the closing is audited. The
   provider, and a business's worker if somebody else is doing the job, get the cancellation notice
   (`notification.job.cancelled.*`, `params.reason = 'payment_reversed'`) with no amount in it. A
   job charged back after its earnings were recognised is left where it is: the work was done, and
   posting 7 already takes the money back from the provider. **A job that carries goods money is
   not ended either**: `record_chargeback` has always refused its chargeback, because which
   repayment to unwind is a judgment, so it goes to a person under decision 3. The job is not
   stopped, but nothing is paid out on it until finance decides (decision 4).
2. **Every chargeback the books take is a task for finance.** One `chargeback_contest` row in
   `payment_exceptions` per charged-back payment, held or settled, job or tip, under the gateway's
   own reference, so finance can contest it with the job record.
3. **A chargeback the books refuse is recorded for a person and the webhook is answered.**
   `gateway_record_chargeback` catches `ERR_CHARGEBACK_NEEDS_REVIEW` and `ERR_ILLEGAL_TRANSITION`
   from `record_chargeback`, which roll back whatever the attempt began, records a
   `chargeback_needs_review` row (opening a resolved one again if the same chargeback arrives
   again) and returns NULL. Every other error still fails the webhook, so the gateway retries.
   `record_chargeback` itself still raises, as test 104 requires.
4. **A job the sweeps cannot settle waits for a person.** When `recognise_earnings` or
   `release_item_float` fails in a way that will repeat, the sweep records
   `earnings_recognise_failed` or `float_release_failed` against the job (the request id is the
   row's reference) and skips that job while the row is open. Finance resolving the row lets the
   next sweep try once more; failing again opens the same row. Retried as before, because each
   clears on its own: goods money the float sweep has not released yet (`ERR_ITEM_FLOAT_PENDING`),
   and a lock, deadlock, serialisation failure or resource shortage (SQLSTATE classes 40 and 53,
   and 55P03). A goods-money job with a top-up the customer has not answered is not attempted at
   all until the top-up is paid, declined or expires. The earnings sweep also skips a job whose
   goods money is held this way, because its earnings cannot be recognised before that money is
   released. **Both sweeps also skip a job while a `chargeback_needs_review` row is open on any of
   its payments but a tip**: the bank has taken that money back, so neither the goods money nor
   the earnings are paid out until finance resolves the row, and resolving it lets the next run
   settle the job as usual.
5. **The same chargeback twice does nothing twice.** If a `chargeback` posting already exists for
   the payment, `record_chargeback` returns it and sends no second notice, flag, event or task.
6. **Jobs the old code left behind are moved once.** `private.repair_charged_back_jobs()` runs in
   the migration and moves every job charged back while held that is still in a working state to
   `refunded`, without notifications, since those jobs are old news to everyone involved. It is
   safe to run again.

## Consequences

- A provider is told to stop the moment the bank takes the money back, instead of finishing a job
  nobody will pay for.
- A goods-money job charged back while held keeps running until finance acts on its
  `chargeback_needs_review` row, so its provider is not told to stop. Ending it automatically
  would leave a `refunded` job with a payment still marked held, which is worse. Nothing is paid
  out on it meanwhile, with one exception: a customer who approves the receipt themselves still
  releases the goods money, because `approve_float_receipt` calls the release directly. RB-02
  tells finance to contact the provider before they spend their own money on the goods, and to
  check the receipt.
- The sweeps no longer fail the same job every hour: a job they cannot settle is held for a
  person and skipped.
- The cost is that a job which would have cleared on its own, by a cause not listed in decision 4,
  now waits until finance resolves its row. Each such row names its error code, and a failure that
  is not a lock and not goods money is worth a person's look anyway.
- Each new row records a `payment_exception` health check at `warn`, as the existing kinds do.
  Nothing pages: only `fail` does.
- The console lists the four new kinds as "Unrecognised kind" until their labels are added
  (HANDOFF, 2026-12-18).
- On deploy, the repair moves any job already in that state. On staging that may include jobs
  from earlier end-to-end runs.

## Not built

- **Paying the provider when Suskii wins a chargeback.** The gateway returning the money needs a
  posting of its own in money-flows and a way for a job out of `refunded`. Until then, finance
  resolves the contest task with a note, and the draft terms keep that clause marked as an
  assumption.
- **Stalled paid jobs** (the owner's decision 5, OD-75): support alerted after 48 hours with no
  progress. It needs a health alarm (Edge Function and Terraform, both deployed by hand) and a
  staff view, so it is a separate change.
