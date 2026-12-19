# ADR-0060: A staff review is decided by somebody else, and a job under chargeback review is held from withdrawal

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-19 |
| Deciders | The owner, 2026-12-19, on both questions: "use your recommendation". Claude Code: the recommendations and how they are built |
| Supersedes | Nothing. Adds to ADR-0056 (who decides a staff review) and ADR-0055 (what waits while finance reviews a chargeback). Restates `resolve_dispute` and `pay_out_settled_jobs` (both from `20261219170000`), `private.available_minor` (from `20261205120000`) and `public.available_balance` (from `20260921121500`) whole |
| Related | OD-77, OD-78, audit 2026-12-19 rows B.1 and A.6 (`docs/audit/AUDIT-2026-12-19.md`), RB-02, `20261219190000_owner_decisions_review_and_chargeback_hold.sql`, `137_owner_decisions_2026_12_19_test` |

## Context

The 2026-12-19 audit left two questions for the owner.

- **OD-77 (audit B.1).** ADR-0056 lets support, a dispute officer or a super admin put a stalled paid
  job under review (`staff_open_dispute`). `resolve_dispute` refused only somebody who was on the
  job, so the person who opened a review about money could also decide it.
- **OD-78 (audit A.6).** ADR-0055 makes the payout runs wait while finance reviews a chargeback
  (`chargeback_needs_review`), but a provider's balance is pooled. Earnings recognised before the
  chargeback arrived could still leave by a withdrawal the provider asked for, and the payout run
  could still pay other jobs out of the money the review was about.

The owner answered both on 2026-12-19 with "use your recommendation". The recommendations were:

1. Whoever opens a review cannot decide it. Another dispute officer or a super admin decides it.
2. While finance reviews a chargeback on a job, that job's earnings are held back from withdrawal;
   the rest of the provider's balance stays withdrawable.

## Decision

1. **The opener of a review does not decide it (OD-77).**
   - `resolve_dispute` refuses the staff member recorded as `opened_by`:
     `ERR_PERMISSION_DENIED`, detail "you opened this review: another officer decides it".
   - It applies to super admins too, as the rule against deciding a job you were on already does.
   - Opening a review and withdrawing it are unchanged. Only the opener may withdraw, and they
     still can.
   - A dispute a customer or provider opened is unaffected. Neither can call `resolve_dispute`, and
     the participant rule refuses them first.
   - **This needs two people.** Production must have at least two people among `super_admin` and
     `dispute_officer` before launch, or a review one of them opens cannot be decided. RB-08 lists
     it with the go-live steps. Staging has two super admins.

2. **The job's earnings are held while its chargeback is reviewed (OD-78).**
   - **The amount.** `private.chargeback_reserve_minor(provider, currency)` holds, for each job the
     payout run would pay but for an open `chargeback_needs_review`, the share that run would pay:
     `net_minor - actual_gateway_fee_minor`. The run's own test decides which jobs qualify: the
     job is `settlement_pending`, has no live payout, and has a review open.
   - **Nothing is held twice.** The held amount is reduced by whatever has already been taken back
     from the provider against the job: debits to their `provider_earnings` under `chargeback`,
     `adjustment`, `refund` or `cancellation` carrying the job's request id. RB-02 tells finance to
     take the earnings back with an adjustment against the job when the chargeback is lost and to
     leave the review open, and that money is then out of the balance once, not twice.
   - **Only debits count.** A split dispute decision (`refund`) and a cancellation fee
     (`cancellation`) credit the provider's share under the same kinds. Netting that credit
     against finance's take-back would cancel it and hold the share twice. A dispute split and
     then charged back before the hourly payout run is exactly that case. So a credit against the
     job never raises the hold. If finance gives back what it took, it resolves the review at the
     same time.
   - **Not held:** a tip or goods money credited on the same job. They are not the job's earnings.
   - **Where it applies.** `private.available_minor` subtracts the hold for `provider_earnings`.
     That one function is the gate for `request_withdrawal`, the balance guard on `withdrawals` and
     the payout run, so all three see the same number.
   - **It can go below zero.** A provider who withdrew before the chargeback arrived stands below
     zero by the held share, and every gate refuses. `available_balance`, which the app shows,
     never reports less than zero.
   - **The payout run.** When a job cannot be paid only because the hold on another job takes what
     is left, the run leaves it `settlement_pending` instead of marking it settled as paid by a
     withdrawal. The money has not left. The job is paid or marked on the run after finance
     decides. Totals do not depend on this; the label does.
   - **The hold ends** when finance resolves the review, or as finance takes the earnings back.

## Consequences

- One person can no longer both raise and settle a case about money on their own. With a single
  officer, a staff review waits for a second person; that is the point, and RB-08 says so.
- A provider with a chargeback under review sees a lower balance until finance decides. The app
  shows the available balance only; why it is lower is a support answer for now (HANDOFF).
- A finance adjustment made **without** the job's request id does not reduce the hold. RB-02 says to
  post it against the job.
- Out of scope, unchanged: goods money a customer releases by approving the receipt themselves
  while a review is open (audit A.7, ADR-0055 Consequences).
