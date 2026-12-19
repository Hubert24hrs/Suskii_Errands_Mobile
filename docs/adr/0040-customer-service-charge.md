# ADR-0040: A 5% customer service charge, separate from the provider's 10% commission

| | |
|---|---|
| Status | Accepted; decision 5 superseded by ADR-0054 (2026-12-18) |
| Date | 2026-12-08 |
| Deciders | Owner, for the client, in writing (the brief of 2026-12-07 and its summary) |
| Supersedes | ADR-0034 on what the customer pays (the agreed price alone). ADR-0034's 10% commission and "the platform carries every gateway fee" stand. OD-04's 3% goods-money surcharge while the platform bears the fees |
| Related | ADR-0034 (Flutterwave), ADR-0002 ("held", never "escrow"), ADR-0011 (ledger), ADR-0041 (payment methods), `docs/plan/money-flows.md`, OD-67 |

## Context

The owner's brief (2026-12-07) splits the platform's take into two halves. The customer pays a
**5% service charge on top of the original service price**, shown as its own "Service charge"
line at checkout before paying. The provider pays the **10% commission**, deducted from their
earnings. The platform bears Flutterwave's and every other processing fee: none is deducted from
the provider or added to the customer. The owner's summary: "the platform takes 15% (5% from
customer, 10% from services provider payment); customer shouldn't see the 10% deduction while the
service provider shouldn't see the platform 5% service charge."

The worked example: a 100,000 job costs the customer 105,000, the provider is owed 90,000, and
the platform's gross revenue is 15,000, less the processing fees. Everything is calculated on the
server, the whole payment is held, and it must work in Nigeria, Rwanda and the countries that
follow.

Until now the customer paid the agreed price, and every job participant could read the payment
row. With a service charge inside `payments.amount_minor`, a provider able to read that row
could subtract their way to the charge.

## Decision

1. **The terms are configuration.** `service_charge_bps` = 500 in `remote_config`, server-only,
   with `service_charge_bps_<cc>` for a country that differs; `commission_rate_bps` stays 1000.
   The charge is snapshotted on the payment (`payments.service_charge_bps`,
   `service_charge_minor`) as the commission is on the job, so a job keeps the terms it was paid
   under.
2. **One function does the arithmetic.** `private.customer_charge` computes the customer's lines:
   the price, any promo discount, the service charge on the **agreed price before the promo**
   (the owner's "original service price"), the goods money, and the total. `start_payment`
   charges it; `get_payment_quote` shows it before anything is charged, so what the customer saw
   is what they pay. Half-even rounding in minor units, never floats.
3. **The whole payment is held** (`amount_minor` includes the charge), so the hosted checkout and
   every amount check against Flutterwave already include it. The charge becomes revenue in its
   own ledger account, `service_charge_revenue`, when the commission does (posting 1c), so the
   books report the two streams separately.
4. **Each side sees only its half.** The customer sees price, charge and total
   (`get_payment_quote`, the payment's snapshot). The provider sees price, the 10% and their net
   through `get_job_earnings`, which knows nothing of the charge. A payment and its refunds are
   the **payer's** records (`payments_read_payer`, `refunds_read`); a provider reads none. The
   customer's apps stop selecting the commission columns on `jobs`, which are revoked from
   clients in a later release once `min_supported_app_version` has moved past every app that
   still reads them (expand, then contract).
5. **The charge follows the price on the way back.** A refund of part of the job's payment
   returns the same share of the charge; a fault-free cancellation returns all of it; a late
   cancellation keeps only the charge on the cancellation fee; a chargeback takes back everything.
   These are Claude Code's defaults, not the owner's words, and are open as **OD-67**.
6. **No processing fee reaches the customer.** The goods-money surcharge (OD-04) applies only
   while the provider bears the gateway's fees. Under ADR-0034 the platform bears them, so a
   customer no longer pays 3% extra on an item float. A tip carries no service charge.
7. **Back office.** `admin_finance_summary` reports commission revenue, service-charge revenue,
   processing fees and net revenue separately; `dispute_resolution_quote` shows an officer the
   customer's and the provider's side of a proposed resolution before it is made. A change to
   either rate needs two approvals through `propose_config_change`.

## Consequences

- The owner's example holds to the unit in pgTAP (`100_service_charge_test`): 105,000.00 charged
  and held, 90,000.00 owed to the provider, 15,000.00 of revenue in two accounts, less the fee.
- `resolve_dispute` could not resolve a dispute on a promo job (the entries did not balance and
  `ledger.post` refused them); fixed in the same migration.
- Older payments have no rate and a zero charge; every screen shows them as they were charged.
- Apps released before this change still read `jobs.commission_minor` and `net_minor`. Those
  figures are the provider's and never include the charge, so nothing leaks; the column revoke
  waits for those apps to age out.
- Rwanda's charge rounds to whole francs (RWF has no minor unit).
- The admin console's commission tab edits `countries.commission_rate_bps`, which charging does
  not read, and has no control for `service_charge_bps`. Filed for the console.

## Notes

- **2026-12-17, audit fix A.4.** A card success that arrives after its payment attempt had failed
  or expired, when the job can no longer take it, is refunded in full with reason
  `paid_after_close`, the service charge included (no service could be given). The owner's
  2026-12-15 answer to OD-67 is "never refund the service charge"; this case is recorded as a
  carve-out for the owner to confirm in `docs/OPEN-DECISIONS.md` (note under OD-67). The decision
  above is unchanged; if the owner's answer is built, it needs a superseding ADR that names this
  carve-out.
- **2026-12-18, superseded in part by ADR-0054.** The owner settled OD-67: the charge is kept when
  the customer cancels and returned in full when the provider cancels or a dispute decision gives
  any of the price back. Decision 5 above no longer describes the system; ADR-0054 does, and it
  names the `paid_after_close` carve-out as the owner's rule applied.
