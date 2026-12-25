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
- Withdrawals sitting in `awaiting_approval` because nobody approved them. The console's dashboard
  counts them, and after 24 hours the queue alarm fails (`health?scope=queues`, check `withdrawals`;
  RB-01, *Cost and security alarms*). See C under *Resolution*.
- The money alarm (`health?scope=money`) with `checks.held_payouts` failing: Flutterwave refused a
  payout for a reason of ours, and it waits for staff. See *Payout held for staff* below.
- The same alarm with `checks.payouts_paid_after_end` failing: Flutterwave paid a payout that had already
  ended here, so a provider may be paid twice. See *A payout paid after it had ended* below. Today.
- The same alarm with `checks.payouts_waiting_for_balance` failing: a payout has waited 24 hours for
  money to arrive in the Flutterwave balance. See *The balance is too low* below.
- The same alarm with `checks.stuck_payouts` failing: a payout has waited 24 hours on the gateway. See
  *Payout stuck at the gateway* below.
- The same alarm with `checks.payouts_by_hand` failing: a payout that a person has to send, or an account
  that a person has to check first, has waited 12 hours, or a payout is three days old and the provider's
  balance does not cover it. See *Paying providers by hand* below.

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

- **Never send a provider money that the console does not list under *Pay providers by hand*,** and
  reconcile later. It reliably produces a double payment, because a payout that Flutterwave sends can
  still go through.
- **Never mark a payout that Flutterwave sends `succeeded` by hand.** That posts settlement. The only
  door is `public.gateway_record_payout_result`, granted to `service_role`, and since 2026-12-22 the
  database refuses to record such a payout as paid by hand.
- **Never decrypt or read a payout account's ciphertext.** It is granted to nobody, deliberately
  (ADR-0007). A person sees an account number in one place only: the console, for a payout they have
  taken or an account they are checking (*Paying providers by hand*), and each time is in the audit
  log. Wanting it for anything else, the thing you actually want is a gateway-side lookup.
- **Never approve your own withdrawal**, and never approve to clear a queue. Four eyes means two
  people who both looked.

## Diagnosis

| Check | Where | Healthy looks like |
|---|---|---|
| Which rail | `payout_accounts.rail`, joined on `payouts.payout_account_id`, grouped with status | Failures concentrated on one rail points at the rail, not at us |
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
   A job's automatic payout goes only to a verified account in a country that uses the payout's
   currency (2026-12-22, `20261222120300`), the default one first. With none, no payout is made: the
   job stays `settlement_pending`, and each hourly run writes `payout.deferred` to `private.outbox`
   with `ERR_PAYOUT_ACCOUNT_NOT_FOUND`, or `ERR_PAYOUT_ACCOUNT_ON_HOLD` while a new account waits
   out its hold. A run takes the jobs that can be paid first, so these never keep anybody else's
   money back. An account is added for the country the provider is in. One who moved country with
   a job unpaid, and has no account where they did it, moves back in the app, adds one, and can
   move again.
3. There is nothing to send again: a payout that failed is over, and a new one is made for the job or
   the withdrawal. A **withdrawal** ends with its payout, and the provider asks again. A **job** is
   still owed. If its payout failed because of the account (`gateway_account_invalid`,
   `transfer_refused` or `transfer_failed`), it waits until the account changes (2026-12-22,
   `20261222120430`): the provider makes another verified account the default, or removes this one and
   adds it again so that it is checked again, and the next hourly run pays. Or they withdraw the
   amount from the wallet, where it is available all the time. They are told of the account once.
   After any other failure the next hourly run makes a new payout by itself. Somebody who is banned
   can do none of this: RB-01, *Their money, after a ban*.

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

Above the second threshold two different people must approve, so with one officer it waits for a
second finance officer or a super admin. The one who has signed cannot sign again but can refuse it
(2026-12-22, `20261222120300`), which gives the amount back to the provider's balance.

**D. Systemic failure on one rail.**

Stop dispatch, tell providers the delay and the expected resolution, and let the hourly run pay again
once the rail is confirmed healthy. Watch the first ten individually.

## Backout

