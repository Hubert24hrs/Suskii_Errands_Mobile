# RB-04 — A payout or withdrawal failed, reversed, or is stuck

| | |
|---|---|
| Owner | Claude Code / Finance |
| Severity | SEV2. SEV1 if payouts are failing across a country — that is people's income |
| Last rehearsed | **Not yet.** Rehearse on staging, including a reversal, before the first live country |
| Related | ADR-0007 (envelope encryption); ADR-0011; ADR-0057 (stuck payouts); money-flows 1d, 7, 8, 9; OD-10 (who pays transfer fees), OD-18 (withholding); RB-02, RB-03 |

## Why payouts have their own state machine

A charge either works or does not. **A transfer can succeed and then reverse hours later**, so
`public.payouts` carries its own states rather than borrowing the job's:

`requested → submitted → pending → succeeded`, with `failed` and `reversed`.

`reversed` is the one that matters. It arrives after `succeeded`, after the provider has been told
they were paid, and sometimes after they have spent it.

Withdrawals are separate and human-gated:
`requested → awaiting_approval → approved → processing → paid`, with `rejected` and `failed`.
The country pack sets one- and two-approver thresholds and they run through the existing four-eyes
`approvals` table. Since ADR-0042 (2026-12-08) an approved withdrawal becomes its payout at
once, by a trigger on `withdrawals`, and `payments-worker` is woken to start the transfer;
`dispatch-withdrawals` (every five minutes) only retries one whose dispatch failed.

## Symptoms

- `kpi_payout_failures` non-zero, or climbing.
- Providers reporting money promised and not arriving.
- A gateway reversal webhook.
- Withdrawals sitting in `awaiting_approval` past the SLA because nobody approved them.
- The money alarm (`health?scope=money`) with `checks.stuck_payouts` failing: a payout has waited
  24 hours on the gateway. See *Payout stuck at the gateway* below.

## Impact

A provider's week. Treat a payout failure as more urgent than its transaction size suggests: the
person on the other end may have planned around it.

## Immediate actions (first 5 minutes)

1. Open the incident (RB-01). Bring Finance in — approvals are theirs.
2. Separate the three cases, because the fixes differ:
   ```sql
   SELECT status, count(*), min(created_at) AS oldest FROM public.payouts
   WHERE created_at > now() - interval '24 hours'
      OR status IN ('requested', 'submitted', 'pending')
   GROUP BY 1;
   SELECT status, count(*) FROM public.withdrawals
   WHERE coalesce(paid_at, decided_at, created_at) > now() - interval '24 hours' GROUP BY 1;
   ```
   Neither table has an `updated_at` column.
3. If failures are **systemic** (one country, one rail, many providers), stop dispatching before you
   make it worse — a retry storm against a broken rail spends fees and proves nothing.

**Stop conditions.**

- **Never pay a provider out-of-band** and reconcile later. It reliably produces a double payment.
- **Never mark a payout `succeeded` by hand.** That posts settlement. The only door is
  `public.gateway_record_payout_result`, granted to `service_role`.
- **Never decrypt or read a payout account's ciphertext.** It is granted to nobody, deliberately
  (ADR-0007). Name enquiry and verification are the supported operations; if you find yourself
  wanting the raw account number, the thing you actually want is a gateway-side lookup.
- **Never approve your own withdrawal**, and never approve to clear a queue. Four eyes means two
  people who both looked.

## Diagnosis

| Check | Where | Healthy looks like |
|---|---|---|
| Which rail | `payouts.rail` grouped with status | Failures concentrated on one rail points at the rail, not at us |
| Name mismatch | `payout_accounts` verification state | Verified and name-matched before any transfer |
| Shared account flag | `payout_accounts`, blind index collisions | **Flagged, not refused.** Two people may genuinely share one, and refusing strands somebody with no way to be paid |
| Balance actually available | `private.available_minor(user)` | Subtracts referral commissions that are posted but still `holding` |
| Approval trail | `approvals` for the withdrawal | Two distinct approvers above threshold |
| Gateway view | Vendor dashboard for the same reference | Matches our status |
| Dispatch failures | `private.outbox` events `withdrawal.dispatch_failed` (payload `reason_key`) | None. One means a withdrawal stayed `approved` and waits for the five-minute retry; a repeating `reason_key` is the cause to fix |
| Withdrawal stuck in `approved` | `withdrawals` where `status = 'approved'` and `coalesce(decided_at, created_at)` is more than ten minutes ago | None. Under ADR-0042 an approved withdrawal leaves within a minute of its approval |

