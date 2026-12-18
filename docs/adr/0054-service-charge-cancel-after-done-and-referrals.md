# ADR-0054: The service charge comes back only when the customer is not the cause; no cancelling a job marked done; no cash referral rewards at launch

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-18 |
| Deciders | Owner, in writing (answers to the open terms-of-service questions, 2026-12-18); Claude Code for how each is built |
| Supersedes | **ADR-0040 decision 5** ("the charge follows the price on the way back") and the owner's 2026-12-15 answer to OD-67 ("never refund the service charge"). Every other decision in ADR-0040 stands |
| Related | ADR-0040 (the 5% service charge), ADR-0048 (wave-1 countries open on Rwanda's terms), ADR-0051 (in-app payment only), OD-67, OD-01 … OD-03 (referrals), `docs/plan/money-flows.md`, `126_owner_decisions_1218_test.sql` |

## Context

ADR-0040 added a 5% service charge the customer pays on top of the agreed price, and set as a
default, open as OD-67, that the charge follows the price on the way back: a refund of half the
price returned half the charge, and a cancellation kept only the charge on the cancellation fee.
On 2026-12-15 the owner answered OD-67 with "never refund the service charge", which was recorded
but never built, and a later audit fix found one case it could not cover (a card charged after its
payment attempt had closed, when no service could be given).

On 2026-12-18 the owner settled the question together with two others that the draft terms of
service left open:

- the service charge is **kept when the customer cancels** and **returned in full when the provider
  cancels, or when a dispute finds the provider or Suskii at fault**;
- once the provider has marked a job done, the customer **cannot cancel**; a problem then goes
  through a dispute;
- **no cash referral rewards at launch**.

## Decision

1. **Customer cancels: the charge is kept, at any stage.** `cancel_job` keeps the whole
   `service_charge_minor` when the caller is the customer, whether or not a cancellation fee
   applies. The customer is refunded the price (less any fee, and the fee's gateway cost where
   that already applied) plus any goods money; the cancellation fee rules are unchanged.
2. **Provider cancels: the charge comes back.** When the caller is the job's provider or worker,
   the whole charge is refunded with the price. As before, the provider is told the refund in the
   job's own terms and never sees the charge (ADR-0040 decision 4).
3. **Disputes: the outcome decides.** `resolve_dispute` records no fault field, and adding one
   would change the officer console's call while that console is being rebuilt. So the outcome is
   the test: a decision that gives the customer **any** of the price back finds the provider or
   Suskii at fault and returns the **whole** charge; a decision that gives nothing back keeps it.
   `dispute_resolution_quote` shows the officer the same numbers before they decide.
4. **Unchanged:** a card success after its attempt had closed (`paid_after_close`) refunds the whole
   payment, charge included, because no service could be given; this is the carve-out ADR-0040's
   note asked a superseding ADR to name, and it is the owner's rule applied (not the customer's
   doing). A chargeback takes back everything, because the bank forces it. Goods money and tips
   carry no charge.
5. **No cancelling once the provider marks the job done.** `cancel_job` refuses a **customer** at
   `completed_by_provider` with `ERR_JOB_NOT_CANCELLABLE` and the detail "the job is marked done:
   open a dispute instead", the code every other refusal uses. The goods-receipt refusal is
   checked first and keeps its own detail. `open_dispute` already accepts `completed_by_provider`.
   A provider can still cancel at that stage, which refunds the customer in full; the contract's
   transition 25 (`contracts/v1/state-machines/job.json`) now lists it, as the code always allowed.
6. **No cash referral rewards.** `countries.referral_rate_bps` is 0 in every country, and its column
   default is 0, so a wave-1 country (ADR-0048: Rwanda's terms) cannot start paying 2.5% the day it
   opens. At a rate of 0, `referral_track_job` and `accrue_referrals` write nothing: no commission
   rows, no ledger lines, and settlement goes ahead. Codes and attribution keep working, so who
   introduced whom is still recorded. Rewards come back only deliberately: a two-signature
   `propose_config_change` on the country, or a referral campaign.

Built in `20261218190000_owner_decisions_2026_12_18.sql`, which replaces `cancel_job`,
`resolve_dispute` and `dispute_resolution_quote` whole from their latest definitions; signatures,
returns and error codes are unchanged. Tested in `126_owner_decisions_1218_test.sql`, with the
earlier tests that encoded the old rule updated (`100_service_charge`, `104_review_money_fixes`,
`115_direct_payment_removed`) and the referral tests given a country that pays (`35_referrals`,
`38_hardening`).

## Consequences

- **None of decisions 1, 2 and 5 reaches a user yet.** Neither app calls `cancel_job`: both call
  `cancel_request`, which refuses every paid job, so a paid job cannot be cancelled in the app at
  all. Kimi was asked to wire it on 2026-09-21 and it is still open (`HANDOFF.md`, 2026-12-18).
  Until then a paid job is cancelled only through support. The dispute rule (decision 3) does
  reach users, through the officer console.
- A customer who cancels before the provider sets off gets the price back but not the 5%. The app
  must say so before they confirm, and the cancel action must be hidden once the job is marked
  done (both filed for the frontend in `HANDOFF.md`).
- A provider's cancellation now costs the platform the whole charge it would have kept.
- A partial dispute refund returns more than before (the whole charge, not a share), so a decision
  of a small token refund is no longer cheap for the platform; officers see it in the quote.
- The app and websites still describe referral rewards; that wording is wrong from this change
  until the frontend is updated (filed in `HANDOFF.md`).
- Ledger balance is unaffected: in both `cancel_job` and `resolve_dispute` the entries balance
  whatever the split between charge kept and charge returned, which the tests assert.