Sending the same payout again pays nobody twice, because the reference is the same, but it does not
help either: a refused transfer keeps its reference, so Flutterwave only answers that it has seen it.
A payout that is held or finished cannot be sent again at all (2026-12-22). What helps is a new
payout, and that is made only once the old one is over. If dispatch was paused, resume only after a
successful controlled batch.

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
  `payout_account.opened` row to `audit.log` every time. Staff open one only through the console, to
  pay or check it by hand, with the same row. For anything else you want the transfer lookup instead.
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
  2026-12-17 (revision `flw-relay-00002`). A payout refused with `gateway_ip_not_allowed` is held
  (*Payout held for staff* below): release it once the whitelist is right.
  **Staging, 2026-12-09**: the relay is live (`https://flw-relay-l4ia2adgca-nw.a.run.app`, outbound IP
  `35.246.102.218`, secrets set); the Flutterwave whitelist is the owner's.
  The dashboard's whitelist page said "Not approved to use this feature" (2026-12-09), so the
  whitelist has to be enabled by Flutterwave support first. Requested 2026-12-10 through the support chat in the Flutterwave mobile app (test mode, `35.246.102.218`); the app itself has no whitelist setting, and support replies by email. Production: `docs/HANDOVER.md` §8.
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
  **Staging, 2026-12-11: moved to Faberon Group Technologies (its own merchant account, test mode).** The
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
  switched on for the account), `gateway_no_wallet` (no balance in that currency yet), and
  `gateway_http_<status>` for anything else. Two are not refusals: `waiting_for_balance` (never sent,
  *The balance is too low* below) and `account_opened` (the worker has the account number and has not
  said how it went; after five minutes it is tried again, under the same reference). A wrong account fails
  the payout at once, but only when Flutterwave refuses the transfer with those words. An error on its
  side (HTTP 5xx or 408) is tried again under the same reference, whatever it says, because the transfer
  may have been made. The platform's own four (`gateway_insufficient_balance`, `gateway_not_enabled`,
  `gateway_ip_not_allowed`, `gateway_http_401`) hold it for staff at once (*Payout held for staff*
  below). Everything else is retried, up to eight attempts, and then counts in `outbox_stuck`, which
  fails the health check. That is deliberate: the money stays reserved and a person decides.
- **Returning the money when a payout cannot go** (a refusal that will not clear by itself and has
  used its eight tries). A held payout is not one of these: release it instead. Nor is one with
  `last_error` `waiting_for_balance`: the worker may be sending it at this moment, so use the statement
  under *The balance is too low* below. Never set `attempts` back on a payout. Look the payout up on
  Flutterwave first, as for a held one. Then find the event and the payout, stop the retries and fail
  the payout; failing posts nothing, so the amount is available to the provider again and they are
  told:
  ```sql
  select id, attempts, last_error, aggregate_id as payout_id
  from private.outbox where event_type = 'payout.requested' and dispatched_at is null;
  select private.fail_outbox(<outbox id>, '<reason key>', false);   -- false: no more retries
  select private.record_payout_result('<payout id>', 'failed', 'flutterwave', null, 0, '<reason key>');
  ```
  The withdrawal fails with the payout. If the cause was the provider's account, ask them to fix it
  in the app and withdraw again; if it was ours, fix that first. With one of the platform's own four
  reasons the second statement holds the payout instead of failing it.
  **The reason key decides what the provider sees** (2026-12-22): use the one in `last_error`, not
  one of your own. A failed job payout is listed in their wallet as failed, unless its reason is the
  platform's own (`gateway_insufficient_balance`, `gateway_not_enabled`, `gateway_ip_not_allowed`,
  `gateway_http_401` or `gateway_relay_*`), which is not theirs to fix, or `charged_back`: the wallet
  lists the chargeback itself.
  A payout with **no `withdrawal_id`** came from the settled-job sweep (`payout-settled-jobs`, at
  minute 29), and the job is still owed: the next sweep creates a new payout for it, unless the
  reason key is one about the account (A.3 above). So fix the cause, or change the country's
  `payout_providers`, before failing it, or set `auto_payout_settled_jobs` to `false` meanwhile;
  otherwise the new payout fails the same way.
- **Pausing payouts** without stopping withdrawals: `remote_config.auto_payout_settled_jobs` = `false`
  stops the settled-job sweep; settled jobs wait and pay out when it is turned back on.
- **What the provider sees** (2026-12-22, `20261222120230`). The wallet lists a failed job payout
  once for each job, account and reason, dated from the first try, so an hourly retry adds nothing.
  A refused withdrawal carries the reason the officer chose in the console. The provider reads that
  the name does not match, or that the account is not valid, so choose those only when they are
  true. *Suspected fraud* and *Other* both read as a general refusal. The reason itself still reaches
  their phone, so *Suspected fraud* is not a secret.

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

## Paying providers by hand (2026-12-22, ADR-0066)