## Resolution

**A. A single transfer failed.**

1. Read the gateway's reason. Most are the account, not the platform: wrong number, closed account,
   name mismatch, limit.
2. If it is the account, the provider must fix it. `add_payout_account` takes the new one; the old
   one stays for the record. Do not edit the existing row.
3. Re-drive the payout. `private.record_payout_result` takes the answer back; the instruction is
   emitted by `private.create_payout`.

**B. A payout reversed after succeeding.**

1. This is `record_chargeback`'s neighbour and it posts. Confirm what the ledger already did:
   settlement may or may not have been recognised, and the correct reversal depends on which
   (audit T.3 is the same class of bug on the charge side).
2. Tell the provider **before** their balance changes under them. A balance that silently drops is
   how you lose somebody who did nothing wrong.
3. If the reversal is disputed, it is a dispute — `open_dispute`, not a manual adjustment.

**C. Withdrawals stuck in `awaiting_approval`.**

Usually not a fault: it means nobody approved them. Check the threshold is what the country pack
intends, check the approvers exist and have the role, and check they have `aal2` — every admin verb
requires MFA at the database level, so an approver without it will find the button does nothing.

**D. Systemic failure on one rail.**

Stop dispatch, tell providers the delay and the expected resolution, and re-drive in a controlled
batch once the rail is confirmed healthy. Watch the first ten individually.

## Backout

Re-driving a payout is safe: the instruction carries an idempotency key and the gateway
de-duplicates. If dispatch was paused, resume only after a successful controlled batch.

## Communication

- **The affected provider, first and plainly.** "Your payout failed because the account name did not
  match; here is how to fix it" beats silence by a wide margin.
- **Finance:** every reversal, every manual intervention.
- **All providers in a country**, if systemic: say it is a transfer problem on our side, give a time,
  and hold to it.
- **Tax:** per-country withholding is OD-18 and unanswered. If a correction crosses a tax boundary,
  ask counsel before posting it.

## After the incident

- Timeline within 24 h.
- Any reversal that reached a provider's balance gets a written explanation to that provider.
- If approvals were the bottleneck, the fix is staffing or thresholds, not removing the second pair
  of eyes.


## Flutterwave (ADR-0034, 2026-12-05)

- **Who pays the fee.** The transfer fee is charged on top of the amount sent and posted to
  `gateway_fees`; the provider receives the whole payout. OD-10's provider-borne fee is superseded.
- **Where account numbers live.** Sealed with the `payout_account` data key (ADR-0018, RB-16). The
  worker opens one through `gateway_payout_target` / `gateway_payout_account_target`, which write a
  `payout_account.opened` row to `audit.log` every time. Nobody else opens one; if you think you need
  to, you want the transfer lookup instead.
