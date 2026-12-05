# ADR-0034: In-app payments through Flutterwave, 10% commission, the platform carries the gateway's fees

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-05 |
| Deciders | Owner, for the client, in writing (the brief quoted below, and the answer on fee bearing) |
| Supersedes | ADR-0025 **for Nigeria and Rwanda, once each is switched** (direct payment stays available as a country setting). ADR-0003 on who bears the collection fee. OD-06's 12.5% (now 10%). OD-10's "the provider bears the transfer fee" |
| Related | ADR-0002 ("held", never "escrow"), ADR-0011 (ledger), ADR-0018 (field encryption), money-flows 1a–1d, RB-02, RB-03, RB-04, `docs/research/flutterwave-api.md`, `docs/audit/AUDIT-2026-12-05-payments.md` |

## Context

ADR-0025 took money out of the app because the personal Play developer account could not
carry financial features. The app moved to the Faberon Group Technologies Limited organisation
account on 2026-12-04. The Phase 5 money system — ledger, holds, refunds, disputes, payouts,
withdrawals and the gateway seam — was built in September and has waited for a gateway since.
Spike S-12 was blocked on merchant accounts; the owner now has a Flutterwave account in test mode.

The owner's brief (2026-12-05) asks for the original model back: the customer pays Suskii, the
funds are held and tracked, 10% commission is taken, and the provider's 90% is released after
completion. NGN and RWF, Flutterwave test mode only, secrets only in backend environment
variables, every payment verified with Flutterwave's API, webhooks verified, de-duplicated and
replay-protected, and nothing claimed as done that is not built and tested.

Asked who carries Flutterwave's fees, the owner chose **"Suskii absorbs it"**: the provider gets
exactly 90% of the agreed price.

Later the same day: "for people in Rwanda, integrate the different payout system … MTN Mobile
money (MoMo), Airtel Money, Visa & Mastercard, Bank transfers".

## Decision

1. **Terms.** `commission_rate_bps` = 1000 and `gateway_fee_bearer` = `platform` in
   `remote_config`. The rate is snapshotted at `start_payment` and the bearer at capture, so a
   job keeps the terms it was paid under. A platform-borne fee is written as `0` in
   `jobs.actual_gateway_fee_minor`, which every earnings path already subtracts; the fee is still
   posted to `gateway_fees` as the platform's cost. Transfer fees are charged on top of the payout,
   so the provider receives the whole payout.
2. **Flutterwave v3** (`_shared/payments/flutterwave.ts`), written from the official
   documentation and OpenAPI file, read on 2026-12-05 and recorded with sources in
   `docs/research/flutterwave-api.md`: hosted checkout (`POST /v3/payments`), verification by
   reference, the `verif-hash` webhook header, transfers, transfer lookup, bank name enquiry,
   refunds by charge id, and the bank list. Amounts cross the boundary in major units through
   `money.ts`, which knows RWF has no minor unit.
3. **Nothing is believed without asking Flutterwave.** A webhook is verified by hash, stored raw,
   de-duplicated on event + id + status, and then the charge or transfer is looked up by our own
   reference or id. Only the looked-up amount and currency reach `gateway_capture_payment`, which
   compares both to what we asked for. A late, short, wrong-currency or unknown capture becomes a
   `payment_exceptions` row for finance, and the webhook is acknowledged.
4. **Reconciliation does not depend on webhooks.** The payments worker runs every minute there is
   outbox work, and every five minutes it asks about pending payments and unfinished transfers.
   An app-facing function, `payments-client`, gives the customer the checkout link immediately and
   checks the payment when they return from it, throttled per payment.
5. **Payout accounts** are typed in the app and sealed in the database (ADR-0018 class
   `payout_account`), with a blind index and a masked copy. Only `service_role` can open one, and
   every open is audited. A Nigerian bank account is checked by name enquiry; where Flutterwave
   documents none (Rwanda, mobile money), `name_check` records `not_available` and the app tells the
   provider to check the number.
6. **Rwanda pays out to MTN MoMo, Airtel Money and bank accounts.** Visa and Mastercard are ways
   to pay at checkout, not ways to be paid: Flutterwave's RWF payout routes are mobile money and bank
   transfer. Operators are country configuration (`config.server.mobile_money_operators`), because
   the documentation lists Rwanda's codes as `MPS` and `MTN` without saying which network `MPS`
   reaches. VERIFY-IN-RESEARCH; the first test-mode transfer settles it (RB-04).
7. **Test mode is enforced in code.** A live key is refused unless `FLW_ALLOW_LIVE=true`, and a test
   key is refused in production unless `FLW_ALLOW_TEST_IN_PRODUCTION=true`. The brief forbids live
   mode without explicit authorisation, and that authorisation should be a deliberate setting, not a
   key pasted into the wrong place.
8. **The switch per country is configuration**, not code: `payment_mode` `in_app` plus
   `payment_providers: ["flutterwave"]` and `payout_providers: ["flutterwave"]`. It is made on
   staging first. Production needs the owner's SQL and an app release.

## Consequences

- Every Phase 5 pgTAP file written around the 12.5% worked example now pins those terms at its
  top: they test the mechanics, and the example is still the clearest way to read them.
  `98_flutterwave_payments_test` tests the new terms.
- Flutterwave asks merchants to whitelist the IPs that call the Transfer API. Edge Functions have
  no fixed IP, so **live payouts probably need a fixed-IP relay** (RB-04). Test mode is not
  affected.
- "Held" is a ledger state. Flutterwave is a payment processor, not a licensed escrow agent, and
  nothing in the product may say otherwise (ADR-0002).
- The Play listing must declare financial features on the Faberon account before an in-app payment
  build ships.