Flutterwave does not send transfers for us yet. Until it does, a person sends each payout from the
company's bank account (Nigeria) or mobile money (Rwanda) and writes down in the console how it ended.
This part needs no knowledge of the systems.

**Who.** Finance officers and super admins, for the people of their own countries. The console asks for a
fresh code before it shows a number or records an answer. Nobody pays themselves: somebody else has to.

**Every working day, morning and afternoon:** console, Payments, *Pay providers by hand*. The payout
waiting longest is at the top. For each one:

1. Press **I'm paying this now**. It is yours from then on, and the others see your name on it. The
   account number is shown for a short time.
2. In the bank app or mobile money, type the number and the exact amount. **Compare the name the app
   shows with the name in the console before you confirm.** In the description write the words the
   console gives you (`SUSKII` and twelve characters): they tie the line on the statement to its payout.
3. One payout is one transfer. Never put two together, never round, and never take the charge off the
   amount: the charge is ours.
4. Say what happened. **The console moves no money.** Its buttons only write down what you did in the bank
   or mobile money app: on 24 December 2026 the first payout of all was recorded as sent before anybody
   had sent it. The page now says so, and *I have sent it* waits for a tick that the amount has left the
   account (#281).

   | Button | When | What follows |
   |---|---|---|
   | **I have sent it** | The money has left the account. Give the number the bank gave this transfer (*Session ID* or *Transaction No.*; for mobile money the transaction ID) and the charge | The provider reads that they have been paid |
   | **I did not send it** | Nothing left the account. Say why | It is back on the list for anybody |
   | **Wrong account, or another name** | The bank refused the account, or shows somebody else's name, and nothing was sent | The provider is asked for another account, and is paid only after they have changed it |

5. If the bank sends the money back later: *Show finished ones*, **It came back**. The amount is in the
   provider's balance in the app again and they can withdraw it. It does not return to the list by itself.

**Not sure whether you sent it** (the app closed, the phone died)? Look for the description on the bank
statement first. If it is there, record it with its reference. Send it only if it is not there. The
payout stays yours until you answer, and nobody else can take it. If the person who took it is away, a
super admin asks them and answers for them.

**Never:**

- pay anybody who is not on this list, or a payout you have not taken. A payout under *Payouts the
  gateway has not answered*, or a `payout_held` problem, is still Flutterwave's;
- send again because the provider says that nothing has arrived. Ask the bank, with the reference. If the
  money came back, record that;
- write an account number in a note.

**On hold.** Some payouts cannot be taken, and the console says why:

| The console says | Means | It ends when |
|---|---|---|
| The customer's bank is taking this payment back | A chargeback on the job is under review | Finance settles the chargeback (RB-02) |
| Money this provider was paid before has to come back first | Their balance no longer covers the payout | They earn it again, or the payout is ended (below) |
| This money is for you | It is your own | Somebody else pays it |

If a chargeback arrives after you took the payout and you have already sent the money, record it as sent.
It is written down all the same, and finance gets a `chargeback_needs_review` problem that says so.

A payout can also leave the list by itself, before anybody took it. Either the customer's bank has taken
the payment for that job back, so nothing is owed for it any more. Or the provider removed that account: the
money is still theirs, and it comes back to the list with the account they have next. If one of the two
happens after you took the payout, the console does not show you its number again. Say how it ended all the
same: *I have sent it* if you had sent it. With *I did not send it* the payout ends, and what is still owed
comes back to the list by itself.

**Accounts whose name nobody has checked** (Nigeria). Flutterwave normally checks the name on a bank
account within a minute. Where it does not, the account appears here after ten minutes, and money owed to
that person appears in the list above only once the account is checked. Until then the dashboard and the
alarm count the finished jobs that wait for it as well. Type the number into the bank app as if you were
sending money, read the name, and stop there. The same words in another order are the same person. Another
family name is not: say so, and the provider is asked for another account.

**The list of banks.** Where Flutterwave does not say which banks it can pay into, a provider in Nigeria
picks from the copy we keep (`_shared/payments/nigerian_banks.ts`, 2026-12-23), and `payments-client` logs
`payments.client.banks_not_listed` with the reason. A bank that is newer than the copy is missing from it
until Flutterwave answers again; the provider can add another account meanwhile. Rwanda's mobile money
operators do not come from Flutterwave and are always there.

**The alarm.** `health?scope=money`, `checks.payouts_by_hand`, says how many wait, how many somebody has
taken, how many finished jobs wait for an account to be checked (`account_unchecked`), and how much in each
currency. It warns from the first one and fails when the oldest has waited 12 hours, a payout somebody took
and has not answered for included. One that is on hold is counted and does not make it fail, with one
exception: a payout that is three days old and that the provider's balance does not cover. Somebody has to
end it (*A payout that stays on hold for good*, below). The hours are `payouts.by_hand_alarm_hours` in
`remote_config`; 0 turns it off.

### For the database owner

**The switch.** `payouts.by_hand` in `remote_config`, for one country or, without a country, for all of
them; the country's own row wins. It decides for the payouts made after it. Those that exist keep the way
they were made with, in both directions.

```sql
insert into public.remote_config (key, country_code, value, client_visible)
values ('payouts.by_hand', 'NG', 'true', false)
on conflict (key, country_code) do update set value = excluded.value;
```

**A payout Flutterwave refused** cannot be turned into one paid by hand. Prove on Flutterwave's dashboard
that nothing was sent, then release it (*Payout held for staff* below). With the switch on, the payout
that replaces it is paid by hand.

**A payout that stays on hold for good.** When the books take a chargeback, the payout of that job ends by
itself (2026-12-22). Three cases are left: finance settled a chargeback with an adjustment that took the
earnings back, then end the payout of that job; a withdrawal is more than the balance now holds; or the
provider was paid before and does not earn it back. Until it is ended, it keeps the provider's other
payouts on hold, however little is missing. Write to the provider first, because the app does not explain
it. Then end it. Where the balance is too low for several, end the newest first, and stop as soon as the
others are off hold. Nothing is posted, and the next hourly run pays whatever their balance still holds, or
closes the job.

```sql
select private.record_payout_result('<payout id>', 'failed', 'manual', null, 0, 'charged_back');
```

**The company's money.** What customers paid stays in the Flutterwave balance, and what the company sends
comes out of its own bank. The books keep that apart as `platform_bank`: below zero is what the company has
advanced, which the console shows as *The company has advanced*. When Flutterwave lets the company take
money out, and it has arrived in the bank, write it down once, in minor units (kobo; whole francs):

```sql
select ledger.post('adjustment', 'NGN', 'bank-from-flutterwave:<date>', jsonb_build_array(
  jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_bank', 'amount_minor', <amount>),
  jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available', 'amount_minor', -<amount>)));
```

**When Flutterwave can send again.** First check every account that is still on the list of accounts:
afterwards nobody is asked about them again, and their owners cannot be paid. Then set the switch to
`false`. New payouts go to Flutterwave at the next hourly run, and those on the list are still paid by
hand. Watch the first ten (Resolution D), and look at the list once more the next day: it should be empty.

**What is written where.** The payout's `gateway` is `manual` and its `gateway_reference` is the bank's
reference, which no other payout can carry. Who took it, when, how it ended and the notes are in
`private.manual_payout_steps`; what staff saw on an account is in `private.payout_account_checks`. The
person paid can see neither.

## Payout held for staff (2026-12-22)

The money alarm (`health?scope=money`) with `checks.held_payouts` failing means Flutterwave refused at
least one payout for a reason that is the platform's to fix. The alarm fails at once, on the first one.

| Reason (`by_reason`, and the reason of the problem in the console) | What to fix |
|---|---|
| `gateway_insufficient_balance` | The Flutterwave balance in that currency is too low (*The balance is too low* below) |
| `gateway_not_enabled` | Settings, Business preferences, Security, Transfer preferences must be "Enable Transfers via API only", and the account approved for transfers |
| `gateway_ip_not_allowed` | The relay's address is missing from the whitelist (*Flutterwave* above) |
| `gateway_http_401` | The secret key is wrong or was changed |

**What has already happened.** The payout is held where it is and nothing sends it again: a refused
transfer keeps its reference at Flutterwave, so another try would say nothing new. Its amount stays set
aside, the hourly run makes no second payout for the job, and the provider has been told once that the
payout is delayed. The console lists it under the payment problems as `payout_held`, with the payout's
id. The same happens when Flutterwave takes a transfer and fails it later because our balance was short.

**What to do**, a finance officer or a super admin:

1. Fix the cause in the table. Releasing first only gets the next payout refused the same way.
2. Look the payout up on Flutterwave's dashboard, under Transfers, by its reference
   `suskii-payout-<payout id>`. Expect nothing, or a transfer that failed. **If one is still processing
   or went through, stop**: do not release the payout. Its result arrives by itself and ends the hold.
3. **Never press Retry on the dashboard.** That sends money for a payout we are about to replace.
4. Release the payout with a note of what the dashboard showed and what was fixed (3 to 500
   characters). In the console: *Finance*, the payment problem *Payout on hold*, **Release payout**. It
   asks for a fresh code, takes your own countries only, and never a payout of your own. If the console
   does not open, the database owner runs this in the SQL editor:
   ```sql
   select private.release_held_payout('<payout id>', null, '<what you found and fixed>');
   ```
5. Nothing else. The old payout is over, and the next one is a new payout with a reference of its own.
   A job is paid at the next hourly run (minute 29). A withdrawal goes out again at once; if the
   provider's balance no longer covers it, it ends as failed instead and they are told.

If the cause cannot be fixed soon and a provider needs the amount back in the wallet, add a fourth
argument, `false`: a withdrawal then ends as failed instead of going out again. For a job it changes
nothing.

**The list**, for the database owner:

```sql
select h.payout_id, h.reason_key, h.held_at, p.status, p.amount_minor, p.currency,
       p.gateway_transfer_id, p.request_id, p.withdrawal_id
from private.payout_holds h join public.payouts p on p.id = h.payout_id
where h.ended_at is null order by h.held_at;
```

Closing the `payout_held` problem in the console without releasing the payout changes nothing: the
payout stays held and the alarm keeps failing. An earlier try that got no clear answer is written on the
problem ("What happened"), and then step 2 matters most.

## A payout paid after it had ended (2026-12-22)

The money alarm with `checks.payouts_paid_after_end` failing, and a problem `payout_paid_after_end` in the
console with the payout, the amount and Flutterwave's reference: Flutterwave says that it paid a payout
that had already ended here. An earlier try had got through and its answer was lost. Usually another payout
has been made for the same money since.

**What has already happened.** Nothing is booked. The amount is kept out of what can be paid: the provider
cannot withdraw it, no run pays it again, and a second payout that is paid by hand goes on hold.

**What to do**, finance and the database owner together, the same day:

1. Look the payout up on Flutterwave's dashboard, under Transfers, by `suskii-payout-<payout id>`. If it
   was not paid there, close the problem with a note of what you saw. The amount is free again, and that is
   all.
2. Look for a second payout of the same money: the same job, the same withdrawal, or a new withdrawal the
   provider asked for meanwhile.
   ```sql
   select s.id, s.status, s.gateway, s.amount_minor, s.currency, s.created_at, s.request_id, s.withdrawal_id
   from public.payouts f join public.payouts s on s.beneficiary_id = f.beneficiary_id
   where f.id = '<payout id>' and s.created_at > f.created_at and s.status <> 'failed'
   order by s.created_at;
   ```
   A withdrawal that still waits for approval has no payout, so look for one of those as well:
   ```sql
   select w.id, w.amount_minor, w.currency, w.created_at
   from public.payouts f join public.withdrawals w on w.user_id = f.beneficiary_id
   where f.id = '<payout id>' and w.created_at > f.created_at and w.status = 'awaiting_approval'
   order by w.created_at;
   ```
3. Stop the second one if it has not gone:
   - A withdrawal that waits for approval: reject it in the console, with *Other* as the reason, **before
     step 4**. The provider can ask again for what is left. Once the first payout is written down, the
     console lets it be approved even if the balance does not cover it.
   - `manual` and `requested`: nobody has taken it. End it. The reason is one of the platform's own, so the
     wallet does not ask the provider for another account.
     ```sql
     select private.record_payout_result('<second payout id>', 'failed', 'manual', null, 0,
                                         'gateway_insufficient_balance');
     ```
   - `manual` and `submitted`: ask the person who took it. If they have not sent it, they answer *I did not
     send it*, and it is ended as above.
   - Not `manual`, and `requested`: take it away from the worker (*Taking one away from the worker*, below).
     On *true*, end it with
     `select private.release_held_payout('<second payout id>', null, '<note>', false);`.
   - Anything else has gone.
4. Write the first one down as paid:
   ```sql
   begin;
   update public.payouts set status = 'submitted', failure_reason_key = null, settled_at = null
   where id = '<payout id>' and status = 'failed';
   select private.record_payout_result(p.id, 'succeeded', 'flutterwave', e.detail ->> 'gateway_reference',
                                       (e.detail ->> 'fee_minor')::bigint)
   from public.payouts p join public.payment_exceptions e
     on e.reference = 'payout:' || p.id and e.kind = 'payout_paid_after_end'
   where p.id = '<payout id>';
   commit;
   ```
   It must answer `succeeded`. The job or the withdrawal is closed as paid, and the provider is told so.
5. If both have gone, the provider's balance is now below zero by one payout, and that comes out of what
   they earn next. Tell them before they notice.
6. Close the problem in the console and write what you did. The alarm clears. **Never close it before
   step 4**: that frees the amount, and it is paid once more.

## The balance is too low (2026-12-22)

What customers pay reaches the balance that transfers are taken from on the **next business day**.
Weekends and public holidays do not count, and an international card takes five business days. A job's
payout is due 24 hours after the customer confirms, so after a weekend the money is often not there yet.

**What happens by itself.** Before it sends, the worker asks Flutterwave for the available balance. If
that does not cover the payout and the dearest transfer fee, the payout waits, unsent, and is looked at
again every 15 minutes until the money is there. A large payout does not hold up smaller ones. The amount
stays set aside and nothing makes a second payout. When Flutterwave does not say what the balance is, the
payout is sent, and if there was too little after all it is held for staff (above).

**The alarm.** `health?scope=money`, `checks.payouts_waiting_for_balance`: how many wait (`waiting`), how
much in each currency (`sum_minor`, in kobo and whole francs) and how long the oldest has waited. It warns
from the first one. After 24 hours it fails, and the provider is told that the payout is delayed. The hours
are `payout_balance_wait_alarm_hours` in `remote_config`; 0 means at once. Refunds that wait for the
balance use the same number (RB-02). If the balance is high enough and a payout still waits, the worker
meets an error before it sends: look for `payments.worker.unhandled` in its log.

**What to do.**

1. Compare the sum with the available balance on the dashboard, under Balances. The collected balance
   beside it cannot be used for transfers yet. On a weekend or a holiday the rest usually arrives on the
   next business day, and nothing has to be done.
2. If it cannot wait, top the balance up:
   - **Naira**: a bank transfer to the account under Balances, *Fund balance*. Flutterwave has to approve
     that first: on 2026-12-22 it answered "Not approved to use this feature".
   - **Rwandan francs**: only a transfer between the currency balances on the dashboard. For that moment
     Transfers has to be set to "via API and Dashboard" (Settings, Business preferences, Security). **Set it
     back to "via API only" straight afterwards.**
3. Or pay by hand meanwhile: turn the switch on (*Paying providers by hand* above), then take the payouts
   that wait away from the worker as below.

Keep about three days of payouts in each balance, so that nobody waits over a weekend.

**The live account, 2026-12-22**: payments are settled to the balance that transfers use, one for each
currency, and transfers are allowed via the API only.

**Who waits**, for the database owner:

```sql
select w.payout_id, w.currency, w.amount_minor, w.waiting_since, p.request_id, p.withdrawal_id
from private.waiting_payouts() w join public.payouts p on p.id = w.payout_id
order by w.waiting_since;
```

**Taking one away from the worker**, to pay it by hand or to give the amount back:

```sql
select private.hold_waiting_payout('<payout id>');
```

*True*: it is held for staff now. It was never sent, so there is nothing to look up on Flutterwave.
Release it like any other held payout; the one that replaces it is paid by hand if the switch is on, and
waits for the balance again if it is not. *False*: it does not wait any more, or the worker has it at this
moment. Look at the list again a minute later. For everything that waits:

```sql
select w.payout_id, private.hold_waiting_payout(w.payout_id) from private.waiting_payouts() w;
```

**Never** end one that waits with `fail_outbox` and `record_payout_result`, and never set `attempts` back
or clear `not_before` on its instruction. The worker may be sending it, and the provider would be paid
twice.

**It ended without being sent.** A payout that waited is looked at once more before it goes, also when a
worker that had it was cut off. If the account was removed or is no longer checked, a chargeback on the
job is under review, or the provider's balance no longer covers it, it ends as failed with
`gateway_insufficient_balance`, and the next hourly run (or the withdrawal) decides afresh.
`private.payout_holds.note` says which it was. A payout whose account the provider removes while it waits
ends at once.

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
instruction that used up its tries, and a payout held for staff has its own check (above) and is not
counted here. `payouts.last_reconciled_at` moves on every attempt to ask, an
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
and be paid twice. Nothing in the console marks a payout that Flutterwave sends succeeded or failed,
deliberately (one paid by hand is never in this list), and a check changes nothing but the clock: no
status, no ledger posting, no notification.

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
