# ADR-0057: A payout the gateway has not answered for 24 hours alarms until finance has checked it

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-19 |
| Deciders | Claude Code, from the end-to-end run of 2026-12-19. The 24 hours is operations configuration (`ops.stuck_payout_hours`), not a client decision, so there is no OPEN-DECISIONS entry |
| Supersedes | Nothing. Restates `public.get_money_alarm()` (from `20261219120000`, ADR-0056) whole, to add a second check beside the first |
| Related | ADR-0056 (the alarm this extends), ADR-0034 (Flutterwave), ADR-0042 (instant withdrawals), RB-04, RB-01, RB-14, `20261219130000_stuck_payout_alarm.sql`, test 129 |

## Context

The end-to-end run of 2026-12-19 found two staging payouts that had been `pending` at Flutterwave
since 2026-12-17, about 45 hours, with no webhook ever received for either. Nothing had noticed,
and nothing would have:

- The worker asks the gateway about every `submitted` or `pending` payout every five minutes, for
  ever (`gateway_reconcile_candidates`). A non-final answer leaves the payout where it is, and is
  not an error.
- `outbox_stuck`, which fails the main health check, sees only an instruction the gateway refused:
  the `payout.requested` event uses its eight attempts. Once the gateway accepts the transfer the
  event is done, so a transfer that never finishes is invisible to it.
- `payouts.last_reconciled_at` cannot be the clock. The worker stamps it in a `finally` block, after
  an error or a non-final answer as much as after a real one, so it says when we last asked and not
  that anything happened.

Meanwhile the money is reserved: `private.available_minor` subtracts every open payout, so the
provider has the amount neither in the app nor in their bank, with no end date and nobody told.
Every state that holds a customer's money has had a clock since ADR-0056; money on its way to a
provider had none.

## Decision

1. **What counts as stuck.** A payout in `requested`, `submitted` or `pending` whose clock is older
   than `ops.stuck_payout_hours` (remote config, global, 24 hours; 0 turns the check off; at most
   a year). The clock is the later of when the payout was made and when finance last checked it.
   - A healthy payout is final within minutes: an approved withdrawal leaves within a minute
     (ADR-0042) and a Flutterwave test transfer resolves in about one. RB-04 already calls a
     transfer pending past 30 minutes the slow path. A day is far past both, and short enough
     that a provider is not left a second day without their money.
   - Status changes inside the three do not restart it. `payouts` records no time for them, and
     `submitted` to `pending` is the gateway acknowledging, not finishing.
   - `last_reconciled_at` is not used, for the reason above.
   - `requested` is included: a payout whose instruction never left is the provider's money
     reserved just the same, whether the outbox is still retrying it or a person stopped it.

2. **The alarm.** `public.get_money_alarm()` gains `checks.stuck_payouts` (`status`, `stuck`,
   `by_status`, `oldest_hours`, `after_hours`) beside `checks.stalled_paid_jobs`, which is
   unchanged, and `health?scope=money` fails while either fails. It is the same endpoint, uptime
   check and alert as ADR-0056; the health function returns whatever the alarm says and needed
   no change. Counts only, never a payout id. The query is written on `payouts_open`, the existing
   partial index on the three statuses, so the probe never scans `payouts`, which gains a row for
   every job and every withdrawal.

3. **Finance's list.** `public.staff_stuck_payouts(p_limit)`, longest-stuck first, with the
   gateway, our reference and the gateway's transfer id: what the dashboard is searched by. For
   `super_admin` and `finance_officer`, in a step-up session. The RLS matrix gives finance the
   functions on `payouts` (`R + F`) and support a read only, and RB-04 makes payouts finance's.
   Scoped to the caller's countries through `private.admin_may_read_user` on the beneficiary,
   which is what the `payouts` read policy uses, so the list never shows a payout the table would
   hide from the same person. At most 200 rows.

4. **Checked.** Finance looks the transfer up on the gateway's dashboard and records it with
   `public.staff_check_stuck_payout(key, payout, note)`: a note of what the gateway said
   (required, up to 500 characters), a row in `private.stuck_payout_checks`, and an audit line
   `stuck_payout.checked` with the status and the check's id but not the note, because the audit
   log cannot be edited and a note may name somebody. The clock restarts, so a payout still
   unanswered a day later alarms again. Any of the three states can be checked, stuck yet or not,
   so a transfer known to be slow can be checked before it alarms. Nobody can check a payout of
   their own. The same idempotency key answers the same, and a payout that does not exist and one
   outside the caller's countries get the same `ERR_PAYOUT_NOT_FOUND`, so an id cannot be probed.

5. **No outcome by hand.** Neither the alarm nor a check changes a payout's status, posts to the
   ledger or tells anybody anything. There is deliberately no way to mark a payout succeeded or
   failed from the console. A transfer the gateway has accepted can still complete, and failing
   the payout releases the amount: the provider could withdraw it again and be paid twice. The
   outcome comes from the gateway, through its webhook or the worker's reconcile, into
   `gateway_record_payout_result`. RB-04's existing procedures for a refusal that will not clear
   and for a payout left `submitted` with no transfer are unchanged, and both start from the
   gateway's own record.

## Consequences

- Every payout that has not been answered now has a clock, as every held payment has had since
  ADR-0056.
- The money alarm is two checks behind one alert. The alert is renamed *money alarm* and its text
  names both; the body's `checks` says which one failed and so which runbook applies (RB-02 for a
  stalled job, RB-04 for a stuck payout).
- **It pages nobody until the steps ADR-0056 lists are done**: the backend deployed, the console's
  screens built, then Terraform applied by hand. The stuck-payouts screen joins that list.
- On staging, the two payouts from 2026-12-17 trip it the moment it deploys. RB-04 says to look
  them up on Flutterwave's dashboard first and never to fail them by hand.
- A dispatch stopped deliberately for more than a day trips it too, since the payouts waiting
  behind the stop are stuck by this definition. Finance checks each with the reason (RB-04).
- Finance can keep a payout off the list indefinitely by checking it every day. That is
  deliberate: only the gateway can finish a transfer, and each check carries a note and an audit
  line.
- `ERR_PAYOUT_NOT_FOUND` can now reach an app, the console, so its catalogue entry is `client`.
- RB-04's first-five-minutes queries named an `updated_at` column that neither `payouts` nor
  `withdrawals` has. Corrected in the same change.

## Not built

- **The console screen**: the list and its check button (Kimi; HANDOFF). Until it exists, RB-04
  gives the interim procedure.
- **Asking the gateway on demand** from the console. The worker already asks every five minutes; a
  button that asked again would add a way to hammer the gateway's API and nothing else.
- **Any automatic outcome** after a further delay, for the reason in decision 5.