- **Finding a transfer.** `payouts.gateway_reference` is our reference (in test mode with
  Flutterwave's `_PMCKDU_1` suffix, which makes a test transfer resolve in about a minute);
  `payouts.gateway_transfer_id` is Flutterwave's id, which `GET /v3/transfers/:id` takes. The worker
  asks about every `submitted`/`pending` payout every five minutes (`gateway_reconcile_candidates`),
  so a lost `transfer.completed` webhook delays an answer by minutes, not forever.
- **Rwanda.** MTN MoMo is `account_bank = MTN`, Airtel Money is `MPS` (country config
  `server.mobile_money_operators`), and `account_number` is `2507xxxxxxxx`. **VERIFY-IN-RESEARCH:**
  the documentation lists `MPS` for Rwanda without naming the network. The first test-mode transfer
  to an Airtel number settles it; if it is wrong, change the country config, not code. Rwanda has no
  name enquiry, so accounts are `name_check = not_available` and the app asks the provider to check
  the number; a wrong number is the likeliest cause of a Rwandan payout failure.
- **IP allowlist: needed in test mode too.** Flutterwave refuses Transfer API calls from addresses
  that are not on the merchant's whitelist, and on 2026-12-07 it did so **in test mode** (the
  earlier line here, "test mode works without one", was wrong). Supabase Edge Functions have no
  fixed outbound IP, so no Flutterwave transfer can run from any environment until the relay in
  ADR-0039 is applied (accepted 2026-12-09; built, applied per environment with the owner's yes).
  Until then **no country pack may list
  `flutterwave` in `payout_providers`**: a withdrawal would be approved and then refused on every
  attempt. **Switching an environment on**: run `services-flw-relay` (workflow_dispatch) for the
  environment (for `prod` its publish job runs in the GitHub environment `production`, from `main`
  only, so approve it there) and set the printed digest as `FLW_RELAY_IMAGE` on `infra-<env>`; run `infra-deploy`
  plan, then apply; add a 40+ character value to the `flw-relay-secret` secret in Secret Manager and
  set the same value as `FLW_RELAY_SECRET`, and the output `flw_relay_url` as `FLW_RELAY_URL`, on the
  Supabase project's functions; whitelist the output `flw_relay_egress_ip` on the Flutterwave
  dashboard; then set `payout_providers` to `["flutterwave"]`. **Updating the relay later is
  different**: the Cloud Run module ignores image changes (the deploy pipeline owns revisions), so
  a new `FLW_RELAY_IMAGE` plus `infra-deploy` changes nothing on a relay that exists. Run
  `services-flw-relay` for the environment, then
  `gcloud run services update flw-relay --project <project> --region europe-west2 --image <digest>`, and still set
  `FLW_RELAY_IMAGE` to the same digest so a recreated relay starts on it. Done on staging
  2026-12-17 (revision `flw-relay-00002`). A payout stuck with
  `gateway_ip_not_allowed` retries by itself only until `claim_outbox` gives up after 8 attempts;
  after that, reset the event once the whitelist is right: `UPDATE private.outbox SET attempts = 0,
  last_error = NULL WHERE event_type = 'payout.requested' AND dispatched_at IS NULL AND id = <id>`.
  **Staging, 2026-12-09**: the relay is live (`https://flw-relay-l4ia2adgca-nw.a.run.app`, outbound IP
  `35.246.102.218`, secrets set); the Flutterwave whitelist is the owner's.
  The dashboard's whitelist page said "Not approved to use this feature" (2026-12-09), so the
  whitelist has to be enabled by Flutterwave support first. Requested 2026-12-10 through the support chat in the Flutterwave mobile app (merchant 100868121, test mode, `35.246.102.218`); the app itself has no whitelist setting, and support replies by email. Production: `docs/HANDOVER.md` §8.
  **Production, 2026-12-21**: the relay is live in `suskii-prod` (Cloud Run `flw-relay`,
  europe-west2). Its URL is the `flw_relay_url` output of the prod apply and production's
  `FLW_RELAY_URL` secret; it is kept out of this public repository. Outbound IP
  **`35.234.128.192`**, whitelisted on Flutterwave's **live** dashboard (Settings, Whitelisted IP
  addresses). `flw-relay-secret` got its first version before the service was created, which
  avoided staging's 2026-12-09 failure: Cloud Run will not start a revision whose secret version
  does not exist. No production country lists a payout provider yet (HANDOVER §8 item 9).
  **`/healthz` cannot be checked from outside.** Cloud Run reserves paths ending in `z` on
  `run.app` addresses, so `GET /healthz` returns Google's own HTML 404 page and never reaches the
  relay. To check a relay from outside, call any other path without the secret and expect 401
  `relay_unauthorised`: that proves it is up and refusing strangers. Renaming the path is a code
  change and a new image (a `services-flw-relay` publish and a `gcloud run services update`, both
  approved by the owner), so it waits for the next change to the relay.
  **Staging, 2026-12-11: moved to Faberon Group Technologies (merchant 100879343, test mode).** The
  whitelist page works on that account and `35.246.102.218` is whitelisted; staging Nigeria's
  `payout_providers` is `["flutterwave"]`. Re-driving outbox 5630 (Chidi, ₦11,700) no longer gets
  `gateway_ip_not_allowed`; Flutterwave answers **`gateway_not_enabled`**, meaning transfers are
  not switched on for the merchant. Requested by email to hi@flutterwavego.com (ref FLW-643187).
  The dashboard's "Two-Factor Authentication Indemnity Clause" is unrelated (it waives 2FA for
  dashboard transfers) and should not be accepted for this. Once Flutterwave confirms, reset 5630
  and the older `requested` payouts as above.
  **2026-12-14: first Flutterwave payout succeeded.** Flutterwave's support answer was that transfers
  are a merchant setting: Settings → Business preferences → Security → **Transfer preferences** was
  on "Disable all transfers". Set to **"Enable Transfers via API only"** (test mode; confirmed with
  a code sent to the business email/phone). The payout then failed as **"Account resolve failed"**
  (dashboard → Payments → Transfers → the transfer): Chidi's account was a made-up GTBank number.
  In test mode Flutterwave only resolves its own test accounts; Access Bank `044` / `0690000031`
  resolved and was name-checked `matched` [S: observed on staging, not from the docs, which 404].
  Failing the old payout (procedure above) let the settled-job sweep make a new one to the new
  default account, and it went `pending` → **`succeeded`** in about two minutes.
  - **A refused transfer burns its reference.** Flutterwave keeps the failed transfer, so re-driving
    the same payout answers `gateway_duplicate_reference` for ever. Fail the payout and let a new
    one be created; do not keep resetting `attempts`.
  - **Since 2026-12-15 a duplicate reference no longer retries.** The worker records the payout
    `submitted` under the reference Flutterwave already holds and closes the event (log line
    `payments.worker.transfer_duplicate_reference`), and the webhook recognises a transfer by our
    reference `suskii-payout-<payout id>` (with the test-mode `_PMCKDU_n` suffix) even when the
    payout never recorded one, so that transfer's `transfer.completed` settles or fails it. A
    payout left `submitted` with no `gateway_transfer_id` and no webhook means Flutterwave never
    sent one: check the transfer on the dashboard, then record the outcome with
    `private.record_payout_result`.
  - In test mode an unrecognised refusal now keeps Flutterwave's text, digits masked, in
    `private.outbox.last_error` (#189); live mode still keeps only the key.
  **2026-12-15, staging: the backlog cleared.** Four `payout.requested` events had used their 8
  attempts on 9–11 Dec (`gateway_ip_not_allowed` ×3, `gateway_not_enabled` ×1), which is what
  made `/health` return 503 and failed the post-deploy smoke test of #190. Three of those payouts
  pointed at Chidi's old, unresolvable GTBank account, so they were **failed, not re-driven**:
  `private.record_payout_result(<payout>, 'failed', 'flutterwave', NULL, 0, <reason>)` then
  `private.fail_outbox(<event>, <note>, false)`. Failing a withdrawal's payout fails the withdrawal
  and releases its amount; `private.pay_out_settled_jobs()` then made new job payouts to the
  current default account, and all three went `pending` → `succeeded` within a minute. A
  withdrawal sent afterwards to the archived-in-practice GTBank account answered
  `gateway_duplicate_reference` from its second attempt on and had to be failed the same way: a
  payout to a bad account can stall instead of failing cleanly (audit 2026-12-14, A.1 remainder).
  A fresh ₦1,000 withdrawal to the default account succeeded. The end-to-end order that night
  (phone customer, card in Flutterwave test mode, ₦5,775 held, ₦4,950 paid out) settled.
- **Why a transfer was refused.** The adapter never logs Flutterwave's message, because it can carry
  account details. It reduces it to a key, which lands in `private.outbox.last_error` and, when a
  payout is failed, in `payouts.failure_reason_key`: `gateway_ip_not_allowed` (the whitelist above),
  `gateway_insufficient_balance` (top up the Flutterwave balance in that currency),
  `gateway_account_invalid` (the provider's account number or bank is wrong),
  `gateway_amount_limit`, `gateway_duplicate_reference`, `gateway_not_enabled` (transfers are not
  switched on for the account), and `gateway_http_<status>` for anything else. Every refusal is
  retried, up to eight attempts, and then counts in `outbox_stuck`, which fails the health check.
  That is deliberate: the money stays reserved and a person decides.
- **Returning the money when a payout cannot go** (a refusal that will not clear by itself, such as
  the whitelist or a wrong account). Find the event and the payout, then stop the retries and fail
  the payout; failing posts nothing, so the amount is available to the provider again and they are
  told:
  ```sql
  select id, attempts, last_error, aggregate_id as payout_id
  from private.outbox where event_type = 'payout.requested' and dispatched_at is null;
  select private.fail_outbox(<outbox id>, '<reason key>', false);   -- false: no more retries
  select private.record_payout_result('<payout id>', 'failed', 'flutterwave', null, 0, '<reason key>');
  ```
  The withdrawal fails with the payout. If the cause was the provider's account, ask them to fix it
  in the app and withdraw again; if it was ours (whitelist, balance), fix that first.
  A payout with **no `withdrawal_id`** came from the settled-job sweep (`payout-settled-jobs`, at
  minute 29), and the job is still owed: the next sweep creates a new payout for it. So fix the
  cause, or change the country's `payout_providers`, before failing it, or set
  `auto_payout_settled_jobs` to `false` meanwhile; otherwise the new payout fails the same way.
- **Pausing payouts** without stopping withdrawals: `remote_config.auto_payout_settled_jobs` = `false`
  stops the settled-job sweep; settled jobs wait and pay out when it is turned back on.

## Staging check (2026-12-06)

A provider's withdrawal ran the whole path on staging with the console provider (RB-02, "Staging
end to end"): `request_withdrawal` of ₦4,050 from `provider_earnings` → `approved` (under
`withdrawal_single_approver_minor`) → `dispatch-withdrawals` (cron at minute 43) created the payout
→ the payments worker's transfer → payout `succeeded`, withdrawal `paid`. No reversal was
rehearsed, so *Last rehearsed* stays "not yet"; Flutterwave's Transfer API in test mode is next,
once the test secret key is set.

## Staging check (2026-12-07): Flutterwave test mode

With the test secret key set, a provider's withdrawal of ₦4,500 was approved and dispatched, and
Flutterwave refused `POST /v3/transfers` on every attempt: `gateway_ip_not_allowed`. The procedure
above returned the money (payout and withdrawal `failed`, nothing posted, ₦4,500 available again),
and staging Nigeria's `payout_providers` went back to `["console"]` until the relay exists. The
settled-job sweep had meanwhile made a second payout for the same job, still routed to Flutterwave,
which was refused eight times and held the health check at `outbox_stuck` until it was failed by
the same procedure; the sweep's next payout then went through `console`. The
refusal used to be invisible, because the adapter discarded Flutterwave's message; it now becomes
one of the keys above. Still not rehearsed: a transfer that Flutterwave accepts, a
`transfer.completed` webhook, and a reversal.

## Instant withdrawals (ADR-0042, 2026-12-08)

What changed for whoever is on call:

- **Approval is dispatch.** No queue waits for minute 43. A withdrawal that sits in `approved`
  for more than a few minutes has a failed dispatch: look for `withdrawal.dispatch_failed` in
  `private.outbox` for its id and read `reason_key`. The five-minute sweep retries it on its own,
  so fix the cause, not the withdrawal.
- **The account the provider picked is the one paid.** Before this, `create_payout` paid the
  default account whatever the withdrawal named. A complaint that money "went to the wrong
  account" from before 2026-12-08 is that bug. After it, check `withdrawals.payout_account_id`
  against `payouts.payout_account_id`.
- **Young transfers are checked every minute** for half an hour, then every five. A transfer
  pending for longer than 30 minutes is on the slow path, not stuck.
- `103_instant_withdrawals_test` (24 assertions) covers the trigger on both paths, the retry and
  the chosen account. Staging carries the migration. *Last rehearsed* is unchanged: a transfer
  that Flutterwave accepts still waits on ADR-0039.

### Archived payout account (2026-12-08, `20261208120500`)

ADR-0042 retries a failed dispatch every five minutes and never refuses. One case is now an exception:
if the account a withdrawal names has been **archived**, the withdrawal fails with
`rejection_reason_key = 'withdrawal_account_invalid'`, the provider is notified
(`notification.withdrawal.rejected.*`), `withdrawal.failed` is emitted and the amount is available again.
Retrying could never succeed, and the balance was reserved for ever. A live account that is merely still
being name-checked is retried as before. Fix: the provider adds or picks a verified account and withdraws
again. Note: if a finance officer's `approve_withdrawal` triggers this, its answer still says `approved`;
reload the row.

## Payout stuck at the gateway (2026-12-19, ADR-0057)

The money alarm (`health?scope=money`, the alert *suskii-prod: money alarm*) with
`checks.stuck_payouts` failing means at least one payout is still `requested`, `submitted` or
`pending` 24 hours (`ops.stuck_payout_hours`) after it was made, or after finance last checked it.
A healthy payout is final within minutes, so this is not the slow path above. Until it is answered,
the provider has the amount neither in the app (it stays reserved for the payout) nor in their
bank. The alert is a count and names no payout, and it stays open until every stuck payout has
been checked or answered. `checks.stalled_paid_jobs` in the same body is RB-02's.

Nothing else catches this. The worker asks the gateway about every `submitted` or `pending` payout
every five minutes, for ever, and a non-final answer is not an error. `outbox_stuck` sees only an
instruction the gateway refused. `payouts.last_reconciled_at` moves on every attempt to ask, an
error included, so it says when we last asked and not that anything happened.

**What the worker's logs say** (since 2026-12-19). Each time the five-minute reconcile asks about a
payout and nothing changes, the `payments-worker` function logs why, with the payout's id. Find the
lines in the Supabase dashboard (Edge Functions, `payments-worker`, Logs), searching for the id.

| Event | Level | Means | Do |
|---|---|---|---|
| `payments.worker.reconcile_not_final` | info | The gateway answered and the transfer isn't final. `gateway_status` is the gateway's own word for it (Flutterwave: `NEW`, `PENDING`). | Still processing: step 3 below. |
| `payments.worker.reconcile_lookup_failed` | warn | The lookup itself failed. `reason` is a code: `gateway_http_404` (no such transfer), `gateway_ip_not_allowed`, `gateway_unreachable`, `gateway_timeout`, … | Ours or the relay's to fix, not the gateway's. |
| `payments.worker.reconcile_no_transfer_id` | warn | The transfer's id never came back, so there is nothing to look up. | Start from the gateway's record, by our reference. |
| `payments.worker.reconcile_no_provider` | warn | This environment has no provider for the payout's gateway. | Configuration: the function's secrets or the country's routes. |

A payment's failed lookup is logged under its own name, `payments.worker.reconcile_payment_unanswered`,
at info: Flutterwave may answer a checkout nobody has paid with an error (not documented), so the line
alone is not a fault. A checkout the gateway reports as unpaid is not logged.

**The list.** Console → Payments, "Payouts the gateway has not answered" (`staff_stuck_payouts`),
longest-stuck first, inside your countries, with the gateway, our reference and the gateway's
transfer id. Finance officers and super admins, in a step-up session. For each payout:

1. Look the transfer up on the gateway's dashboard: on Flutterwave, Transfers, by the transfer id,
   or by our reference (`suskii-payout-<payout id>`) when there is no transfer id.
2. Record a check (`staff_check_stuck_payout`) with a note of what the dashboard showed and what
   you did about it (required, up to 500 characters). The payout leaves the list and comes back in
   24 hours if the gateway still has not answered. A payout known to be slow can be checked before
   it alarms. Nobody can check their own.
3. Then, by what the dashboard showed:
   - **Still processing.** Ask the gateway's support about the transfer, with its id. Nothing on
     our side can finish it.
   - **Final there, still open here.** The worker's five-minute reconcile should have brought the
     answer back: read the worker's logs for the payout and fix what stops it. That is a defect,
     not a row to edit.
   - **No transfer there at all.** *Flutterwave* above covers it: a refusal that will not clear by
     itself, or a payout left `submitted` with no transfer. Both start from the gateway's own
     record.

**Never fail a stuck payout by hand because the alarm fired.** A transfer the gateway has accepted
can still complete, and failing the payout releases the amount: the provider can withdraw it again
and be paid twice. Nothing in the console marks a payout succeeded or failed, deliberately, and a
check changes nothing but the clock: no status, no ledger posting, no notification.

**Until the console with the screen is deployed** (built on branch `fix/app-findings-2026-12-19`),
read the list as the database owner in the SQL editor:

```sql
select s.*, p.gateway, p.gateway_reference, p.gateway_transfer_id
from private.stuck_payouts(private.stuck_payout_hours()) s
join public.payouts p on p.id = s.payout_id;
```

A check needs a staff session, so the SQL editor cannot record one. Until the screen is deployed, a
payout you have looked up and are waiting on can be kept off the alarm only by raising
`ops.stuck_payout_hours` (0 turns the check off): write down why in the incident log, because an
open alert cannot page again. Stopping dispatch for longer than a day (*D. Systemic failure on one
rail*) trips it too, since the payouts waiting behind the stop are stuck by this definition: check
each one with the reason.

**Switching it on** (RB-14). It shares the uptime check and the alert with stalled paid jobs, so
the order is RB-02's: deploy; wait until the console with both screens is deployed; then apply the
infrastructure. **On staging, two payouts will trip it the moment this deploys**: `4233e454…`
(₦2,250, Flutterwave transfer 2265063) and `8cf4cd39…` (₦1,800, transfer 2265073), both `pending`
since 2026-12-17 with no webhook ever received. Look both up on Flutterwave's dashboard (test mode)
first, and **never fail them by hand**. Working them through this section is a fair first
rehearsal of it.
