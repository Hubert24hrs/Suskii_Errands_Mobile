# ADR-0056: A paid job with no progress for 48 hours alarms until support has checked it or opened a review

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-19 |
| Deciders | Owner (decision 5 of 2026-12-18: a paid job that makes no progress alerts support after 48 hours, and support has its money refunded or released); Claude Code for the design |
| Supersedes | Nothing. Restates `public.withdraw_dispute` (from `20260921121400`) so that a review support opened is withdrawn by support and recorded as such |
| Related | OD-75, ADR-0055 (a chargeback under review is left out), ADR-0054 (the finding of fault a dispute officer records), job transition 35 and the `stalled_paid_job` timer in `contracts/v1/state-machines/job.json`, RB-02, RB-01, RB-14, `20261219120000_stalled_paid_jobs.sql`, test 128 |

## Context

Once a job is paid, only the provider moves it forward: `assigned`, `en_route`, `arrived`,
`in_progress`, `completed_by_provider`. If the provider never does, nothing else will.
Transition 26, which was to release a provider who never sets off, has no function behind it.
The customer can cancel or open a dispute, and one who does neither (gave up, lost the phone,
is waiting politely) leaves the money held with no end date.

Every other state that holds money already has a clock. `completed_by_provider` confirms itself
after `job_auto_confirm_hours` (24). `confirmed` is settled by the hourly earnings sweep after the
dispute window. `disputed` has its SLA and `escalate_overdue_disputes`. The five working states
had none.

## Decision

1. **What counts as stalled.** A job in `paid_held`, `assigned`, `en_route`, `arrived` or
   `in_progress` whose clock is older than `ops.stalled_job_hours` (remote config, global,
   48 hours; 0 turns the check off). The clock is the latest of:
   - its last **status change**. A line of history that changes no status does not count: the
     customer looking at their PIN, a proof added, a failed PIN attempt, a business swapping the
     worker. A worried customer opening the PIN screen every few hours while waiting for a
     provider who never comes is exactly the job this is for;
   - its booked time, for a scheduled errand paid days ahead;
   - the last time support checked it (decision 4).

   The job's payment must actually be `held`, which is also what a dispute officer needs to decide
   a review: a job left over from the retired cash mode has nothing held and is not counted. A
   job whose chargeback a person is reviewing (`chargeback_needs_review`, ADR-0055) is left out
   too: the bank has that money back already, and refunding it through a review would pay the
   customer twice.

2. **The alarm.** `public.get_money_alarm()` answers `health?scope=money`, with an uptime check and
   alert policy of its own, as the cost and security alarms have (`alarms.tf`). It fails while
   any job is stalled. It is level-triggered: it stays red until every stalled job has had a
   decision, so a stalled job is always somebody's. It gives counts only (how many, by status,
   how long the oldest has waited), never a job id. Its query reads a partial index on the five
   statuses (`requests_money_held_working`) and never scans `requests`, because it is probed
   from three regions every 15 minutes, and a probe that scanned was the 2026-11-30 outage.

3. **Support's list.** `public.staff_stalled_jobs(p_limit)` lists them, longest-stalled first. It
   is for `super_admin`, `support_agent` and `dispute_officer`, in a step-up session, scoped to
   the caller's countries through `private.admin_may_read_request`, with at most 200 rows.

4. **The job is moving after all.** Support calls both sides. If the job is in fact going ahead
   (rebooked for Monday, waiting for a part), `public.staff_check_stalled_job(key, request, note)`
   records that, with a note of what was checked, and the clock restarts. Any of the five states
   can be checked, stalled yet or not, so a job known to be long can be checked before it
   alarms. Nobody can check a job they are on. Each check is a row in
   `private.stalled_job_checks` and a line in the audit log.

5. **It is not.** `public.staff_open_dispute(key, request, note)` puts a stalled job under review:
   - only a stalled job, because every other state has a clock of its own and either side can
     open a dispute themselves;
   - not by anybody on the job, and never twice (`ERR_DISPUTE_ALREADY_OPEN`);
   - the same dispute `open_dispute` creates, with reason `stalled_job`, support as the opener
     and support's note as the description. The job moves to `disputed` (transition 35, actor
     `admin`), frozen where it stopped;
   - both sides are told (the same notification keys, with `reason_key: stalled_job` and
     `by_staff: true`), the event is emitted and the action is audited.

   A dispute officer then decides it through `resolve_dispute`, like any dispute: the money back
   to the customer (transition 29) or released to the provider (transition 28), with the finding
   of fault from ADR-0054. Neither the alarm nor support moves money; the owner's rule is that a
   person decides.

6. **A review opened in error.** While it is still `open` (no officer has taken it), the support
   agent who opened it can withdraw it with `withdraw_dispute`, and the job goes back to where it
   stopped. That needs a step-up staff session, is recorded in the job's history as `admin`
   rather than as the provider (which is what the old function would have written for anybody
   who was not the customer), and is audited. A withdrawal is a status change, so it restarts the
   clock, as a check does.

## Consequences

- Every state that holds a customer's money now has a clock.
- **The alarm pages nobody until two manual steps are done**: the `health` function deployed
  with this scope, then Terraform applied (`infra-deploy` runs by hand). In that order: applied
  first, the check would get a 400 from the old function and alert at once (RB-14). And apply
  Terraform only once the console's stalled-jobs screen exists: until then support cannot record
  a check or open a review, so the alert would stay open and a new stall could not page.
- On staging, the jobs left over from end-to-end runs will trip it as soon as it is live. Working
  through them is a reasonable first rehearsal of RB-02's new section.
- Support can keep a job off the list indefinitely by checking it every 48 hours. That is
  deliberate, since some jobs are long, and each check carries a note and an audit row.
- The alarm is one signal for all stalled jobs. The detail is in the console's list, not in the
  alert, which names no job.
- `withdraw_dispute` can now raise `ERR_PERMISSION_DENIED`, only for staff without a step-up
  session. The customer's and the provider's paths are unchanged.
- The app's text for `notification.dispute.opened` should say that Suskii support opened the
  review when `by_staff` is true, not the other party (HANDOFF, for Kimi).

## Not built

- **The console screen**: the list and its two buttons (Kimi; HANDOFF). Until it exists, RB-02
  gives the interim procedure.
- **Moving money automatically** after a further delay. The owner's decision is that support
  decides.
