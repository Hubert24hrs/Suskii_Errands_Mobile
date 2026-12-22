# ADR-0066: Until the gateway may send transfers, a person sends them, through a channel of its own

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-22 |
| Deciders | The owner (OD-89: "since the customer can pay, we can transfer the money to the service provider (until we fix the flutterwave transfer)"), Claude Code for how |
| Supersedes | Nothing. Narrows ADR-0057, decision 5, to payouts that a gateway sends |
| Related | ADR-0011 (ledger), ADR-0034 (Flutterwave), ADR-0042, ADR-0057, OD-89, OD-90, RB-04, migrations `20261222120440` to `20261222120500`, tests `149_pay_by_hand` and `149_payout_waits_for_balance` |

## Context

Customers can pay in the app, but the gateway account may not send transfers yet, so providers would
earn money that nothing pays out. ADR-0057 rightly refuses to let anybody mark a gateway's payout as
paid: the transfer can still go through, and the person would be paid twice.

## Decision

1. **By hand is a channel, given to a payout when its row is made and kept for good.**
   `payouts.gateway = 'manual'`. The switch `payouts.by_hand` (per country, off when absent) is read
   in one place, `private.create_payout`, and decides only for the payouts made after it. A payout
   made for the gateway never becomes one paid by hand: it is proven unsent, released, and replaced
   by a new row.
2. **The two channels never meet.** The worker gets no instruction for a manual payout, and every
   function a gateway answers through refuses it. Staff functions see manual payouts only.
3. **One person at a time.** Taking a payout gives the account number to one member of staff and
   keeps everybody else off it. Only they, or a super admin, say how it ended. Nobody pays
   themselves. Each action needs a fresh code, and each time a number is shown there is an audit row.
4. **Paid means a bank reference.** One reference proves one payout. A returned payment is recorded
   as the gateway's reversal is.
5. **What the bank did is always written down.** Hours pass between making a payout and paying it,
   so taking one checks again that the job still waits, that no chargeback is under review and that
   the balance covers it. Recording a payment that has already left never fails for those reasons;
   finance is told instead.
6. **The books say whose money it was.** `platform_bank` is the company's own account. Below zero is
   what the company has advanced and may take out of the gateway's balance later.
7. **Waiting has an alarm.** The money check warns from the first payout and fails when the oldest
   has waited 12 hours.
8. **An account the gateway does not check is checked by a person**, who types the number into the
   bank's app and compares the name. Only where payouts are made by hand.
9. **A payout that the gateway's balance does not cover waits, unsent, until it does.** It counts as
   never sent only while the database has not given its account number out, and only such a payout
   may be ended and paid again without looking at the gateway.

## Consequences

The company needs money in its own bank for what it pays, until the gateway lets it take the
customers' money out. The bank's charge is the platform's, as the gateway's fee is. Somebody has to
look at the list every working day. Turning the switch off sends new payouts through the gateway at
once; those already on the list are still finished by hand.
