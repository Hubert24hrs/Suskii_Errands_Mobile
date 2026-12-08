# ADR-0042: A withdrawal leaves the moment it is approved

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-08 |
| Deciders | Owner, for the client, in writing (2026-12-08) |
| Supersedes | The hourly `dispatch-withdrawals` sweep as the only way an approved withdrawal became a payout |
| Related | ADR-0034 (Flutterwave), ADR-0039 (fixed egress IP for transfers), migration `20261208120400_instant_withdrawals`, `103_instant_withdrawals_test`, RB-04 |

## Context

The owner, 2026-12-08: "once the service provider clicks withdraw to bank or others, it should go
to his/her bank or others immediately".

Before this, `request_withdrawal` approved a withdrawal below the country's single-approver
threshold on the spot, and nothing else happened until `dispatch-withdrawals` ran at minute 43 of
the hour. The transfer it then started was checked every five minutes. A provider waited up to an
hour and five minutes for money nobody had to decide about. Separately, `create_payout` paid the
provider's default account whatever account the withdrawal named.

## Decision

1. **An approved withdrawal becomes a payout at once.** Triggers on `withdrawals` (on insert as
   `approved`, and on the change to `approved`) call `private.dispatch_withdrawal`, so every path
   that approves one is covered, including any added later. The trigger then wakes
   `payments-worker`, which starts the transfer once the transaction commits.
2. **A failed dispatch never refuses the withdrawal.** The trigger catches the error and records
   it. The withdrawal stays `approved`, and the sweep, now every five minutes instead of hourly,
   retries it.
3. **The four-eyes thresholds are unchanged.** In Nigeria a withdrawal from ₦500,000 waits for
   one approver and from ₦2,000,000 for two (country pack
   `withdrawal_approval_thresholds_minor`, still an assumption). It
   leaves the moment the last one signs.
4. **A payout goes to the account the withdrawal names**, if that account is still the
   provider's and still verified, and to the default account only when the withdrawal names
   none.
5. **A young transfer is checked every minute.** For its first half hour a transfer is checked
   each minute; after that it goes back to every five minutes, so a slow bank is not polled all
   day.

## Consequences

- "Immediately" means as fast as the gateway moves money. The app shows the payout's own states,
  and a reversal is still possible hours later (ADR-0034's payout state machine).
- Flutterwave transfers still need the fixed outbound IP (ADR-0039). Until the owner picks an
  option, staging routes payouts to the console provider, which completes them at once, and
  nothing here changes that.
- The app's separate "Instant payout" button became redundant and was removed. Every withdrawal
  is now instant.
- The trigger runs inside the approving transaction. A slow `invoke_edge_worker` would slow the
  approval, so it is fire-and-forget (`pg_net`), and the per-minute schedule wakes the worker if
  the call is lost.
